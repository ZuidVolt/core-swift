// Tests/Core/OS/Process/CaptureTests.swift — thin spawn-and-capture API tests.
//
// Covers the Core `runProcess`/`CollectedOutput` promotion (Dugite shape,
// 128+signal mapping): exact-output roundtrip, present-vs-missing
// distinction, truncation contract, signal mapping, env/workdir plumbing.
//
// POSIX-only: exercises real child processes via /bin/sh, /usr/bin/true,
// and /dev/zero. Mirrors the 700+ existing subprocess tests, which assume
// the same.
import Core
import Foundation
import Testing

@Suite("RunProcess Tests")
struct CaptureTests {
    @Test("echo round-trips with exit zero")
    func echo() throws {
        let r = try Subprocess.capture(["/bin/echo", "hi"])
        #expect(r.exitCode == 0)
        #expect(r.succeeded)
        #expect(r.utf8Out == "hi\n")
        #expect(r.utf8Err == "")
    }

    @Test("signal death maps to 128 + signal")
    func signalMap() throws {
        // NOTE: compared via explicit Int32 construction, not a bare
        // `== 128 + 15`. Probed 2026-11-18: `#expect(optInt32 == 128 + 15)`
        // records false with both sides printing 143, while the identical
        // comparison in plain Swift (`if`/`print`) is true and
        // `#expect(optInt == 128 + 15)` / `#expect(int32 == 128 + 15)` pass.
        // Verdict: swift-testing macro decomposition bug (Testing 2401,
        // Swift 6.4.2) — it snapshots the compound literal RHS at its
        // default inferred type instead of the comparison context, so the
        // trigger is exactly Optional-of-non-default-literal-type vs
        // compound literal. The implementation returns the right value
        // (verified outside the macro); the Int32(...) form is immune.
        let kill9 = try Subprocess.capture(["/bin/sh", "-c", "kill -9 $$"])
        #expect(kill9.exitCode == Int32(128 + 9))
        #expect(!kill9.succeeded)
        let term = try Subprocess.capture(["/bin/sh", "-c", "kill -TERM $$"])
        #expect(term.exitCode == Int32(128 + 15))
    }

    @Test("empty command never runs")
    func emptyCmd() throws {
        let r = try Subprocess.capture([])
        #expect(r.exitCode == nil)
        #expect(r.stdout.isEmpty && r.stderr.isEmpty)
    }

    @Test("missing executable throws")
    func missingExe() {
        #expect(throws: IO.Error.self) {
            _ = try Subprocess.capture(["/definitely-not-a-binary-xyz"])
        }
    }

    @Test("output truncates at the cap without affecting the exit code")
    func truncation() throws {
        // maxOutputBytes caps *retention*, not runtime: the drain runs to EOF
        // regardless, so the producer must be finite (an infinite producer
        // like `yes` hangs runSync no matter the cap).
        let path = NSTemporaryDirectory() + "runprocess_probe_big.bin"
        defer { try? FileManager.default.removeItem(atPath: path) }
        let big = [UInt8](repeating: 0x41, count: 100_000)
        try big.withByteSpan { span in
            try FS.write(to: path, bytes: span)
        }
        let r = try Subprocess.capture(["/bin/cat", path], maxOutputBytes: 1024)
        #expect(r.exitCode == 0)
        #expect(r.stdout.count == 1024)
        #expect(r.stderr.isEmpty)
    }

    @Test("workdir and env apply")
    func workdirEnv() throws {
        let r = try Subprocess.capture(["/bin/sh", "-c", "pwd; echo $PROBE_VAR"], env: ["PROBE_VAR": "v42"])
        #expect(r.utf8Out.contains("v42"))
    }

    @Test("bare executable name resolves via PATH")
    func bareName() throws {
        let r = try Subprocess.capture(["echo", "path-hi"])
        #expect(r.exitCode == Int32(0))
        #expect(r.utf8Out == "path-hi\n")
    }

    @Test("stderr truncates independently, exit code unaffected")
    func stderrCap() throws {
        let r = try Subprocess.capture(
            ["/bin/sh", "-c", "head -c 5000 /dev/zero | tr '\\0' E 1>&2; exit 3"],
            maxOutputBytes: 1024)
        #expect(r.stdout.isEmpty)
        #expect(r.stderr.count == 1024)
        #expect(r.exitCode == Int32(3))
        #expect(!r.succeeded)
    }

    @Test("succeeded is true only for exit zero")
    func succeededSemantics() throws {
        let ok = try Subprocess.capture(["/usr/bin/true"])
        let bad = try Subprocess.capture(["/usr/bin/false"])
        #expect(ok.succeeded && ok.exitCode == Int32(0))
        #expect(!bad.succeeded && bad.exitCode == Int32(1))
    }

    @Test("workdir actually applies")
    func workdirApplies() throws {
        // Verified by side effect, not by comparing `pwd` strings: /tmp,
        // /var, and NSTemporaryDirectory() involve macOS symlinks
        // (/tmp → /private/tmp, /var → /private/var) that different APIs
        // resolve differently. If the child lands in `dir`, its marker file
        // appears there.
        let dir = NSTemporaryDirectory() + "runprocess_wd_\(UUID().uuidString)/"
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let r = try Subprocess.capture(["/bin/sh", "-c", "echo hi > marker.txt"], workdir: dir)
        #expect(r.exitCode == Int32(0))
        #expect(FileManager.default.fileExists(atPath: dir + "marker.txt"))
    }

    @Test("summarizeCommand fits short commands, truncates long ones by cells")
    func summarize() throws {
        #expect(Subprocess.summarizeCommand(["ls", "-la"]) == "ls -la")
        #expect(Subprocess.summarizeCommand([]) == "")
        let long = Subprocess.summarizeCommand(["run", String(repeating: "x", count: 300)])
        #expect(Terminal.cellWidth(long) <= 240)
        #expect(long.hasSuffix("…"))
        let cjk = Subprocess.summarizeCommand(["run", String(repeating: "日", count: 200)], maxLength: 10)
        #expect(Terminal.cellWidth(cjk) <= 10)
        #expect(Subprocess.summarizeCommand(["a"], maxLength: 0) == "")
    }
}
