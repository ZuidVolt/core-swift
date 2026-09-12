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

// 2b. Runtime trap-primitive ban (validation contract, see core_freestanding.hpp §0).
// CoreCxx must never trap: a C++ trap bypasses the Swift Panic hook (no embedded
// cleanup, no test interception). Compile-time static_assert/_Static_assert are
// explicitly allowed; everything below aborts, traps, or kills at RUNTIME.
let trapBannedTokens = [
    "__builtin_trap", "__builtin_abort", "__builtin_unreachable",
    "abort(", "assert(", "unreachable(",
    "__assert", "__assert_fail", "__assert_rtn",
]
let trapDisplayTarget = embeddedTargets[0]
var inBlockComment = false
for relPath in (cppFiles.map { "\(cxxSourceDir)/\($0)" } + headerFiles) {
    guard let content = try? String(contentsOfFile: relPath, encoding: .utf8) else { continue }
    for (lineIndex, rawLine) in content.components(separatedBy: .newlines).enumerated() {
        // Strip comments: policy prose routinely names the banned primitives
        // (e.g. "no assert(), no abort()"). Only code is scanned. Block
        // comments are tracked across lines; string literals are left intact
        // (reword any message literal that trips the scan).
        var line = rawLine
        if inBlockComment {
            if let end = line.range(of: "*/") {
                line = String(line[end.upperBound...])
                inBlockComment = false
            } else {
                continue
            }
        }
        while let start = line.range(of: "/*") {
            if let end = line.range(of: "*/", range: start.upperBound..<line.endIndex) {
                line.removeSubrange(start.lowerBound..<end.upperBound)
            } else {
                line = String(line[..<start.lowerBound])
                inBlockComment = true
                break
            }
        }
        if inBlockComment { continue }
        if let comment = line.range(of: "//") {
            line = String(line[..<comment.lowerBound])
        }
        let isStaticAssert = line.contains("static_assert") || line.contains("_Static_assert")
        for token in trapBannedTokens {
            if token == "assert(" && isStaticAssert { continue }
            if line.contains(token) {
                reportFailure(
                    title: "Runtime Trap Primitive '\(token)' in CoreCxx",
                    target: trapDisplayTarget,
                    unit: "\(relPath):\(lineIndex + 1)",
                    category: "Validation Contract Violation (core_freestanding.hpp §0)",
                    details: [
                        "Source file: \(relPath), line \(lineIndex + 1)",
                        "Matched token: '\(token)'",
                        "C++ traps bypass the Swift Panic hook: no embedded cleanup runs, no test can intercept.",
                    ],
                    suggestions: [
                        "Return a sentinel (nullptr, false, -1, 0) and let the Swift caller decide (panic, fallible return, nil propagation).",
                        "Move the validation to Swift at the FFI boundary using stdlib `precondition` (mode-coupled) — never `runtimePrecondition` (always-on).",
                        "Compile-time checks via static_assert remain allowed.",
                    ],
                    rawOutput: line.trimmingCharacters(in: .whitespaces)
                )
            }
        }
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
                    // One section per function/data item so firmware links with
                    // -Wl,--gc-sections can drop unused C++ (else whole .text rides along).
                    "-ffunction-sections",
                    "-fdata-sections",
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

// MARK: - Swift Embedded Stage (gated on Swift 6.4 + embedded stdlib)
//
// Compiles every Sources/Core/**/*.swift for the bare-metal targets below using
// the same freestanding C++ headers the C++ stage validates.
//
// Master switch: set to `true` once a Swift ≥ 6.4 toolchain shipping
// lib/swift/embedded/ is available. While `false`, the Swift stage is skipped
// silently (no warning) and only the C++ checks run. When re-enabled, the
// discovery gate below still enforces version ≥ 6.4 + embedded stdlib presence,
// so an older embedded-capable toolchain (e.g. 6.3.x) can never slip through —
// it fails with an explicit version error instead.
//
// Discovery order (when enabled):
//   1. $SWIFT_EMBEDDED_SWIFTC (explicit override)
//   2. /usr/bin/swiftc, then `which swiftc`
// The first candidate that is both version >= 6.4 AND ships the embedded
// stdlib for armv7em-none-none-eabi wins. Rationale: our sources require Swift
// 6.4 language semantics (relaxed ~Copyable/~Escapable conformances, subscript
// lifetime inference); older embedded-capable toolchains (e.g. 6.3.x) cannot
// parse them, so running the stage there would only produce version noise.
//
// NOTE on triples: Swift uses `riscv32-none-none-eabi` where the C++ matrix
// above uses `riscv32-unknown-none-elf`. The vendor field does not affect
// codegen (identical rv32imc/ilp32); only arch/ABI must match for linking.
// (Declared as `var` so the compiler does not emit dead-code warnings while
// the stage is switched off; treat as a constant.)
var swiftEmbeddedChecksEnabled = false

struct SwiftEmbeddedTarget: Sendable {
    let id: String
    let name: String
    let triple: String
    let xccFlags: [String]
}

let swiftEmbeddedTargets: [SwiftEmbeddedTarget] = [
    SwiftEmbeddedTarget(
        id: "m4",
        name: "ARM Cortex-M4",
        triple: "armv7em-none-none-eabi",
        xccFlags: ["-mcpu=cortex-m4", "-mthumb"]
    ),
    SwiftEmbeddedTarget(
        id: "rv32",
        name: "RISC-V 32-bit",
        triple: "riscv32-none-none-eabi",
        xccFlags: ["-march=rv32imc", "-mabi=ilp32"]
    ),
]

func swiftVersion(of swiftc: String) -> (major: Int, minor: Int)? {
    let res = runCommand(swiftc, ["--version"], echoOnError: false)
    guard res.exitCode == 0 else { return nil }
    let first = res.output.components(separatedBy: .newlines).first ?? ""
    // Match the compiler version ("Apple Swift version 6.4", "Swift version
    // 6.4-dev"), NOT the driver line ("swift-driver version: 1.168.5").
    guard let marker = first.range(of: "Swift version ") else { return nil }
    let rest = String(first[marker.upperBound...])
    guard let r = rest.range(of: #"^\d+\.\d+"#, options: .regularExpression) else { return nil }
    let parts = rest[r].split(separator: ".").compactMap({ Int($0) })
    guard parts.count >= 2 else { return nil }
    return (parts[0], parts[1])
}

func toolchainRoot(forSwiftc swiftc: String) -> String? {
    var path = swiftc
    if let dest = try? fileManager.destinationOfSymbolicLink(atPath: path) {
        path =
            dest.hasPrefix("/")
            ? dest : (URL(fileURLWithPath: path).deletingLastPathComponent().appendingPathComponent(dest).path)
    }
    // Expect <root>/usr/bin/swiftc
    let url = URL(fileURLWithPath: path)
    guard url.lastPathComponent == "swiftc" else { return nil }
    let bin = url.deletingLastPathComponent()
    guard bin.lastPathComponent == "bin" else { return nil }
    let usr = bin.deletingLastPathComponent()
    guard usr.lastPathComponent == "usr" else { return nil }
    return usr.deletingLastPathComponent().path
}

/// Returns a swiftc that can compile our sources for bare metal, or nil with
/// a human-readable reason describing the newest unsuitable candidate found.
func locateSwiftEmbedded() -> (swiftc: String, detail: String)? {
    let override = ProcessInfo.processInfo.environment["SWIFT_EMBEDDED_SWIFTC"].flatMap {
        $0.isEmpty ? nil : $0
    }
    var candidates: [String] = []
    if let override {
        candidates.append(override)
    }
    candidates += ["/usr/bin/swiftc", which("swiftc")]

    var bestNote = "no swiftc candidate executed successfully"
    for swiftc in candidates {
        let isOverride = (swiftc == override)
        guard let ver = swiftVersion(of: swiftc) else {
            if isOverride {
                fputs("Error: SWIFT_EMBEDDED_SWIFTC=\(swiftc) could not be executed.\n", stderr)
                exit(1)
            }
            continue
        }
        let label = "\(swiftc) (Swift \(ver.major).\(ver.minor))"
        guard ver.major > 6 || (ver.major == 6 && ver.minor >= 4) else {
            if isOverride {
                fputs(
                    "Error: SWIFT_EMBEDDED_SWIFTC=\(swiftc) is Swift \(ver.major).\(ver.minor), older than the required Swift 6.4.\n",
                    stderr)
                exit(1)
            }
            bestNote = "\(label) is older than the required Swift 6.4"
            continue
        }
        if let root = toolchainRoot(forSwiftc: swiftc) {
            let emb = "\(root)/usr/lib/swift/embedded/armv7em-none-none-eabi"
            var isDir: ObjCBool = false
            if fileManager.fileExists(atPath: emb, isDirectory: &isDir), isDir.boolValue {
                return (swiftc, "Swift \(ver.major).\(ver.minor) + embedded stdlib")
            }
        }
        if isOverride {
            fputs(
                "Error: SWIFT_EMBEDDED_SWIFTC=\(swiftc) (Swift \(ver.major).\(ver.minor)) ships no lib/swift/embedded/ stdlib.\n",
                stderr)
            exit(1)
        }
        bestNote = "\(label) ships no lib/swift/embedded/ stdlib"
    }
    print("⚠ Swift embedded checks SKIPPED: \(bestNote).")
    print("  The Swift stage requires a Swift ≥ 6.4 toolchain shipping an embedded stdlib")
    print("  (lib/swift/embedded/<triple>/); it stays disabled until 6.4 embedded ships.")
    print("  Set SWIFT_EMBEDDED_SWIFTC=/path/to/swiftc to override discovery.")
    print("  C++ freestanding checks still run below.")
    return nil
}

func coreSwiftSources() -> [String] {
    var out: [String] = []
    guard let enumerator = fileManager.enumerator(atPath: "Sources/Core") else { return out }
    for case let relative as String in enumerator where relative.hasSuffix(".swift") {
        out.append("Sources/Core/\(relative)")
    }
    return out.sorted()
}

func resolveCoreCxxModuleMap() -> String {
    let generated = [
        ".build/out/Intermediates.noindex/GeneratedModuleMaps/CoreCxx.modulemap",
        ".build/out/Intermediates.noindex/Core.build/Debug/CoreCxx-t.build/CoreCxx.modulemap",
        ".build/out/Intermediates.noindex/Core.build/Release/CoreCxx-t.build/CoreCxx.modulemap",
    ]
    for path in generated where fileManager.fileExists(atPath: path) {
        return path
    }
    // No SwiftPM-generated map (clean checkout): synthesize a minimal umbrella
    // map outside Sources/ so it never interferes with the package itself.
    let synth = ".build/CoreCxx.embedded.modulemap"
    let absInclude = URL(fileURLWithPath: fileManager.currentDirectoryPath)
        .appendingPathComponent("Sources/CoreCxx/include").path
    let contents = "module CoreCxx [system] {\n  umbrella \"\(absInclude)\"\n  export *\n}\n"
    try? contents.write(toFile: synth, atomically: true, encoding: .utf8)
    return synth
}

func swiftEmbeddedBaseArgs(triple: String) -> [String] {
    // Proven flag set: Embedded + Lifetimes + NonescapableTypes. If a future
    // 6.4-final toolchain renames these features, the retry below drops them.
    [
        "-enable-experimental-feature", "Embedded",
        "-enable-experimental-feature", "Lifetimes",
        "-enable-experimental-feature", "NonescapableTypes",
        "-target", triple,
    ]
}

if swiftEmbeddedChecksEnabled, let tool = locateSwiftEmbedded() {
    print("⚙ Swift embedded stage: \(tool.detail) (\(tool.swiftc))")
    let swiftSources = coreSwiftSources()
    guard !swiftSources.isEmpty else {
        fputs("Error: No Swift sources found under Sources/Core\n", stderr)
        exit(1)
    }
    let modulemap = resolveCoreCxxModuleMap()

    var swiftNewest = Date.distantPast
    for src in swiftSources {
        if let m = getMTime(url: URL(fileURLWithPath: src)), m > swiftNewest {
            swiftNewest = m
        }
    }
    // Headers feed the Swift compile through C++ interop: reuse the C++ mtime.
    swiftNewest = max(swiftNewest, newestHeaderMTime)

    for target in swiftEmbeddedTargets {
        let objPath = "\(buildDir)/core_swift_\(target.id).o"
        let objMTime = getMTime(url: URL(fileURLWithPath: objPath))
        if let objMTime, swiftNewest <= objMTime {
            print("  ✓ Core Swift [\(target.id)] up to date (\(objPath))")
            continue
        }

        var args = swiftEmbeddedBaseArgs(triple: target.triple)
        for flag in target.xccFlags { args += ["-Xcc", flag] }
        args +=
            [
                "-Xcc", "-std=c++2b",
                "-Xcc", "-ffreestanding",
                "-Xcc", "-fno-exceptions",
                "-Xcc", "-fno-rtti",
                "-Xcc", "-nostdinc++",
                "-wmo", "-Osize",
                "-D", "Embedded",
                "-parse-as-library",
                "-module-name", "Core",
                "-cxx-interoperability-mode=default",
                "-Xcc", "-fmodule-map-file=\(modulemap)",
                "-I\(cxxIncludeDir)",
                "-o", objPath, "-c",
            ] + swiftSources

        func displayTarget() -> EmbeddedTarget {
            EmbeddedTarget(
                id: "swift-\(target.id)",
                name: "\(target.name) (Swift \(target.triple))",
                flags: ["-target \(target.triple)"] + target.xccFlags
            )
        }

        var result = runCommand(tool.swiftc, args)
        if result.exitCode != 0
            && (result.output.contains("unknown argument") || result.output.contains("unknown feature"))
        {
            // Future toolchain renamed the experimental features: retry once
            // with only the Embedded feature flag and re-report if it persists.
            var retryArgs: [String] = []
            var skipNext = false
            for (index, arg) in args.enumerated() {
                if skipNext {
                    skipNext = false
                    continue
                }
                if arg == "-enable-experimental-feature",
                    index + 1 < args.count,
                    args[index + 1] == "Lifetimes" || args[index + 1] == "NonescapableTypes"
                {
                    skipNext = true
                    continue
                }
                retryArgs.append(arg)
            }
            result = runCommand(tool.swiftc, retryArgs)
        }

        guard result.exitCode == 0 else {
            reportFailure(
                title: "Swift Embedded Compilation Failed",
                target: displayTarget(),
                unit: "Sources/Core/**/*.swift (\(swiftSources.count) files)",
                category: "Embedded Swift Compilation Failure",
                details: [
                    "Swift compiler: \(tool.swiftc) (\(tool.detail))",
                    "Target object: \(objPath)",
                    "Compiler exited with code \(result.exitCode)",
                ],
                suggestions: [
                    "Ensure the toolchain is Swift ≥ 6.4 with lib/swift/embedded/ for \(target.triple).",
                    "Verify Sources/Core uses only Embedded-safe constructs (no classes, no Foundation, explicit allocators).",
                    "If a 6.4-final toolchain renamed experimental features, update swiftEmbeddedBaseArgs().",
                    "Set SWIFT_EMBEDDED_SWIFTC to pin a known-good compiler.",
                ],
                rawOutput: result.output
            )
        }
        print("  ✓ Core Swift [\(target.id)] compiled (\(swiftSources.count) files → \(objPath))")
    }
}

// Compact, clean success output
print("✔ checks passed!")
