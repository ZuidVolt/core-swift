// AllocAudit.swift
//
// Allocation auditor for Core.
//
// Two modes:
//   * gate (default): compile for an embedded triple with -no-allocations and
//     fail closed. Exit 0 clean, 1 allocation sites, 2 usage, 3 compile/tool
//     failure with no attributed allocation diagnostics.
//   * --sil: compile with -emit-sil -g and inventory heap-relevant SIL
//     instructions per (function, kind, file, line). Informational: exit 0
//     when the compile succeeds.
//
// Single self-contained file: Foundation only, no package dependencies.

import Foundation

#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#endif

let schemaVersion = 1
let toolVersion = "2.2"
/// Bump whenever the SIL classifier changes: it is part of the cache key.
let classifierVersion = "3"

enum ExitStatus: Int32 {
    case clean = 0
    case violations = 1
    case usage = 2
    case toolFailure = 3
    case baselineRegression = 4
    case coverageFailure = 5
}

func writeStderr(_ text: String) {
    FileHandle.standardError.write(Data(text.utf8))
}

func failUsage(_ message: String) -> Never {
    writeStderr("AllocAudit: \(message)\n")
    writeStderr("Try 'AllocAudit --help' for usage.\n")
    exit(ExitStatus.usage.rawValue)
}

// MARK: - Process helpers

/// Runs a tool and captures stdout+stderr in one pipe.
///
/// The pipe is drained to EOF *before* `waitUntilExit()`: the child can write
/// more than the pipe buffer holds, and waiting first would deadlock (child
/// blocked writing, parent blocked waiting).
func run(_ exe: String, _ args: [String]) -> (status: Int32, output: String) {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: exe)
    process.arguments = args
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = pipe
    do {
        try process.run()
    } catch {
        return (-1, "failed to launch \(exe): \(error)")
    }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return (process.terminationStatus, String(decoding: data, as: UTF8.self))
}

func which(_ tool: String) -> String {
    let (_, out) = run("/usr/bin/which", [tool])
    let trimmed = out.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.isEmpty ? tool : trimmed
}

func findSwiftFiles(under dir: String) -> [String] {
    guard let enumerator = FileManager.default.enumerator(atPath: dir) else { return [] }
    var out: [String] = []
    for case let rel as String in enumerator where rel.hasSuffix(".swift") {
        out.append("\(dir)/\(rel)")
    }
    return out.sorted()
}

// MARK: - Target matrix

struct TargetConfig {
    let name: String
    let triple: String
    let xccFlags: [String]
    var isHost = false
}

#if arch(arm64)
    let hostArch = "arm64"
#else
    let hostArch = "x86_64"
#endif
#if os(macOS)
    let hostTriple = "\(hostArch)-apple-macosx27.0"
#elseif os(Linux)
    let hostTriple = "\(hostArch)-unknown-linux-gnu"
#else
    let hostTriple = "\(hostArch)-unknown-none"
#endif

let targetConfigs: [String: TargetConfig] = [
    "esp32c6": TargetConfig(
        name: "esp32c6",
        triple: "riscv32-none-none-eabi",
        xccFlags: ["-Xcc", "-march=rv32imac", "-Xcc", "-mabi=ilp32"]
    ),
    "pico": TargetConfig(
        name: "pico",
        triple: "armv6m-none-none-eabi",
        xccFlags: ["-Xcc", "-mcpu=cortex-m0plus", "-Xcc", "-mthumb"]
    ),
    "pico2": TargetConfig(
        name: "pico2",
        triple: "armv8m.main-none-none-eabi",
        xccFlags: ["-Xcc", "-mcpu=cortex-m33", "-Xcc", "-mthumb"]
    ),
    "host": TargetConfig(
        name: "host",
        triple: hostTriple,
        xccFlags: [],
        isHost: true
    ),
]

// MARK: - Options

struct Options {
    var targetName = "esp32c6"
    var sourcePath = "Sources/Core"
    var moduleName = "Core"
    var traits: [String] = []
    var filters: [String] = []
    var sil = false
    var json = false
    var verbose = false
    var allowPath: String? = "Scripts/alloc-allow.json"
    var allowExplicit = false
    var baselinePath: String? = "Scripts/alloc-baseline.json"
    var baselineExplicit = false
    var diff = false
    var updateBaseline = false
    var selfTest = false
    var configName: String?
    var useCache = true
    var policyPath: String?
    var policyExplicit = false
    var topCount = 0
}

/// Named trait configurations for the audit matrix. Mirrors the package
// trait defaults in Package.swift; kept here so the tool needs no manifest.
let configPresets: [String: [String]] = [
    "minimal": [],
    "default": ["FS", "Parsers", "AsyncIO", "Net", "Process", "Terminal", "VirtualIO"],
]

/// Known traits and the traits they imply (mirrors Package.swift).
let traitDependencies: [String: [String]] = [
    "FS": [],
    "Parsers": [],
    "AsyncIO": [],
    "Net": ["AsyncIO"],
    "Process": ["FS", "AsyncIO"],
    "Terminal": [],
    "VirtualIO": ["FS", "AsyncIO", "Net", "Process"],
    "FoundationInterop": [],
]

func expandTraits(_ traits: [String]) -> [String] {
    var seen = Set<String>()
    var queue = traits
    while let trait = queue.popLast() {
        guard let dependencies = traitDependencies[trait] else {
            failUsage("unknown trait '\(trait)'; known: \(traitDependencies.keys.sorted().joined(separator: ", "))")
        }
        guard seen.insert(trait).inserted else { continue }
        queue.append(contentsOf: dependencies)
    }
    return seen.sorted()
}

func printHelp() {
    print(
        """
        Usage: AllocAudit [options]

        Audits Sources/Core for heap allocations on an embedded triple.

        Targets: esp32c6 (default), pico, pico2, host (--sil only)

        Options:
          --target <name>     Target preset: esp32c6 | pico | pico2
          --path <dir>        Source directory (default: Sources/Core)
          --module <name>     Module name (default: Core)
          --trait <name>      Enable a Core trait define (repeatable)
          --config <name>     Trait preset: minimal | default (repeatable --trait also applies)
          --filter <substr>   Only report files whose path contains <substr> (repeatable)
          --sil               SIL allocation inventory instead of the -no-allocations gate
          --policy <file>     Enforce per-file allocation policies from <file> (implies --sil)
          --top <n>           Rank the n functions with the most allocating sites (SIL mode)
          --allow <file>      Allowlist JSON (default: Scripts/alloc-allow.json when present)
          --baseline <file>   Baseline JSON (default: Scripts/alloc-baseline.json when present)
          --diff              Compare against the baseline; exit 4 on new/increased sites
          --update-baseline   Rewrite the baseline from this run
          --no-allow          Disable the allowlist
          --no-cache          Disable the SIL compile cache
          --self-test         Run the bundled fixture checks
          --json              Emit a machine-readable JSON report on stdout
          --verbose, -v       Print the compiler command and its output
          --help, -h          Show this help

        Exit codes: 0 clean, 1 allocation/policy violations, 2 usage,
                    3 compile/tool failure, 4 baseline regression
        """
    )
}

func parseArguments(_ argv: [String]) -> Options {
    var options = Options()
    var index = 1
    while index < argv.count {
        let arg = argv[index]
        switch arg {
        case "--target", "--path", "--module", "--trait", "--filter", "--allow", "--baseline", "--config",
            "--policy", "--top":
            index += 1
            guard index < argv.count else { failUsage("\(arg) requires a value") }
            let value = argv[index]
            switch arg {
            case "--target": options.targetName = value
            case "--path": options.sourcePath = value
            case "--module": options.moduleName = value
            case "--trait": options.traits.append(value)
            case "--config":
                if let existing = options.configName, existing != value {
                    failUsage("--config given more than once ('\(existing)', '\(value)')")
                }
                options.configName = value
            case "--allow":
                options.allowPath = value
                options.allowExplicit = true
            case "--baseline":
                options.baselinePath = value
                options.baselineExplicit = true
            case "--policy":
                options.policyPath = value
                options.policyExplicit = true
            case "--top":
                guard let count = Int(value), count >= 0 else { failUsage("--top needs a non-negative integer") }
                options.topCount = count
            default: options.filters.append(value)
            }
        case "--sil":
            options.sil = true
        case "--json":
            options.json = true
        case "--diff":
            options.diff = true
        case "--update-baseline":
            options.updateBaseline = true
        case "--self-test":
            options.selfTest = true
        case "--no-allow":
            options.allowPath = nil
        case "--no-cache":
            options.useCache = false
        case "--verbose", "-v":
            options.verbose = true
        case "--help", "-h":
            printHelp()
            exit(ExitStatus.clean.rawValue)
        default:
            failUsage("unknown argument '\(arg)'")
        }
        index += 1
    }
    return options
}

// MARK: - JSON report

struct TopFunction: Codable {
    var function: String
    var file: String
    var sites: Int
    var allocations: Int
    var kinds: [String]
}

struct ReportSite: Codable {
    var kind: String
    var implicit: Bool?
    var file: String
    var line: Int
    var column: Int?
    var function: String?
    var mangled: String?
    var message: String?
    var policy: String? = nil
    var policyViolation: Bool? = nil
    var count: Int? = nil
}

struct ReportError: Codable {
    var file: String?
    var line: Int?
    var message: String
}

struct AuditReport: Codable {
    var schemaVersion: Int
    var tool: String
    var toolVersion: String
    var mode: String
    var target: String
    var triple: String
    var path: String
    var module: String
    var traits: [String]
    var filters: [String]
    var fileCount: Int
    var exitCode: Int
    var summary: [String: Int]
    var sites: [ReportSite]
    var errors: [ReportError]
    var syntheticCount: Int
    var notes: [String]
    var baseline: BaselineSummary? = nil
    var allowed: [ReportSite]? = nil
    var topFunctions: [TopFunction]? = nil
}

func emitJSON(_ report: AuditReport) {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    do {
        let data = try encoder.encode(report)
        FileHandle.standardOutput.write(data)
        FileHandle.standardOutput.write(Data("\n".utf8))
    } catch {
        writeStderr("AllocAudit: failed to encode JSON report: \(error)\n")
        exit(ExitStatus.toolFailure.rawValue)
    }
}

// MARK: - Gate diagnostics

struct AllocationDiagnostic {
    var file: String
    var line: Int?
    var column: Int?
    var message: String
    var raw: String
}

struct GateResult {
    var named: [AllocationDiagnostic] = []
    var synthetic: [String] = []
    var ordinary: [ReportError] = []
}

/// Splits `file:line:col` (or `file:line`, or plain `file`) into parts.
func splitLocation(_ location: String) -> (file: String, line: Int?, column: Int?) {
    var parts = location.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
    var column: Int?
    if parts.count >= 3, let parsed = Int(parts[parts.count - 1]) {
        column = parsed
        parts.removeLast()
    }
    var line: Int?
    if parts.count >= 2, let parsed = Int(parts[parts.count - 1]) {
        line = parsed
        parts.removeLast()
    }
    return (parts.joined(separator: ":"), line, column)
}

func isSyntheticFile(_ file: String) -> Bool {
    file.hasPrefix("<")
}

func parseGateOutput(_ output: String) -> GateResult {
    var result = GateResult()
    var seen = Set<String>()
    for rawLine in output.split(separator: "\n", omittingEmptySubsequences: true) {
        let line = String(rawLine)
        // Only column-0 diagnostics are real: continuation and source-snippet
        // lines are indented (or start with a bar) and may contain ": error:".
        if line.first == " " || line.first == "\t" || line.first == "|" { continue }
        var location: (file: String, line: Int?, column: Int?)?
        var message: String?
        if let range = line.range(of: ": error:") {
            location = splitLocation(String(line[..<range.lowerBound]))
            message = String(line[range.upperBound...]).trimmingCharacters(in: .whitespaces)
        } else if line.hasPrefix("error:") {
            location = ("<unknown>", nil, nil)
            message = String(line.dropFirst("error:".count)).trimmingCharacters(in: .whitespaces)
        }
        guard let location, let message else { continue }

        if message.contains("-no-allocations") {
            if isSyntheticFile(location.file) {
                result.synthetic.append(line)
            } else if seen.insert(line).inserted {
                result.named.append(
                    AllocationDiagnostic(
                        file: location.file,
                        line: location.line,
                        column: location.column,
                        message: message,
                        raw: line
                    )
                )
            }
        } else if seen.insert(line).inserted {
            result.ordinary.append(
                ReportError(file: location.file, line: location.line, message: message)
            )
        }
    }
    return result
}

// MARK: - SIL inventory

enum SILKind: String, CaseIterable {
    case heapClass = "heap.class"
    case heapBox = "heap.box"
    case heapExistential = "heap.existential"
    case heapClosureContext = "heap.closure_context"
    case heapRuntime = "heap.runtime"
    case heapAsync = "heap.async"
    case coroutine
    case globalStorage = "global.storage"
    case stack
    case explicitAlloc = "explicit.alloc"

    var implicit: Bool? {
        switch self {
        case .heapClass, .heapBox, .heapExistential, .heapClosureContext, .heapRuntime, .heapAsync:
            return true
        case .explicitAlloc:
            return false
        case .coroutine, .globalStorage, .stack:
            return nil
        }
    }
}

struct SILSite {
    var mangledFunction: String
    var functionName: String
    var kind: SILKind
    var file: String
    var line: Int
    var column: Int
    var count: Int = 1
}

func siteKey(_ site: SILSite) -> String {
    "\(site.mangledFunction)|\(site.kind.rawValue)|\(site.file)|\(site.line)|\(site.column)"
}

struct SILInventory {
    var sites: [SILSite] = []
    var stackCount = 0
    var functionCount = 0
    var unattributed: [SILKind: Int] = [:]
    var seenFiles: Set<String> = []

    var countsByKind: [SILKind: Int] {
        var counts: [SILKind: Int] = [:]
        for site in sites { counts[site.kind, default: 0] += 1 }
        if stackCount > 0 { counts[.stack] = stackCount }
        return counts
    }
}

/// Extracts the first `loc ["*"] "file":line:col` in `text`.
func parseSILocation(_ text: String) -> (file: String, line: Int, column: Int)? {
    guard let locRange = text.range(of: "loc ") else { return nil }
    var rest = text[locRange.upperBound...]
    if rest.hasPrefix("* ") { rest = rest.dropFirst(2) }
    guard rest.hasPrefix("\"") else { return nil }
    rest = rest.dropFirst()
    guard let endQuote = rest.firstIndex(of: "\"") else { return nil }
    let file = String(rest[..<endQuote])
    let after = rest[rest.index(after: endQuote)...]
    let components = after.split(separator: ":", maxSplits: 2, omittingEmptySubsequences: false)
    guard components.count >= 3,
        let line = Int(components[1]),
        let column = Int(components[2].prefix(while: { $0.isNumber }))
    else { return nil }
    return (file, line, column)
}

func instructionScope(_ line: String) -> Int? {
    guard let range = line.range(of: "scope ", options: .backwards) else { return nil }
    return Int(line[range.upperBound...].prefix(while: { $0.isNumber }))
}

let runtimeStorageMarkers = [
    "_ContiguousArrayStorage", "__ContiguousArrayStorageBase", "_ArrayStorage",
    "_BridgeStorage", "_StringStorage", "_NativeDictionaryStorage",
    "_RawNativeDictionaryStorage", "_SetStorage", "_NativeSetStorage", "HeapObject",
]

// The brief's minimum plus the array/string runtime entry points that the
// embedded stdlib actually calls at -Osize (verified against emitted SIL).
let runtimeCalleeMarkers = [
    "_allocateUninitializedArray", "_allocateBufferUninitialized",
    "swift_allocObject", "swift_slowAlloc", "swift_allocBox",
    "swift_allocError", "swift_makeBoxUnique", "swift_allocEmptyBox",
    "_consumeAndCreateNew", "_StringGutsV4grow", "_allocateStringStorage",
]

func isRuntimeCallee(_ mangled: String) -> Bool {
    runtimeCalleeMarkers.contains { mangled.contains($0) }
}

func isExplicitCallee(_ mangled: String) -> Bool {
    for marker in ["malloc", "posix_memalign", "calloc", "realloc"] where mangled.contains(marker) {
        return true
    }
    if mangled.contains("UnsafeMutableRawPointer") && mangled.contains("allocate") { return true }
    if mangled.contains("9Allocator") && mangled.contains("allocate") { return true }
    if mangled.contains("Arena") && (mangled.contains("allocate") || mangled.contains("cfC")) { return true }
    if mangled.contains("PoolAllocator") && (mangled.contains("allocate") || mangled.contains("cfC")) { return true }
    return false
}

/// `%13` from `%13<Int>(...)`, or `@foo` for a direct callee.
func applyCallee(_ line: String, functionRefs: [String: String]) -> String? {
    guard let range = line.range(of: "apply ") else { return nil }
    let rest = line[range.upperBound...]
    if rest.hasPrefix("@") {
        return String(rest.dropFirst().prefix(while: { !$0.isWhitespace && $0 != "(" }))
    }
    guard rest.hasPrefix("%") else { return nil }
    let token = rest.prefix(while: { !$0.isWhitespace && $0 != "(" && $0 != "<" })
    return functionRefs[String(token)]
}

/// `// Foo.bar, loc "file":line:col, scope 12` -> `Foo.bar`
func functionCommentName(_ line: String) -> String? {
    guard line.hasPrefix("// ") else { return nil }
    let body = line.dropFirst(3)
    guard let locRange = body.range(of: ", loc "),
        body.range(of: ", scope ", options: .backwards) != nil
    else { return nil }
    return String(body[..<locRange.lowerBound])
}

func parseSILInventory(_ text: String) -> SILInventory {
    let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    var inventory = SILInventory()

    // Pass 1: scope table (scopes are referenced before/after their definition).
    var scopeLoc: [Int: (file: String, line: Int, column: Int)] = [:]
    var scopeParent: [Int: Int] = [:]
    var scopeInlinedAt: [Int: Int] = [:]
    var scopeParentFunction: [Int: String] = [:]
    for line in lines where line.hasPrefix("sil_scope ") {
        let afterPrefix = line.dropFirst("sil_scope ".count)
        guard let space = afterPrefix.firstIndex(of: " "), let id = Int(afterPrefix[..<space]) else {
            continue
        }
        if let loc = parseSILocation(line) { scopeLoc[id] = loc }
        if let parentRange = line.range(of: "parent ") {
            let token = line[parentRange.upperBound...].prefix(while: { !$0.isWhitespace && $0 != "}" })
            if let parent = Int(token) {
                scopeParent[id] = parent
            } else if token.hasPrefix("@") {
                scopeParentFunction[id] = String(token.dropFirst())
            }
        }
        if let inlinedRange = line.range(of: "inlined_at ") {
            let token = line[inlinedRange.upperBound...].prefix(while: { $0.isNumber })
            if let inlined = Int(token) { scopeInlinedAt[id] = inlined }
        }
    }

    /// Nearest real source location for a scope. Stdlib specialization scopes
    /// often have no loc of their own; their `inlined_at` chain still points at
    /// the Core call site, so follow inlined_at before parent (breadth-first).
    /// Returns the scope that supplied the location, so the caller can
    /// attribute the function that lexically owns it.
    func resolveScope(_ scope: Int?) -> (file: String, line: Int, column: Int, scope: Int)? {
        var queue: [Int] = []
        if let scope { queue.append(scope) }
        var visited = Set<Int>()
        while !queue.isEmpty {
            let id = queue.removeFirst()
            guard visited.insert(id).inserted else { continue }
            if let loc = scopeLoc[id], loc.line > 0, !isSyntheticFile(loc.file) {
                return (loc.file, loc.line, loc.column, id)
            }
            if let inlined = scopeInlinedAt[id] { queue.append(inlined) }
            if let parent = scopeParent[id] { queue.append(parent) }
        }
        return nil
    }

    /// The function that lexically contains `scope`: walk `parent` links to the
    /// `parent @mangled` anchor. `inlined_at` is deliberately not followed: it
    /// points at the caller, which does not contain the scope's source line.
    func functionRoot(of scope: Int) -> (root: Int, ref: String)? {
        var id: Int? = scope
        var visited = Set<Int>()
        while let current = id, visited.insert(current).inserted {
            if let parent = scopeParent[current] {
                id = parent
                continue
            }
            if let ref = scopeParentFunction[current] { return (current, ref) }
            return nil
        }
        return nil
    }

    var seen: [String: Int] = [:]
    var currentMangled = ""
    var currentName = ""
    var pendingName: String?
    var functionRefs: [String: String] = [:]
    var functionCommentNames: [String: String] = [:]
    /// (site index, scope that supplied its location) for the post-pass rename.
    var scopeOwnedSites: [(index: Int, scope: Int)] = []

    for line in lines {
        if line.hasPrefix("// ") {
            if let name = functionCommentName(line) { pendingName = name }
            continue
        }
        if line.hasPrefix("sil_scope") || line.trimmingCharacters(in: .whitespaces).isEmpty {
            continue
        }
        if line.hasPrefix("sil ") {
            currentMangled = ""
            if let at = line.firstIndex(of: "@") {
                let rest = line[line.index(after: at)...]
                if let colon = rest.range(of: " :") {
                    currentMangled = String(rest[..<colon.lowerBound])
                } else {
                    currentMangled = String(rest.prefix(while: { !$0.isWhitespace }))
                }
            }
            currentName = pendingName ?? currentMangled
            if let pendingName { functionCommentNames[currentMangled] = pendingName }
            pendingName = nil
            functionRefs.removeAll()
            inventory.functionCount += 1
            continue
        }
        pendingName = nil

        let trimmed = line.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("bb") && trimmed.contains(":") { continue }
        if trimmed.hasPrefix("[") || trimmed.hasPrefix("{") || trimmed.hasPrefix("}") { continue }

        if let loc = parseSILocation(trimmed), !isSyntheticFile(loc.file), loc.line > 0 {
            inventory.seenFiles.insert(loc.file)
        }

        var body = trimmed[...]
        var resultName: String?
        if body.hasPrefix("%"), let equals = body.range(of: " = ") {
            resultName = String(body[..<equals.lowerBound])
            body = body[equals.upperBound...]
        } else if body.hasPrefix("("), let equals = body.range(of: ") = ") {
            // Multi-result instructions, e.g. `(%a, %b) = begin_apply ...`.
            body = body[equals.upperBound...]
        }
        let opcode = String(body.prefix(while: { !$0.isWhitespace && $0 != "," && $0 != "(" }))
        guard !opcode.isEmpty else { continue }

        func record(_ kind: SILKind, _ rawLine: String) {
            var location = parseSILocation(rawLine).map {
                (file: $0.file, line: $0.line, column: $0.column)
            }
            var ownerScope: Int?
            if location == nil || location!.line == 0 || isSyntheticFile(location!.file) {
                if let resolved = resolveScope(instructionScope(rawLine)) {
                    location = (resolved.file, resolved.line, resolved.column)
                    ownerScope = resolved.scope
                }
            }
            guard let location, location.line > 0, !isSyntheticFile(location.file) else {
                inventory.unattributed[kind, default: 0] += 1
                return
            }
            let key = "\(currentMangled)|\(kind.rawValue)|\(location.file)|\(location.line)"
            if let index = seen[key] {
                // Same (function, kind, file, line): keep multiplicity instead
                // of silently collapsing the second allocation.
                inventory.sites[index].count += 1
                return
            }
            seen[key] = inventory.sites.count
            if let ownerScope { scopeOwnedSites.append((inventory.sites.count, ownerScope)) }
            inventory.sites.append(
                SILSite(
                    mangledFunction: currentMangled,
                    functionName: currentName,
                    kind: kind,
                    file: location.file,
                    line: location.line,
                    column: location.column
                )
            )
        }

        switch opcode {
        case "function_ref":
            if let resultName, let at = body.firstIndex(of: "@") {
                let callee = body[body.index(after: at)...].prefix(while: { !$0.isWhitespace })
                functionRefs[resultName] = String(callee)
            }
        case "alloc_ref", "alloc_ref_dynamic":
            if line.contains("[stack]") {
                inventory.stackCount += 1
            } else if runtimeStorageMarkers.contains(where: { line.contains($0) }) {
                record(.heapRuntime, line)
            } else {
                record(.heapClass, line)
            }
        case "alloc_box":
            record(.heapBox, line)
        case "alloc_existential_box":
            record(.heapExistential, line)
        case "partial_apply":
            if line.contains("[on_stack]") {
                inventory.stackCount += 1
            } else {
                record(.heapClosureContext, line)
            }
        case "begin_apply":
            record(.coroutine, line)
        case "alloc_global":
            record(.globalStorage, line)
        case "alloc_stack":
            inventory.stackCount += 1
        case "apply", "try_apply":
            guard let callee = applyCallee(line, functionRefs: functionRefs) else { break }
            if isRuntimeCallee(callee) {
                record(.heapRuntime, line)
            } else if isExplicitCallee(callee) {
                record(.explicitAlloc, line)
            } else if line.contains("@async") {
                record(.heapAsync, line)
            }
        case "builtin":
            if line.contains("\"allocRaw\"") { record(.explicitAlloc, line) }
        default:
            break
        }
    }

    /// Comment name for a function ref: exact match first, then the longest
    /// mangled prefix (specializations append suffixes to the generic name).
    func resolvedFunctionName(for ref: String) -> String? {
        if let exact = functionCommentNames[ref] { return exact }
        var best: (mangled: String, name: String)?
        for (mangled, name) in functionCommentNames where ref.hasPrefix(mangled) {
            if best == nil || mangled.count > best!.mangled.count { best = (mangled, name) }
        }
        return best?.name
    }
    // Attribute scope-resolved sites to the function that owns the scope which
    // supplied the location, when that differs from the emitted function.
    for (index, scope) in scopeOwnedSites {
        guard let root = functionRoot(of: scope),
            let name = resolvedFunctionName(for: root.ref)
        else { continue }
        inventory.sites[index].functionName = name
    }
    return inventory
}

// MARK: - Allowlist

struct AllowEntry: Codable {
    var file: String
    var function: String?
    var kind: String?
    var max: Int
    var reason: String
}

struct AllowFile: Codable {
    var schemaVersion: Int
    var entries: [AllowEntry]
}

/// Applies an allowlist to sites in stable order. Each entry covers at most
/// `max` sites. Returns the kept sites, the allowed ones, and entries that
/// matched nothing (a typo should not silently weaken the policy).
func applyAllowList(
    _ entries: [AllowEntry], to sites: [SILSite]
) -> (kept: [SILSite], allowed: [(site: SILSite, reason: String)], unmatched: [AllowEntry]) {
    guard !entries.isEmpty else { return (sites, [], []) }
    var remaining: [Int] = entries.map(\.max)
    var matched = [Bool](repeating: false, count: entries.count)
    var kept: [SILSite] = []
    var allowed: [(site: SILSite, reason: String)] = []
    for site in sites {
        let file = normalizedPath(site.file)
        var allowedReason: String?
        for (index, entry) in entries.enumerated() {
            guard entry.file == file else { continue }
            if let function = entry.function, function != site.functionName,
                function != site.mangledFunction
            {
                continue
            }
            if let kind = entry.kind, kind != site.kind.rawValue { continue }
            guard remaining[index] > 0 else { continue }
            remaining[index] -= 1
            matched[index] = true
            allowedReason = entry.reason
            break
        }
        if let reason = allowedReason {
            allowed.append((site, reason))
        } else {
            kept.append(site)
        }
    }
    let unmatched = entries.enumerated().compactMap { matched[$0.offset] ? nil : $0.element }
    return (kept, allowed, unmatched)
}

func loadAllowFile(_ path: String) -> [AllowEntry] {
    guard let data = FileManager.default.contents(atPath: path) else {
        failUsage("allowlist not found at \(path)")
    }
    do {
        let file = try JSONDecoder().decode(AllowFile.self, from: data)
        let knownKinds = Set(SILKind.allCases.map(\.rawValue)).union(["gate.allocation"])
        for entry in file.entries {
            if entry.reason.trimmingCharacters(in: .whitespaces).isEmpty {
                failUsage("allowlist entry for \(entry.file) has an empty reason")
            }
            if entry.max < 1 { failUsage("allowlist entry for \(entry.file) needs max >= 1") }
            if let kind = entry.kind, !knownKinds.contains(kind) {
                failUsage("allowlist entry for \(entry.file) has unknown kind '\(kind)'")
            }
        }
        return file.entries
    } catch {
        failUsage("could not decode allowlist \(path): \(error)")
    }
}

// MARK: - Baseline

struct BaselineEntry: Codable {
    var target: String
    var config: String
    var file: String
    var function: String
    var mangled: String
    var kind: String
    var count: Int
}

struct BaselineFile: Codable {
    var schemaVersion: Int
    var toolVersion: String
    var entries: [BaselineEntry]
}

func baselineKey(target: String, config: String, file: String, mangled: String, kind: String) -> String {
    "\(target)|\(config)|\(file)|\(mangled)|\(kind)"
}

func currentBaselineEntries(
    sites: [SILSite],
    target: String,
    config: String
) -> [BaselineEntry] {
    var counts: [String: BaselineEntry] = [:]
    for site in sites {
        let file = normalizedPath(site.file)
        let key = baselineKey(
            target: target, config: config, file: file, mangled: site.mangledFunction,
            kind: site.kind.rawValue)
        if var existing = counts[key] {
            existing.count += site.count
            counts[key] = existing
        } else {
            counts[key] = BaselineEntry(
                target: target, config: config, file: file, function: site.functionName,
                mangled: site.mangledFunction, kind: site.kind.rawValue, count: site.count)
        }
    }
    return counts.values.sorted {
        ($0.file, $0.mangled, $0.kind) < ($1.file, $1.mangled, $1.kind)
    }
}

func loadBaseline(_ path: String) -> BaselineFile? {
    guard let data = FileManager.default.contents(atPath: path) else { return nil }
    do {
        let baseline = try JSONDecoder().decode(BaselineFile.self, from: data)
        guard baseline.schemaVersion == schemaVersion else {
            failUsage("baseline \(path) has schema \(baseline.schemaVersion), expected \(schemaVersion)")
        }
        return baseline
    } catch {
        failUsage("could not decode baseline \(path): \(error)")
    }
}

func writeBaseline(_ baseline: BaselineFile, to path: String) {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    do {
        let data = try encoder.encode(baseline)
        try data.write(to: URL(fileURLWithPath: path))
        let message = "✓ Baseline updated: \(path) (\(baseline.entries.count) entries)"
        if options.json { writeStderr(message + "\n") } else { print(message) }
    } catch {
        failUsage("could not write baseline \(path): \(error)")
    }
}

struct BaselineDiff {
    var added: [BaselineEntry] = []
    var increased: [(current: BaselineEntry, previous: Int)] = []
    var improved: [(current: BaselineEntry, previous: Int)] = []
    var removed: [BaselineEntry] = []

    var regressions: Int { added.count + increased.count }
}

struct BaselineChange: Codable {
    var entry: BaselineEntry
    var previous: Int
}

struct BaselineSummary: Codable {
    var added: [BaselineEntry]
    var increased: [BaselineChange]
    var improved: [BaselineChange]
    var removed: [BaselineEntry]
}

enum PolicyKind: String, CaseIterable {
    case none
    case manual
    case initOnly = "init-only"
    case `default`
}

struct PolicyRule: Codable {
    var path: String
    var policy: String
    /// Optional target scope (e.g. embedded only). A rule with no targets
    /// applies everywhere.
    var targets: [String]?
}

struct PolicyFile: Codable {
    var schemaVersion: Int
    var defaultPolicy: String
    var policies: [PolicyRule]
}

struct PolicySet {
    var rules: [(pattern: String, policy: PolicyKind, targets: [String]?)]
    var defaultPolicy: PolicyKind

    /// Last matching rule wins; `defaultPolicy` when nothing matches.
    func policy(for file: String, target: String) -> PolicyKind {
        var result = defaultPolicy
        for rule in rules where globMatches(rule.pattern, file) {
            if let targets = rule.targets, !targets.contains(target) { continue }
            result = rule.policy
        }
        return result
    }
}

/// Single path component wildcard: `*` any run, `?` one character.
func matchSegment(_ pattern: String, _ text: String) -> Bool {
    let p = Array(pattern), t = Array(text)
    var pi = 0, ti = 0
    var star = -1, mark = 0
    while ti < t.count {
        if pi < p.count && (p[pi] == t[ti] || p[pi] == "?") {
            pi += 1
            ti += 1
        } else if pi < p.count && p[pi] == "*" {
            star = pi
            mark = ti
            pi += 1
        } else if star >= 0 {
            pi = star + 1
            mark += 1
            ti = mark
        } else {
            return false
        }
    }
    while pi < p.count && p[pi] == "*" { pi += 1 }
    return pi == p.count
}

/// Path glob: `*` within a component, `**` across components, `?` one char.
func globMatches(_ pattern: String, _ path: String) -> Bool {
    let pat = pattern.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
    let seg = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
    func match(_ i: Int, _ j: Int) -> Bool {
        if i == pat.count { return j == seg.count }
        if pat[i] == "**" {
            if match(i + 1, j) { return true }
            return j < seg.count && match(i, j + 1)
        }
        return j < seg.count && matchSegment(pat[i], seg[j]) && match(i + 1, j + 1)
    }
    return match(0, 0)
}

/// Allocation-bearing kinds: anything that can put bytes on the heap.
/// `coroutine` is inventory-only: `begin_apply` is a yield whose frame may be
/// callee-allocated, so it is not a per-call heap allocation by itself.
/// Async applies carry `heap.async` instead.
func isAllocatingKind(_ kind: SILKind) -> Bool {
    switch kind {
    case .stack, .globalStorage, .coroutine: return false
    case .heapClass, .heapBox, .heapExistential, .heapClosureContext, .heapRuntime,
        .heapAsync, .explicitAlloc:
        return true
    }
}

/// Heuristic init/deinit/static-initializer context, from the function name
/// and the mangled entity markers (`fC` init, `fD` deinit, `WZ` global init,
/// `vpfi` default property initializer).
func isInitializationContext(_ site: SILSite) -> Bool {
    let name = site.functionName
    if name.contains("init(") || name.contains("deinit") || name.contains("globalinit") {
        return true
    }
    for marker in ["fC", "fD", "WZ", "vpfi"] where site.mangledFunction.contains(marker) {
        return true
    }
    return false
}

func policyViolation(_ kind: SILKind, policy: PolicyKind, site: SILSite) -> Bool {
    switch policy {
    case .default:
        return false
    case .none:
        return isAllocatingKind(kind)
    case .manual:
        return isAllocatingKind(kind) && kind != .explicitAlloc
    case .initOnly:
        return isAllocatingKind(kind) && !isInitializationContext(site)
    }
}

func loadPolicy(_ path: String) -> PolicySet {
    guard let data = FileManager.default.contents(atPath: path) else {
        failUsage("policy file not found at \(path)")
    }
    do {
        let file = try JSONDecoder().decode(PolicyFile.self, from: data)
        guard file.schemaVersion == schemaVersion else {
            failUsage("policy \(path) has schema \(file.schemaVersion), expected \(schemaVersion)")
        }
        guard let fallback = PolicyKind(rawValue: file.defaultPolicy) else {
            failUsage("unknown defaultPolicy '\(file.defaultPolicy)'")
        }
        var rules: [(pattern: String, policy: PolicyKind, targets: [String]?)] = []
        for rule in file.policies {
            guard let kind = PolicyKind(rawValue: rule.policy) else {
                failUsage("unknown policy '\(rule.policy)' for \(rule.path)")
            }
            guard !rule.path.isEmpty else { failUsage("policy rule with empty path") }
            if let targets = rule.targets {
                for target in targets where targetConfigs[target] == nil {
                    failUsage("policy rule for \(rule.path) names unknown target '\(target)'")
                }
            }
            rules.append((rule.path, kind, rule.targets))
        }
        return PolicySet(rules: rules, defaultPolicy: fallback)
    } catch {
        failUsage("could not decode policy \(path): \(error)")
    }
}

func diffBaseline(current: [BaselineEntry], previous: BaselineFile) -> BaselineDiff {
    var old: [String: BaselineEntry] = [:]
    for entry in previous.entries {
        old[baselineKey(
            target: entry.target, config: entry.config, file: entry.file, mangled: entry.mangled,
            kind: entry.kind)] = entry
    }
    var diff = BaselineDiff()
    var seen = Set<String>()
    for entry in current {
        let key = baselineKey(
            target: entry.target, config: entry.config, file: entry.file, mangled: entry.mangled,
            kind: entry.kind)
        seen.insert(key)
        guard let prior = old[key] else {
            diff.added.append(entry)
            continue
        }
        if entry.count > prior.count {
            diff.increased.append((entry, prior.count))
        } else if entry.count < prior.count {
            diff.improved.append((entry, prior.count))
        }
    }
    for entry in previous.entries {
        let key = baselineKey(
            target: entry.target, config: entry.config, file: entry.file, mangled: entry.mangled,
            kind: entry.kind)
        if !seen.contains(key) { diff.removed.append(entry) }
    }
    return diff
}


// MARK: - Main

var options = parseArguments(CommandLine.arguments)

if let config = options.configName {
    guard let preset = configPresets[config] else {
        failUsage("unknown --config '\(config)'; use minimal or default")
    }
    options.traits += preset
}
options.traits = expandTraits(options.traits)
options.sourcePath = (options.sourcePath as NSString).standardizingPath
if options.policyPath != nil { options.sil = true }

guard let cfg = targetConfigs[options.targetName] else {
    failUsage("unknown target '\(options.targetName)'; use esp32c6, pico or pico2")
}

let fileManager = FileManager.default
if !options.sil && cfg.isHost {
    failUsage("the host target supports --sil only: -no-allocations requires Embedded")
}
if !options.sil && (options.diff || options.updateBaseline) {
    failUsage("--diff and --update-baseline require --sil")
}
if options.allowExplicit, let path = options.allowPath, !fileManager.fileExists(atPath: path) {
    failUsage("allowlist not found at \(path)")
}
if options.policyExplicit, let path = options.policyPath, !fileManager.fileExists(atPath: path) {
    failUsage("policy file not found at \(path)")
}
let repoRoot = fileManager.currentDirectoryPath
let absSourcePath =
    options.sourcePath.hasPrefix("/")
    ? options.sourcePath
    : "\(repoRoot)/\(options.sourcePath)"
let allSourceFiles = findSwiftFiles(under: absSourcePath)
guard !allSourceFiles.isEmpty else {
    failUsage("no .swift files found under \(absSourcePath)")
}

func normalizedPath(_ path: String) -> String {
    if path.hasPrefix(repoRoot + "/") { return String(path.dropFirst(repoRoot.count + 1)) }
    return path
}

func matchesFilter(_ path: String) -> Bool {
    guard !options.filters.isEmpty else { return true }
    let relative = normalizedPath(path)
    return options.filters.contains { path.contains($0) || relative.contains($0) }
}

let selectedFiles = allSourceFiles.filter { matchesFilter($0) }
guard !selectedFiles.isEmpty else {
    failUsage("no .swift files match --filter \(options.filters.joined(separator: ", "))")
}

/// Human-readable notes stay on stdout by default, but JSON mode keeps stdout
/// machine-parseable and moves every note to stderr.
func note(_ message: String) {
    if options.json {
        writeStderr("AllocAudit: \(message)\n")
    } else {
        print(message)
    }
}

// Build artifacts go to the system temporary directory, never into the repo:
// the auditor must be safe to run against a checkout it does not own.
// Run artifacts are per-process so concurrent runs cannot clobber each
// other; the SIL cache is shared and written atomically.
let cacheRoot = (NSTemporaryDirectory() as NSString).appendingPathComponent("alloc-audit-\(cfg.name)")
let runDir = (cacheRoot as NSString).appendingPathComponent("run-\(ProcessInfo.processInfo.processIdentifier)")
let cacheDir = (cacheRoot as NSString).appendingPathComponent("cache")
try? fileManager.createDirectory(atPath: runDir, withIntermediateDirectories: true)
try? fileManager.createDirectory(atPath: cacheDir, withIntermediateDirectories: true)

/// Content hash for the SIL cache: tool/compiler identity, flags, traits and
/// every source file's bytes. FNV-1a 64 (no crypto dependency on the host).
func contentHash(_ files: [String], _ extra: String) -> String {
    var hash: UInt64 = 0xcbf2_9ce4_8422_2325
    func feed(_ bytes: some Sequence<UInt8>) {
        for byte in bytes { hash = (hash ^ UInt64(byte)) &* 0x0000_0100_0000_01b3 }
    }
    feed(extra.utf8)
    for file in files.sorted() {
        feed(file.utf8)
        if let data = fileManager.contents(atPath: file) { feed(data) }
    }
    return String(hash, radix: 16)
}

let coreCxxMap = "\(runDir)/core_cxx.modulemap"
let coreCxxHeader = "\(repoRoot)/Sources/CoreCxx/include/core_cxx_abi.h"
var extraFlags: [String] = []
if fileManager.fileExists(atPath: coreCxxHeader) {
    try? """
    module CoreCxx {
        header "\(coreCxxHeader)"
        export *
    }
    """.write(toFile: coreCxxMap, atomically: true, encoding: .utf8)
    extraFlags += [
        "-Xcc", "-fmodule-map-file=\(coreCxxMap)",
        "-I", "\(repoRoot)/Sources/CoreCxx/include",
    ]
}
for trait in options.traits {
    extraFlags += ["-D", trait]
}

var commonArgs: [String] = [
    "-target", cfg.triple,
    "-enable-experimental-feature", "Lifetimes",
    "-wmo", "-Osize",
    "-module-name", options.moduleName,
    "-package-name", options.moduleName,
    "-parse-as-library",
]
if cfg.isHost {
    commonArgs += ["-D", "CORE_HAS_HOST_OS"]
} else {
    commonArgs += [
        "-enable-experimental-feature", "Embedded",
        "-D", "CORE_FREESTANDING", "-D", "Embedded",
        "-Xcc", "-DCORE_FREESTANDING=1",
    ]
}
commonArgs += cfg.xccFlags + extraFlags

let swiftc = which("swiftc")
let compilerIdentity: String = {
    let (_, out) = run(swiftc, ["--version"])
    return out.trimmingCharacters(in: .whitespacesAndNewlines)
}()

/// Atomic cache install: write a private temp file, then rename over the
/// final path (rename is atomic on the same filesystem).
func installCacheFile(from source: String, to destination: String) {
    let temporary = "\(destination).tmp-\(ProcessInfo.processInfo.processIdentifier)"
    try? fileManager.removeItem(atPath: temporary)
    guard (try? fileManager.copyItem(atPath: source, toPath: temporary)) != nil else { return }
    if rename(temporary, destination) != 0 {
        try? fileManager.removeItem(atPath: temporary)
    }
}

/// Cache entries are multi-MB SIL files; keep the last week only.
func pruneCache(keepingDays: Int = 7) {
    guard let items = try? fileManager.contentsOfDirectory(atPath: cacheDir) else { return }
    let cutoff = Date().addingTimeInterval(-Double(keepingDays) * 86_400)
    for item in items {
        let path = "\(cacheDir)/\(item)"
        guard let attributes = try? fileManager.attributesOfItem(atPath: path),
            let modified = attributes[.modificationDate] as? Date, modified < cutoff
        else { continue }
        try? fileManager.removeItem(atPath: path)
    }
}
pruneCache()

func swiftcArgs(files: [String], sil: Bool, artifact: String) -> [String] {
    var args = commonArgs
    if sil {
        args += ["-emit-sil", "-g"]
    } else {
        args += ["-no-allocations", "-c"]
    }
    args += ["-o", artifact]
    args += files
    return args
}

func compile(files: [String], sil: Bool) -> (status: Int32, output: String, artifact: String) {
    let artifactModule = options.moduleName.replacingOccurrences(of: "/", with: "_")
    let artifact = "\(runDir)/\(artifactModule).\(sil ? "sil" : "o")"
    let cacheKey: String? =
        sil && options.useCache && files.count == allSourceFiles.count
        ? contentHash(
            files + (fileManager.fileExists(atPath: coreCxxHeader) ? [coreCxxHeader] : []),
            "\(toolVersion)|\(classifierVersion)|\(compilerIdentity)|\(cfg.triple)|\(options.moduleName)|\(options.traits.sorted().joined(separator: ","))|sil-v1"
        )
        : nil
    if let cacheKey {
        let cached = "\(cacheDir)/\(cacheKey).sil"
        if fileManager.fileExists(atPath: cached) {
            note("cache: hit \(cacheKey)")
            return (0, "", cached)
        }
        note("cache: miss \(cacheKey)")
    }
    let args = swiftcArgs(files: files, sil: sil, artifact: artifact)
    if options.verbose {
        let command = "$ \(swiftc) \(args.joined(separator: " "))\n"
        if options.json { writeStderr(command) } else { print(command, terminator: "") }
    }
    let (status, output) = run(swiftc, args)
    if options.verbose && !output.isEmpty {
        if options.json { writeStderr(output) } else { print(output, terminator: "") }
    }
    if let cacheKey, status == 0 {
        installCacheFile(from: artifact, to: "\(cacheDir)/\(cacheKey).sil")
    }
    return (status, output, artifact)
}

let traitDescription =
    options.traits.isEmpty ? "none (default traits disabled)" : options.traits.joined(separator: ", ")
let filterDescription = options.filters.isEmpty ? "none" : options.filters.joined(separator: ", ")

// MARK: Gate mode

func runGate() -> Never {
    var files = selectedFiles
    var compileResult = compile(files: files, sil: false)
    var parsed = parseGateOutput(compileResult.output)
    var notes: [String] = []
    var droppedByFilter = 0

    // A literal subset of one WMO module usually does not typecheck (types
    // live in files outside the subset). Retry the full module and filter the
    // report instead of giving up on narrow probes.
    if compileResult.status != 0, !options.filters.isEmpty, files.count < allSourceFiles.count,
        !parsed.ordinary.isEmpty
    {
        let retryNote =
            "subset of \(files.count) file(s) did not typecheck; retrying the full module (\(allSourceFiles.count) files) and filtering the report"
        notes.append(retryNote)
        note(retryNote)
        files = allSourceFiles
        compileResult = compile(files: files, sil: false)
        parsed = parseGateOutput(compileResult.output)
        let beforeFilter = parsed.named.count
        parsed.named = parsed.named.filter { matchesFilter($0.file) }
        droppedByFilter = beforeFilter - parsed.named.count
    }

    let namedBefore = parsed.named
    let ordinary = parsed.ordinary
    let synthetic = parsed.synthetic
    let status = compileResult.status

    // Allowlist in gate mode: diagnostics carry no function, so entries match
    // on file (and the pseudo-kind "gate.allocation") only.
    var named = namedBefore
    var allowedGate = 0
    if let allowPath = options.allowPath, fileManager.fileExists(atPath: allowPath) {
        let entries = loadAllowFile(allowPath)
        var remaining: [Int] = entries.map(\.max)
        var kept: [AllocationDiagnostic] = []
        for diagnostic in named {
            let file = normalizedPath(diagnostic.file)
            var matched = false
            for (index, entry) in entries.enumerated() {
                guard entry.file == file else { continue }
                if entry.function != nil { continue }  // no function info at this granularity
                if let kind = entry.kind, kind != "gate.allocation" { continue }
                guard remaining[index] > 0 else { continue }
                remaining[index] -= 1
                matched = true
                break
            }
            if matched { allowedGate += 1 } else { kept.append(diagnostic) }
        }
        named = kept
    }

    let finalExit: ExitStatus
    if status == 0 {
        finalExit = .clean
    } else if !ordinary.isEmpty {
        finalExit = .toolFailure
    } else if !named.isEmpty {
        finalExit = .violations
    } else if allowedGate > 0 {
        finalExit = .clean
    } else {
        finalExit = .toolFailure
    }

    var summary: [String: Int] = [
        "allocationSites": named.count,
        "synthetic": synthetic.count,
        "compilerErrors": ordinary.count,
    ]
    if allowedGate > 0 { summary["allowed"] = allowedGate }
    if finalExit == .clean { summary["clean"] = 1 }

    if options.json {
        emitJSON(
            AuditReport(
                schemaVersion: schemaVersion,
                tool: "AllocAudit",
                toolVersion: toolVersion,
                mode: "gate",
                target: cfg.name,
                triple: cfg.triple,
                path: options.sourcePath,
                module: options.moduleName,
                traits: options.traits,
                filters: options.filters,
                fileCount: files.count,
                exitCode: Int(finalExit.rawValue),
                summary: summary,
                sites: named.map {
                    ReportSite(
                        kind: "gate.allocation",
                        implicit: true,
                        file: normalizedPath($0.file),
                        line: $0.line ?? 0,
                        column: $0.column,
                        function: nil,
                        mangled: nil,
                        message: $0.message
                    )
                },
                errors: ordinary,
                syntheticCount: synthetic.count,
                notes: notes
            )
        )
    } else {
        switch finalExit {
        case .clean:
            if allowedGate > 0 {
                print("✓ \(allowedGate) allocation site(s) allowlisted; nothing outside the allowlist.")
            } else {
                print(
                    "✓ Zero heap allocations detected across all \(files.count) files (-no-allocations clean)!"
                )
            }
        case .violations:
            print(
                "✗ Found \(named.count) allocation site(s) across \(Set(named.map(\.file)).count) file(s) (plus \(synthetic.count) synthetic):"
            )
            var byFile: [String: [AllocationDiagnostic]] = [:]
            for diagnostic in named { byFile[normalizedPath(diagnostic.file), default: []].append(diagnostic) }
            let sortedFiles = byFile.sorted {
                $0.value.count > $1.value.count || ($0.value.count == $1.value.count && $0.key < $1.key)
            }
            for (file, diagnostics) in sortedFiles {
                print("  \(String(format: "%3d", diagnostics.count))  \(file)")
                for diagnostic in diagnostics.sorted(by: {
                    ($0.line ?? 0, $0.column ?? 0) < ($1.line ?? 0, $1.column ?? 0)
                }) {
                    let position = [diagnostic.line.map(String.init), diagnostic.column.map(String.init)]
                        .compactMap { $0 }.joined(separator: ":")
                    print("       \(file):\(position): \(diagnostic.message)")
                }
            }
        case .toolFailure:
            if ordinary.isEmpty {
                if droppedByFilter > 0 {
                    writeStderr(
                        "✗ Compiler exited with status \(status): \(droppedByFilter) allocation site(s) outside --filter, none inside. Cannot certify the filtered files."
                    )
                } else {
                    let syntheticNote =
                        synthetic.isEmpty
                        ? "no diagnostics at all" : "\(synthetic.count) unattributed allocation diagnostic(s)"
                    writeStderr(
                        "✗ Compiler exited with status \(status) and produced no attributed allocation sites (\(syntheticNote))."
                    )
                    if options.verbose {
                        for line in synthetic.prefix(10) { writeStderr("   \(line)") }
                        if synthetic.count > 10 { writeStderr("   … \(synthetic.count - 10) more") }
                    }
                }
            } else {
                writeStderr("✗ Compilation failed with \(ordinary.count) non-allocation error(s):\n")
                for error in ordinary.prefix(20) {
                    let position = [error.file, error.line.map(String.init)].compactMap { $0 }.joined(separator: ":")
                    writeStderr("   \(position): \(error.message)\n")
                }
                if ordinary.count > 20 { writeStderr("   … \(ordinary.count - 20) more") }
                if !named.isEmpty {
                    print("Note: \(named.count) allocation site(s) were also reported (see --json for details).")
                }
            }
        case .usage:
            break
        case .baselineRegression:
            break
        case .coverageFailure:
            break
        }
    }
    exit(finalExit.rawValue)
}

// MARK: SIL mode

func runSIL() -> Never {
    var files = selectedFiles
    var compileResult = compile(files: files, sil: true)
    var notes: [String] = []

    // Same WMO subset caveat as the gate: retry the full module, then filter
    // the inventory by source path.
    if compileResult.status != 0, !options.filters.isEmpty, files.count < allSourceFiles.count {
        let retryNote =
            "subset of \(files.count) file(s) did not compile; retrying the full module and filtering the report"
        notes.append(retryNote)
        note(retryNote)
        files = allSourceFiles
        compileResult = compile(files: files, sil: true)
    }

    guard compileResult.status == 0, fileManager.fileExists(atPath: compileResult.artifact) else {
        let errors = parseGateOutput(compileResult.output).ordinary
        let message =
            errors.isEmpty
            ? "SIL compilation failed (status \(compileResult.status)) without a diagnostic"
            : "SIL compilation failed with \(errors.count) error(s)"
        if options.json {
            emitJSON(
                AuditReport(
                    schemaVersion: schemaVersion, tool: "AllocAudit", toolVersion: toolVersion,
                    mode: "sil", target: cfg.name, triple: cfg.triple, path: options.sourcePath,
                    module: options.moduleName, traits: options.traits, filters: options.filters,
                    fileCount: files.count, exitCode: Int(ExitStatus.toolFailure.rawValue),
                    summary: [:], sites: [], errors: errors, syntheticCount: 0,
                    notes: notes + [message]
                )
            )
        } else {
            writeStderr("✗ \(message)\n")
            for error in errors.prefix(20) {
                let position = [error.file, error.line.map(String.init)].compactMap { $0 }.joined(separator: ":")
                writeStderr("   \(position): \(error.message)\n")
            }
        }
        exit(ExitStatus.toolFailure.rawValue)
    }

    guard let silText = try? String(contentsOfFile: compileResult.artifact, encoding: .utf8) else {
        writeStderr("✗ Could not read SIL output at \(compileResult.artifact)\n")
        exit(ExitStatus.toolFailure.rawValue)
    }

    var inventory = parseSILInventory(silText)
    let filteredFallback = !options.filters.isEmpty && files.count > selectedFiles.count
    if filteredFallback {
        inventory.sites = inventory.sites.filter { matchesFilter($0.file) }
        // alloc_stack instructions carry no resolvable source location, so a
        // stack count from the whole module cannot be split per filter.
        inventory.stackCount = 0
        notes.append("stack allocations omitted: their count would be module-wide after the filter fallback")
    }

    // Allowlist: justified exceptions live in the file, not in code comments.
    var allowedCount = 0
    var allowedSites: [ReportSite] = []
    if let allowPath = options.allowPath, fileManager.fileExists(atPath: allowPath) {
        let entries = loadAllowFile(allowPath)
        let result = applyAllowList(entries, to: inventory.sites)
        inventory.sites = result.kept
        allowedCount = result.allowed.count
        allowedSites = result.allowed.map {
            ReportSite(
                kind: $0.site.kind.rawValue, implicit: $0.site.kind.implicit,
                file: normalizedPath($0.site.file), line: $0.site.line, column: $0.site.column,
                function: $0.site.functionName, mangled: $0.site.mangledFunction,
                message: $0.reason)
        }
        if allowedCount > 0 { notes.append("allowlisted: \(allowedCount) site(s) from \(allowPath)") }
        for entry in result.unmatched where entry.kind != "gate.allocation" {
            notes.append("allowlist entry matched nothing: \(entry.file) \(entry.kind ?? "*")")
        }
    }

    // Policy: per-file allocation domain (none/manual/init-only/default).
    var policyOf: [String: (kind: PolicyKind, violation: Bool)] = [:]
    var policyCounts: [PolicyKind: Int] = [:]
    var policyViolations: [SILSite] = []
    if let policyPath = options.policyPath {
        let policy = loadPolicy(policyPath)
        for site in inventory.sites {
            let kind = policy.policy(for: normalizedPath(site.file), target: cfg.name)
            policyCounts[kind, default: 0] += 1
            let violation = policyViolation(site.kind, policy: kind, site: site)
            policyOf[siteKey(site)] = (kind, violation)
            if violation { policyViolations.append(site) }
        }
        notes.append(
            "policy: \(policyViolations.count) violation(s) across \(Set(policyViolations.map { normalizedPath($0.file) }).count) file(s)"
        )
    }

    // Concentration ranking: which functions own the most allocating sites
    // (weighted by multiplicity). Answers "where to look next" rather than
    // "which line".
    var topFunctions: [TopFunction] = []
    if options.topCount > 0 {
        var aggregates: [String: TopFunction] = [:]
        for site in inventory.sites where isAllocatingKind(site.kind) {
            let key = "\(site.file)|\(site.functionName)"
            var entry = aggregates[key] ?? TopFunction(
                function: site.functionName, file: normalizedPath(site.file), sites: 0,
                allocations: 0, kinds: [])
            entry.sites += 1
            entry.allocations += site.count
            if !entry.kinds.contains(site.kind.rawValue) { entry.kinds.append(site.kind.rawValue) }
            aggregates[key] = entry
        }
        topFunctions = Array(
            aggregates.values.sorted {
                $0.allocations != $1.allocations
                    ? $0.allocations > $1.allocations : $0.sites > $1.sites
            }.prefix(options.topCount))
    }

    // Coverage: how much of the source tree actually produced SIL under this
    // configuration. A trait typo that compiles everything out must be loud.
    let sourceFiles = Set(allSourceFiles.map { normalizedPath($0) })
    let coveredFiles = Set(inventory.seenFiles.map { normalizedPath($0) }).intersection(sourceFiles)
    let coverageNote = "coverage: \(coveredFiles.count)/\(sourceFiles.count) source file(s) emitted code"
    notes.append(coverageNote)
    if options.verbose, coveredFiles.count < sourceFiles.count {
        let compiledOut = sourceFiles.subtracting(coveredFiles).sorted()
        notes.append("compiled out: \(compiledOut.joined(separator: ", "))")
    }

    // Baseline: aggregate after the allowlist so justified exceptions do not
    // need baseline churn. The config label is derived from the trait set when
    // --config is absent, so manual --trait runs cannot collide.
    let configName: String = {
        if let name = options.configName { return name }
        return options.traits.isEmpty ? "minimal" : options.traits.sorted().joined(separator: "+")
    }()
    var baselineEntries: [BaselineEntry] = []
    var baselineDiff: BaselineDiff?
    if options.diff || options.updateBaseline {
        guard options.filters.isEmpty else {
            failUsage("--diff and --update-baseline require a full-module run (no --filter)")
        }
        baselineEntries = currentBaselineEntries(
            sites: inventory.sites, target: cfg.name, config: configName)
        if options.updateBaseline {
            guard let path = options.baselinePath else {
                failUsage("--update-baseline needs --baseline <file>")
            }
            guard options.sourcePath == "Sources/Core" else {
                failUsage("--update-baseline requires the default --path Sources/Core")
            }
            // Merge: only this (target, config) group is replaced; other
            // targets/configs in the baseline are preserved.
            var merged = loadBaseline(path)?.entries ?? []
            merged.removeAll { $0.target == cfg.name && $0.config == configName }
            merged.append(contentsOf: baselineEntries)
            merged.sort { ($0.file, $0.mangled, $0.kind) < ($1.file, $1.mangled, $1.kind) }
            writeBaseline(
                BaselineFile(
                    schemaVersion: schemaVersion, toolVersion: toolVersion,
                    entries: merged), to: path)
        }
        if options.diff {
            guard let path = options.baselinePath, let prior = loadBaseline(path) else {
                failUsage("no baseline found at \(options.baselinePath ?? "<none>"); run --update-baseline first")
            }
            let diff = diffBaseline(current: baselineEntries, previous: prior)
            baselineDiff = diff
            notes.append(
                "baseline: \(diff.regressions) regression(s), \(diff.improved.count) improvement(s), \(diff.removed.count) removed"
            )
        }
    }

    let counts = inventory.countsByKind
    var summary: [String: Int] = [:]
    for (kind, count) in counts { summary[kind.rawValue] = count }
    if allowedCount > 0 { summary["allowed"] = allowedCount }
    if !policyCounts.isEmpty { summary["policyViolations"] = policyViolations.count }
    if let baselineDiff {
        summary["baselineRegressions"] = baselineDiff.regressions
    }
    summary["coverageFiles"] = coveredFiles.count
    let coverageFailed = options.diff && coveredFiles.isEmpty
    let finalExit: ExitStatus =
        (baselineDiff?.regressions ?? 0) > 0
        ? .baselineRegression
        : coverageFailed
            ? .coverageFailure : policyViolations.isEmpty ? .clean : .violations

    if options.json {
        emitJSON(
            AuditReport(
                schemaVersion: schemaVersion, tool: "AllocAudit", toolVersion: toolVersion,
                mode: "sil", target: cfg.name, triple: cfg.triple, path: options.sourcePath,
                module: options.moduleName, traits: options.traits, filters: options.filters,
                fileCount: files.count, exitCode: Int(finalExit.rawValue),
                summary: summary,
                sites: inventory.sites.sorted {
                    ($0.file, $0.line, $0.column, $0.kind.rawValue, $0.mangledFunction)
                        < ($1.file, $1.line, $1.column, $1.kind.rawValue, $1.mangledFunction)
                }.map {
                    ReportSite(
                        kind: $0.kind.rawValue, implicit: $0.kind.implicit,
                        file: normalizedPath($0.file), line: $0.line, column: $0.column,
                        function: $0.functionName, mangled: $0.mangledFunction, message: nil,
                        policy: policyOf[siteKey($0)]?.kind.rawValue,
                        policyViolation: policyOf[siteKey($0)]?.violation,
                        count: $0.count > 1 ? $0.count : nil
                    )
                },
                errors: [], syntheticCount: 0, notes: notes,
                baseline: baselineDiff.map {
                    BaselineSummary(
                        added: $0.added,
                        increased: $0.increased.map {
                            BaselineChange(entry: $0.current, previous: $0.previous)
                        },
                        improved: $0.improved.map {
                            BaselineChange(entry: $0.current, previous: $0.previous)
                        },
                        removed: $0.removed)
                },
                allowed: allowedSites.isEmpty ? nil : allowedSites,
                topFunctions: topFunctions.isEmpty ? nil : topFunctions
            )
        )
    } else {
        print(
            "▶ AllocAudit SIL [\(cfg.name) / \(cfg.triple)] path=\(options.sourcePath) (\(files.count) files) traits=\(traitDescription) filter=\(filterDescription)"
        )
        let kindList = SILKind.allCases.compactMap { kind in
            counts[kind].map { "\(kind.rawValue) \($0)" }
        }.joined(separator: "  ")
        print(
            "  \(inventory.sites.count) site(s) across \(Set(inventory.sites.map(\.mangledFunction)).count) function(s); \(inventory.stackCount) stack allocation(s) omitted"
        )
        if !kindList.isEmpty { print("  kinds: \(kindList)") }
        if !inventory.unattributed.isEmpty {
            let unattributed = SILKind.allCases.compactMap { kind in
                inventory.unattributed[kind].map { "\(kind.rawValue) \($0)" }
            }.joined(separator: "  ")
            print("  unattributed (compiler-generated/stdlib, no source loc): \(unattributed)")
        }
        for site in inventory.sites.sorted(by: {
            ($0.file, $0.line, $0.column, $0.kind.rawValue, $0.mangledFunction)
                < ($1.file, $1.line, $1.column, $1.kind.rawValue, $1.mangledFunction)
        }) {
            let implicit = site.kind.implicit.map { $0 ? "implicit" : "explicit" } ?? "info"
            let multiplicity = site.count > 1 ? "  x\(site.count)" : ""
            print(
                "  \(normalizedPath(site.file)):\(site.line):\(site.column)  \(site.kind.rawValue)  \(implicit)\(multiplicity)  \(site.functionName)"
            )
        }
        if !topFunctions.isEmpty {
            print("  top \(topFunctions.count) allocating function(s):")
            for entry in topFunctions {
                let kinds = entry.kinds.sorted().joined(separator: ", ")
                print(
                    "    \(String(format: "%4d", entry.allocations))  \(entry.file)  \(entry.function)  [\(kinds)]"
                )
            }
        }
        for note in notes { print("  note: \(note)") }
        if !policyCounts.isEmpty {
            let policyList = PolicyKind.allCases.compactMap { kind in
                policyCounts[kind].map { "\(kind.rawValue) \($0)" }
            }.joined(separator: "  ")
            print("  policy: \(policyList)")
        }
        for site in policyViolations.sorted(by: {
            ($0.file, $0.line, $0.kind.rawValue) < ($1.file, $1.line, $1.kind.rawValue)
        }) {
            let policy = policyOf[siteKey(site)]?.kind.rawValue ?? "?"
            print(
                "  ✗ policy(\(policy))  \(normalizedPath(site.file)):\(site.line):\(site.column)  \(site.kind.rawValue)  \(site.functionName)"
            )
        }
        if let baselineDiff {
            for entry in baselineDiff.added {
                print("  + new        \(entry.file)  \(entry.function)  \(entry.kind)  x\(entry.count)")
            }
            for (entry, previous) in baselineDiff.increased {
                print("  ↑ increased  \(entry.file)  \(entry.function)  \(entry.kind)  \(previous) -> \(entry.count)")
            }
            for (entry, previous) in baselineDiff.improved {
                print("  ↓ improved   \(entry.file)  \(entry.function)  \(entry.kind)  \(previous) -> \(entry.count)")
            }
            for entry in baselineDiff.removed {
                print("  - removed    \(entry.file)  \(entry.function)  \(entry.kind)  (was x\(entry.count))")
            }
        }
        if finalExit == .baselineRegression {
            writeStderr(
                "✗ Baseline regression: \(baselineDiff?.regressions ?? 0) new or increased allocation group(s)"
            )
        }
    }
    exit(finalExit.rawValue)
}

// MARK: - Self-test

func runSelfTest() -> Never {
    let fixtures = "Scripts/Fixtures/AllocAudit"
    guard fileManager.fileExists(atPath: fixtures) else {
        writeStderr("✗ self-test fixtures not found at \(fixtures) (run from the repo root)\n")
        exit(ExitStatus.toolFailure.rawValue)
    }
    var failures: [String] = []

    let classifierFiles = findSwiftFiles(under: "\(fixtures)/Classifier")
    let classifier = compile(files: classifierFiles, sil: true)
    if classifier.status != 0 {
        failures.append("classifier fixture failed to compile (status \(classifier.status))")
    } else if let text = try? String(contentsOfFile: classifier.artifact, encoding: .utf8) {
        let inventory = parseSILInventory(text)
        let kinds = Set(inventory.sites.map(\.kind))
        for expected in [SILKind.heapClass, .heapRuntime, .heapClosureContext]
        where !kinds.contains(expected) {
            failures.append(
                "classifier fixture missing kind \(expected.rawValue) (got \(kinds.map(\.rawValue).sorted()))"
            )
        }
        if let classSite = inventory.sites.first(where: { $0.kind == .heapClass }) {
            let allowProbe = applyAllowList(
                [
                    AllowEntry(
                        file: normalizedPath(classSite.file), function: nil, kind: "heap.class",
                        max: 1, reason: "self-test")
                ],
                to: inventory.sites)
            if allowProbe.allowed.count != 1 {
                failures.append(
                    "allowlist self-check: expected exactly 1 allowed site, got \(allowProbe.allowed.count)")
            }
            if allowProbe.allowed.first?.reason != "self-test" {
                failures.append("allowlist self-check: reason did not propagate into the report")
            }
            let heapClasses = inventory.sites.filter { $0.kind == .heapClass }.count
            if heapClasses > 1 && !allowProbe.kept.contains(where: { $0.kind == .heapClass }) {
                failures.append("allowlist self-check: max budget did not exhaust after one site")
            }
        } else {
            failures.append("allowlist self-check: no heap.class site to allow")
        }

        // Golden attribution: each fixture construct must land on its function
        // with the expected kind.
        func attributed(_ needle: String, _ kind: SILKind) -> Bool {
            inventory.sites.contains { $0.kind == kind && $0.functionName.contains(needle) }
        }
        for (needle, kind) in [
            ("makeBox", SILKind.heapClass),
            ("makeClosure", .heapClosureContext),
            ("makeArray", .heapRuntime),
        ] where !attributed(needle, kind) {
            failures.append("classifier self-check: \(needle) not attributed as \(kind.rawValue)")
        }
        // Stack forms must never be classified as heap.
        if inventory.sites.contains(where: { $0.kind == .heapClass && $0.functionName.contains("promoted") }) {
            failures.append("classifier self-check: stack-promoted class classified as heap.class")
        }
        if inventory.sites.contains(where: {
            $0.kind == .heapClosureContext && ($0.functionName.contains("closureOnStack") || $0.functionName.contains("callIt"))
        }) {
            failures.append("classifier self-check: on-stack closure context classified as heap")
        }
    } else {
        failures.append("classifier fixture produced no readable SIL")
    }

    let brokenFiles = findSwiftFiles(under: "\(fixtures)/Broken")
    let broken = compile(files: brokenFiles, sil: false)
    let parsed = parseGateOutput(broken.output)
    if broken.status == 0 { failures.append("broken fixture compiled; the fail-closed path is untested") }
    if !parsed.named.isEmpty { failures.append("broken fixture produced allocation diagnostics") }
    if parsed.ordinary.isEmpty { failures.append("broken fixture produced no ordinary compiler error") }

    // Glob matcher self-checks.
    let globs: [(pattern: String, path: String, expected: Bool)] = [
        ("Sources/Core/Memory/*.swift", "Sources/Core/Memory/Arena.swift", true),
        ("Sources/Core/Memory/*.swift", "Sources/Core/Memory/sub/Arena.swift", false),
        ("Sources/Core/**/*.swift", "Sources/Core/OS/Net/Tcp.swift", true),
        ("Sources/Core/**/*.swift", "Sources/Core/Single.swift", true),
        ("Sources/Core/OS/*", "Sources/Core/OS/Net/Tcp.swift", false),
        ("Sources/Core/OS/**", "Sources/Core/OS/Net/Tcp.swift", true),
    ]
    for probe in globs where globMatches(probe.pattern, probe.path) != probe.expected {
        failures.append("glob self-check failed: \(probe.pattern) vs \(probe.path)")
    }

    // Policy semantics self-checks.
    let policySet = PolicySet(rules: [("Sources/Core/**", .none, nil)], defaultPolicy: .default)
    if policySet.policy(for: "Sources/Core/DataStructures/List.swift", target: "esp32c6") != .none {
        failures.append("policy self-check: rule did not match")
    }
    if policySet.policy(for: "Scripts/AllocAudit.swift", target: "esp32c6") != .default {
        failures.append("policy self-check: default did not apply")
    }
    let scoped = PolicySet(
        rules: [("Sources/Core/**", .none, ["pico"])], defaultPolicy: .default)
    if scoped.policy(for: "Sources/Core/List.swift", target: "esp32c6") != .default {
        failures.append("policy self-check: target scope did not exclude")
    }
    if scoped.policy(for: "Sources/Core/List.swift", target: "pico") != .none {
        failures.append("policy self-check: target scope did not apply")
    }
    let heapSite = SILSite(
        mangledFunction: "$s4Core3fooyyF", functionName: "foo()", kind: .heapClass,
        file: "Sources/Core/Foo.swift", line: 1, column: 1)
    if !policyViolation(.heapClass, policy: .none, site: heapSite) {
        failures.append("policy self-check: heap class must violate none")
    }
    if policyViolation(.stack, policy: .none, site: heapSite) {
        failures.append("policy self-check: stack must not violate none")
    }
    let initSite = SILSite(
        mangledFunction: "$s4Core1SVfC", functionName: "init()", kind: .heapClass,
        file: "Sources/Core/Foo.swift", line: 1, column: 1)
    if policyViolation(.heapClass, policy: .initOnly, site: initSite) {
        failures.append("policy self-check: init context must pass init-only")
    }
    if !policyViolation(.heapClass, policy: .initOnly, site: heapSite) {
        failures.append("policy self-check: steady state must violate init-only")
    }
    if policyViolation(.explicitAlloc, policy: .manual, site: heapSite) {
        failures.append("policy self-check: explicit alloc must pass manual")
    }

    // End-to-end policy over the classifier fixture: init-context allocations
    // pass init-only, steady-state ones do not.
    if classifier.status == 0, let text = try? String(contentsOfFile: classifier.artifact, encoding: .utf8) {
        let inventory = parseSILInventory(text)
        var initAllowed = 0
        var initRejected = 0
        for site in inventory.sites {
            if policyViolation(site.kind, policy: .initOnly, site: site) {
                initRejected += 1
            } else {
                initAllowed += 1
            }
        }
        if initAllowed == 0 { failures.append("policy e2e: no site classified as initialization context") }
        if initRejected == 0 { failures.append("policy e2e: no steady-state allocation rejected") }
    }

    if failures.isEmpty {
        print("✓ Self-test passed: classifier kinds present, allowlist applies, broken fixture fails closed.")
        exit(ExitStatus.clean.rawValue)
    }
    writeStderr("✗ Self-test failed:\n")
    for failure in failures { writeStderr("   \(failure)\n") }
    exit(ExitStatus.toolFailure.rawValue)
}

// MARK: Dispatch

if options.selfTest {
    runSelfTest()
}

if options.sil {
    runSIL()
} else {
    let header =
        "▶ AllocAudit [\(cfg.name) / \(cfg.triple)] path=\(options.sourcePath) (\(selectedFiles.count) files) traits=\(traitDescription) filter=\(filterDescription)"
    if options.json {
        writeStderr(header + "\n")
    } else {
        print(header)
    }
    runGate()
}
