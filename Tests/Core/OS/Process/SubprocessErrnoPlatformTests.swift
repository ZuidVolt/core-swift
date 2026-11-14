import Core
import Testing

/// Regression tests for backend-scoped errno decoding in the subprocess
/// paths: `IO.Error.fromErrno` defaults to the host platform, so every
/// `fromErrno(backend.getErrno())` site had to become `backend.lastError()`
/// (or an explicit `platform:`).
@Suite("Subprocess errno decodes in the backend platform")
struct SubprocessErrnoPlatformTests {
    @Test("Linux EDEADLK does not misreport as .wouldBlock", .timeLimit(.minutes(1)))
    func linuxEdeadlkIsNotWouldBlock() throws {
        // 35 is EAGAIN on Darwin but EDEADLK on Linux: the decode must follow
        // the backend platform, not the host. Pre-fix this surfaced as
        // .wouldBlock (host decode of a Linux errno).
        let vio = VirtualIO(platform: .linux)
        let backend = vio.makeBackend()
        vio.faultNextReadErrno = 35
        do {
            _ = try Subprocess.runSync(
                executable: .at("/bin/echo"),
                arguments: ["hi"],
                backend: backend
            )
            Issue.record("drain must surface the injected fault")
        } catch let err {
            #expect(err == IO.Error.other(35))
            #expect(err != IO.Error.wouldBlock)
        }
    }

    @Test("Darwin EAGAIN retries transparently instead of throwing", .timeLimit(.minutes(1)))
    func darwinEagainRetriesTransparently() throws {
        // A transient EAGAIN is silence, not an error: the drain waits and
        // re-reads. Pre-fix this threw .wouldBlock (only EINTR was retried).
        let vio = VirtualIO(platform: .darwin)
        let backend = vio.makeBackend()
        vio.faultNextReadErrno = 35
        let result = try Subprocess.runSync(
            executable: .at("/bin/echo"),
            arguments: ["hi"],
            backend: backend
        )
        #expect(result.status == .exited(0))
        #expect(String(decoding: result.standardOutput, as: UTF8.self) == "hi\n")
    }
}
