// Downstream.swift — Core downstream verification (self-compiling Swift script).
//
// Scans a projects folder for Swift packages depending on core-swift,
// inventories them (LOC, last activity), and verifies the biggest ones
// still build AND pass tests against the current Core tree.
// Designed as a repeatable CI boundary: bare `downstream` runs the
// .env-configured gate (build+test each); `downstream list` inventories.
//
// Configuration lives in Scripts/.env (see Scripts/.env.example), never
// here:
//   DOWNSTREAM_ROOT   scan-root fallback (default: current directory)
//   DOWNSTREAM_REPOS  default run list (full paths, comma/space separated)
//
//
// Build: swiftc -Ounchecked -parse-as-library Downstream.swift -o Downstream
// (or `just downstream ...`, which rebuilds when stale).
//
//   downstream                                   verify .env repos (build+test)
//   downstream list [root]                       inventory, largest first
//   downstream [root] --sort newest|name|loc   inventory ordering (no oldest: largest drive CI)
//   downstream [root] --top N                  only the N largest
//   downstream [root] --json                   machine-readable inventory
//   downstream [root] verify [NAME ...]        verify listed (default: all)
//   downstream --verify-all                    verify every dependent
//   downstream ... --clean                     wipe .build/ before building
//   downstream ... --jobs N                    max concurrent verifies, work-stealing (default 2)
//   downstream ... --timeout SECS               per-build timeout (default 1200)
//   downstream ... --dry-run                   print actions without doing them
//   downstream ... --stop-on-failure           abort remaining verifies on first failure
//
// Exit codes: 0 all green (or list mode), 1 usage error, 2 verification failure.
import Foundation

// MARK: - Model

struct Repo: Sendable {
    let name: String
    let dir: String
    let dep: String
    let loc: Int
    let files: Int
    let unixTs: Int
    let dateLabel: String
    let hasBuildDir: Bool
}

struct VerifyResult: Sendable {
    let index: Int
    let ok: Bool
    let detail: String
}

// MARK: - .env config (Scripts/.env, never committed)
//
// Keys (see Scripts/.env.example):
//   DOWNSTREAM_ROOT   scan root fallback (default: current directory)
//   DOWNSTREAM_REPOS  default run list, full paths; repeat the key or
//                     separate with commas/whitespace. Listed repos run
//                     on a bare `downstream` invocation (the CI gate).

/// Candidate .env locations: repo-relative first (the script assumes a repo
/// working directory), then next to argv[0] for direct invocations.
func dotenvCandidates() -> [String] {
    var out = ["Scripts/.env"]
    let arg0 = CommandLine.arguments[0]
    if arg0.contains("/") {
        let p = ((arg0 as NSString).deletingLastPathComponent as NSString)
            .appendingPathComponent(".env")
        if p != "Scripts/.env" { out.append(p) }
    }
    return out
}

/// Parses `KEY=value` lines: `#` comments and blank lines skipped, optional
/// matching single/double quotes stripped, split on the first `=` only.
func parseDotEnv(at path: String) -> [String: String]? {
    guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { return nil }
    var env: [String: String] = [:]
    for raw in text.components(separatedBy: "\n") {
        let line = raw.trimmingCharacters(in: .whitespaces)
        if line.isEmpty || line.hasPrefix("#") { continue }
        guard let eq = line.firstIndex(of: "=") else { continue }
        let key = String(line[..<eq]).trimmingCharacters(in: .whitespaces)
        var value = String(line[line.index(after: eq)...]).trimmingCharacters(in: .whitespaces)
        if value.count >= 2, let q = value.first, q == "\"" || q == "'", value.last == q {
            value = String(value.dropFirst().dropLast())
        }
        if !key.isEmpty { env[key] = value }
    }
    return env
}

func loadEnv() -> [String: String] {
    for p in dotenvCandidates() {
        if let e = parseDotEnv(at: p) { return e }
    }
    return [:]
}

/// Full paths from DOWNSTREAM_REPOS (comma- and/or whitespace-separated).
func envRepos(_ env: [String: String]) -> [String] {
    guard let v = env["DOWNSTREAM_REPOS"], !v.isEmpty else { return [] }
    return v.split(whereSeparator: { $0 == "," || $0.isWhitespace }).map(String.init)
}

// MARK: - Discovery

let skipDirs: Set<String> = [".build", ".git", ".swiftpm", "checkouts", "DerivedData", ".builds"]

func findPackages(root: String) -> [(name: String, dir: String)] {
    let fm = FileManager.default
    guard let entries = try? fm.contentsOfDirectory(atPath: root) else { return [] }
    var out: [(String, String)] = []
    for e in entries.sorted() where !e.hasPrefix(".") {
        let dir = (root as NSString).appendingPathComponent(e)
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: dir + "/Package.swift", isDirectory: &isDir), !isDir.boolValue else { continue }
        var isPkgDir: ObjCBool = false
        guard fm.fileExists(atPath: dir, isDirectory: &isPkgDir), isPkgDir.boolValue else { continue }
        out.append((e, dir))
    }
    return out
}

func coreSwiftDep(manifestPath: String) -> String? {
    guard let text = try? String(contentsOfFile: manifestPath, encoding: .utf8) else { return nil }
    // Prefer the explicit path form: .package(path: "...core-swift...")
    for line in text.components(separatedBy: "\n") {
        if line.contains(".package"), line.contains("core-swift") {
            if let r = line.range(of: #"path\s*:\s*"([^"]+)""#, options: .regularExpression) {
                let v = String(line[r])
                if let q1 = v.firstIndex(of: "\""), let q2 = v.lastIndex(of: "\""), q1 != q2 {
                    return String(v[v.index(after: q1)..<q2])
                }
            }
            return "(path form)"
        }
    }
    if text.contains("package: \"core-swift\"") || text.contains("package:\"core-swift\"") {
        return "(product ref only)"
    }
    return nil
}

func swiftStats(pkgDir: String) -> (loc: Int, files: Int) {
    var loc = 0
    var files = 0
    let fm = FileManager.default
    guard let en = fm.enumerator(atPath: pkgDir) else { return (0, 0) }
    for case let p as String in en {
        let parts = p.components(separatedBy: "/")
        if parts.contains(where: { skipDirs.contains($0) }) { continue }
        guard p.hasSuffix(".swift") else { continue }
        files += 1
        if let s = try? String(contentsOfFile: pkgDir + "/" + p, encoding: .utf8), !s.isEmpty {
            var n = s.reduce(0) { $0 + ($1 == "\n" ? 1 : 0) }
            if !s.hasSuffix("\n") { n += 1 }  // match wc -l + partial-line semantics
            loc += n
        }
    }
    return (loc, files)
}

func shellOut(_ exe: String, _ args: [String], cwd: String, timeoutSecs: Int = 30) -> (Int32?, String) {
    let proc = Process()
    proc.executableURL = URL(fileURLWithPath: exe)
    proc.arguments = args
    proc.currentDirectoryURL = URL(fileURLWithPath: cwd)
    let pipe = Pipe()
    proc.standardOutput = pipe
    proc.standardError = pipe
    do { try proc.run() } catch { return (nil, "spawn failed: \(error)") }
    let deadline = Date().addingTimeInterval(Double(timeoutSecs))
    while proc.isRunning {
        if Date() > deadline {
            proc.terminate()
            return (nil, "timeout")
        }
        Thread.sleep(forTimeInterval: 0.1)
    }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    return (proc.terminationStatus, String(data: data, encoding: .utf8) ?? "")
}

func lastActivity(pkgDir: String) -> (Int, String) {
    let (code, out) = shellOut("/usr/bin/git", ["-C", pkgDir, "log", "-1", "--format=%ct %ci"], cwd: pkgDir)
    if code == 0 {
        let parts = out.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: " ", maxSplits: 1)
        if parts.count == 2, let ts = Int(parts[0]) { return (ts, String(parts[1])) }
    }
    // Fall back to newest mtime (excluding build/vcs dirs).
    var newest = 0
    let fm = FileManager.default
    guard let en = fm.enumerator(atPath: pkgDir) else { return (0, "unknown") }
    for case let p as String in en {
        if p.components(separatedBy: "/").contains(where: { skipDirs.contains($0) }) { continue }
        if let a = try? fm.attributesOfItem(atPath: pkgDir + "/" + p), let d = a[.modificationDate] as? Date {
            newest = max(newest, Int(d.timeIntervalSince1970))
        }
    }
    let s = newest > 0 ? Date(timeIntervalSince1970: Double(newest)).description : "unknown"
    return (newest, s + " (mtime)")
}

func discover(root: String) -> [Repo] {
    var repos: [Repo] = []
    for (name, dir) in findPackages(root: root) {
        guard let dep = coreSwiftDep(manifestPath: dir + "/Package.swift") else { continue }
        let (loc, files) = swiftStats(pkgDir: dir)
        let (ts, label) = lastActivity(pkgDir: dir)
        let hasBuild = FileManager.default.fileExists(atPath: dir + "/.build")
        repos.append(
            Repo(
                name: name, dir: dir, dep: dep, loc: loc, files: files, unixTs: ts, dateLabel: label,
                hasBuildDir: hasBuild))
    }
    return repos
}

// MARK: - Build

struct BuildOutcome: Sendable {
    let exitCode: Int32?
    let errorLines: [String]
}

func stripANSI(_ s: String) -> String {
    var out = s
    // OSC hyperlinks: ESC ] ... BEL-or-ST
    while let r = out.range(of: "\u{1B}\\][^\\u{0007}\u{009C}]*[\\u{0007}\u{009C}]", options: .regularExpression) {
        out.removeSubrange(r)
    }
    // CSI SGR sequences
    while let r = out.range(of: "\u{1B}\\[[0-9;]*m", options: .regularExpression) {
        out.removeSubrange(r)
    }
    return out
}

func runSwift(pkgDir: String, args: [String], timeoutSecs: Int) async -> BuildOutcome {
    await withCheckedContinuation { cont in
        DispatchQueue.global().async {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            proc.arguments = ["swift"] + args
            proc.currentDirectoryURL = URL(fileURLWithPath: pkgDir)
            let outPipe = Pipe()
            let errPipe = Pipe()
            proc.standardOutput = outPipe
            proc.standardError = errPipe
            var outData = Data()
            var errData = Data()
            outPipe.fileHandleForReading.readabilityHandler = { h in outData.append(h.availableData) }
            errPipe.fileHandleForReading.readabilityHandler = { h in errData.append(h.availableData) }
            func finish(_ code: Int32?, errs: [String]) {
                cont.resume(returning: BuildOutcome(exitCode: code, errorLines: errs))
            }
            do { try proc.run() } catch {
                outPipe.fileHandleForReading.readabilityHandler = nil
                errPipe.fileHandleForReading.readabilityHandler = nil
                finish(nil, errs: ["spawn failed: \(error)"])
                return
            }
            let deadline = DispatchTime.now() + .seconds(timeoutSecs)
            let timedOut: Bool = {
                while proc.isRunning {
                    if DispatchTime.now() > deadline { return true }
                    Thread.sleep(forTimeInterval: 0.2)
                }
                return false
            }()
            outPipe.fileHandleForReading.readabilityHandler = nil
            errPipe.fileHandleForReading.readabilityHandler = nil
            if timedOut {
                proc.terminate()
                finish(nil, errs: ["TIMEOUT after \(timeoutSecs)s"])
                return
            }
            outData.append(outPipe.fileHandleForReading.readDataToEndOfFile())
            errData.append(errPipe.fileHandleForReading.readDataToEndOfFile())
            let text = stripANSI(
                (String(data: outData, encoding: .utf8) ?? "") + "\n" + (String(data: errData, encoding: .utf8) ?? ""))
            var errs: [String] = []
            for line in text.components(separatedBy: "\n")
            where line.contains(".swift:")
                && (line.contains("error:") || line.contains("warning:") || line.contains("failed"))
            {
                let t = line.trimmingCharacters(in: .whitespaces)
                if t.count > 8 { errs.append(String(t.prefix(220))) }
                if errs.count >= 15 { break }
            }
            // swift test failures without file:line diagnostics (summary lines).
            if errs.isEmpty {
                for line in text.components(separatedBy: "\n") where line.contains("failed") || line.contains("✘") {
                    let t = line.trimmingCharacters(in: .whitespaces)
                    if t.count > 4 { errs.append(String(t.prefix(220))) }
                    if errs.count >= 5 { break }
                }
            }
            finish(proc.terminationStatus, errs: errs)
        }
    }
}

func verifyOne(_ repo: Repo, index: Int, clean: Bool, timeout: Int, dryRun: Bool, runTests: Bool) async -> VerifyResult
{
    let fm = FileManager.default
    if clean {
        let b = repo.dir + "/.build"
        if fm.fileExists(atPath: b) {
            if dryRun {
                print("[dry-run] would remove \(b)")
            } else {
                print("  removing \(b)")
                try? fm.removeItem(atPath: b)
            }
        }
    } else if fm.fileExists(atPath: repo.dir + "/.build") {
        print("  keeping existing .build (pass --clean to wipe)")
    }
    if dryRun {
        print("  [dry-run] would run: swift build" + (runTests ? " && swift test" : ""))
        return VerifyResult(index: index, ok: true, detail: "dry-run")
    }
    print("  running: swift build")
    let r = await runSwift(pkgDir: repo.dir, args: ["build"], timeoutSecs: timeout)
    guard let code = r.exitCode, code == 0 else {
        var d = "build failed"
        if let c = r.exitCode { d += " (exit=\(c))" }
        if let first = r.errorLines.first { d += ": \(first)" }
        return VerifyResult(index: index, ok: false, detail: d)
    }
    if !runTests {
        return VerifyResult(index: index, ok: true, detail: "build exit=0")
    }
    print("  running: swift test")
    let t = await runSwift(pkgDir: repo.dir, args: ["test"], timeoutSecs: timeout)
    guard let tcode = t.exitCode, tcode == 0 else {
        var d = "tests failed"
        if let c = t.exitCode { d += " (exit=\(c))" }
        if let first = t.errorLines.first { d += ": \(first)" }
        return VerifyResult(index: index, ok: false, detail: d)
    }
    return VerifyResult(index: index, ok: true, detail: "build+test exit=0")
}

// MARK: - CLI

func usage() -> Never {
    fputs("usage: downstream [root] [--sort loc|newest|name] [--top N] [--json] [--list]\n", stderr)
    fputs(
        "       downstream [root] verify [NAME ...] | --verify-all [--clean] [--jobs N] [--timeout SECS] [--dry-run] [--stop-on-failure] [--no-test]\n",
        stderr)
    fputs("       downstream                        verify .env repos (build+test); without .env, inventory\n", stderr)
    exit(1)
}

struct Options {
    var root: String = ""  // resolved later: arg > DOWNSTREAM_ROOT > cwd
    var sort = "loc"
    var top: Int? = nil
    var json = false
    var listOnly = false
    var verifyNames: [String]? = nil
    var verifyAll = false
    var clean = false
    var jobs = 2
    var timeout = 1200
    var dryRun = false
    var stopOnFailure = false
    var runTests = true
}

func parseArgs(_ args: [String]) -> Options {
    var o = Options()
    var rest = args.dropFirst()
    if rest.first == "list" {
        o.listOnly = true
        rest = rest.dropFirst()
    } else if rest.first == "verify" {
        o.verifyNames = []
        rest = rest.dropFirst()
    } else if let first = rest.first, !first.hasPrefix("-") {
        o.root = first
        rest = rest.dropFirst()
    }
    var positional: [String] = []
    var it = rest.makeIterator()
    while let a = it.next() {
        switch a {
        case "--sort":
            guard let v = it.next(), ["loc", "newest", "name"].contains(v) else { usage() }
            o.sort = v
        case "--top":
            guard let v = it.next(), let n = Int(v) else { usage() }
            o.top = n
        case "--json": o.json = true
        case "--list": o.listOnly = true
        case "--verify-all": o.verifyAll = true
        case "--verify": o.verifyNames = []
        case "--clean": o.clean = true
        case "--jobs":
            guard let v = it.next(), let n = Int(v), n > 0 else { usage() }
            o.jobs = n
        case "--timeout":
            guard let v = it.next(), let n = Int(v), n > 0 else { usage() }
            o.timeout = n
        case "--dry-run": o.dryRun = true
        case "--stop-on-failure": o.stopOnFailure = true
        case "--no-test": o.runTests = false
        case "--help", "-h": usage()
        default:
            if a.hasPrefix("-") {
                fputs("unknown flag: \(a)\n", stderr)
                usage()
            }
            positional.append(a)
        }
    }
    if o.verifyNames != nil {
        o.verifyNames = positional
    } else if !positional.isEmpty {
        if positional.first == "verify" {
            o.verifyNames = Array(positional.dropFirst())
        } else if positional.first == "list" {
            o.listOnly = true
        } else {
            fputs("unexpected argument: \(positional.first!)\n", stderr)
            usage()
        }
    }
    return o
}

/// Build a Repo entry directly from an absolute path (for .env-listed repos,
/// independent of any scan root). Returns nil with a warning if unusable.
func repoFromPath(_ dir: String) -> Repo? {
    let fm = FileManager.default
    var isDir: ObjCBool = false
    guard fm.fileExists(atPath: dir, isDirectory: &isDir), isDir.boolValue else {
        print("warning: .env entry is not a directory: \(dir)")
        return nil
    }
    guard fm.fileExists(atPath: dir + "/Package.swift") else {
        print("warning: .env entry has no Package.swift, skipped: \(dir)")
        return nil
    }
    let name = (dir as NSString).lastPathComponent
    let dep = coreSwiftDep(manifestPath: dir + "/Package.swift") ?? "(no core-swift dep found)"
    let (loc, files) = swiftStats(pkgDir: dir)
    let (ts, label) = lastActivity(pkgDir: dir)
    return Repo(
        name: name, dir: dir, dep: dep, loc: loc, files: files, unixTs: ts, dateLabel: label,
        hasBuildDir: fm.fileExists(atPath: dir + "/.build"))
}

func printInventory(_ repos: [Repo], json: Bool) {
    if json {
        let arr = repos.map { r in
            "{\"name\":\"\(r.name)\",\"dir\":\"\(r.dir)\",\"loc\":\(r.loc),\"files\":\(r.files),\"date\":\"\(r.dateLabel)\",\"dep\":\"\(r.dep)\"}"
        }
        print("[" + arr.joined(separator: ",") + "]")
        return
    }
    print("project                      swift-loc  files  last activity              core-swift dep")
    for r in repos {
        let loc = String(format: "%d", r.loc)
        print(
            String(
                format: "%-28@ %10@ %6d  %-26@ %@", r.name as NSString, loc as NSString, r.files,
                r.dateLabel as NSString, r.dep as NSString))
    }
    print("\n\(repos.count) core-swift dependents")
}

/// Async counting semaphore: bounds concurrency without ever blocking a
/// cooperative thread. Tasks beyond the limit suspend until a slot frees.
actor SlotPool {
    private var available: Int
    private var waiters: [CheckedContinuation<Void, Never>] = []
    init(_ n: Int) { available = max(1, n) }
    func acquire() async {
        if available > 0 { available -= 1; return }
        await withCheckedContinuation { waiters.append($0) }
    }
    func release() {
        if !waiters.isEmpty { waiters.removeFirst().resume() } else { available += 1 }
    }
}

func runVerify(repos: [Repo], o: Options) async -> Int32 {
    var targets = repos
    if let names = o.verifyNames, !names.isEmpty {
        let want = Set(names)
        let missing = want.subtracting(repos.map(\.name)).subtracting(repos.map(\.dir))
        for m in missing.sorted() { print("unknown or non-dependent project: \(m)") }
        targets = repos.filter { want.contains($0.name) || want.contains($0.dir) }
        if targets.isEmpty {
            print("no matching projects to verify")
            return 1
        }
    }
    // Single task group over everything, semaphore-limited: no batch
    // barriers, so a finished worker immediately picks up the next repo
    // instead of idling behind a slower sibling (true work-stealing).
    var results = [VerifyResult?](repeating: nil, count: targets.count)
    let pool = SlotPool(o.jobs)
    var stop = false
    await withTaskGroup(of: VerifyResult.self) { group in
        for (idx, r) in targets.enumerated() {
            if stop { break }
            group.addTask {
                await pool.acquire()
                defer { await pool.release() }
                if Task.isCancelled {
                    return VerifyResult(index: idx, ok: false, detail: "cancelled")
                }
                print("=== [\(idx + 1)/\(targets.count)] \(r.name) (\(r.dir))")
                return await verifyOne(
                    r, index: idx, clean: o.clean, timeout: o.timeout, dryRun: o.dryRun, runTests: o.runTests)
            }
        }
        for await v in group {
            results[v.index] = v
            if v.detail != "cancelled" {
                print(v.ok ? "PASS: \(targets[v.index].name)" : "FAIL: \(targets[v.index].name) :: \(v.detail)")
            }
            if !v.ok, o.stopOnFailure {
                stop = true
                group.cancelAll()
            }
        }
    }
    if stop { print("stopped early (--stop-on-failure)") }
    let failed = results.compactMap { $0 }.filter { !$0.ok && $0.detail != "cancelled" }
    if !failed.isEmpty {
        print("\nFAILED: \(failed.map { targets[$0.index].name }.joined(separator: ", "))")
        return 2
    }
    let skipped = targets.count - results.compactMap { $0 }.count
    print("\nall \(targets.count - skipped) verified OK" + (skipped > 0 ? " (\(skipped) skipped)" : ""))
    return skipped > 0 ? 2 : 0
}

@main
struct Downstream {
    static func main() async {
        var o = parseArgs(CommandLine.arguments)
        let env = loadEnv()
        // Root: explicit arg > DOWNSTREAM_ROOT > cwd. No hardcoded paths.
        if o.root.isEmpty {
            if let r = env["DOWNSTREAM_ROOT"], !r.isEmpty {
                o.root = r
            } else {
                o.root = FileManager.default.currentDirectoryPath
            }
        } else if !o.root.hasPrefix("/") {
            o.root = (FileManager.default.currentDirectoryPath as NSString).appendingPathComponent(o.root)
        }
        var repos = discover(root: o.root)
        // Default run: verify the .env-listed repos (the CI gate). Without
        // .env repos, fall back to inventory (discovery aid).
        var defaultGate: [String]? = nil
        if o.verifyNames == nil, !o.verifyAll, !o.listOnly, !o.json, o.top == nil {
            let listed = envRepos(env)
            if !listed.isEmpty {
                defaultGate = listed
            } else {
                printInventory(repos, json: o.json)
                return
            }
        }
        if o.listOnly {
            printInventory(repos, json: o.json)
            return
        }
        if let gate = defaultGate {
            var targets: [Repo] = []
            for entry in gate {
                if let r = repoFromPath(entry) { targets.append(r) }
            }
            if targets.isEmpty {
                print("no usable .env repos found")
                exit(1)
            }
            repos = targets
        }
        switch o.sort {
        case "newest": repos.sort { $0.unixTs > $1.unixTs }
        case "name": repos.sort { $0.name < $1.name }
        default: repos.sort { $0.loc > $1.loc }
        }
        if let n = o.top { repos = Array(repos.prefix(n)) }
        if o.verifyNames == nil, !o.verifyAll, defaultGate == nil {
            printInventory(repos, json: o.json)
            return
        }
        let code = await runVerify(repos: repos, o: o)
        if code != 0 { exit(code) }
    }
}
