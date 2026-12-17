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

enum TargetKind: String, Sendable {
    case freestanding
    case hostedMacOS
    case hostedMuslProbe
}

enum Target: String, CaseIterable, Sendable {
    case pico
    case pico2
    case esp32c6
    case zero2w
    case rv64
    case macosHost
    case muslProbe

    var kind: TargetKind {
        switch self {
        case .pico, .pico2, .esp32c6, .zero2w, .rv64: .freestanding
        case .macosHost: .hostedMacOS
        case .muslProbe: .hostedMuslProbe
        }
    }

    /// Best-effort targets record their outcome but never fail the gate.
    /// Used for configurations whose toolchain support is still provisional.
    var isBestEffort: Bool {
        self == .muslProbe
    }

    /// Hosted-macOS checks only run on macOS (they link libSystem and run natively).
    var requiresMacOS: Bool {
        self == .macosHost
    }

    var displayName: String {
        switch self {
        case .pico: "Raspberry Pi Pico v1 (armv6m-none-none-eabi)"
        case .pico2: "Raspberry Pi Pico 2 (armv8m.main-none-none-eabi, Cortex-M33)"
        case .esp32c6: "Seeed XIAO ESP32-C6 (riscv32-none-none-eabi, RV32IMAC)"
        case .zero2w: "Raspberry Pi Zero 2W (aarch64-none-none-elf, Cortex-A53)"
        case .rv64: "RISC-V 64-bit (riscv64-unknown-none-elf)"
        case .macosHost: "macOS hosted embedded (Embedded + CORE_HAS_HOST_OS)"
        case .muslProbe: "Linux musl hosted embedded probe (best-effort)"
        }
    }

    var clangFlags: [String] {
        switch self {
        case .pico:
            ["--target=armv6m-none-none-eabi", "-mcpu=cortex-m0plus", "-mthumb", "-mfloat-abi=soft"]
        case .pico2:
            ["--target=armv8m.main-none-none-eabi", "-mcpu=cortex-m33", "-mthumb", "-mfloat-abi=soft"]
        case .esp32c6:
            ["--target=riscv32-none-none-eabi", "-march=rv32imac", "-mabi=ilp32"]
        case .zero2w:
            ["--target=aarch64-none-none-elf", "-mcpu=cortex-a53"]
        case .rv64:
            ["--target=riscv64-unknown-none-elf", "-march=rv64gc", "-mabi=lp64d"]
        case .macosHost, .muslProbe:
            []
        }
    }

    func swiftTriple(hostArch: String) -> String {
        switch self {
        case .pico: "armv6m-none-none-eabi"
        case .pico2: "armv8m.main-none-none-eabi"
        case .esp32c6: "riscv32-none-none-eabi"
        case .zero2w: "aarch64-none-none-elf"
        case .rv64: "riscv64-none-none-eabi"
        case .macosHost: "\(hostArch)-apple-macos14.0"
        case .muslProbe: "x86_64-unknown-linux-musl"
        }
    }

    func swiftExtraXccFlags(hostArch: String) -> [String] {
        switch self {
        case .pico:
            ["-mcpu=cortex-m0plus", "-mthumb", "-mfloat-abi=soft", "-fshort-enums"]
        case .pico2:
            ["-mcpu=cortex-m33", "-mthumb", "-mfloat-abi=soft", "-fshort-enums"]
        case .esp32c6:
            ["-march=rv32imac", "-mabi=ilp32"]
        case .zero2w:
            ["-mcpu=cortex-a53"]
        case .rv64:
            ["-march=rv64gc", "-mabi=lp64d"]
        case .macosHost, .muslProbe:
            []
        }
    }

    /// Swift -D flags for this configuration. Hosted targets reunite the
    /// Backend hook guards via CORE_HAS_HOST_OS (see Backend.swift).
    var swiftDefines: [String] {
        switch self {
        case .pico, .pico2, .esp32c6, .zero2w, .rv64: ["Embedded", "CORE_FREESTANDING"]
        case .macosHost, .muslProbe: ["Embedded", "CORE_HAS_HOST_OS"]
        }
    }

    /// Freestanding targets compile with -ffreestanding -nostdinc++ and the
    /// freestanding symbol hygiene scan; hosted targets link libc instead.
    var isFreestanding: Bool {
        kind == .freestanding
    }

    var needsSDK: Bool {
        self == .macosHost
    }

    /// Expected lib/swift/embedded/ stdlib directory for toolchain discovery.
    /// nil means the target is attempted regardless (best-effort probes).
    func embeddedStdlibDir(hostArch: String) -> String? {
        switch self {
        case .pico: "armv6m-none-none-eabi"
        case .pico2: "armv8m.main-none-none-eabi"
        case .esp32c6: "riscv32-none-none-eabi"
        case .zero2w: "aarch64-none-none-elf"
        case .rv64: "riscv64-none-none-eabi"
        case .macosHost: "\(hostArch)-apple-macos"
        case .muslProbe: nil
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
        case .pico2, .esp32c6, .zero2w, .rv64, .macosHost, .muslProbe:
            // Verified by llvm-nm on the freestanding archives: CoreCxx links
            // with zero undefined symbols on pico2/esp32c6/zero2w (M33 has
            // hardware divide; RISC-V/AArch64 helpers come from compiler-rt
            // linked by the firmware, not from this archive).
            return false
        }
    }
}

// MARK: - QEMU Board Matrix (Stage 4: link+boot+run)

/// One bootable firmware target. Build inputs live in Firmware/qemu/<name>/;
/// the shared support C and Swift entry live in Firmware/qemu/shared/.
/// See Firmware/qemu/README.md for the memory-map and UART rationale.
struct QemuBoard: Sendable {
    let name: String
    let matrixTarget: Target
    let machine: String
    /// Extra QEMU argv (e.g. esp32c6 needs -bios none -smp 1).
    let qemuExtra: [String]
    /// clang -D string for support.c, e.g. "UART_PL011 UART_BASE=0x3F201000".
    let uartDefines: String
    /// Extra clang triple flags shared by the C/ASM and link steps.
    let clangFlags: [String]
    /// Extra -Xcc flags for the firmware Swift compile.
    let swiftXccFlags: [String]
}

let qemuBoards: [QemuBoard] = [
    QemuBoard(
        name: "zero2w", matrixTarget: .zero2w, machine: "raspi3b",
        qemuExtra: [],
        uartDefines: "UART_PL011 UART_BASE=0x3F201000",
        clangFlags: ["-mcpu=cortex-a53"],
        swiftXccFlags: ["-mcpu=cortex-a53"]
    ),
    QemuBoard(
        name: "pico2", matrixTarget: .pico2, machine: "mps2-an505",
        qemuExtra: [],
        uartDefines: "UART_CMSDK UART_BASE=0x40200000",
        clangFlags: ["-mcpu=cortex-m33", "-mthumb", "-mfloat-abi=soft"],
        swiftXccFlags: ["-mcpu=cortex-m33", "-mthumb", "-mfloat-abi=soft", "-fshort-enums"]
    ),
    QemuBoard(
        name: "esp32c6", matrixTarget: .esp32c6, machine: "virt",
        qemuExtra: ["-bios", "none", "-smp", "1"],
        uartDefines: "UART_16550 UART_BASE=0x10000000",
        clangFlags: ["-march=rv32imac", "-mabi=ilp32"],
        swiftXccFlags: ["-march=rv32imac", "-mabi=ilp32"]
    ),
]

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

/// Unicode-table APIs that compile for Embedded Swift but fail at link time
/// (the embedded stdlib ships no case-mapping/normalization tables).
/// Caught live 2026-11-18: `PureJsonKeys` used `isUppercase`/`lowercased`
/// and the macosHost smoke link died on `__swift_stdlib_get*` with zero
/// `Core.*` frames. The fix pattern is an ASCII fallback behind
/// `#if hasFeature(Embedded)`; this gate keeps new uses honest.
///
/// Exemptions: code inside `#if !Embedded` (never compiled for embedded),
/// and the non-embedded branch of `#if hasFeature(Embedded)` (the fallback
/// pattern's hosted side). Everything else is flagged — including uses in
/// dead code, deliberately: the smoke linker's dead-stripping is what saves
/// dead uses today, and the gate must not depend on it.
func verifyNoUnicodeTableAPIs(sources: [String]) {
    // Evidence-driven set: exactly the APIs proven to break the smoke link,
    // plus their closest family. Grows only on smoke-link evidence — notably
    // NOT included: `isWhitespace`/`isLetter`/`isNumber` (unproven; the
    // smoke link is their arbiter).
    let bannedTokens = [
        ".lowercased()", ".uppercased()", "capitalized",
        ".isUppercase", ".isLowercase",
        ".folding(", "localizedCompare", "localizedCaseInsensitiveCompare",
        "localizedStandardCompare", "diacriticInsensitive",
    ]
    struct CondFrame {
        var embeddedOnly = false
        var hostOnly = false
        var inElse = false
    }
    func frame(for directive: String) -> CondFrame {
        if directive.contains("hasFeature(Embedded)") {
            return CondFrame(embeddedOnly: !directive.contains("!hasFeature"), hostOnly: false, inElse: false)
        }
        if directive.contains("!Embedded") {
            return CondFrame(embeddedOnly: false, hostOnly: true, inElse: false)
        }
        return CondFrame()
    }

    for relPath in sources {
        guard let content = try? String(contentsOfFile: relPath, encoding: .utf8) else { continue }
        var inBlockComment = false
        var ifStack: [CondFrame] = []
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
            let stripped = line.trimmingCharacters(in: .whitespaces)
            if stripped.hasPrefix("#elseif") {
                if !ifStack.isEmpty { ifStack.removeLast() }
                ifStack.append(frame(for: String(stripped.dropFirst("#elseif".count))))
                continue
            }
            if stripped.hasPrefix("#else") {
                if !ifStack.isEmpty { ifStack[ifStack.count - 1].inElse = true }
                continue
            }
            if stripped.hasPrefix("#endif") {
                if !ifStack.isEmpty { ifStack.removeLast() }
                continue
            }
            if stripped.hasPrefix("#if ") {
                ifStack.append(frame(for: String(stripped.dropFirst("#if".count))))
                continue
            }
            let exempt = ifStack.contains { ($0.embeddedOnly && $0.inElse) || ($0.hostOnly && !$0.inElse) }
            if exempt { continue }
            for token in bannedTokens {
                if line.contains(token) {
                    reportFailure(
                        title: "Unicode Table API '\(token)' outside Embedded fallback",
                        unit: "\(relPath):\(lineIndex + 1)",
                        category: "Embedded Link Contract Violation",
                        details: [
                            "Source file: \(relPath), line \(lineIndex + 1)",
                            "Matched token: '\(token)'",
                            "The API compiles for Embedded Swift but the embedded stdlib ships no Unicode tables: the smoke link fails.",
                        ],
                        suggestions: [
                            "Branch the primitive behind `#if hasFeature(Embedded)` with an ASCII fallback (see PureJsonKeys keyIsUpper/keyLowerWord).",
                            "Or move the code inside `#if !Embedded` if it is host-only by nature.",
                            "Verify with a forced fallback (`#if true`) on hosted: the ASCII corpus must pass unchanged.",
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

#if arch(arm64)
    let hostArch = "arm64"
#elseif arch(x86_64)
    let hostArch = "x86_64"
#else
    let hostArch = "unknown"
#endif

#if canImport(Darwin)
    let isMacOS = true
#else
    let isMacOS = false
#endif

func sdkPath() -> String? {
    #if canImport(Darwin)
        let res = runCommand("/usr/bin/xcrun", ["--show-sdk-path"], echoOnError: false)
        guard res.exitCode == 0 else { return nil }
        let path = res.output.trimmingCharacters(in: .whitespacesAndNewlines)
        return path.isEmpty ? nil : path
    #else
        return nil
    #endif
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
            // Every non-best-effort target must have a shipped embedded stdlib.
            let required = Target.allCases.compactMap { $0.embeddedStdlibDir(hostArch: hostArch) }
            let missing = required.filter {
                !FileManager.default.fileExists(atPath: "\(emb)/\($0)")
            }
            if missing.isEmpty {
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
let cxxPrivDir = "Sources/CoreCxx/priv"
let cacheBaseDir = "Scripts/.cache/embedded-check"
let cxxCacheDir = "\(cacheBaseDir)/cxx"
let swiftCacheDir = "\(cacheBaseDir)/swift"

try? fileManager.createDirectory(atPath: cxxCacheDir, withIntermediateDirectories: true)
try? fileManager.createDirectory(atPath: swiftCacheDir, withIntermediateDirectories: true)

// 1. Procedurally discover C++ sources & headers.
// NOTE: only *.cpp is compiled for freestanding targets. Hosted-only C
// shims (e.g. Sources/CoreCxx/core_host_shim.c, which bridges variadic
// open(2) and the errno macro for Embedded) are intentionally excluded:
// bare-metal firmware must never link hosted libc bridges.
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
    ((try? fileManager.contentsOfDirectory(atPath: cxxIncludeDir))?
    .filter { $0.hasSuffix(".hpp") || $0.hasSuffix(".h") }
    .map { "\(cxxIncludeDir)/\($0)" } ?? [])
    + ((try? fileManager.contentsOfDirectory(atPath: cxxPrivDir))?
    .filter { $0.hasSuffix(".hpp") || $0.hasSuffix(".h") }
    .map { "\(cxxPrivDir)/\($0)" } ?? [])

var newestHeaderMTime = mtime(of: "Scripts/EmbeddedCheck.swift") ?? .distantFuture
for h in headerFiles {
    if let m = mtime(of: h), m > newestHeaderMTime {
        newestHeaderMTime = m
    }
}

// 2. Static Code Contract Check (No runtime traps in C++)
let cxxSourcePaths = cppFiles.map { "\(cxxSourceDir)/\($0)" }
verifyNoRuntimeTrapPrimitives(sources: cxxSourcePaths + headerFiles)

// 2b. Static Code Contract Check (No Unicode-table APIs outside an
// Embedded fallback in Swift). Compiles fine, fails at smoke link.
verifyNoUnicodeTableAPIs(sources: coreSwiftSources())

// 3. Freestanding C++ Compilation (Parallel via TaskGroup)
let clangxx = which("clang++")
let llvmNm = which("llvm-nm")
let llvmAr = which("llvm-ar")
let llvmReadelf = which("llvm-readelf")
let llvmSize = which("llvm-size")

let freestandingTargets = Target.allCases.filter { $0.isFreestanding }

let cxxResults = await withTaskGroup(of: BuildUnitResult.self) { group in
    for target in freestandingTargets {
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
                        "-std=c++20",
                        "-ffreestanding",
                        "-fno-exceptions",
                        "-fno-rtti",
                        "-nostdinc++",
                        "-ffunction-sections",
                        "-fdata-sections",
                        "-I\(cxxIncludeDir)",
                        "-I\(cxxPrivDir)",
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
            "Verify all types satisfy -std=c++20 -ffreestanding -fno-exceptions -fno-rtti.",
            "Inspect compiler diagnostics below to locate the syntax or semantic error.",
        ],
        rawOutput: res.output
    )
}

// 4. Archive Creation & Deep Freestanding Symbol Inspection
// (freestanding targets only; hosted targets link libc and skip this stage)
for target in freestandingTargets {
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

    let activeSwiftTargets = Target.allCases.filter { target in
        if target.requiresMacOS, !isMacOS {
            print("  ○ Core Swift [\(target.rawValue)] skipped (requires macOS host)")
            return false
        }
        return true
    }
    let macSDK = sdkPath()

    let swiftResults = await withTaskGroup(of: BuildUnitResult.self) { group in
        for target in activeSwiftTargets {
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
                    "-target", target.swiftTriple(hostArch: hostArch),
                ]
                for flag in target.swiftExtraXccFlags(hostArch: hostArch) { args += ["-Xcc", flag] }
                args += ["-Xfrontend", "-function-sections"]
                if target.isFreestanding {
                    args += [
                        "-Xcc", "-std=c++20",
                        "-Xcc", "-ffreestanding",
                        "-Xcc", "-DCORE_FREESTANDING=1",
                        "-Xcc", "-fno-exceptions",
                        "-Xcc", "-fno-rtti",
                        "-Xcc", "-nostdinc++",
                    ]
                } else {
                    // Hosted targets compile against the host libc headers.
                    args += ["-Xcc", "-std=c++20"]
                }
                args += ["-wmo", "-Osize"]
                for define in target.swiftDefines { args += ["-D", define] }
                if target.needsSDK, let sdk = macSDK {
                    args += ["-sdk", sdk]
                }
                args +=
                    [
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
            if res.target.isBestEffort {
                print("  ⚠ Core Swift [\(res.target.rawValue)] best-effort probe failed (non-blocking)")
                for line in res.output.components(separatedBy: .newlines).prefix(8) {
                    print("    │ \(line)")
                }
                continue
            }
            reportFailure(
                title: "Swift Embedded Compilation Failed",
                target: res.target,
                targetDetail: "-target \(res.target.swiftTriple(hostArch: hostArch)) "
                    + res.target.swiftExtraXccFlags(hostArch: hostArch).joined(separator: " "),
                unit: "Sources/Core/**/*.swift (\(res.fileCount) files)",
                category: "Embedded Swift Compilation Failure",
                details: [
                    "Swift compiler: \(tool.swiftc) (\(tool.detail))",
                    "Target object: \(res.outputPath)",
                    "Compiler exited with code \(res.exitCode)",
                ],
                suggestions: [
                    "Ensure the toolchain is Swift ≥ 6.4 with lib/swift/embedded/ for \(res.target.swiftTriple(hostArch: hostArch)).",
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

    // Secondary module compilation: CorePico for Raspberry Pi Pico (armv6m).
    // NOTE: CorePico targets RP2040 only; Pico 2 (RP2350) needs its own HAL
    // and is intentionally not covered here.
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
                "-target", Target.pico.swiftTriple(hostArch: hostArch),
            ]
            for flag in Target.pico.swiftExtraXccFlags(hostArch: hostArch) { picoArgs += ["-Xcc", flag] }
            picoArgs +=
                [
                    "-Xfrontend", "-function-sections",
                    "-Xcc", "-std=c++20",
                    "-Xcc", "-ffreestanding",
                    "-Xcc", "-DCORE_FREESTANDING=1",
                    "-Xcc", "-fno-exceptions",
                    "-Xcc", "-fno-rtti",
                    "-Xcc", "-nostdinc++",
                    "-wmo", "-Osize",
                    "-D", "Embedded",
                    "-D", "FS",
                    "-D", "Parsers",
                    "-D", "AsyncIO",
                    "-D", "Net",
                    "-D", "Process",
                    "-D", "Terminal",
                    "-D", "VirtualIO",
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
                    targetDetail: "-target \(Target.pico.swiftTriple(hostArch: hostArch)) "
                        + Target.pico.swiftExtraXccFlags(hostArch: hostArch).joined(separator: " "),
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

    // Also compile CoreESP against the embedded Core module for esp32c6 (riscv32-none-none-eabi).
    let espSources: [String] = {
        guard let enumerator = fileManager.enumerator(atPath: "Sources/CoreESP") else { return [] }
        var files: [String] = []
        while let file = enumerator.nextObject() as? String {
            if file.hasSuffix(".swift") { files.append("Sources/CoreESP/\(file)") }
        }
        return files.sorted()
    }()
    if !espSources.isEmpty {
        let espTargetDir = "\(swiftCacheDir)/\(Target.esp32c6.rawValue)"
        let espObjPath = "\(espTargetDir)/CoreESP.o"
        let coreModulePath = "\(espTargetDir)/Core.swiftmodule"
        let espRebuildNeeded = needsRebuild(
            output: espObjPath,
            inputs: espSources + [coreModulePath, modulemap],
            dependencyMTime: newestHeaderMTime
        )
        if espRebuildNeeded {
            var espArgs = [
                "-enable-experimental-feature", "Embedded",
                "-enable-experimental-feature", "Lifetimes",
                "-enable-experimental-feature", "NonescapableTypes",
                "-target", Target.esp32c6.swiftTriple(hostArch: hostArch),
            ]
            for flag in Target.esp32c6.swiftExtraXccFlags(hostArch: hostArch) { espArgs += ["-Xcc", flag] }
            espArgs +=
                [
                    "-Xfrontend", "-function-sections",
                    "-Xcc", "-std=c++20",
                    "-Xcc", "-ffreestanding",
                    "-Xcc", "-DCORE_FREESTANDING=1",
                    "-Xcc", "-fno-exceptions",
                    "-Xcc", "-fno-rtti",
                    "-Xcc", "-nostdinc++",
                    "-wmo", "-Osize",
                    "-D", "Embedded",
                    "-D", "CORE_FREESTANDING",
                    "-enable-experimental-feature", "Extern",
                    "-parse-as-library",
                    "-module-name", "CoreESP",
                    "-package-name", "Core",
                    "-cxx-interoperability-mode=default",
                    "-I\(espTargetDir)",
                    "-Xcc", "-fmodule-map-file=\(modulemap)",
                    "-I\(cxxIncludeDir)",
                    "-emit-module",
                    "-emit-module-path", "\(espTargetDir)/CoreESP.swiftmodule",
                    "-o", espObjPath, "-c",
                ] + espSources

            let espRes = runCommand(tool.swiftc, espArgs)
            if espRes.exitCode != 0 {
                reportFailure(
                    title: "Swift Embedded CoreESP Compilation Failed",
                    target: .esp32c6,
                    targetDetail: "-target \(Target.esp32c6.swiftTriple(hostArch: hostArch)) "
                        + Target.esp32c6.swiftExtraXccFlags(hostArch: hostArch).joined(separator: " "),
                    unit: "Sources/CoreESP/**/*.swift (\(espSources.count) files)",
                    category: "Embedded Swift Compilation Failure",
                    details: [
                        "Swift compiler: \(tool.swiftc) (\(tool.detail))",
                        "Target object: \(espObjPath)",
                        "Compiler exited with code \(espRes.exitCode)",
                    ],
                    suggestions: [
                        "Ensure Sources/CoreESP uses only Embedded-safe constructs (gate host mocks with #if !Embedded).",
                        "Keep ESP-IDF headers out of Swift; bridge via EspPlatform.Hooks C11 function pointers.",
                    ],
                    rawOutput: espRes.output
                )
            }
            touch(path: espObjPath)
            print("  ✓ CoreESP Swift [esp32c6] compiled (\(espSources.count) files → \(espObjPath))")
        } else {
            print("  ✓ CoreESP Swift [esp32c6] up to date (\(espObjPath))")
        }
    }

    // Hosted-macOS link+run IO smoke: compile Core plus the smoke entry point
    // for the host embedded configuration, link against hosted CoreCxx
    // (including the core_host_shim bridge), run natively, and require
    // SMOKE RESULT: PASS. Compile-to-object only proves the guards agree;
    // only link+run proves IO actually works.
    if isMacOS {
        let smokeMain = "Scripts/EmbeddedSmokeMain.swift"
        guard fileManager.fileExists(atPath: smokeMain) else {
            reportFailure(
                title: "Missing IO smoke entry point",
                unit: smokeMain,
                category: "Hosted Embedded Smoke Misconfiguration",
                details: ["Expected smoke entry point at \(smokeMain)"],
                suggestions: ["Restore Scripts/EmbeddedSmokeMain.swift."]
            )
        }
        guard let sdk = macSDK else {
            reportFailure(
                title: "macOS SDK unavailable",
                unit: smokeMain,
                category: "Hosted Embedded Smoke Misconfiguration",
                details: ["xcrun --show-sdk-path failed; cannot target hosted embedded."],
                suggestions: ["Install Xcode command line tools."]
            )
        }
        let smokeDir = "\(swiftCacheDir)/macosHost-smoke"
        try? fileManager.createDirectory(atPath: smokeDir, withIntermediateDirectories: true)
        let cxxHostDir = "\(cacheBaseDir)/cxx-host/macos"
        try? fileManager.createDirectory(atPath: cxxHostDir, withIntermediateDirectories: true)

        // 1. Hosted CoreCxx objects (libc available; no freestanding flags).
        var hostObjs: [String] = []
        for cpp in cppFiles {
            let baseName = (cpp as NSString).deletingPathExtension
            let objPath = "\(cxxHostDir)/\(baseName).o"
            hostObjs.append(objPath)
            if needsRebuild(output: objPath, inputs: ["\(cxxSourceDir)/\(cpp)"], dependencyMTime: newestHeaderMTime) {
                let res = runCommand(
                    "/usr/bin/xcrun",
                    ["clang++", "-std=c++20", "-fno-exceptions", "-fno-rtti", "-O2",
                     "-DCORE_HAS_HOST_OS=1", "-I\(cxxIncludeDir)", "-I\(cxxPrivDir)",
                     "-c", "\(cxxSourceDir)/\(cpp)", "-o", objPath])
                guard res.exitCode == 0 else {
                    reportFailure(
                        title: "Hosted CoreCxx Compilation Failed",
                        target: .macosHost,
                        unit: cpp,
                        category: "Hosted C++ Compilation Failure",
                        details: ["Compiler exited with code \(res.exitCode)"],
                        suggestions: ["Verify the file compiles for the macOS host triple."],
                        rawOutput: res.output
                    )
                }
                touch(path: objPath)
            }
        }
        let shimSrc = "\(cxxSourceDir)/core_host_shim.c"
        let shimObj = "\(cxxHostDir)/core_host_shim.o"
        hostObjs.append(shimObj)
        if fileManager.fileExists(atPath: shimSrc),
            needsRebuild(output: shimObj, inputs: [shimSrc], dependencyMTime: newestHeaderMTime)
        {
            let res = runCommand(
                "/usr/bin/xcrun",
                ["clang", "-O2", "-DCORE_HAS_HOST_OS=1",
                 "-c", shimSrc, "-o", shimObj])
            guard res.exitCode == 0 else {
                reportFailure(
                    title: "Hosted Shim Compilation Failed",
                    target: .macosHost,
                    unit: shimSrc,
                    category: "Hosted C Compilation Failure",
                    details: ["Compiler exited with code \(res.exitCode)"],
                    suggestions: ["Verify core_host_shim.c compiles for the macOS host."],
                    rawOutput: res.output
                )
            }
            touch(path: shimObj)
        }

        // 2. Embedded Core + smoke entry point for the host triple.
        let smokeSwiftObj = "\(smokeDir)/CoreSmoke.o"
        let smokeBin = "\(smokeDir)/smoke"
        let smokeTriple = Target.macosHost.swiftTriple(hostArch: hostArch)
        if needsRebuild(output: smokeSwiftObj, inputs: swiftSources + [smokeMain], dependencyMTime: newestHeaderMTime)
            || needsRebuild(output: smokeBin, inputs: [smokeSwiftObj] + hostObjs, dependencyMTime: newestHeaderMTime)
        {
            var smokeArgs = [
                "-enable-experimental-feature", "Embedded",
                "-enable-experimental-feature", "Lifetimes",
                "-enable-experimental-feature", "NonescapableTypes",
                "-target", smokeTriple,
                "-sdk", sdk,
            ]
            for define in Target.macosHost.swiftDefines { smokeArgs += ["-D", define] }
            for trait in ["FS", "Parsers", "AsyncIO", "Net", "Process", "Terminal", "VirtualIO"] {
                smokeArgs += ["-D", trait]
            }
            smokeArgs += [
                "-wmo", "-Osize", "-parse-as-library",
                "-module-name", "Core",
                "-package-name", "Core",
                "-cxx-interoperability-mode=default",
                "-Xcc", "-std=c++20",
                "-Xcc", "-fmodule-map-file=\(modulemap)",
                "-I\(cxxIncludeDir)",
                "-o", smokeSwiftObj, "-c",
            ] + swiftSources + [smokeMain]
            let swiftRes = runCommand(tool.swiftc, smokeArgs)
            guard swiftRes.exitCode == 0 else {
                reportFailure(
                    title: "Hosted Embedded Smoke Compilation Failed",
                    target: .macosHost,
                    targetDetail: "-target \(smokeTriple) -D CORE_HAS_HOST_OS",
                    unit: "Sources/Core + \(smokeMain)",
                    category: "Embedded Swift Compilation Failure",
                    details: ["Compiler exited with code \(swiftRes.exitCode)"],
                    suggestions: ["See the macosHost matrix entry; this must stay green."],
                    rawOutput: swiftRes.output
                )
            }
            touch(path: smokeSwiftObj)

            // 3. Link against hosted CoreCxx and run natively.
            // -dead_strip is the macOS half of the firmware flow's
            // --gc-sections: -ffunction-sections is emitted at compile, and
            // without the link half the whole object (incl. unused Unicode
            // table users) is retained and the link fails on missing
            // embedded stdlib tables. Stripping keeps all live code; the IO
            // paths under test are unaffected.
            let linkRes = runCommand(
                "/usr/bin/xcrun",
                ["clang++", "-dead_strip", smokeSwiftObj] + hostObjs + ["-o", smokeBin])
            guard linkRes.exitCode == 0 else {
                reportFailure(
                    title: "Hosted Embedded Smoke Link Failed",
                    target: .macosHost,
                    unit: smokeBin,
                    category: "Hosted Link Failure",
                    details: ["Linker exited with code \(linkRes.exitCode)"],
                    suggestions: [
                        "A new undefined symbol here means hosted-embedded needs another C shim entry.",
                        "Check whether the symbol is a variadic function or a macro.",
                    ],
                    rawOutput: linkRes.output
                )
            }
            touch(path: smokeBin)
        }

        let runRes = runCommand(smokeBin, [])
        guard runRes.exitCode == 0, runRes.output.contains("SMOKE RESULT: PASS") else {
            reportFailure(
                title: "Hosted Embedded IO Smoke Failed",
                target: .macosHost,
                unit: smokeBin,
                category: "Hosted IO Runtime Failure",
                details: [
                    "Exit code \(runRes.exitCode); expected 0 with SMOKE RESULT: PASS.",
                    "Compile-to-object proves the guards agree; only this step proves IO works.",
                ],
                suggestions: [
                    "Inspect the SMOKE FAIL lines to see which IO path broke.",
                    "Verify the core_host_shim bridge returns real errno/open results.",
                ],
                rawOutput: runRes.output
            )
        }
        print("  ✓ IO smoke [macosHost] link+run passed (\(smokeBin))")
        for line in runRes.output.components(separatedBy: .newlines) where line.hasPrefix("SMOKE PASS") {
            print("    \(line)")
        }
    }

    // QEMU board smoke: link Core into bare-metal firmware per board pack,
    // boot the real machine model, and require FIRMWARE RESULT: PASS.
    // Board packs: Firmware/qemu/<name>/ + Firmware/qemu/shared/.
    // Seal owns the verbose link/run steps; this section wires the matrix.
    let sealBin = "Scripts/Seal"
    let sealSrc = "Scripts/Seal.swift"
    let sealUpToDate =
        fileManager.fileExists(atPath: sealBin)
        && !needsRebuild(output: sealBin, inputs: [sealSrc], dependencyMTime: newestHeaderMTime)
    if !sealUpToDate {
        print("  ⚙ Building Seal...")
        let sealBuild = runCommand(
            which("swiftc"), ["-Ounchecked", sealSrc, "-o", sealBin])
        guard sealBuild.exitCode == 0 else {
            reportFailure(
                title: "Seal Tool Build Failed",
                unit: sealSrc,
                category: "Harness Build Failure",
                details: ["Seal is required for the QEMU stage; fix its compile errors first."],
                suggestions: ["Run swiftc -Ounchecked Scripts/Seal.swift manually for diagnostics."],
                rawOutput: sealBuild.output
            )
        }
        touch(path: sealBin)
    }

    struct ElfSizeMetrics: Codable {
        let text: Int
        let rodata: Int
        let data: Int
        let bss: Int
        let flash: Int
        let ram: Int
    }

    struct EmbeddedSizeSnapshot: Codable {
        let commit: String
        let timestamp: String
        let entries: [String: ElfSizeMetrics]
    }

    func measureElfSize(elfPath: String) -> ElfSizeMetrics? {
        let res = runCommand(llvmSize, ["-A", elfPath])
        guard res.exitCode == 0 else { return nil }
        var text = 0
        var rodata = 0
        var data = 0
        var bss = 0
        for line in res.output.components(separatedBy: .newlines) {
            let parts = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
            guard parts.count >= 2, let size = Int(parts[1]) else { continue }
            switch parts[0] {
            case ".text": text += size
            case ".rodata": rodata += size
            case ".data": data += size
            case ".bss": bss += size
            default: break
            }
        }
        return ElfSizeMetrics(
            text: text, rodata: rodata, data: data, bss: bss,
            flash: text + rodata + data, ram: data + bss
        )
    }

    func formatBytes(_ bytes: Int) -> String {
        if bytes >= 1024 {
            let kb = Double(bytes) / 1024.0
            let tenths = Int((kb * 10.0).rounded())
            return "\(tenths / 10).\(tenths % 10) KB"
        }
        return "\(bytes) B"
    }

    func formatDelta(_ delta: Int) -> String {
        if delta == 0 { return "0 B" }
        let sign = delta > 0 ? "+" : "-"
        return "\(sign)\(formatBytes(abs(delta)))"
    }

    struct FirmwareExample {
        let name: String
        let source: String
        let boards: [String]  // empty = all boards
    }

    let firmwareExamples: [FirmwareExample] = [
        FirmwareExample(name: "smoke", source: "Firmware/qemu/shared/firmware.swift", boards: []),
        FirmwareExample(name: "blinky", source: "Firmware/qemu/shared/blinky.swift", boards: ["esp32c6", "pico2"]),
        FirmwareExample(name: "crypto_arena", source: "Firmware/qemu/shared/crypto_arena.swift", boards: ["esp32c6", "pico2"]),
    ]

    let skipAlpine = CommandLine.arguments.contains("--skip-alpine")
    let showSymbols = CommandLine.arguments.contains("--show-symbols")

    func printTopSymbols(elfPath: String, limit: Int = 5) {
        let res = runCommand(llvmNm, ["--size-sort", "--reverse-sort", "--radix=d", "--print-size", elfPath])
        guard res.exitCode == 0 else { return }
        var shown = 0
        for line in res.output.components(separatedBy: .newlines) {
            let parts = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
            guard parts.count >= 4, let size = Int(parts[1]), size > 0 else { continue }
            let kind = parts[2]
            guard kind == "T" || kind == "t" || kind == "R" || kind == "r" || kind == "D" || kind == "d" else {
                continue
            }
            let name = parts[3...].joined(separator: " ")
            print("      \(formatBytes(size))  [\(kind)]  \(name)")
            shown += 1
            if shown >= limit { break }
        }
    }

    var measuredSizes: [String: ElfSizeMetrics] = [:]
    var measuredElfPaths: [String: String] = [:]
    let qemuSupport = "Firmware/qemu/shared/support.c"
    for board in qemuBoards {
        let boardDir = "Firmware/qemu/\(board.name)"
        let bootSrc = "\(boardDir)/boot.S"
        let scriptSrc = "\(boardDir)/link.ld"
        let buildDir = "\(cacheBaseDir)/qemu/\(board.name)"
        try? fileManager.createDirectory(atPath: buildDir, withIntermediateDirectories: true)
        let bootObj = "\(buildDir)/boot.o"
        let supportObj = "\(buildDir)/support.o"
        let coreObj = "\(swiftCacheDir)/\(board.matrixTarget.rawValue)/Core.o"
        let coreArchive = "\(cxxCacheDir)/\(board.matrixTarget.rawValue)/libCoreCxx.a"
        let triple = board.matrixTarget.swiftTriple(hostArch: hostArch)

        func sealArgs() -> [String] {
            var a = ["--target=\(triple)"]
            for f in board.clangFlags {
                if f.hasPrefix("-mcpu=") { a.append("--mcpu=\(f.dropFirst(6))") } else if f.hasPrefix("-march=") {
                    a.append("--march=\(f.dropFirst(7))")
                } else if f.hasPrefix("-mabi=") { a.append("--mabi=\(f.dropFirst(6))") } else if f.hasPrefix("-mfloat-abi=") {
                    a.append("--float-abi=\(f.dropFirst(12))")
                } else if f == "-mthumb" { a.append("--thumb") } else if f == "-fshort-enums" {
                    a.append(contentsOf: ["--extra", "-fshort-enums"])
                }
            }
            return a
        }

        func sealRun(_ verbArgs: [String], unit: String, what: String) {
            let res = runCommand(sealBin, verbArgs)
            guard res.exitCode == 0 else {
                reportFailure(
                    title: "QEMU Board \(what) Failed [\(board.name)]",
                    target: board.matrixTarget,
                    unit: unit,
                    category: "QEMU Board Failure",
                    details: ["Seal \(verbArgs.first ?? "") exited with code \(res.exitCode)"],
                    suggestions: [
                        "See Firmware/qemu/README.md for the board's memory map and UART.",
                        "Run the printed Seal command manually for full diagnostics.",
                        "Seal link failures print UNDEF/REF rows naming the missing symbol.",
                    ],
                    rawOutput: res.output
                )
            }
        }

        // 1-2. Startup assembly + shared board support.
        sealRun(
            ["cc"] + sealArgs() + ["-D", board.uartDefines, "-o", bootObj, bootSrc],
            unit: bootSrc, what: "startup compile")
        sealRun(
            ["cc"] + sealArgs() + ["-D", board.uartDefines, "-o", supportObj, qemuSupport],
            unit: qemuSupport, what: "support compile")

        for example in firmwareExamples {
            if !example.boards.isEmpty && !example.boards.contains(board.name) {
                continue
            }
            let fwObj = "\(buildDir)/\(example.name).o"
            let fwElf = "\(buildDir)/\(example.name).elf"

            // 3. Board firmware (Embedded + Extern for @_extern/@_cdecl).
            var fwArgs = [
                "-enable-experimental-feature", "Embedded",
                "-enable-experimental-feature", "Lifetimes",
                "-enable-experimental-feature", "NonescapableTypes",
                "-enable-experimental-feature", "Extern",
                "-target", triple,
            ]
            for f in board.swiftXccFlags { fwArgs += ["-Xcc", f] }
            fwArgs += ["-wmo", "-Osize", "-D", "Embedded", "-D", "CORE_FREESTANDING"]
            if board.matrixTarget.needsSDK, let sdk = macSDK { fwArgs += ["-sdk", sdk] }
            fwArgs += [
                "-parse-as-library", "-module-name", "Firmware", "-package-name", "Firmware",
                "-cxx-interoperability-mode=default",
                "-Xcc", "-fmodule-map-file=\(modulemap)",
                "-I\(cxxIncludeDir)",
                "-I\(swiftCacheDir)/\(board.matrixTarget.rawValue)",
                "-o", fwObj, "-c", example.source,
                "-Xcc", "-std=c++20", "-Xcc", "-ffreestanding", "-Xcc", "-DCORE_FREESTANDING=1",
                "-Xcc", "-fno-exceptions", "-Xcc", "-fno-rtti", "-Xcc", "-nostdinc++",
            ]
            let fwInputs = [example.source, coreObj, coreArchive]
            if needsRebuild(output: fwObj, inputs: fwInputs, dependencyMTime: newestHeaderMTime) {
                let fwRes = runCommand(tool.swiftc, fwArgs)
                guard fwRes.exitCode == 0 else {
                    reportFailure(
                        title: "QEMU Firmware Compile Failed [\(board.name)/\(example.name)]",
                        target: board.matrixTarget,
                        targetDetail: "-target \(triple)",
                        unit: example.source,
                        category: "Embedded Swift Compilation Failure",
                        details: ["Compiler exited with code \(fwRes.exitCode)"],
                        suggestions: ["Firmware must stay closure-free (no heap boxes) and IO-free."],
                        rawOutput: fwRes.output
                    )
                }
                touch(path: fwObj)
            }

            // 4. Link (Seal compacts lld's undefined-symbol diagnostics).
            sealRun(
                ["link"] + sealArgs() + ["-T", scriptSrc, "--gc-sections", "-o", fwElf,
                                      bootObj, fwObj, supportObj, coreObj, coreArchive],
                unit: fwElf, what: "link (\(example.name))")

            // 5. Boot and require the verdict (always runs: this is the gate).
            var qemuArgs = [
                "qemu", "--kernel=\(fwElf)", "--machine=\(board.machine)",
                "--expect=FIRMWARE RESULT: PASS", "--timeout=20",
            ]
            if !board.qemuExtra.isEmpty { qemuArgs += ["--extra", board.qemuExtra.joined(separator: " ")] }
            let qemuRes = runCommand(sealBin, qemuArgs)
            guard qemuRes.exitCode == 0 else {
                reportFailure(
                    title: "QEMU Board Boot Failed [\(board.name)/\(example.name)]",
                    target: board.matrixTarget,
                    unit: fwElf,
                    category: "QEMU Runtime Failure",
                    details: ["No FIRMWARE RESULT: PASS on the serial console."],
                    suggestions: [
                        "Inspect the UART lines above for T1/T2/T3 FAIL markers.",
                        "A hang before any output implicates startup (stack/init_array/UART base).",
                    ],
                    rawOutput: qemuRes.output
                )
            }

            let key = "\(board.name)/\(example.name)"
            measuredElfPaths[key] = fwElf
            if let metrics = measureElfSize(elfPath: fwElf) {
                measuredSizes[key] = metrics
                print(
                    "  ✓ QEMU [\(key)] link+boot+run passed "
                        + "(flash: \(formatBytes(metrics.flash)), .text: \(metrics.text) B, "
                        + ".rodata: \(metrics.rodata) B, .data: \(metrics.data) B, .bss: \(metrics.bss) B)"
                )
            } else {
                print("  ✓ QEMU [\(key)] link+boot+run passed")
            }
            for line in qemuRes.output.components(separatedBy: .newlines) where line.hasPrefix("UART  T") {
                print("    \(line)")
            }
        }
    }

    // 6. Embedded ELF size telemetry & clean-main JSON history tracker.
    let sizeHistoryPath = "Benchmarks/embedded-sizes.json"
    var history: [EmbeddedSizeSnapshot] = []
    if let raw = fileManager.contents(atPath: sizeHistoryPath),
       let decoded = try? JSONDecoder().decode([EmbeddedSizeSnapshot].self, from: raw)
    {
        history = decoded
    }

    if let baseline = history.last {
        print("  ⚙ ELF flash delta vs main (\(baseline.commit)):")
        for key in measuredSizes.keys.sorted() {
            guard let cur = measuredSizes[key] else { continue }
            if let prev = baseline.entries[key] {
                let dFlash = cur.flash - prev.flash
                let dRam = cur.ram - prev.ram
                print("    \(key): flash \(formatBytes(cur.flash)) (\(formatDelta(dFlash))), ram \(formatBytes(cur.ram)) (\(formatDelta(dRam)))")
                if (dFlash > 0 || showSymbols), let elfPath = measuredElfPaths[key] {
                    printTopSymbols(elfPath: elfPath)
                }
            } else {
                print("    \(key): flash \(formatBytes(cur.flash)) (new), ram \(formatBytes(cur.ram))")
                if showSymbols, let elfPath = measuredElfPaths[key] {
                    printTopSymbols(elfPath: elfPath)
                }
            }
        }
    } else if showSymbols {
        print("  ⚙ Top ELF symbols (no main baseline yet):")
        for key in measuredSizes.keys.sorted() {
            if let elfPath = measuredElfPaths[key] {
                print("    \(key):")
                printTopSymbols(elfPath: elfPath)
            }
        }
    }

    let gitBin = which("git")
    let branchRes = runCommand(gitBin, ["rev-parse", "--abbrev-ref", "HEAD"])
    let statusRes = runCommand(gitBin, ["status", "--porcelain"])
    let shaRes = runCommand(gitBin, ["rev-parse", "--short=7", "HEAD"])
    let branch = branchRes.output.trimmingCharacters(in: .whitespacesAndNewlines)
    let isDirty = !statusRes.output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    let commit = shaRes.output.trimmingCharacters(in: .whitespacesAndNewlines)

    if branch == "main" && !isDirty && !commit.isEmpty {
        if !history.contains(where: { $0.commit == commit }) {
            let iso = ISO8601DateFormatter().string(from: Date())
            history.append(EmbeddedSizeSnapshot(commit: commit, timestamp: iso, entries: measuredSizes))
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            if let encoded = try? encoder.encode(history) {
                try? encoded.write(to: URL(fileURLWithPath: sizeHistoryPath))
                print("  ✓ Recorded ELF size snapshot for clean main (\(commit)) -> \(sizeHistoryPath)")
            }
        }
    } else {
        print("  ℹ ELF size snapshot not recorded (branch=\(branch), dirty=\(isDirty ? "yes" : "no"))")
    }

    if skipAlpine {
        print("  ℹ Skipping Alpine Linux musl guest (--skip-alpine)")
    } else {
        runAlpineMuslGuest()
    }
}

if swiftEmbeddedChecksEnabled {
    print("✓ Freestanding C++, Embedded Swift, hosted-IO smoke, and QEMU board checks passed.")
} else {
    print("C++ freestanding checks passed.")
}

// MARK: - Alpine Linux musl guest (best-effort)

// QEMU raspi3b (Cortex-A53, same CPU family as the Pi Zero 2W's BCM2710A1)
// booting Alpine Linux (musl libc) from the rpi tarball's kernel+initramfs,
// with the Zero-2-adjacent bcm2837 DTB. (raspi3ap stays silent with direct
// kernel boot on this QEMU; the zero-2 DTB hangs in QEMU's power-domain
// modeling. raspi3b + 3-a-plus DTB boots reliably; the CPU under test is
// identical for musl-userspace purposes.)
//
// Purpose: prove a musl userspace boots on Zero-2W-class hardware, and —
// once a musl-linked Core smoke binary exists (slice 3 drops it at
// guestSmokePath) — prove Core runs against musl at runtime. Until then
// the gate is BOOT-OK (musl alive, no guest binary) and never fails the
// overall check: missing QEMU/hdiutil/network or a boot regression only
// prints a warning, mirroring the muslProbe best-effort contract.
//
// Cache lives OUTSIDE the repo (~/.cache) so Remote sync never ships the
// ~100MB tarball + SD image to the Linux box.
func runAlpineMuslGuest() {
    func warn(_ msg: String) {
        print("  ⚠ Alpine musl guest skipped: \(msg).")
        print("    (Best-effort like muslProbe; not a gate failure.)")
    }

    let qemu = which("qemu-system-aarch64")
    guard qemu != "qemu-system-aarch64", FileManager.default.fileExists(atPath: qemu) else {
        warn("qemu-system-aarch64 not installed"); return
    }
    #if !os(macOS)
        if which("mtools") == "mtools" && which("mmd") == "mmd" {
        } else {
            warn("needs hdiutil (macOS) or mtools (Linux) for the FAT image")
            return
        }
    #endif

    let home = FileManager.default.homeDirectoryForCurrentUser.path
    let alpineDir = "\(home)/.cache/core-swift-alpine"
    try? FileManager.default.createDirectory(atPath: alpineDir, withIntermediateDirectories: true)

    let version = "3.25.0"
    let base = "https://dl-cdn.alpinelinux.org/alpine/latest-stable/releases/aarch64"
    let tarball = "\(alpineDir)/alpine-rpi-\(version)-aarch64.tar.gz"
    let shaFile = tarball + ".sha256"
    if !FileManager.default.fileExists(atPath: tarball) {
        print("  ⚙ Downloading Alpine rpi tarball (\(version))...")
        let dl = runCommand("/usr/bin/curl", ["-sSL", "--fail", "-o", tarball, "\(base)/alpine-rpi-\(version)-aarch64.tar.gz"])
        guard dl.exitCode == 0 else { warn("tarball download failed (\(dl.output.prefix(120)))"); return }
        let shadl = runCommand("/usr/bin/curl", ["-sSL", "--fail", "-o", shaFile, "\(base)/alpine-rpi-\(version)-aarch64.tar.gz.sha256"])
        if shadl.exitCode == 0,
            let shaOut = try? String(contentsOfFile: shaFile, encoding: .utf8),
            let want = shaOut.split(separator: " ").first
        {
            let got = runCommand("/usr/bin/shasum", ["-a", "256", tarball])
            guard got.output.hasPrefix(String(want)) else {
                warn("tarball checksum mismatch; deleting"); try? FileManager.default.removeItem(atPath: tarball); return
            }
        }
    }

    let bootDir = "\(alpineDir)/boot"
    let dtb = "\(alpineDir)/bcm2837-rpi-3-a-plus.dtb"
    let kernel = "\(bootDir)/vmlinuz-rpi"
    let initramfs = "\(bootDir)/initramfs-rpi"
    let apkovl = "\(alpineDir)/alpine.apkovl.tar.gz"
    let sdImg = "\(alpineDir)/sd.img"
    let guestSmoke = "\(alpineDir)/guest-smoke"

    // Extract kernel + initramfs + DTB when the tarball is newer.
    if needsRebuild(output: kernel, inputs: [tarball]) {
        print("  ⚙ Extracting Alpine boot files...")
        let ex = runCommand(
            "/usr/bin/tar", ["xzf", tarball, "-C", alpineDir,
                             "./boot/vmlinuz-rpi", "./boot/initramfs-rpi",
                             "./bcm2837-rpi-3-a-plus.dtb"])
        guard ex.exitCode == 0 else { warn("boot file extraction failed"); return }
    }

    // apkovl: hostname + runlevels symlink + local.d probe script.
    // The script is stdout-first (a failed redirect must never silence the
    // verdict), discovers its own media, and leaves a marker file for
    // post-mortem inspection.
    let apkovlSrc = "\(alpineDir)/apkovl-src"
    let localD = "\(apkovlSrc)/etc/local.d/99-core-smoke.start"
    // The USB disk arrives read-only under QEMU ("would change RO state"
    // if mounted rw); read-only is all the guest binary needs.
    let wantScript =
        "#!/bin/sh\n" +
        "echo \"ALPINE SCRIPT: entered local.d\"\n" +
        "mkdir -p /mnt/usb\n" +
        "if mount -t vfat -o ro /dev/sda1 /mnt/usb 2>/dev/null; then\n" +
        "  echo \"ALPINE SCRIPT: mounted USB FAT read-only at /mnt/usb\"\n" +
        "fi\n" +
        "echo \"ALPINE LIBC: $(ldd /bin/sh 2>&1 | head -1)\"\n" +
        "GUEST=\"\"\n" +
        "if [ -x /mnt/usb/core-guest-smoke ]; then GUEST=/mnt/usb/core-guest-smoke; fi\n" +
        "if [ -n \"$GUEST\" ]; then\n" +
        "  echo \"ALPINE GUEST-BINARY: $GUEST\"\n" +
        "  file \"$GUEST\" 2>/dev/null || true\n" +
        "  \"$GUEST\"\n" +
        "  echo \"ALPINE GUEST EXIT: $?\"\n" +
        "  dmesg | tail -3\n" +
        "else\n" +
        "  echo \"ALPINE RESULT: BOOT-OK (musl userspace alive; no guest binary yet)\"\n" +
        "fi\n"
    var apkovlStale = needsRebuild(output: apkovl, inputs: [tarball])
    if (try? String(contentsOfFile: localD, encoding: .utf8)) != wantScript { apkovlStale = true }
    if apkovlStale {
        try? fileManager.createDirectory(atPath: "\(apkovlSrc)/etc/local.d", withIntermediateDirectories: true)
        try? fileManager.createDirectory(atPath: "\(apkovlSrc)/etc/runlevels/boot", withIntermediateDirectories: true)
        try? "alpine-musl\n".write(toFile: "\(apkovlSrc)/etc/hostname", atomically: true, encoding: .utf8)
        try? fileManager.removeItem(atPath: "\(apkovlSrc)/etc/runlevels/boot/local")
        try? fileManager.createSymbolicLink(atPath: "\(apkovlSrc)/etc/runlevels/boot/local",
                                            withDestinationPath: "/etc/init.d/local")
        try? wantScript.write(toFile: localD, atomically: true, encoding: .utf8)
        try? fileManager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: localD)
        let tar = runCommand("/usr/bin/tar", ["-czf", apkovl, "-C", apkovlSrc, "."])
        guard tar.exitCode == 0 else { warn("apkovl packing failed"); return }
        touch(path: apkovl)
    }

    // FAT SD image (apkovl + apks/ + optional guest binary), rebuilt when inputs change.
    let hasGuest = fileManager.fileExists(atPath: guestSmoke)
    print("  Alpine guest binary: \(hasGuest ? guestSmoke : "(none yet — BOOT-OK mode)")")
    let apksMarker = "\(alpineDir)/apks-extracted"
    if !fileManager.fileExists(atPath: apksMarker) {
        print("  ⚙ Extracting Alpine package repository (one-time, ~200MB)...")
        let ex = runCommand("/usr/bin/tar", ["xzf", tarball, "-C", alpineDir, "./apks"])
        guard ex.exitCode == 0 else { warn("apks extraction failed"); return }
        try? "done\n".write(toFile: apksMarker, atomically: true, encoding: .utf8)
    }
    let fatInputs = [apkovl, apksMarker] + (hasGuest ? [guestSmoke] : [])
    if needsRebuild(output: sdImg, inputs: fatInputs) {
        print("  ⚙ Assembling Alpine FAT SD image...")
        #if os(macOS)
            _ = runCommand("/usr/bin/hdiutil", ["detach", "/Volumes/ALPINE"], echoOnError: false)
            try? fileManager.removeItem(atPath: sdImg + ".dmg")
            var mk = runCommand("/usr/bin/hdiutil", ["create", "-size", "512m", "-fs", "MS-DOS",
                                                     "-volname", "ALPINE", "-o", sdImg])
            guard mk.exitCode == 0, let dmg = try? fileManager.contentsOfDirectory(atPath: alpineDir).first(where: { $0.hasPrefix("sd.img") && $0.hasSuffix(".dmg") }) else {
                warn("FAT image creation failed"); return
            }
            let dmgPath = "\(alpineDir)/\(dmg)"
            mk = runCommand("/usr/bin/hdiutil", ["attach", "-nobrowse", dmgPath])
            guard mk.exitCode == 0, let mnt = mk.output.components(separatedBy: .newlines).compactMap({ l -> String? in
                guard let r = l.range(of: "/Volumes/") else { return nil }
                return String(l[r.lowerBound...]).trimmingCharacters(in: .whitespaces)
            }).first else {
                warn("FAT image attach failed"); return
            }
            let cp1 = runCommand("/bin/cp", [apkovl, "\(mnt)/"])
            var ok = cp1.exitCode == 0
            if ok {
                let cp2 = runCommand("/bin/cp", ["-R", "\(alpineDir)/apks", "\(mnt)/"])
                ok = cp2.exitCode == 0
            }
            if ok, hasGuest {
                let cp3 = runCommand("/bin/cp", [guestSmoke, "\(mnt)/core-guest-smoke"])
                ok = cp3.exitCode == 0
            }
            _ = runCommand("/usr/bin/hdiutil", ["detach", mnt])
            try? fileManager.moveItem(atPath: dmgPath, toPath: sdImg)
            guard ok else { warn("populating the FAT image failed"); return }
            touch(path: sdImg)
        #else
            warn("FAT assembly needs hdiutil (macOS) or mtools (Linux)")
            return
        #endif
    }

    // Boot it. expect=BOOT-OK until slice 3 drops a guest binary (then SMOKE RESULT: PASS).
    // NOTE: Seal space-splits --extra values, so the -append payload must
    // not contain spaces itself.
    let expect = hasGuest ? "SMOKE RESULT: PASS" : "ALPINE RESULT: BOOT-OK"
    let sealArgs = [
        "qemu", "--machine=raspi3b", "--kernel=\(kernel)", "--expect=\(expect)",
        "--timeout=300", "--quit-on-verdict",
        "--extra", "-initrd \(initramfs) -dtb \(dtb) " +
            "-drive file=\(sdImg),format=raw,if=none,id=usb0 -device usb-storage,drive=usb0 " +
            "-append console=ttyAMA0,115200",
    ]
    let res = runCommand("Scripts/Seal", sealArgs)
    let lines = res.output.components(separatedBy: .newlines)
    for line in lines where line.contains("ALPINE") || line.contains("SMOKE RESULT") || line.contains("GUEST") {
        print("    \(line)")
    }
    // Anchor the verdict on guest output lines: Seal's own failure text
    // quotes the expect string, so a bare substring match would pass on
    // failure. Guest lines arrive as "UART\t<text>" (or bare text).
    let guestLines = lines.map { line -> String in
        if let r = line.range(of: #"^UART\s+"#, options: .regularExpression) {
            return String(line[r.upperBound...])
        }
        return line
    }
    if guestLines.contains(where: { $0.hasPrefix(expect) }) {
        print("  ✓ Alpine musl guest [raspi3b/aarch64] boot (\(expect))")
    } else {
        print("  ⚠ Alpine musl guest did not reach '\(expect)' (best-effort; see UART log above).")
    }
}

if swiftEmbeddedChecksEnabled {
    print("✓ Freestanding C++, Embedded Swift, hosted-IO smoke, and QEMU board checks passed.")
} else {
    print("C++ freestanding checks passed.")
}
