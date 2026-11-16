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

func runCommand(_ executable: String, _ args: [String], echoOnError: Bool = false, stdin: Data? = nil) -> CommandResult
{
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
    process.waitUntilExit()
    let out = String(decoding: outPipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    let err = String(decoding: errPipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    let combined = out + (err.isEmpty ? "" : "\n[stderr]\n" + err)
    if echoOnError, process.terminationStatus != 0 {
        fputs(combined, stderr)
    }
    return CommandResult(exitCode: process.terminationStatus, output: combined)
}

func which(_ tool: String) -> String {
    let r = runCommand("/usr/bin/which", [tool])
    let first = r.output.split(separator: "\n").first.map(String.init) ?? tool
    return r.exitCode == 0 ? first : tool
}

func fail(_ message: String) -> Never {
    fputs("REMOTE fail\t\(message)\n", stderr)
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

func cmdCheck(_ inv: Invocation) {
    let timeout = Int(flag(inv, "timeout", "t") ?? "60") ?? 60
    let r = remote(
        "uname -a; echo ---; swift --version 2>&1 | head -2; echo ---; nproc; uptime; echo ---; df -h ~ | tail -1",
        timeoutSecs: timeout)
    print(r.output, terminator: "")
    print("BOX\tcheck\texit=\(r.exitCode)")
    if r.exitCode != 0 { exit(r.exitCode) }
}

func cmdSync(_ inv: Invocation) {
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
    print(r.output, terminator: "")
    print(
        "SYNC\tsync\tdelete=\(hasFlag(inv, "no-delete") ? "no" : "yes")\tdry-run=\(hasFlag(inv, "dry-run", "n") ? "yes" : "no")\texit=\(r.exitCode)"
    )
    if r.exitCode != 0 { exit(r.exitCode) }
}

func cmdBuild(_ inv: Invocation) {
    let timeout = Int(flag(inv, "timeout", "t") ?? "600") ?? 600
    var cmd = "cd \(BOX_DIR) && swift build"
    if let t = flag(inv, "target") {
        cmd += " --target \(t)"
    }
    let r = remote(cmd, timeoutSecs: timeout)
    print(r.output, terminator: "")
    print("BUILD\tbuild\texit=\(r.exitCode)")
    if r.exitCode != 0 { exit(r.exitCode) }
}

func cmdTest(_ inv: Invocation) {
    let timeout = Int(flag(inv, "timeout", "t") ?? "600") ?? 600
    var cmd = "cd \(BOX_DIR) && swift test"
    if hasFlag(inv, "skip-build") {
        cmd += " --skip-build"
    }
    if let f = flag(inv, "filter") {
        cmd += " --filter \(shQuote(f))"
    }
    let r = remote(cmd, timeoutSecs: timeout)
    print(r.output, terminator: "")
    print("TEST\ttest\texit=\(r.exitCode)")
    if r.exitCode != 0 { exit(r.exitCode) }
}

func cmdRun(_ inv: Invocation) {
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
    print(r.output, terminator: "")
    print("RUN\trun\tfile=\(base)\texit=\(r.exitCode)")
    if r.exitCode != 0 { exit(r.exitCode) }
}

func cmdShell(_ inv: Invocation) {
    guard !inv.positionals.isEmpty else {
        fail("shell needs a command: Remote shell <cmd...>")
    }
    let timeout = Int(flag(inv, "timeout", "t") ?? "300") ?? 300
    // Joined verbatim; runs under /bin/sh -c. Fish never sees it, but single
    // quotes inside still break the -c quoting — keep commands quote-free.
    let r = remote(inv.positionals.joined(separator: " "), timeoutSecs: timeout)
    print(r.output, terminator: "")
    print("SHELL\tshell\texit=\(r.exitCode)")
    if r.exitCode != 0 { exit(r.exitCode) }
}

func cmdFetch(_ inv: Invocation) {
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
    print(r.output, terminator: "")
    print("FETCH\tfetch\tsrc=\(inv.positionals[0])\texit=\(r.exitCode)")
    if r.exitCode != 0 { exit(r.exitCode) }
}

func cmdWipe(_ inv: Invocation) {
    guard hasFlag(inv, "force") else {
        fail("wipe deletes \(BOX_DIR) on \(BOX_HOST); re-run with --force")
    }
    let r = remote("rm -rf \(BOX_DIR) \(BOX_RUN_DIR)", timeoutSecs: 120)
    print(r.output, terminator: "")
    print("WIPE\twipe\tforced\texit=\(r.exitCode)")
    if r.exitCode != 0 { exit(r.exitCode) }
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
        Notes: remote commands run under /bin/sh -c (box login shell is fish;
          travel via ssh stdin to /bin/sh -s, so no quoting layer touches them. The remote dir is scratch by
          contract — never store anything else in it. Nothing here modifies the
          local tree except fetch with explicit paths.
        All : -h/--help on any verb prints this.
        """)
}

checkSelfRecompile()
let inv = parseArgs(CommandLine.arguments)
if inv.verb == "help" || inv.verb == "-h" || inv.verb == "--help" || hasFlag(inv, "h", "help") {
    usage()
    exit(0)
}
switch inv.verb {
case "check": cmdCheck(inv)
case "sync": cmdSync(inv)
case "build": cmdBuild(inv)
case "test": cmdTest(inv)
case "run": cmdRun(inv)
case "shell": cmdShell(inv)
case "fetch": cmdFetch(inv)
case "wipe": cmdWipe(inv)
default:
    usage()
    exit(1)
}
