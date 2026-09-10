import Foundation

#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#endif

// MARK: - Process Execution Helper

struct CommandResult: Sendable {
    let exitCode: Int32
    let output: String
}

@discardableResult
func runCommand(_ executable: String, _ args: [String], echoOnError: Bool = true) -> CommandResult {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: executable)
    process.arguments = args

    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = pipe

    do {
        try process.run()
        process.waitUntilExit()
    } catch {
        if echoOnError {
            fputs("Error executing \(executable): \(error)\n", stderr)
        }
        return CommandResult(exitCode: -1, output: "\(error)")
    }

    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    let output = String(data: data, encoding: .utf8) ?? ""
    return CommandResult(exitCode: process.terminationStatus, output: output)
}

func which(_ tool: String) -> String {
    let result = runCommand("/usr/bin/which", [tool], echoOnError: false)
    let trimmed = result.output.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.isEmpty ? tool : trimmed
}

// MARK: - MTime & Self-Recompilation

func getMTime(url: URL) -> Date? {
    guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
        let mtime = attrs[.modificationDate] as? Date
    else {
        return nil
    }
    return mtime
}

func checkSelfRecompile() {
    let scriptURL = URL(fileURLWithPath: "Scripts/EmbeddedCheck.swift").standardizedFileURL
    let binaryURL = URL(fileURLWithPath: "Scripts/EmbeddedCheck").standardizedFileURL

    let currentExecutable = URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL

    if currentExecutable.path == binaryURL.path {
        if let scriptMTime = getMTime(url: scriptURL),
            let binMTime = getMTime(url: binaryURL),
            scriptMTime > binMTime
        {
            print("⚙ EmbeddedCheck.swift was modified; recompiling binary...")
            let swiftc = which("swiftc")
            let result = runCommand(swiftc, ["-Ounchecked", scriptURL.path, "-o", binaryURL.path])
            guard result.exitCode == 0 else {
                fputs("Failed to recompile EmbeddedCheck:\n\(result.output)\n", stderr)
                exit(1)
            }
            // Re-exec the updated binary
            var cArgs = CommandLine.arguments.map { strdup($0) }
            cArgs.append(nil)
            execv(binaryURL.path, cArgs)
        }
    }
}

// MARK: - Target Matrix & Data Types

struct EmbeddedTarget: Sendable {
    let id: String
    let name: String
    let flags: [String]
}

let embeddedTargets: [EmbeddedTarget] = [
    EmbeddedTarget(
        id: "m4",
        name: "ARM Cortex-M4 (armv7em-none-none-eabi)",
        flags: [
            "--target=armv7em-none-none-eabi",
            "-mcpu=cortex-m4",
            "-mthumb",
        ]
    ),
    EmbeddedTarget(
        id: "rv32",
        name: "RISC-V 32-bit (riscv32-unknown-none-elf)",
        flags: [
            "--target=riscv32-unknown-none-elf",
            "-march=rv32imc",
            "-mabi=ilp32",
        ]
    ),
]

struct UnitCompilationResult: Sendable {
    let targetId: String
    let cpp: String
    let objPath: String
    let exitCode: Int32
    let output: String
    let wasRebuilt: Bool
}

// MARK: - Main Concurrent Embedded Check

checkSelfRecompile()

let fileManager = FileManager.default
let cxxSourceDir = "Sources/CoreCxx"
let cxxIncludeDir = "Sources/CoreCxx/include"
let buildDir = ".build"

try? fileManager.createDirectory(atPath: buildDir, withIntermediateDirectories: true)

// 1. Procedurally discover all C++ source files
guard let files = try? fileManager.contentsOfDirectory(atPath: cxxSourceDir) else {
    fputs("Error: Could not list directory \(cxxSourceDir)\n", stderr)
    exit(1)
}

let cppFiles = files.filter { $0.hasSuffix(".cpp") }.sorted()
guard !cppFiles.isEmpty else {
    fputs("Warning: No .cpp files found in \(cxxSourceDir)\n", stderr)
    exit(0)
}

// 2. Discover all headers to check mtime dependencies
let headerFiles =
    (try? fileManager.contentsOfDirectory(atPath: cxxIncludeDir))?
    .filter { $0.hasSuffix(".hpp") || $0.hasSuffix(".h") }
    .map { "\(cxxIncludeDir)/\($0)" } ?? []

var newestHeaderMTime: Date = .distantPast
for h in headerFiles {
    if let m = getMTime(url: URL(fileURLWithPath: h)), m > newestHeaderMTime {
        newestHeaderMTime = m
    }
}

let clangxx = which("clang++")
let llvmNm = which("llvm-nm")
let llvmAr = which("llvm-ar")
let llvmReadelf = which("llvm-readelf")

// 3. Parallel Compilation using TaskGroup across all Targets & Source Files
let compilationResults = await withTaskGroup(of: UnitCompilationResult.self) { group in
    for target in embeddedTargets {
        for cpp in cppFiles {
            let sourcePath = "\(cxxSourceDir)/\(cpp)"
            let baseName = (cpp as NSString).deletingPathExtension
            let objPath = "\(buildDir)/\(baseName)_\(target.id).o"

            let sourceMTime = getMTime(url: URL(fileURLWithPath: sourcePath)) ?? .distantFuture
            let objMTime = getMTime(url: URL(fileURLWithPath: objPath))

            let needsRebuild: Bool
            if let objMTime = objMTime {
                needsRebuild = (sourceMTime > objMTime) || (newestHeaderMTime > objMTime)
            } else {
                needsRebuild = true
            }

            group.addTask {
                if !needsRebuild {
                    return UnitCompilationResult(
                        targetId: target.id,
                        cpp: cpp,
                        objPath: objPath,
                        exitCode: 0,
                        output: "",
                        wasRebuilt: false
                    )
                }

                var clangArgs = [
                    "-std=c++2b",
                    "-ffreestanding",
                    "-fno-exceptions",
                    "-fno-rtti",
                    "-nostdinc++",
                    "-I\(cxxIncludeDir)",
                    "-DCORE_FREESTANDING=1",
                    "-Wnullability",
                    "-Wnullability-completeness",
                    "-Wnullable-to-nonnull-conversion",
                ]
                clangArgs += target.flags
                clangArgs += ["-c", sourcePath, "-o", objPath]

                let result = runCommand(clangxx, clangArgs)
                return UnitCompilationResult(
                    targetId: target.id,
                    cpp: cpp,
                    objPath: objPath,
                    exitCode: result.exitCode,
                    output: result.output,
                    wasRebuilt: true
                )
            }
        }
    }

    var collected: [UnitCompilationResult] = []
    for await res in group {
        collected.append(res)
    }
    return collected
}

// MARK: - Rich Error Diagnostics Helper

func reportFailure(
    title: String,
    target: EmbeddedTarget,
    unit: String? = nil,
    category: String,
    details: [String],
    suggestions: [String],
    rawOutput: String? = nil
) -> Never {
    let red = "\u{001B}[1;31m"
    let yellow = "\u{001B}[1;33m"
    let cyan = "\u{001B}[1;36m"
    let bold = "\u{001B}[1m"
    let reset = "\u{001B}[0m"

    fputs("\n\(red)╔════════════════════════════════════════════════════════════════════════════════\(reset)\n", stderr)
    fputs("\(red)║ FREESTANDING EMBEDDED CHECK FAILED: \(title)\(reset)\n", stderr)
    fputs("\(red)╚════════════════════════════════════════════════════════════════════════════════\(reset)\n\n", stderr)

    fputs("  \(bold)Target:\(reset)     \(cyan)\(target.name) [\(target.id)]\(reset)\n", stderr)
    fputs("  \(bold)Flags:\(reset)      \(target.flags.joined(separator: " "))\n", stderr)
    if let u = unit {
        fputs("  \(bold)Unit:\(reset)       \(u)\n", stderr)
    }
    fputs("  \(bold)Category:\(reset)   \(yellow)\(category)\(reset)\n\n", stderr)

    fputs("  \(bold)Diagnostics:\(reset)\n", stderr)
    for d in details {
        fputs("    • \(d)\n", stderr)
    }
    fputs("\n", stderr)

    if let raw = rawOutput, !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        fputs("  \(bold)Tool Output:\(reset)\n", stderr)
        for line in raw.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: .newlines) {
            fputs("    │ \(line)\n", stderr)
        }
        fputs("\n", stderr)
    }

    if !suggestions.isEmpty {
        fputs("  \(bold)Remedy / Suggestions:\(reset)\n", stderr)
        for s in suggestions {
            fputs("    👉 \(s)\n", stderr)
        }
        fputs("\n", stderr)
    }

    exit(1)
}

// Check for any compilation failures
for res in compilationResults where res.exitCode != 0 {
    let target = embeddedTargets.first(where: { $0.id == res.targetId }) ?? embeddedTargets[0]
    reportFailure(
        title: "Compilation Error in \(res.cpp)",
        target: target,
        unit: res.cpp,
        category: "Clang++ Freestanding Compilation Failure",
        details: [
            "Source file: \(cxxSourceDir)/\(res.cpp)",
            "Target object: \(res.objPath)",
            "Compiler exited with code \(res.exitCode)",
        ],
        suggestions: [
            "Ensure the source file does not include standard library headers (e.g. <vector>, <string>, <iostream>).",
            "Verify all types satisfy -std=c++2b -ffreestanding -fno-exceptions -fno-rtti.",
            "Inspect compiler diagnostics below to locate the syntax or semantic error.",
        ],
        rawOutput: res.output
    )
}

// 4. Archive (.a) Creation & Multi-Target Freestanding Checks
for target in embeddedTargets {
    let targetObjs = cppFiles.map { cpp in
        let baseName = (cpp as NSString).deletingPathExtension
        return "\(buildDir)/\(baseName)_\(target.id).o"
    }
    let archivePath = "\(buildDir)/libCoreCxx_\(target.id).a"

    // 4a. Build static archive with llvm-ar
    let arResult = runCommand(llvmAr, ["crs", archivePath] + targetObjs)
    guard arResult.exitCode == 0 else {
        reportFailure(
            title: "Static Archive Creation Failed",
            target: target,
            category: "llvm-ar Archiving Failure",
            details: ["Failed to archive objects into \(archivePath)"],
            suggestions: ["Check file permissions in \(buildDir) and object file integrity."],
            rawOutput: arResult.output
        )
    }

    // 4b. Verify zero undefined symbols with llvm-nm --undefined-only
    let nmResult = runCommand(llvmNm, ["--undefined-only", archivePath])
    guard nmResult.exitCode == 0 else {
        reportFailure(
            title: "Symbol Inspection Failed",
            target: target,
            category: "llvm-nm Tool Failure",
            details: ["Failed executing llvm-nm --undefined-only on \(archivePath)"],
            suggestions: ["Verify LLVM toolchain installation."],
            rawOutput: nmResult.output
        )
    }

    let rawLines = nmResult.output.components(separatedBy: .newlines)
    var undefinedSymbolsByObject: [String: [String]] = [:]
    var currentObj: String = "unknown"

    for line in rawLines {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty { continue }
        if trimmed.hasSuffix(":") {
            currentObj = String(trimmed.dropLast())
            continue
        }
        if trimmed.contains(" U ") || trimmed.hasPrefix("U ") {
            undefinedSymbolsByObject[currentObj, default: []].append(trimmed)
        }
    }

    if !undefinedSymbolsByObject.isEmpty {
        var detailLines: [String] = []
        for (obj, symbols) in undefinedSymbolsByObject {
            detailLines.append("\(obj):")
            for sym in symbols {
                detailLines.append("  \(sym)")
            }
        }
        reportFailure(
            title: "Undefined External Symbols Detected",
            target: target,
            category: "Freestanding Unresolved Reference Violation",
            details: detailLines,
            suggestions: [
                "Freestanding code cannot have unresolved external references; bare-metal targets lack dynamic linkers.",
                "If soft-math routines appear (e.g. __aeabi_uidiv, __aeabi_lmul), provide explicit non-dividing or 32-bit math algorithms.",
                "Ensure functions are fully defined inline or within linked C++ translation units.",
            ]
        )
    }

    // 4c. Deep Poison / Forbidden Symbol Scan across archive symbol table
    let nmAll = runCommand(llvmNm, [archivePath])
    let exactForbidden = [
        "malloc", "free", "realloc", "calloc", "posix_memalign", "aligned_alloc",
        "printf", "fprintf", "sprintf", "snprintf", "puts", "exit", "abort",
    ]
    let prefixForbidden = ["__cxa_", "_Unwind_", "__gxx_personality"]

    let allLines = nmAll.output.components(separatedBy: .newlines)
    for line in allLines {
        let parts = line.trimmingCharacters(in: .whitespaces).components(separatedBy: .whitespaces)
        guard let symName = parts.last, !symName.isEmpty else { continue }

        if exactForbidden.contains(symName) {
            reportFailure(
                title: "Forbidden Libc Symbol Referenced: '\(symName)'",
                target: target,
                category: "Libc / Heap Dependency Violation",
                details: [
                    "Found symbol: '\(symName)' in archive \(archivePath)",
                    "Bare-metal embedded systems cannot assume libc malloc/free/printf are available.",
                ],
                suggestions: [
                    "Replace malloc/free with Arena bump allocation or CRPool.",
                    "Ensure #pragma clang poison malloc free is not bypassed.",
                ]
            )
        }

        for prefix in prefixForbidden {
            if symName.hasPrefix(prefix) {
                reportFailure(
                    title: "Forbidden C++ Runtime Symbol: '\(symName)'",
                    target: target,
                    category: "C++ Exception / RTTI Leak",
                    details: [
                        "Found exception/unwinding symbol: '\(symName)'",
                        "Embedded Swift targets disallow C++ exception throwing and runtime typeinfo.",
                    ],
                    suggestions: [
                        "Verify that all C++ methods are marked 'noexcept'.",
                        "Ensure -fno-exceptions and -fno-rtti flags are passed to clang++.",
                    ]
                )
            }
        }
    }

    // 4d. Section Inspection: Ensure NO exception frame tables (.eh_frame / .gcc_except_table)
    let readelf = runCommand(llvmReadelf, ["-S", archivePath])
    if readelf.exitCode == 0 {
        if readelf.output.contains(".eh_frame") || readelf.output.contains(".gcc_except_table") {
            reportFailure(
                title: "Exception Unwinding Section Found",
                target: target,
                category: "ELF Section Hygiene Violation",
                details: ["Found .eh_frame or .gcc_except_table section in \(archivePath)"],
                suggestions: [
                    "Ensure clang++ is called with -fno-exceptions.",
                    "Check for templates or destructors generating implicit landing pads.",
                ]
            )
        }
    }
}

// Compact, clean success output
print("✔ checks passed!")
