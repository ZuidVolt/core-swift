import Core
import Testing

/// Regression tests for backend-scoped errno decoding in the subprocess
/// paths: `IO.Error.fromErrno` defaults to the host platform, so every
/// `fromErrno(backend.getErrno())` site had to become `backend.lastError()`
/// (or an explicit `platform:`). A Linux EAGAIN (11) decoded as Darwin
/// `.other(11)` instead of `.wouldBlock` — silently truncating async
/// captures and misidentifying sync drain failures.
@Suite("Subprocess errno decodes in the backend platform")
struct SubprocessErrnoPlatformTests {
    @Test("Linux EAGAIN surfaces as .wouldBlock, not .other(11)", .timeLimit(.minutes(1)))
    func linuxEagainIsWouldBlock() throws {
        let vio = VirtualIO(platform: .linux)
        let backend = vio.makeBackend()
        // Linux EAGAIN; Darwin decodes raw 11 as .other.
        vio.faultNextReadErrno = 11
        do {
            _ = try Subprocess.runSync(
                executable: .at("/bin/echo"),
                arguments: ["hi"],
                backend: backend
            )
            Issue.record("drain must surface the injected EAGAIN")
        } catch let err {
            #expect(err == IO.Error.wouldBlock)
        }
    }

    @Test("Darwin EAGAIN surfaces as .wouldBlock", .timeLimit(.minutes(1)))
    func darwinEagainIsWouldBlock() throws {
        let vio = VirtualIO(platform: .darwin)
        let backend = vio.makeBackend()
        vio.faultNextReadErrno = 35
        do {
            _ = try Subprocess.runSync(
                executable: .at("/bin/echo"),
                arguments: ["hi"],
                backend: backend
            )
            Issue.record("drain must surface the injected EAGAIN")
        } catch let err {
            #expect(err == IO.Error.wouldBlock)
        }
    }
}
