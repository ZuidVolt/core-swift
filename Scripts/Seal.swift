// Seal.swift — Swift Embedded Analysis Layer.
//
// A small, self-recompiling CLI that wraps the binary-analysis tools used to
// debug embedded firmware builds (lldb, llvm-objdump, llvm-nm, llvm-readelf,
// otool, and GNU <triple>-prefixed equivalents) plus the verbose link and
// QEMU-run steps, behind one composable interface. Every verb prints
// machine-greppable tagged rows so verbs pipe together:
//
//   Seal symbols fw.elf | grep '^U '
//   Seal who-calls firmware.o swift_allocBox
//   Seal link --target=aarch64-none-none-elf --mcpu=cortex-a53 \
//       -T link.ld -o fw.elf boot.o firmware.o --gc-sections
//   Seal qemu --machine=raspi3b --kernel=fw.elf \
//       --expect="FIRMWARE RESULT: PASS" --timeout=10
//
// Verbs: symbols | undef | who-calls | sections | dis | bt | cc | link | qemu
//
// Row tags: SYM / UNDEF / REF / SEC / ASM / SEAL (footers), all tab-separated.

import Foundation

#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#endif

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
    let scriptPath = "Scripts/Seal.swift"
    let binPath = "Scripts/Seal"
    let currentExecutable = URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL.path
    if currentExecutable == URL(fileURLWithPath: binPath).standardizedFileURL.path,
        let s = mtime(of: scriptPath),
        let b = mtime(of: binPath),
        s > b
    {
        print("⚙ Seal.swift was modified; recompiling binary...")
        let swiftc = which("swiftc")
        let result = runCommand(swiftc, ["-Ounchecked", scriptPath, "-o", binPath])
        guard result.exitCode == 0 else {
            fputs("Failed to recompile Seal:\n\(result.output)\n", stderr)
            exit(1)
        }
        var cArgs = CommandLine.arguments.map { strdup($0) }
        cArgs.append(nil)
        execv(binPath, cArgs)
    }
}

// MARK: - Process Helpers

struct CommandResult: Sendable {
    let exitCode: Int32
    let output: String
}

@discardableResult
func runCommand(_ executable: String, _ args: [String], echoOnError: Bool = false) -> CommandResult {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: executable)
    process.arguments = args
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = pipe
    // Read concurrently: children that emit more than the pipe buffer would
    // otherwise block forever while we wait for exit (classic deadlock).
    let outHandle = pipe.fileHandleForReading
    var output = Data()
    let group = DispatchGroup()
    group.enter()
    DispatchQueue.global().async {
        output = (try? outHandle.readToEnd()) ?? Data()
        group.leave()
    }
    do {
        try process.run()
        process.waitUntilExit()
    } catch {
        if echoOnError { fputs("Error executing \(executable): \(error)\n", stderr) }
        return CommandResult(exitCode: -1, output: "\(error)")
    }
    group.wait()
    return CommandResult(
        exitCode: process.terminationStatus, output: String(data: output, encoding: .utf8) ?? "")
}

func which(_ tool: String) -> String {
    let result = runCommand("/usr/bin/which", [tool])
    let trimmed = result.output.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.isEmpty ? tool : trimmed
}

func toolExists(_ path: String) -> Bool {
    FileManager.default.isExecutableFile(atPath: path)
}

/// Resolve a binutils-class tool, preferring a target-prefixed GNU build,
/// then LLVM, for `kind` in {"nm", "objdump", "readelf", "ar", "size"}.
func resolveBinutil(kind: String, target: String?) -> String {
    var candidates: [String] = []
    if let t = target, !t.isEmpty {
        // aarch64-none-none-elf -> aarch64-none-elf-* (GNU names vary).
        let arch = String(t.split(separator: "-").first ?? "")
        candidates.append("\(arch)-none-elf-\(kind)")
        candidates.append("\(arch)-unknown-elf-\(kind)")
        if arch == "arm" || arch.hasPrefix("armv") || arch == "thumb" {
            candidates.append("arm-none-eabi-\(kind)")
        }
        if arch.hasPrefix("riscv") {
            candidates.append("riscv64-unknown-elf-\(kind)")
            candidates.append("riscv32-unknown-elf-\(kind)")
        }
    }
    // LLVM tools read every ELF/Mach-O; GNU arm tools only read 32-bit ARM.
    candidates += ["llvm-\(kind)"]
    if kind == "objdump" { candidates.append("otool") }
    if target != nil { candidates.append("arm-none-eabi-\(kind)") }
    for c in candidates {
        let p = which(c)
        if p != c, toolExists(p) { return p }
        if toolExists("/opt/homebrew/bin/\(c)") { return "/opt/homebrew/bin/\(c)" }
        if toolExists("/usr/bin/\(c)") { return "/usr/bin/\(c)" }
    }
    return which("llvm-\(kind)")
}

func fail(_ message: String) -> Never {
    fputs("SEAL FAIL\t\(message)\n", stderr)
    exit(1)
}

func warn(_ message: String) {
    fputs("SEAL WARN\t\(message)\n", stderr)
}

// MARK: - Argument Parsing

struct Invocation {
    let verb: String
    var flags: [String: String] = [:]
    var positionals: [String] = []
}

func parseArgs(_ argv: [String]) -> Invocation {
    guard argv.count >= 2 else { return Invocation(verb: "help") }
    var inv = Invocation(verb: argv[1])
    var i = 2
    // Single-dash short flags that take a separate value.
    let shortFlags: [String: String] = ["-o": "o", "-T": "T", "-e": "entry", "-D": "D", "-I": "I", "-O": "O"]
    // Long flags that take a value (everything else is boolean and must
    // never swallow the next argument — e.g. --gc-sections -o out).
    let valueFlags: Set<String> = [
        "target", "mcpu", "march", "mabi", "mfpu", "float-abi",
        "o", "T", "script", "entry", "fuse-ld", "D", "I", "O",
        "ld", "cc", "qemu", "machine", "m", "kernel", "k",
        "expect", "e", "timeout", "t", "serial",
        "symbol", "s", "start", "stop", "lldb-o", "extra", "Xcc",
    ]
    while i < argv.count {
        let a = argv[i]
        if a.hasPrefix("--") {
            let body = String(a.dropFirst(2))
            if let eq = body.firstIndex(of: "=") {
                inv.flags[String(body[..<eq])] = String(body[body.index(after: eq)...])
            } else if valueFlags.contains(body), i + 1 < argv.count {
                // Values may start with a single dash (e.g. --extra payload).
                inv.flags[body] = argv[i + 1]
                i += 1
            } else {
                inv.flags[body] = "true"
            }
        } else if let mapped = shortFlags[a], i + 1 < argv.count {
            inv.flags[mapped] = argv[i + 1]
            i += 1
        } else if a == "-" {
            inv.positionals.append(a)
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

// MARK: - Verb: symbols

func cmdSymbols(_ inv: Invocation) {
    guard !inv.positionals.isEmpty else { fail("symbols: need at least one object/archive") }
    let target = flag(inv, "target")
    let nm = resolveBinutil(kind: "nm", target: target)
    for file in inv.positionals {
        let res = runCommand(nm, ["-a", file])
        guard res.exitCode == 0 else { fail("symbols: \(nm) failed on \(file): \(res.output)") }
        for line in res.output.components(separatedBy: .newlines) {
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.isEmpty || t.hasSuffix(":") {
                if t.hasSuffix(":") { print("SEAL\tarchive-member\t\(t.dropLast())") }
                continue
            }
            // llvm-nm form: "<addr> <type> <name>"
            let parts = t.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
            if parts.count == 3 {
                print("SYM\t\(file)\t\(parts[1])\t\(parts[2])")
            } else {
                print("SYM\t\(file)\t?\t\(t)")
            }
        }
    }
    print("SEAL\tsymbols\tok\t\(inv.positionals.count) file(s)")
}

// MARK: - Verb: undef (pre-link triage per object)

func cmdUndef(_ inv: Invocation) {
    guard !inv.positionals.isEmpty else { fail("undef: need at least one object/archive") }
    let target = flag(inv, "target")
    let nm = resolveBinutil(kind: "nm", target: target)
    var total = 0
    for file in inv.positionals {
        let res = runCommand(nm, ["--undefined-only", file])
        guard res.exitCode == 0 else { fail("undef: \(nm) failed on \(file): \(res.output)") }
        for line in res.output.components(separatedBy: .newlines) {
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.isEmpty || t.hasSuffix(":") { continue }
            // forms: "U <name>" or "<addr> U <name>"
            let name = t.split(separator: " ").last.map(String.init) ?? t
            print("UNDEF\t\(file)\t\(name)")
            total += 1
        }
    }
    print("SEAL\tundef\t\(total) undefined symbol(s)")
}

// MARK: - Verb: who-calls (relocation scan: which function references a symbol)

struct FuncSym {
    let name: String
    let addr: UInt64
    let size: UInt64
}

func functionSymbols(objdump: String, file: String) -> [FuncSym] {
    let res = runCommand(objdump, ["-t", file])
    var out: [FuncSym] = []
    // llvm-objdump -t rows: "<addr> <bind> <type> <sec> <size> <name>",
    // e.g. "00000000000029c4 l     F .text  000000000000000c _ZL...".
    for line in res.output.components(separatedBy: .newlines) {
        let parts = line.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        guard let fIdx = parts.firstIndex(of: "F"), parts.count >= fIdx + 4 else { continue }
        guard let addr = UInt64(parts[0], radix: 16),
            let size = UInt64(parts[fIdx + 2], radix: 16)
        else { continue }
        // Rows may carry a visibility field between size and name:
        // "<addr> g F .text <size> .protected <name>".
        var nameIdx = fIdx + 3
        if nameIdx + 1 < parts.count, parts[nameIdx].hasPrefix(".") {
            nameIdx += 1
        }
        guard nameIdx < parts.count else { continue }
        out.append(FuncSym(name: parts[nameIdx...].joined(separator: " "), addr: addr, size: size))
    }
    return out
}

func cmdWhoCalls(_ inv: Invocation) {
    guard inv.positionals.count >= 2 else { fail("who-calls: need <object> <symbol>") }
    let file = inv.positionals[0]
    let want = inv.positionals[1]
    let target = flag(inv, "target")
    let readelf = resolveBinutil(kind: "readelf", target: target)
    let objdump = resolveBinutil(kind: "objdump", target: target)
    let rel = runCommand(readelf, ["--relocs", file])
    guard rel.exitCode == 0 else { fail("who-calls: \(readelf) failed: \(rel.output)") }
    // Build the function table lazily: big objects pay for -t only on a hit.
    var funcs: [FuncSym]? = nil
    var hits = 0
    var currentSection = ""
    for line in rel.output.components(separatedBy: .newlines) {
        if line.hasPrefix("Relocation section") {
            // Relocation section '.rela.text.foo' at offset ...
            if let q1 = line.firstIndex(of: "'"), let q2 = line[line.index(after: q1)...].firstIndex(of: "'") {
                currentSection = String(line[line.index(after: q1)..<q2])
            }
            continue
        }
        guard line.contains(want) else { continue }
        // Offset field is the first token.
        let first = line.split(whereSeparator: { $0.isWhitespace }).first
        guard let offStr = first, let off = UInt64(offStr, radix: 16) else { continue }
        // .rela.text.<func> sections name their owner after the prefix.
        var owner = currentSection
        if owner.hasPrefix(".rela.text.") { owner = String(owner.dropFirst(".rela.text.".count)) }
        else if owner == ".rela.text" || owner == "text" { owner = ".text" }
        else if owner.hasPrefix(".rela.") { owner = String(owner.dropFirst(".rela.".count)) }
        // Refine with function symbol table when the section is plain .text.
        if owner == ".text" {
            if funcs == nil { funcs = functionSymbols(objdump: objdump, file: file) }
            for f in funcs! where off >= f.addr && off < f.addr + f.size {
                owner = f.name
                break
            }
        }
        print("REF\t\(file)\t\(owner)\t\(want)")
        hits += 1
    }
    print("SEAL\twho-calls\t\(hits) reference(s) to \(want)")
}

// MARK: - Verb: sections

func cmdSections(_ inv: Invocation) {
    guard !inv.positionals.isEmpty else { fail("sections: need at least one file") }
    let target = flag(inv, "target")
    let objdump = resolveBinutil(kind: "objdump", target: target)
    if objdump.hasSuffix("otool") {
        for file in inv.positionals {
            let res = runCommand(objdump, ["-l", file])
            print(res.output)
        }
        print("SEAL\tsections\tok")
        return
    }
    for file in inv.positionals {
        let res = runCommand(objdump, ["--section-headers", file])
        guard res.exitCode == 0 else { fail("sections: failed on \(file): \(res.output)") }
        for line in res.output.components(separatedBy: .newlines) {
            let parts = line.split(whereSeparator: { $0.isWhitespace })
            // "Idx Name Size VMA Type" rows: index is numeric.
            guard parts.count >= 5, Int(parts[0]) != nil else { continue }
            print("SEC\t\(file)\t\(parts[1])\t\(parts[2])\t\(parts[3])")
        }
    }
    print("SEAL\tsections\tok")
}

// MARK: - Verb: dis

func cmdDis(_ inv: Invocation) {
    guard !inv.positionals.isEmpty else { fail("dis: need a binary") }
    let file = inv.positionals[0]
    let target = flag(inv, "target")
    let objdump = resolveBinutil(kind: "objdump", target: target)
    var args = ["-d", "--no-show-raw-insn"]
    if let sym = flag(inv, "symbol", "s") { args += ["--disassemble-symbols=\(sym)"] }
    if let start = flag(inv, "start") { args += ["--start-address=\(start)"] }
    if let stop = flag(inv, "stop") { args += ["--stop-address=\(stop)"] }
    args.append(file)
    if objdump.hasSuffix("otool") {
        let oargs = ["-tvV", file]
        if flag(inv, "symbol", "s") != nil { warn("dis: otool ignores --symbol; showing full .text") }
        let res = runCommand(objdump, oargs)
        print(res.output)
        print("SEAL\tdis\tok")
        return
    }
    let res = runCommand(objdump, args)
    guard res.exitCode == 0 else { fail("dis: failed: \(res.output)") }
    for line in res.output.components(separatedBy: .newlines) {
        print("ASM\t\(line)")
    }
    print("SEAL\tdis\tok")
}

// MARK: - Verb: bt (lldb batch backtrace)

func cmdBt(_ inv: Invocation) {
    guard !inv.positionals.isEmpty else { fail("bt: need a binary") }
    let binary = inv.positionals[0]
    let rest = Array(inv.positionals.dropFirst())
    let lldb = which("lldb")
    guard toolExists(lldb) || lldb != "lldb" else { fail("bt: lldb not found") }
    var args = ["-b", "-o", "run", "-o", "bt 5", "-o", "quit", "--", binary] + rest
    if let extra = flag(inv, "lldb-o") { args = ["-b", "-o", extra, "-o", "quit", "--", binary] + rest }
    let res = runCommand(lldb, args)
    let lines = res.output.components(separatedBy: .newlines)
    // Print the stop reason + frames (the interesting tail).
    var inFrames = false
    for line in lines {
        if line.contains("stop reason") || line.contains("frame #0") { inFrames = true }
        if inFrames { print("BT\t\(line)") }
    }
    if !inFrames {
        for line in lines.suffix(15) { print("BT\t\(line)") }
    }
    let crashed = res.output.contains("stop reason")
    print("SEAL\tbt\t\(crashed ? "crashed" : "exit=\(res.exitCode)")")
}

// MARK: - Verbs: cc / link (verbose bare-metal wrappers)

func targetFlags(_ inv: Invocation) -> [String] {
    guard let t = flag(inv, "target") else { return [] }
    var out = ["--target=\(t)"]
    if let mcpu = flag(inv, "mcpu") { out += ["-mcpu=\(mcpu)"] }
    if let march = flag(inv, "march") { out += ["-march=\(march)"] }
    if let mabi = flag(inv, "mabi") { out += ["-mabi=\(mabi)"] }
    if let mfpu = flag(inv, "mfpu") { out += ["-mfpu=\(mfpu)"] }
    if let tfloat = flag(inv, "float-abi") { out += ["-mfloat-abi=\(tfloat)"] }
    if let mt = flag(inv, "thumb"), mt != "false" { out.append("-mthumb") }
    return out
}

func extraFlags(_ inv: Invocation) -> [String] {
    // Repeatable --extra / -Xcc passthrough.
    var out: [String] = []
    for (k, v) in inv.flags where k == "extra" || k == "Xcc" {
        out.append(contentsOf: v.split(separator: " ").map(String.init))
    }
    return out
}

func cmdCc(_ inv: Invocation) {
    guard !inv.positionals.isEmpty else { fail("cc: need input files") }
    let out = flag(inv, "o") ?? "a.o"
    let cc = flag(inv, "cc") ?? which("clang")
    var args = targetFlags(inv)
    if !hasFlag(inv, "hosted") {
        args += ["-ffreestanding", "-nostdlib", "-fno-exceptions", "-fno-rtti"]
    }
    if let std = flag(inv, "std") { args += ["-std=\(std)"] }
    if let opt = flag(inv, "O") { args += ["-O\(opt)"] }
    if let inc = flag(inv, "I") { args += ["-I\(inc)"] }
    if let def = flag(inv, "D") {
        for d in def.split(separator: " ") { args += ["-D\(d)"] }
    }
    args += extraFlags(inv)
    if hasFlag(inv, "c") || out.hasSuffix(".o") { args.append("-c") }
    args += inv.positionals
    args += ["-o", out]
    print("SEAL\tcc\t\(cc) \(args.joined(separator: " "))")
    let res = runCommand(cc, args, echoOnError: true)
    if res.exitCode != 0 { fputs(res.output, stderr); fail("cc: exit \(res.exitCode)") }
    print("SEAL\tcc\tok\t\(out)")
}

func cmdLink(_ inv: Invocation) {
    guard !inv.positionals.isEmpty else { fail("link: need object files") }
    let out = flag(inv, "o") ?? "a.elf"
    let ld = flag(inv, "ld") ?? which("clang")
    var args = targetFlags(inv)
    if !hasFlag(inv, "hosted") { args += ["-nostdlib"] }
    if let script = flag(inv, "T", "script") { args += ["-T", script] }
    if let entry = flag(inv, "entry") { args += ["-e", entry] }
    if hasFlag(inv, "gc-sections") { args += ["-Wl,--gc-sections"] }
    if hasFlag(inv, "print-gc-sections") { args += ["-Wl,--print-gc-sections"] }
    if let fuse = flag(inv, "fuse-ld") { args += ["-fuse-ld=\(fuse)"] }
    else if !hasFlag(inv, "hosted") { args += ["-fuse-ld=lld"] }
    args += extraFlags(inv)
    args += inv.positionals
    args += ["-o", out]
    print("SEAL\tlink\t\(ld) \(args.joined(separator: " "))")
    let res = runCommand(ld, args)
    if res.exitCode != 0 {
        // Compact the lld "undefined symbol / referenced by" report.
        var current: String?
        for line in res.output.components(separatedBy: .newlines) {
            if line.contains("undefined symbol:") {
                current = line.components(separatedBy: "undefined symbol:").last?
                    .trimmingCharacters(in: .whitespaces)
                print("UNDEF\t\(out)\t\(current ?? "?")")
            } else if line.contains("referenced by") {
                let ref = line.trimmingCharacters(in: .whitespaces)
                    .replacingOccurrences(of: ">>> referenced by ", with: "")
                print("REF\t\(out)\t\(ref)\t\(current ?? "?")")
            }
        }
        fputs(res.output, stderr)
        fail("link: exit \(res.exitCode)")
    }
    print("SEAL\tlink\tok\t\(out)")
}

// MARK: - Verb: qemu (timeout-bounded run, serial verdict grep)

func runWithTimeout(exe: String, args: [String], seconds: Double, earlyExitMarker: String? = nil) -> CommandResult {
    let outPipe = Pipe()
    let errPipe = Pipe()
    let lock = NSLock()
    var buffer = Data()

    let process = Process()
    process.executableURL = URL(fileURLWithPath: exe)
    process.arguments = args
    process.standardInput = FileHandle.nullDevice
    process.standardOutput = outPipe
    process.standardError = errPipe
    do {
        try process.run()
    } catch {
        return CommandResult(exitCode: -1, output: "\(error)")
    }
    try? outPipe.fileHandleForWriting.close()
    try? errPipe.fileHandleForWriting.close()

    let group = DispatchGroup()
    for fh in [outPipe.fileHandleForReading, errPipe.fileHandleForReading] {
        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            defer { group.leave() }
            while true {
                let chunk = fh.availableData
                if chunk.isEmpty { break }
                lock.lock()
                buffer.append(chunk)
                lock.unlock()
            }
        }
    }

    let deadline = Date().addingTimeInterval(seconds)
    var timedOut = false
    var earlyExit = false
    while process.isRunning {
        if Date() > deadline {
            timedOut = true
            process.terminate()
            // Give it a beat, then force.
            Thread.sleep(forTimeInterval: 0.5)
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
            break
        }
        if let marker = earlyExitMarker {
            lock.lock()
            let current = String(data: buffer, encoding: .utf8)
            lock.unlock()
            if current?.contains(marker) == true {
                // Verdict already on serial (e.g. a guest that halts instead of
                // exiting QEMU): stop waiting, not a timeout.
                earlyExit = true
                process.terminate()
                Thread.sleep(forTimeInterval: 0.5)
                if process.isRunning { kill(process.processIdentifier, SIGKILL) }
                break
            }
        }
        Thread.sleep(forTimeInterval: 0.05)
    }
    process.waitUntilExit()
    _ = group.wait(timeout: .now() + 2.0)
    lock.lock()
    let data = buffer
    lock.unlock()
    var output = String(data: data, encoding: .utf8) ?? ""
    if timedOut { output += "\nSEAL TIMEOUT after \(seconds)s (expected for halt-loop firmware)\n" }
    if earlyExit { output += "\nSEAL EARLY EXIT on verdict (guest halts instead of exiting QEMU)\n" }
    return CommandResult(exitCode: timedOut ? 124 : process.terminationStatus, output: output)
}

func cmdQemu(_ inv: Invocation) {
    guard let kernel = flag(inv, "kernel", "k") else { fail("qemu: need --kernel=<elf>") }
    let machine = flag(inv, "machine", "m") ?? "raspi3b"
    let expect = flag(inv, "expect", "e") ?? "FIRMWARE RESULT: PASS"
    let timeout = Double(flag(inv, "timeout", "t") ?? "10") ?? 10
    var qemu: String
    if let q = flag(inv, "qemu") {
        qemu = which(q)
    } else if machine.hasPrefix("mps") || machine.hasPrefix("microbit")
        || machine.hasPrefix("lm3s") || machine.hasPrefix("musca")
        || machine == "raspi0" || machine == "raspi1ap"
    {
        // 32-bit Arm machines.
        qemu = which("qemu-system-arm")
    } else if machine.hasPrefix("raspi") {
        // Pi 2/3/4 are AArch64 (Cortex-A7/A53/A72).
        qemu = which("qemu-system-aarch64")
    } else if machine.hasPrefix("virt") || machine.hasPrefix("sifive") || machine.hasPrefix("esp32") {
        let rv32 = which("qemu-system-riscv32")
        if rv32 != "qemu-system-riscv32", toolExists(rv32) {
            qemu = rv32
        } else {
            qemu = which("qemu-system-riscv64")
        }
    } else {
        qemu = which("qemu-system-aarch64")
    }
    var args = ["-M", machine, "-kernel", kernel, "-nographic"]
    if let serial = flag(inv, "serial") { args += ["-serial", serial] }
    args += extraFlags(inv)
    print("SEAL\tqemu\t\(qemu) \(args.joined(separator: " "))")
    // Guests that halt instead of exiting QEMU (no poweroff device):
    // stop waiting as soon as the verdict is on serial.
    let marker = hasFlag(inv, "quit-on-verdict") ? expect : nil
    let res = runWithTimeout(exe: qemu, args: args, seconds: timeout, earlyExitMarker: marker)
    for line in res.output.components(separatedBy: .newlines) {
        print("UART\t\(line)")
    }
    if res.output.contains(expect) {
        print("SEAL\tqemu\tPASS\tfound \(expect)")
    } else {
        fail("qemu: verdict \(expect) not found (exit \(res.exitCode))")
    }
}

// MARK: - Main

func usage() {
    print(
        """
        Seal — Swift Embedded Analysis Layer
        Usage: Seal <verb> [options] [files...]
          symbols <obj...>              list defined/undefined symbols (SYM rows)
          undef <obj...>                undefined symbols per object (UNDEF rows)
          who-calls <obj> <sym>         relocation scan: who references sym (REF rows)
          sections <elf...>             section headers + sizes (SEC rows)
          dis <elf> [--symbol=S]        disassemble (ASM rows; otool on Mach-O)
          bt <bin> [args...]            lldb batch run + backtrace (BT rows)
          cc [--target=T ...] -o o f... freestanding compile wrapper
          link [--target=T ...] -T s -o e objs... [--gc-sections]
                                        bare-metal link wrapper; compacts lld undef errors
          qemu --kernel=elf [--machine=M] [--expect=S] [--timeout=N]
                                        timeout-bounded run; greps serial for verdict
        Global: --target=TRIPLE (binutil prefix + cc/link), --extra="flags..."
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
case "symbols": cmdSymbols(inv)
case "undef": cmdUndef(inv)
case "who-calls": cmdWhoCalls(inv)
case "sections": cmdSections(inv)
case "dis": cmdDis(inv)
case "bt": cmdBt(inv)
case "cc": cmdCc(inv)
case "link": cmdLink(inv)
case "qemu": cmdQemu(inv)
default: usage(); exit(1)
}
