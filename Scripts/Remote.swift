// Remote.swift — one-box Linux verification CLI.
//
// Hardcoded for THIS machine + network (cachyos @ <redacted-ip>). Not
// portable and not trying to be: edit BOX_* below for a new box. Wraps the
// rsync + ssh steps used to verify Linux-only paths (pidfd, spawn flags,
// errno tables) behind verbs with safe defaults:
//
//   Remote check                         box health: os, swift, load, disk
//   Remote sync [--no-delete] [--dry-run] push-only mirror local -> box
//   Remote build [--target=T]            swift build on the box
//   Remote test [--filter=F] [--skip-build]  swift test on the box
//   Remote run <file> [-- args...]       copy one file over, execute it
//   Remote shell <cmd...>                escape hatch: raw remote command
//   Remote fetch <remote> <local>        single-file download (explicit only)
//   Remote wipe --force                  delete the remote mirror dir
//
// Safety contract: sync is push-only and always --delete (exact mirror; a
// stale box file once broke a remote build), so the remote dir is scratch
// by definition — never put anything else in it. Nothing here touches the
// local tree except fetch with explicit paths. wipe refuses without --force.
// Remote commands run under /bin/sh -c: the box login shell is fish, which
// chokes on $?/$$/globs, so the tool never lets fish parse commands.
//
// Row tags: BOX / SYNC / BUILD / TEST / RUN / FETCH / WIPE, tab-separated.

import Foundation

#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#endif

// MARK: - This box only

let BOX_USER = "<redacted-user>"
let BOX_HOST = "<redacted-ip>"
let BOX_TARGET = "\(BOX_USER)@\(BOX_HOST)"
let BOX_DIR = "~/core-verify"
let BOX_RUN_DIR = "~/.cache/remote-run"

// MARK: - Self-Recompilation

func mtime(of path: String) -> Date? {
    guard let attrs = try? FileManager.default.attributesOfItem(atPath: path),
        let date = attrs[.modificationDate] as? Date
    else {
        return nil
    }
    return date
}

func checkSelfRecompile() {
    let scriptPath = "Scripts/Remote.swift"
    let binPath = "Scripts/Remote"
    let currentExecutable = URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL.path
    if currentExecutable == URL(fileURLWithPath: binPath).standardizedFileURL.path,
        let s = mtime(of: scriptPath),
        let b = mtime(of: binPath),
        s > b
    {
        print("Remote.swift was modified; recompiling binary...")
        let swiftc = which("swiftc")
        let result = runCommand(swiftc, ["-Ounchecked", scriptPath, "-o", binPath])
        guard result.exitCode == 0 else {
            fputs("Failed to recompile Remote:\n\(result.output)\n", stderr)
            exit(1)
        }
        var cArgs = CommandLine.arguments.map { strdup($0) }
        cArgs.append(nil)
        execv(binPath, cArgs)
    }
}

// MARK: - Process plumbing (mirrors Seal.swift)

struct CommandResult: Sendable {
    var exitCode: Int32
    var output: String
}

// MARK: - Streaming + disk log (SwiftFilter-shaped)

/// Per-invocation log under Scripts/.cache/remote-logs/. Every streamed
/// chunk is appended verbatim as it arrives, framed by a header (what/where/
/// when) and a footer (exit code, duration). `tail -f` the path printed at
/// startup for live viewing; the file persists after for post-mortems.
final class RunLog: @unchecked Sendable {
    let path: String
    private let handle: FileHandle
    private let lock = NSLock()
    private let start = Date()

    init?(verb: String) {
        let dir = "Scripts/.cache/remote-logs"
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let stamp = ISO8601DateFormatter().string(from: start)
            .replacingOccurrences(of: ":", with: "-")
        self.path = "\(dir)/remote-\(verb)-\(stamp).log"
        FileManager.default.createFile(atPath: path, contents: nil)
        guard let h = FileHandle(forWritingAtPath: path) else { return nil }
        self.handle = h
        writeLine("=== remote \(verb) @ \(BOX_TARGET) started \(start) ===")
    }

    func write(_ bytes: Data) {
        lock.lock()
        defer { lock.unlock() }
        try? handle.write(contentsOf: bytes)
    }

    func writeLine(_ line: String) {
        if let d = (line + "\n").data(using: .utf8) { write(d) }
    }

    func close(exit: Int32) {
        let secs = String(format: "%.1f", Date().timeIntervalSince(start))
        writeLine("=== exit=\(exit) after \(secs)s ===")
        try? handle.close()
    }
}

var currentLog: RunLog? = nil

/// Reader: forwards one pipe to the terminal AND the log AND the
/// accumulated buffer. `availableData` blocks without a runloop; EOF
/// (empty Data) ends the loop. Runs on a DispatchGroup thread.
func streamPipe(_ fh: FileHandle, log: RunLog?, into acc: LockedData, group: DispatchGroup) {
    group.enter()
    DispatchQueue.global().async {
        defer { group.leave() }
        while true {
            let chunk = fh.availableData
            if chunk.isEmpty { break }
            FileHandle.standardOutput.write(chunk)
            log?.write(chunk)
            acc.append(chunk)
        }
    }
}

/// Locked accumulator for streamed bytes (returned for `which` parsing).
final class LockedData: @unchecked Sendable {
    private var data = Data()
    private let lock = NSLock()
    func append(_ chunk: Data) {
        lock.lock()
        defer { lock.unlock() }
        data.append(chunk)
    }
    var bytes: Data {
        lock.lock()
        defer { lock.unlock() }
        return data
    }
}

func runCommand(
    _ executable: String, _ args: [String], echoOnError: Bool = false, stdin: Data? = nil,
    quiet: Bool = false
) -> CommandResult {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: executable)
    process.arguments = args
    let outPipe = Pipe()
    let errPipe = Pipe()
    process.standardOutput = outPipe
    process.standardError = errPipe
    if let stdin {
        let inPipe = Pipe()
        process.standardInput = inPipe
        do {
            try process.run()
        } catch {
            return CommandResult(exitCode: 127, output: "failed to launch \(executable): \(error)")
        }
        try? inPipe.fileHandleForWriting.write(contentsOf: stdin)
        try? inPipe.fileHandleForWriting.close()
    } else {
        do {
            try process.run()
        } catch {
            return CommandResult(exitCode: 127, output: "failed to launch \(executable): \(error)")
        }
    }
    // Stream live like a pty: reader threads forward every chunk to the
    // terminal and the disk log the moment it arrives, instead of dumping
    // everything at exit. `quiet` (tool lookups) collects silently.
    let group = DispatchGroup()
    let acc = LockedData()
    let log = quiet ? nil : currentLog
    if quiet {
        group.enter()
        DispatchQueue.global().async {
            defer { group.leave() }
            while true {
                let chunk = outPipe.fileHandleForReading.availableData
                if chunk.isEmpty { break }
                acc.append(chunk)
            }
        }
        group.enter()
        DispatchQueue.global().async {
            defer { group.leave() }
            while true {
                let chunk = errPipe.fileHandleForReading.availableData
                if chunk.isEmpty { break }
                acc.append(chunk)
            }
        }
    } else {
        streamPipe(outPipe.fileHandleForReading, log: log, into: acc, group: group)
        streamPipe(errPipe.fileHandleForReading, log: log, into: acc, group: group)
    }
    process.waitUntilExit()
    // Closing our read ends is unnecessary (child exit EOFs the readers);
    // just wait for the threads to drain, then report.
    group.wait()
    let combined = String(decoding: acc.bytes, as: UTF8.self)
    return CommandResult(exitCode: process.terminationStatus, output: combined)
}

func which(_ tool: String) -> String {
    let r = runCommand("/usr/bin/which", [tool], quiet: true)
    let first = r.output.split(separator: "\n").first.map(String.init) ?? tool
    return r.exitCode == 0 ? first : tool
}

func fail(_ message: String) -> Never {
    fputs("REMOTE fail\t\(message)\n", stderr)
    currentLog?.close(exit: 1)
    exit(1)
}

struct Invocation {
    let verb: String
    var flags: [String: String] = [:]
    var positionals: [String] = []
}

func parseArgs(_ argv: [String]) -> Invocation {
    guard argv.count >= 2 else { return Invocation(verb: "help") }
    var inv = Invocation(verb: argv[1])
    var i = 2
    let valueFlags: Set<String> = ["target", "filter", "timeout", "t"]
    while i < argv.count {
        let a = argv[i]
        if a == "--" {
            inv.positionals.append(contentsOf: argv[(i + 1)...])
            break
        } else if a.hasPrefix("--") {
            let body = String(a.dropFirst(2))
            if let eq = body.firstIndex(of: "=") {
                inv.flags[String(body[..<eq])] = String(body[body.index(after: eq)...])
            } else if valueFlags.contains(body), i + 1 < argv.count {
                inv.flags[body] = argv[i + 1]
                i += 1
            } else {
                inv.flags[body] = "true"
            }
        } else {
            inv.positionals.append(a)
        }
        i += 1
    }
    return inv
}

func flag(_ inv: Invocation, _ names: String...) -> String? {
    for n in names {
        if let v = inv.flags[n] { return v }
    }
    return nil
}

func hasFlag(_ inv: Invocation, _ names: String...) -> Bool {
    for n in names {
        if let v = inv.flags[n], v != "false", v != "0" { return true }
    }
    return false
}

// MARK: - ssh plumbing

/// Runs a command on the box by piping the script text to /bin/sh -s over
/// ssh. No quoting layers at all: ssh sees three plain words (no spaces,
/// no quotes), so fish never parses the payload — single quotes, $vars,
/// pipes and `;` all survive verbatim. Password prompts (keys are expected
/// to work) fail visibly at the timeout instead of hanging.
func remote(_ cmd: String, timeoutSecs: Int) -> CommandResult {
    let timeout = which("timeout")
    let ssh = which("ssh")
    if timeout.hasSuffix("/timeout") || timeout == "timeout" {
        let r = runCommand(
            timeout, ["\(timeoutSecs)", ssh, "-o", "ConnectTimeout=15", BOX_TARGET, "/bin/sh", "-s"],
            stdin: Data(cmd.utf8))
        // timeout(1) reports 124 on expiry; surface it plainly.
        return r
    }
    return runCommand(
        ssh, ["-o", "ConnectTimeout=15", BOX_TARGET, "/bin/sh", "-s"],
        stdin: Data(cmd.utf8))
}

func shQuote(_ s: String) -> String {
    // Single-quote for /bin/sh. Caller guarantees no single quotes inside.
    return "'" + s + "'"
}

// MARK: - Verbs

func cmdCheck(_ inv: Invocation) -> Int32 {
    let timeout = Int(flag(inv, "timeout", "t") ?? "60") ?? 60
    let r = remote(
        "uname -a; echo ---; swift --version 2>&1 | head -2; echo ---; nproc; uptime; echo ---; df -h ~ | tail -1",
        timeoutSecs: timeout)
    print("BOX\tcheck\texit=\(r.exitCode)")
    if r.exitCode != 0 { return r.exitCode }
    return 0
}

func cmdSync(_ inv: Invocation) -> Int32 {
    let timeout = Int(flag(inv, "timeout", "t") ?? "300") ?? 300
    var args = ["-az", "--delete"]
    if hasFlag(inv, "no-delete") {
        args = ["-az"]
    }
    if hasFlag(inv, "dry-run", "n") {
        args.append("-n")
    }
    args += [
        "--exclude=.build/", "--exclude=.git/", "--exclude=.swiftpm/",
        "--exclude=HANDOFF-subprocess.md",
        "./", "\(BOX_TARGET):\(BOX_DIR)/",
    ]
    var full = [which("rsync")] + args
    if which("timeout") != "timeout" {
        full = [which("timeout"), "\(timeout)"] + full
    }
    let r = runCommand(full[0], Array(full.dropFirst()))
    print(
        "SYNC\tsync\tdelete=\(hasFlag(inv, "no-delete") ? "no" : "yes")\tdry-run=\(hasFlag(inv, "dry-run", "n") ? "yes" : "no")\texit=\(r.exitCode)"
    )
    if r.exitCode != 0 { return r.exitCode }
    return 0
}

func cmdBuild(_ inv: Invocation) -> Int32 {
    let timeout = Int(flag(inv, "timeout", "t") ?? "600") ?? 600
    var cmd = "cd \(BOX_DIR) && swift build"
    if let t = flag(inv, "target") {
        cmd += " --target \(t)"
    }
    let r = remote(cmd, timeoutSecs: timeout)
    print("BUILD\tbuild\texit=\(r.exitCode)")
    if r.exitCode != 0 { return r.exitCode }
    return 0
}

func cmdTest(_ inv: Invocation) -> Int32 {
    let timeout = Int(flag(inv, "timeout", "t") ?? "600") ?? 600
    var cmd = "cd \(BOX_DIR) && swift test"
    if hasFlag(inv, "skip-build") {
        cmd += " --skip-build"
    }
    if let f = flag(inv, "filter") {
        cmd += " --filter \(shQuote(f))"
    }
    let r = remote(cmd, timeoutSecs: timeout)
    print("TEST\ttest\texit=\(r.exitCode)")
    if r.exitCode != 0 { return r.exitCode }
    return 0
}

func cmdRun(_ inv: Invocation) -> Int32 {
    guard let file = inv.positionals.first else {
        fail("run needs a local file: Remote run <file> [-- args...]")
    }
    let timeout = Int(flag(inv, "timeout", "t") ?? "300") ?? 300
    let base = URL(fileURLWithPath: file).lastPathComponent
    let dest = "\(BOX_RUN_DIR)/\(base)"
    let mkdir = remote("mkdir -p \(BOX_RUN_DIR)", timeoutSecs: 60)
    guard mkdir.exitCode == 0 else {
        fail("run dir setup failed:\n\(mkdir.output)")
    }
    let scp = runCommand(which("scp"), [file, "\(BOX_TARGET):\(dest)"])
    guard scp.exitCode == 0 else {
        fail("copy failed:\n\(scp.output)")
    }
    var cmd = "chmod +x \(dest) && \(dest)"
    if !inv.positionals.dropFirst().isEmpty {
        cmd += " " + inv.positionals.dropFirst().joined(separator: " ")
    }
    let r = remote(cmd, timeoutSecs: timeout)
    print("RUN\trun\tfile=\(base)\texit=\(r.exitCode)")
    if r.exitCode != 0 { return r.exitCode }
    return 0
}

func cmdShell(_ inv: Invocation) -> Int32 {
    guard !inv.positionals.isEmpty else {
        fail("shell needs a command: Remote shell <cmd...>")
    }
    let timeout = Int(flag(inv, "timeout", "t") ?? "300") ?? 300
    // Joined verbatim and piped to /bin/sh -s on the box; fish never
    // parses it, so quotes/pipes/semicolons all survive intact.
    let r = remote(inv.positionals.joined(separator: " "), timeoutSecs: timeout)
    print("SHELL\tshell\texit=\(r.exitCode)")
    if r.exitCode != 0 { return r.exitCode }
    return 0
}

func cmdFetch(_ inv: Invocation) -> Int32 {
    guard inv.positionals.count >= 2 else {
        fail("fetch needs paths: Remote fetch <remote-path> <local-path>")
    }
    let timeout = Int(flag(inv, "timeout", "t") ?? "120") ?? 120
    let scp = which("scp")
    var full = [scp, "\(BOX_TARGET):\(inv.positionals[0])", inv.positionals[1]]
    if which("timeout") != "timeout" {
        full = [which("timeout"), "\(timeout)"] + full
    }
    let r = runCommand(full[0], Array(full.dropFirst()))
    print("FETCH\tfetch\tsrc=\(inv.positionals[0])\texit=\(r.exitCode)")
    if r.exitCode != 0 { return r.exitCode }
    return 0
}

func cmdWipe(_ inv: Invocation) -> Int32 {
    guard hasFlag(inv, "force") else {
        fail("wipe deletes \(BOX_DIR) on \(BOX_HOST); re-run with --force")
    }
    let r = remote("rm -rf \(BOX_DIR) \(BOX_RUN_DIR)", timeoutSecs: 120)
    print("WIPE\twipe\tforced\texit=\(r.exitCode)")
    if r.exitCode != 0 { return r.exitCode }
    return 0
}

func usage() {
    print(
        """
        Remote — one-box Linux verification CLI (this box + this network only).
        Usage: Remote <verb> [options]
          check                        box health: os, swift, cpus, load, disk
          sync [--no-delete] [--dry-run]  push-only mirror local -> box (--delete
                                           is the default: exactness beats caution;
                                           stale box files break remote builds)
          build [--target=T]           swift build on the box
          test [--filter=F] [--skip-build]  swift test on the box
          run <file> [-- args...]      copy one file over, execute it there
          shell <cmd...>               escape hatch: raw remote command
          fetch <remote> <local>       single-file download (explicit paths only)
          wipe --force                 delete the remote mirror (refuses otherwise)
        Global: --timeout=N / -t N per-verb remote timeout (check 60, sync 300,
          build/test 600, run/shell 300, fetch 120).
        Notes: remote commands travel via ssh stdin to /bin/sh -s, so no
          quoting layer touches them (fish never parses the payload). Every
          byte of output streams live to this terminal AND to a disk log
          (the LOG row prints its path; tail -f it from another shell).
          The remote dir is scratch by contract — never store anything else
          in it. Nothing here modifies the local tree except fetch with
          explicit paths.
        All : -h/--help on any verb prints this.
        """)
}

checkSelfRecompile()
// Unbuffered stdout: reader threads write their chunks via raw syscalls the
// moment they arrive; print() must not lag behind in a stdio buffer when
// piped (just recipes, log scrapers), or the LOG row would trail the stream.
setbuf(stdout, nil)
let inv = parseArgs(CommandLine.arguments)
if inv.verb == "help" || inv.verb == "-h" || inv.verb == "--help" || hasFlag(inv, "h", "help") {
    usage()
    exit(0)
}
currentLog = RunLog(verb: inv.verb)
if let log = currentLog {
    print("LOG\tlog\tpath=\(log.path)")
} else {
    fputs("REMOTE warn\tcould not open log file; continuing without disk log\n", stderr)
}
let code: Int32
switch inv.verb {
case "check": code = cmdCheck(inv)
case "sync": code = cmdSync(inv)
case "build": code = cmdBuild(inv)
case "test": code = cmdTest(inv)
case "run": code = cmdRun(inv)
case "shell": code = cmdShell(inv)
case "fetch": code = cmdFetch(inv)
case "wipe": code = cmdWipe(inv)
default:
    usage()
    code = 1
}
currentLog?.close(exit: code)
exit(code)
