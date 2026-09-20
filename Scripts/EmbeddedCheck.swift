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

// MARK: - Filesystem & Cache Invalidation

func mtime(of path: String) -> Date? {
    guard let attrs = try? FileManager.default.attributesOfItem(atPath: path),
        let date = attrs[.modificationDate] as? Date
    else {
        return nil
    }
    return date
}

func needsRebuild(output: String, inputs: [String], dependencyMTime: Date = .distantPast) -> Bool {
    guard let outMTime = mtime(of: output) else { return true }
    if dependencyMTime > outMTime { return true }
    for input in inputs {
        if let inMTime = mtime(of: input), inMTime > outMTime {
            return true
        }
    }
    return false
}

func touch(path: String) {
    #if canImport(Darwin) || canImport(Glibc)
        utimes(path, nil)
    #else
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: path)
    #endif
}

func checkSelfRecompile() {
    let scriptPath = "Scripts/EmbeddedCheck.swift"
    let binPath = "Scripts/EmbeddedCheck"
    let currentExecutable = URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL.path

    if currentExecutable == URL(fileURLWithPath: binPath).standardizedFileURL.path,
        let s = mtime(of: scriptPath),
        let b = mtime(of: binPath),
        s > b
    {
        print("⚙ EmbeddedCheck.swift was modified; recompiling binary...")
        let swiftc = which("swiftc")
        let result = runCommand(swiftc, ["-Ounchecked", scriptPath, "-o", binPath])
        guard result.exitCode == 0 else {
            fputs("Failed to recompile EmbeddedCheck:\n\(result.output)\n", stderr)
            exit(1)
        }
        var cArgs = CommandLine.arguments.map { strdup($0) }
        cArgs.append(nil)
        execv(binPath, cArgs)
    }
}

// MARK: - Target Matrix & Compilation Data Types

enum Target: String, CaseIterable, Sendable {
    case pico
    case rv64

    var displayName: String {
        switch self {
        case .pico: "Raspberry Pi Pico v1 (armv6m-none-none-eabi)"
        case .rv64: "RISC-V 64-bit (riscv64-unknown-none-elf)"
        }
    }

    var clangFlags: [String] {
        switch self {
        case .pico:
            ["--target=armv6m-none-none-eabi", "-mcpu=cortex-m0plus", "-mthumb", "-mfloat-abi=soft"]
        case .rv64:
            ["--target=riscv64-unknown-none-elf", "-march=rv64gc", "-mabi=lp64d"]
        }
    }

    var swiftTriple: String {
        switch self {
        case .pico: "armv6m-none-none-eabi"
        case .rv64: "riscv64-none-none-eabi"
        }
    }

    var swiftExtraXccFlags: [String] {
        switch self {
        case .pico:
            ["-mcpu=cortex-m0plus", "-mthumb", "-mfloat-abi=soft", "-fshort-enums"]
        case .rv64:
            ["-march=rv64gc", "-mabi=lp64d"]
        }
    }

    func isAllowedUndefinedSymbol(_ symbol: String) -> Bool {
        switch self {
        case .pico:
            // Cortex-M0+ lacks hardware divide and 64-bit ALU instructions.
            // Standard compiler-rt / libgcc AEABI helper routines are expected runtime builtins.
            let allowedPrefixes = [
                "__aeabi_", "__clz", "__ctz", "__popcount",
                "__div", "__udiv", "__mod", "__umod", "__mul",
            ]
            let exactAllowed = [
                "time_us_64", "sleep_us", "uart_write_blocking", "uart_read_blocking",
                "uart_is_readable", "uart_is_writable",
            ]
            if exactAllowed.contains(symbol) || exactAllowed.contains(where: { "_\($0)" == symbol }) {
                return true
            }
            return allowedPrefixes.contains { symbol.hasPrefix($0) || symbol.hasPrefix("_\($0)") }
        case .rv64:
            return false
        }
    }
}

struct BuildUnitResult: Sendable {
    let target: Target
    let unitName: String
    let outputPath: String
    let exitCode: Int32
    let output: String
    let wasRebuilt: Bool
    let fileCount: Int

    init(
        target: Target,
        unitName: String,
        outputPath: String,
        exitCode: Int32,
        output: String,
        wasRebuilt: Bool,
        fileCount: Int = 1
    ) {
        self.target = target
        self.unitName = unitName
        self.outputPath = outputPath
        self.exitCode = exitCode
        self.output = output
        self.wasRebuilt = wasRebuilt
        self.fileCount = fileCount
    }
}

// MARK: - Rich Error Diagnostics

func reportFailure(
    title: String,
    target: Target? = nil,
    targetDetail: String? = nil,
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

    if let target {
        fputs("  \(bold)Target:\(reset)     \(cyan)\(target.displayName) [\(target.rawValue)]\(reset)\n", stderr)
        let flags = targetDetail ?? target.clangFlags.joined(separator: " ")
        fputs("  \(bold)Config:\(reset)     \(flags)\n", stderr)
    }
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

// MARK: - Static Code Hygiene Verification

func verifyNoRuntimeTrapPrimitives(sources: [String]) {
    let bannedTokens = [
        "__builtin_trap", "__builtin_abort", "__builtin_unreachable",
        "abort(", "assert(", "unreachable(",
        "__assert", "__assert_fail", "__assert_rtn",
    ]

    for relPath in sources {
        guard let content = try? String(contentsOfFile: relPath, encoding: .utf8) else { continue }
        var inBlockComment = false
        for (lineIndex, rawLine) in content.components(separatedBy: .newlines).enumerated() {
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
            for token in bannedTokens {
                if token == "assert(" && isStaticAssert { continue }
                if line.contains(token) {
                    reportFailure(
                        title: "Runtime Trap Primitive '\(token)' in CoreCxx",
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
}

// MARK: - Swift Toolchain & Resolution

func swiftVersion(of swiftc: String) -> (major: Int, minor: Int)? {
    let res = runCommand(swiftc, ["--version"], echoOnError: false)
    guard res.exitCode == 0,
        let match = res.output.firstMatch(of: #/Swift version (?<major>\d+)\.(?<minor>\d+)/#),
        let major = Int(match.major),
        let minor = Int(match.minor)
    else {
        return nil
    }
    return (major, minor)
}

func toolchainRoot(forSwiftc swiftc: String) -> String? {
    let resolvedURL = URL(fileURLWithPath: swiftc).resolvingSymlinksInPath()
    let bin = resolvedURL.deletingLastPathComponent()
    guard bin.lastPathComponent == "bin" else { return nil }
    let usr = bin.deletingLastPathComponent()
    guard usr.lastPathComponent == "usr" else { return nil }
    return usr.deletingLastPathComponent().path
}

func locateSwiftEmbedded() -> (swiftc: String, detail: String)? {
    let env = ProcessInfo.processInfo.environment
    let override = env["SWIFT_EMBEDDED_SWIFTC"].flatMap { $0.isEmpty ? nil : $0 }

    var candidates: [String] = []
    if let override {
        candidates.append(override)
    }

    let home = env["HOME"] ?? ""
    let toolchainsDir = env["SWIFTLY_TOOLCHAINS_DIR"] ?? "\(home)/Library/Developer/Toolchains"

    let standardPaths = [
        "\(toolchainsDir)/swift-latest.xctoolchain/usr/bin/swiftc",
        "\(toolchainsDir)/swift-6.4.0-RELEASE.xctoolchain/usr/bin/swiftc",
        "\(home)/.swiftly/bin/swiftc",
    ]
    for p in standardPaths where FileManager.default.fileExists(atPath: p) && !candidates.contains(p) {
        candidates.append(p)
    }

    if let dirContents = try? FileManager.default.contentsOfDirectory(atPath: toolchainsDir) {
        for item in dirContents where item.hasSuffix(".xctoolchain") {
            let swiftc = "\(toolchainsDir)/\(item)/usr/bin/swiftc"
            if FileManager.default.fileExists(atPath: swiftc) && !candidates.contains(swiftc) {
                candidates.append(swiftc)
            }
        }
    }

    for fallback in ["/usr/bin/swiftc", which("swiftc")] where !candidates.contains(fallback) {
        candidates.append(fallback)
    }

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
            let emb = "\(root)/usr/lib/swift/embedded"
            if FileManager.default.fileExists(atPath: "\(emb)/armv6m-none-none-eabi")
                && FileManager.default.fileExists(atPath: "\(emb)/riscv64-none-none-eabi")
            {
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

func resolveCoreCxxModuleMap(cacheBaseDir: String) -> String {
    let synth = "\(cacheBaseDir)/CoreCxx.embedded.modulemap"
    let absInclude = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        .appendingPathComponent("Sources/CoreCxx/include").path
    let contents = "module CoreCxx [system] {\n  umbrella \"\(absInclude)\"\n  export *\n}\n"
    if let existing = try? String(contentsOfFile: synth, encoding: .utf8), existing == contents {
        return synth
    }
    try? contents.write(toFile: synth, atomically: true, encoding: .utf8)
    return synth
}

// MARK: - Main Execution

checkSelfRecompile()

let fileManager = FileManager.default
let cxxSourceDir = "Sources/CoreCxx"
let cxxIncludeDir = "Sources/CoreCxx/include"
let cacheBaseDir = "Scripts/.cache/embedded-check"
let cxxCacheDir = "\(cacheBaseDir)/cxx"
let swiftCacheDir = "\(cacheBaseDir)/swift"

try? fileManager.createDirectory(atPath: cxxCacheDir, withIntermediateDirectories: true)
try? fileManager.createDirectory(atPath: swiftCacheDir, withIntermediateDirectories: true)

// 1. Procedurally discover C++ sources & headers
guard let cxxDirContents = try? fileManager.contentsOfDirectory(atPath: cxxSourceDir) else {
    fputs("Error: Could not list directory \(cxxSourceDir)\n", stderr)
    exit(1)
}
let cppFiles = cxxDirContents.filter { $0.hasSuffix(".cpp") }.sorted()
guard !cppFiles.isEmpty else {
    fputs("Warning: No .cpp files found in \(cxxSourceDir)\n", stderr)
    exit(0)
}

let headerFiles =
    (try? fileManager.contentsOfDirectory(atPath: cxxIncludeDir))?
    .filter { $0.hasSuffix(".hpp") || $0.hasSuffix(".h") }
    .map { "\(cxxIncludeDir)/\($0)" } ?? []

var newestHeaderMTime = mtime(of: "Scripts/EmbeddedCheck.swift") ?? .distantFuture
for h in headerFiles {
    if let m = mtime(of: h), m > newestHeaderMTime {
        newestHeaderMTime = m
    }
}

// 2. Static Code Contract Check (No runtime traps in C++)
let cxxSourcePaths = cppFiles.map { "\(cxxSourceDir)/\($0)" }
verifyNoRuntimeTrapPrimitives(sources: cxxSourcePaths + headerFiles)

// 3. Freestanding C++ Compilation (Parallel via TaskGroup)
let clangxx = which("clang++")
let llvmNm = which("llvm-nm")
let llvmAr = which("llvm-ar")
let llvmReadelf = which("llvm-readelf")

let cxxResults = await withTaskGroup(of: BuildUnitResult.self) { group in
    for target in Target.allCases {
        let targetDir = "\(cxxCacheDir)/\(target.rawValue)"
        try? fileManager.createDirectory(atPath: targetDir, withIntermediateDirectories: true)

        for cpp in cppFiles {
            let sourcePath = "\(cxxSourceDir)/\(cpp)"
            let baseName = (cpp as NSString).deletingPathExtension
            let objPath = "\(targetDir)/\(baseName).o"

            let rebuildNeeded = needsRebuild(
                output: objPath,
                inputs: [sourcePath],
                dependencyMTime: newestHeaderMTime
            )

            group.addTask {
                if !rebuildNeeded {
                    return BuildUnitResult(
                        target: target,
                        unitName: cpp,
                        outputPath: objPath,
                        exitCode: 0,
                        output: "",
                        wasRebuilt: false
                    )
                }

                let clangArgs =
                    [
                        "-std=c++2b",
                        "-ffreestanding",
                        "-fno-exceptions",
                        "-fno-rtti",
                        "-nostdinc++",
                        "-ffunction-sections",
                        "-fdata-sections",
                        "-I\(cxxIncludeDir)",
                        "-DCORE_FREESTANDING=1",
                        "-Wnullability",
                        "-Wnullability-completeness",
                        "-Wnullable-to-nonnull-conversion",
                    ] + target.clangFlags + ["-c", sourcePath, "-o", objPath]

                let res = runCommand(clangxx, clangArgs)
                if res.exitCode == 0 { touch(path: objPath) }
                return BuildUnitResult(
                    target: target,
                    unitName: cpp,
                    outputPath: objPath,
                    exitCode: res.exitCode,
                    output: res.output,
                    wasRebuilt: true
                )
            }
        }
    }

    var results: [BuildUnitResult] = []
    for await r in group { results.append(r) }
    return results
}

for res in cxxResults where res.exitCode != 0 {
    reportFailure(
        title: "Compilation Error in \(res.unitName)",
        target: res.target,
        unit: res.unitName,
        category: "Clang++ Freestanding Compilation Failure",
        details: [
            "Source file: \(cxxSourceDir)/\(res.unitName)",
            "Target object: \(res.outputPath)",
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

// 4. Archive Creation & Deep Freestanding Symbol Inspection
for target in Target.allCases {
    let targetDir = "\(cxxCacheDir)/\(target.rawValue)"
    let targetObjs = cppFiles.map { cpp in
        let baseName = (cpp as NSString).deletingPathExtension
        return "\(targetDir)/\(baseName).o"
    }
    let archivePath = "\(targetDir)/libCoreCxx.a"

    // 4a. Archive with llvm-ar
    let arResult = runCommand(llvmAr, ["crs", archivePath] + targetObjs)
    guard arResult.exitCode == 0 else {
        reportFailure(
            title: "Static Archive Creation Failed",
            target: target,
            category: "llvm-ar Archiving Failure",
            details: ["Failed to archive objects into \(archivePath)"],
            suggestions: ["Check file permissions in \(targetDir) and object file integrity."],
            rawOutput: arResult.output
        )
    }

    // 4b. Verify zero undefined external symbols (filtering permitted runtime helpers)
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

    var undefinedSymbolsByObject: [String: [String]] = [:]
    var currentObj = "unknown"
    for line in nmResult.output.components(separatedBy: .newlines) {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty { continue }
        if trimmed.hasSuffix(":") {
            currentObj = String(trimmed.dropLast())
            continue
        }
        if trimmed.contains(" U ") || trimmed.hasPrefix("U ") {
            let sym = trimmed.components(separatedBy: .whitespaces).last ?? ""
            if !target.isAllowedUndefinedSymbol(sym) {
                undefinedSymbolsByObject[currentObj, default: []].append(trimmed)
            }
        }
    }

    if !undefinedSymbolsByObject.isEmpty {
        var detailLines: [String] = []
        for (obj, symbols) in undefinedSymbolsByObject {
            detailLines.append("\(obj):")
            for sym in symbols { detailLines.append("  \(sym)") }
        }
        reportFailure(
            title: "Undefined External Symbols Detected",
            target: target,
            category: "Freestanding Unresolved Reference Violation",
            details: detailLines,
            suggestions: [
                "Freestanding code cannot have unresolved external references; bare-metal targets lack dynamic linkers.",
                "If soft-math routines appear (e.g. __aeabi_uidiv), ensure they are recognized in Target.isAllowedUndefinedSymbol.",
                "Ensure functions are fully defined inline or within linked C++ translation units.",
            ]
        )
    }

    // 4c. Deep Poison / Forbidden Symbol Scan
    let nmAll = runCommand(llvmNm, [archivePath])
    let exactForbidden = [
        "malloc", "free", "realloc", "calloc", "posix_memalign", "aligned_alloc",
        "printf", "fprintf", "sprintf", "snprintf", "puts", "exit", "abort",
    ]
    let prefixForbidden = ["__cxa_", "_Unwind_", "__gxx_personality"]

    for line in nmAll.output.components(separatedBy: .newlines) {
        let symName = line.trimmingCharacters(in: .whitespaces).components(separatedBy: .whitespaces).last ?? ""
        if symName.isEmpty { continue }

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

        for prefix in prefixForbidden where symName.hasPrefix(prefix) {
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

// MARK: - Swift Embedded Stage (Parallel TaskGroup)

var swiftEmbeddedChecksEnabled = true

func coreSwiftSources() -> [String] {
    var out: [String] = []
    guard let enumerator = fileManager.enumerator(atPath: "Sources/Core") else { return out }
    for case let rel as String in enumerator where rel.hasSuffix(".swift") {
        out.append("Sources/Core/\(rel)")
    }
    return out.sorted()
}

func corePicoSwiftSources() -> [String] {
    var out: [String] = []
    guard let enumerator = fileManager.enumerator(atPath: "Sources/CorePico") else { return out }
    for case let rel as String in enumerator where rel.hasSuffix(".swift") {
        out.append("Sources/CorePico/\(rel)")
    }
    return out.sorted()
}

if swiftEmbeddedChecksEnabled, let tool = locateSwiftEmbedded() {
    print("⚙ Swift embedded stage: \(tool.detail) (\(tool.swiftc))")
    let swiftSources = coreSwiftSources()
    guard !swiftSources.isEmpty else {
        fputs("Error: No Swift sources found under Sources/Core\n", stderr)
        exit(1)
    }
    let modulemap = resolveCoreCxxModuleMap(cacheBaseDir: cacheBaseDir)

    let swiftResults = await withTaskGroup(of: BuildUnitResult.self) { group in
        for target in Target.allCases {
            let swiftTargetDir = "\(swiftCacheDir)/\(target.rawValue)"
            try? fileManager.createDirectory(atPath: swiftTargetDir, withIntermediateDirectories: true)
            let objPath = "\(swiftTargetDir)/Core.o"
            let modulePath = "\(swiftTargetDir)/Core.swiftmodule"

            let rebuildNeeded =
                needsRebuild(
                    output: objPath,
                    inputs: swiftSources,
                    dependencyMTime: newestHeaderMTime
                )
                || needsRebuild(
                    output: modulePath,
                    inputs: swiftSources,
                    dependencyMTime: newestHeaderMTime
                )

            group.addTask {
                if !rebuildNeeded {
                    return BuildUnitResult(
                        target: target,
                        unitName: "Core",
                        outputPath: objPath,
                        exitCode: 0,
                        output: "",
                        wasRebuilt: false,
                        fileCount: swiftSources.count
                    )
                }

                var args = [
                    "-enable-experimental-feature", "Embedded",
                    "-enable-experimental-feature", "Lifetimes",
                    "-enable-experimental-feature", "NonescapableTypes",
                    "-target", target.swiftTriple,
                ]
                for flag in target.swiftExtraXccFlags { args += ["-Xcc", flag] }
                args +=
                    [
                        "-Xfrontend", "-function-sections",
                        "-Xcc", "-std=c++2b",
                        "-Xcc", "-ffreestanding",
                        "-Xcc", "-DCORE_FREESTANDING=1",
                        "-Xcc", "-fno-exceptions",
                        "-Xcc", "-fno-rtti",
                        "-Xcc", "-nostdinc++",
                        "-wmo", "-Osize",
                        "-D", "Embedded",
                        "-D", "CORE_FREESTANDING",
                        "-parse-as-library",
                        "-module-name", "Core",
                        "-package-name", "Core",
                        "-cxx-interoperability-mode=default",
                        "-Xcc", "-fmodule-map-file=\(modulemap)",
                        "-I\(cxxIncludeDir)",
                        "-emit-module", "-emit-module-path", modulePath,
                        "-o", objPath, "-c",
                    ] + swiftSources

                var res = runCommand(tool.swiftc, args)
                if res.exitCode != 0
                    && (res.output.contains("unknown argument") || res.output.contains("unknown feature"))
                {
                    // If future 6.4-final toolchains graduate or rename features, retry with only Embedded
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
                    res = runCommand(tool.swiftc, retryArgs)
                }

                if res.exitCode == 0 {
                    touch(path: objPath)
                    touch(path: modulePath)
                }

                return BuildUnitResult(
                    target: target,
                    unitName: "Core",
                    outputPath: objPath,
                    exitCode: res.exitCode,
                    output: res.output,
                    wasRebuilt: true,
                    fileCount: swiftSources.count
                )
            }
        }

        var results: [BuildUnitResult] = []
        for await r in group { results.append(r) }
        return results
    }

    for res in swiftResults.sorted(by: { $0.target.rawValue < $1.target.rawValue }) {
        if res.exitCode != 0 {
            reportFailure(
                title: "Swift Embedded Compilation Failed",
                target: res.target,
                targetDetail: "-target \(res.target.swiftTriple) "
                    + res.target.swiftExtraXccFlags.joined(separator: " "),
                unit: "Sources/Core/**/*.swift (\(res.fileCount) files)",
                category: "Embedded Swift Compilation Failure",
                details: [
                    "Swift compiler: \(tool.swiftc) (\(tool.detail))",
                    "Target object: \(res.outputPath)",
                    "Compiler exited with code \(res.exitCode)",
                ],
                suggestions: [
                    "Ensure the toolchain is Swift ≥ 6.4 with lib/swift/embedded/ for \(res.target.swiftTriple).",
                    "Verify Sources/Core uses only Embedded-safe constructs (no classes, no Foundation, explicit allocators).",
                    "Set SWIFT_EMBEDDED_SWIFTC to pin a known-good compiler.",
                ],
                rawOutput: res.output
            )
        }

        if res.wasRebuilt {
            print(
                "  ✓ Core Swift [\(res.target.rawValue)] compiled (\(res.fileCount) files → \(res.outputPath))")
        } else {
            print("  ✓ Core Swift [\(res.target.rawValue)] up to date (\(res.outputPath))")
        }
    }

    // Secondary module compilation: CorePico for Raspberry Pi Pico (armv6m)
    let picoSources = corePicoSwiftSources()
    if !picoSources.isEmpty {
        let picoTargetDir = "\(swiftCacheDir)/\(Target.pico.rawValue)"
        let picoObjPath = "\(picoTargetDir)/CorePico.o"
        let coreModulePath = "\(picoTargetDir)/Core.swiftmodule"

        let picoRebuildNeeded = needsRebuild(
            output: picoObjPath,
            inputs: picoSources + [coreModulePath],
            dependencyMTime: newestHeaderMTime
        )

        if picoRebuildNeeded {
            var picoArgs = [
                "-enable-experimental-feature", "Embedded",
                "-enable-experimental-feature", "Lifetimes",
                "-enable-experimental-feature", "NonescapableTypes",
                "-target", Target.pico.swiftTriple,
            ]
            for flag in Target.pico.swiftExtraXccFlags { picoArgs += ["-Xcc", flag] }
            picoArgs +=
                [
                    "-Xfrontend", "-function-sections",
                    "-Xcc", "-std=c++2b",
                    "-Xcc", "-ffreestanding",
                    "-Xcc", "-DCORE_FREESTANDING=1",
                    "-Xcc", "-fno-exceptions",
                    "-Xcc", "-fno-rtti",
                    "-Xcc", "-nostdinc++",
                    "-wmo", "-Osize",
                    "-D", "Embedded",
                    "-D", "CORE_FREESTANDING",
                    "-parse-as-library",
                    "-module-name", "CorePico",
                    "-package-name", "Core",
                    "-cxx-interoperability-mode=default",
                    "-I\(picoTargetDir)",
                    "-Xcc", "-fmodule-map-file=\(modulemap)",
                    "-I\(cxxIncludeDir)",
                    "-o", picoObjPath, "-c",
                ] + picoSources

            let picoRes = runCommand(tool.swiftc, picoArgs)
            if picoRes.exitCode != 0 {
                reportFailure(
                    title: "Swift Embedded CorePico Compilation Failed",
                    target: .pico,
                    targetDetail: "-target \(Target.pico.swiftTriple) "
                        + Target.pico.swiftExtraXccFlags.joined(separator: " "),
                    unit: "Sources/CorePico/**/*.swift (\(picoSources.count) files)",
                    category: "Embedded Swift Compilation Failure",
                    details: [
                        "Swift compiler: \(tool.swiftc) (\(tool.detail))",
                        "Target object: \(picoObjPath)",
                        "Compiler exited with code \(picoRes.exitCode)",
                    ],
                    suggestions: [
                        "Ensure Sources/CorePico uses only Embedded-safe constructs without class references.",
                        "Verify Pico SDK C externs match @_silgen_name declarations.",
                    ],
                    rawOutput: picoRes.output
                )
            }
            touch(path: picoObjPath)
            print("  ✓ CorePico Swift [pico] compiled (\(picoSources.count) files → \(picoObjPath))")
        } else {
            print("  ✓ CorePico Swift [pico] up to date (\(picoObjPath))")
        }
    }
}

if swiftEmbeddedChecksEnabled {
    print("✓ Freestanding C++ and Embedded Swift checks passed.")
} else {
    print("C++ freestanding checks passed.")
}
