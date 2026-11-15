import Core
import Testing

/// pidfd wiring: Linux signals through pidfd_send_signal, Darwin has no
/// pidfds and keeps the pid-based path.
///
/// History: an earlier revision invoked syscall 422 (preadv2, not the
/// pidfd_send_signal 424), so on Linux every non-group send silently
/// delivered nothing while reporting success. These tests pin the wiring:
/// populated pidfd on Linux, -1 on Darwin, prompt kill delivery, and
/// post-reap send failing instead of risking a recycled pid.
@Suite("pidfd wiring")
struct PidfdTests {
    @Test("Spawn populates pidfd on Linux, -1 on Darwin")
    func spawnPidfd() throws {
        var child = try Subprocess.spawn(
            Configuration(executable: .at("/bin/sleep"), arguments: ["5"])
        )
        #expect(child.pid > 0)
        #if os(Linux)
        #expect(child.pidfd >= 0, "spawn must populate pidfd on Linux")
        #else
        #expect(child.pidfd == -1, "no pidfds on Darwin")
        #endif
        try child.send(signal: .kill)
        #expect(try child.wait() == .signaled(9))
    }

    @Test("Kill lands promptly on a held child")
    func killPrompt() throws {
        // Bounded by construction: the child exits on its own after 5s, so
        // even a fully broken signal path fails (via the peek assertion) in
        // ~2s instead of hanging the runner.
        var child = try Subprocess.spawn(
            Configuration(executable: .at("/bin/sleep"), arguments: ["5"])
        )
        try child.send(signal: .kill)
        let deadline = Instant.now() + .seconds(2)
        while !child.backend.processPeekExited(child.pid), Instant.now() < deadline {
            Clock.sleep(.milliseconds(10))
        }
        #expect(child.backend.processPeekExited(child.pid), "kill must land promptly")
        _ = try? child.wait()
    }

    @Test("Send after reap throws instead of risking a recycled pid")
    func sendAfterReapThrows() throws {
        var child = try Subprocess.spawn(
            Configuration(executable: .at("/bin/sleep"), arguments: ["0"])
        )
        #expect(try child.wait() == .exited(0))
        do {
            try child.send(signal: .terminate)
            Issue.record("send after reap must throw")
        } catch {
            // ESRCH surfaces unmapped on both platforms; the point is it
            // throws (pidfd on Linux, dead pid on Darwin) rather than
            // signaling whatever the pid number was recycled for.
            #expect(error == .other(3), "expected ESRCH, got \(error)")
        }
    }
}
