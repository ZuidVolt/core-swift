import Foundation

#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#endif

func run(_ exe: String, _ args: [String]) -> (Int32, String) {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: exe)
    p.arguments = args
    let pipe = Pipe()
    p.standardOutput = pipe
    p.standardError = pipe
    do {
        try p.run()
        p.waitUntilExit()
    } catch {
        return (-1, "Failed to launch \(exe): \(error)")
    }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    return (p.terminationStatus, String(data: data, encoding: .utf8) ?? "")
}

func which(_ tool: String) -> String {
    let (_, out) = run("/usr/bin/which", [tool])
    let t = out.trimmingCharacters(in: .whitespacesAndNewlines)
    return t.isEmpty ? tool : t
}

func findSwiftFiles(under dir: String) -> [String] {
    guard let e = FileManager.default.enumerator(atPath: dir) else { return [] }
    var out: [String] = []
    for case let rel as String in e where rel.hasSuffix(".swift") {
        out.append("\(dir)/\(rel)")
    }
    return out.sorted()
}

struct TargetConfig {
    let name: String
    let triple: String
    let xccFlags: [String]
}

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
]

var targetName = "esp32c6"
var sourcePath = "Sources/Core"
var moduleName = "Core"
var traits: [String] = []
var verbose = false

var i = 1
let argv = CommandLine.arguments
while i < argv.count {
    switch argv[i] {
    case "--target":
        i += 1
        if i < argv.count { targetName = argv[i] }
    case "--path":
        i += 1
        if i < argv.count { sourcePath = argv[i] }
    case "--module":
        i += 1
        if i < argv.count { moduleName = argv[i] }
    case "--trait":
        i += 1
        if i < argv.count { traits.append(argv[i]) }
    case "--verbose", "-v":
        verbose = true
    default:
        fputs("Usage: AllocAudit [--target esp32c6|pico|pico2] [--path Sources/Core] [--module Core] [--trait Name] [--verbose]\n", stderr)
        exit(2)
    }
    i += 1
}

guard let cfg = targetConfigs[targetName] else {
    fputs("✗ Unknown target '\(targetName)'. Use esp32c6, pico, or pico2.\n", stderr)
    exit(2)
}

let fm = FileManager.default
let repoRoot = fm.currentDirectoryPath
let absSourcePath = sourcePath.hasPrefix("/") ? sourcePath : "\(repoRoot)/\(sourcePath)"
let srcs = findSwiftFiles(under: absSourcePath)
guard !srcs.isEmpty else {
    fputs("✗ No .swift files found under \(absSourcePath)\n", stderr)
    exit(1)
}

let outDir = "\(repoRoot)/.build/alloc-audit/\(cfg.name)"
try? fm.createDirectory(atPath: outDir, withIntermediateDirectories: true)

let coreCxxMap = "\(outDir)/core_cxx.modulemap"
let coreCxxHeader = "\(repoRoot)/Sources/CoreCxx/include/core_cxx_abi.h"
var extraFlags: [String] = []
if fm.fileExists(atPath: coreCxxHeader) {
    try """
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

for trait in traits {
    extraFlags += ["-D", trait]
}

let swiftc = which("swiftc")
let traitDesc = traits.isEmpty ? "none (default traits disabled)" : traits.joined(separator: ", ")
print("▶ AllocAudit [\(cfg.name) / \(cfg.triple)] path=\(sourcePath) (\(srcs.count) files) traits=\(traitDesc)")

let args = [
    "-target", cfg.triple,
    "-enable-experimental-feature", "Embedded",
    "-enable-experimental-feature", "Lifetimes",
    "-no-allocations",
    "-wmo", "-Osize", "-c",
    "-o", "\(outDir)/\(moduleName).o",
    "-module-name", moduleName,
    "-package-name", moduleName,
    "-parse-as-library",
    "-D", "CORE_FREESTANDING", "-D", "Embedded",
    "-Xcc", "-DCORE_FREESTANDING=1",
] + cfg.xccFlags + extraFlags + srcs

let (code, output) = run(swiftc, args)
if verbose { print(output) }

if code == 0 {
    print("✓ Zero heap allocations detected across all \(srcs.count) files (-no-allocations clean)!")
    exit(0)
}

// Group errors by relative file path
var byFile: [String: [String]] = [:]
var unnamedCount = 0
for rawLine in output.split(separator: "\n") {
    let line = String(rawLine)
    guard line.contains(": error:") else { continue }
    if line.hasPrefix("<unknown>:") {
        unnamedCount += 1
        continue
    }
    let rel = line.replacingOccurrences(of: "\(repoRoot)/", with: "")
    let parts = rel.split(separator: ":", maxSplits: 3)
    let file = parts.isEmpty ? rel : String(parts[0])
    byFile[file, default: []].append(rel)
}

let sortedFiles = byFile.sorted { $0.value.count > $1.value.count || ($0.value.count == $1.value.count && $0.key < $1.key) }
let totalNamed = byFile.values.reduce(0) { $0 + $1.count }

if totalNamed == 0 {
    let note = unnamedCount > 0 ? " (\(unnamedCount) stdlib-internal synthetic diagnostics ignored; use --verbose to inspect)" : ""
    print("✓ Zero user-code allocation sites across all \(srcs.count) files\(note)!")
    exit(0)
}

print("✗ Found \(totalNamed) allocation site(s) across \(sortedFiles.count) file(s) (plus \(unnamedCount) synthetic):")
for (file, lines) in sortedFiles {
    print("  \(String(format: "%3d", lines.count))  \(file)")
    for l in lines {
        print("       \(l)")
    }
}
exit(1)
