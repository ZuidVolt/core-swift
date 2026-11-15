import Core
import Testing

/// Executable half of `PORTING-subprocess.md`: exercises the backend hook
/// subset the subprocess stack depends on. A new backend passes the port by
/// passing this file (plus the drain/teardown/errno suites it points at).
/// VirtualIO × {darwin, linux}, hermetic, no wall-clock dependence.
@Suite("Subprocess backend contract")
struct SubprocessBackendContractTests {
    @Test("Pipe write/read/close roundtrips bytes")
    func pipeRoundtrip() throws {
        for platform in [VirtualIO.SimulatedPlatform.darwin, .linux] {
            let vio = VirtualIO(platform: platform)
            let backend = vio.makeBackend()
            let pipe = try IO.Pipe.make(nonBlocking: true, backend: backend)
            let msg: [UInt8] = Array("contract".utf8)
            let n = msg.withUnsafeBytes { backend.write(pipe.writeEnd.rawFd, $0.baseAddress, $0.count) }
            #expect(n == msg.count, "short write on \(platform)")
            var buf = [UInt8](repeating: 0, count: 64)
            let r = buf.withUnsafeMutableBytes { backend.read(pipe.readEnd.rawFd, $0.baseAddress, $0.count) }
            #expect(r == msg.count, "short read on \(platform)")
            #expect(Array(buf[0..<r]) == msg, "roundtrip mismatch on \(platform)")
            _ = backend.close(pipe.readEnd.rawFd)
            _ = backend.close(pipe.writeEnd.rawFd)
        }
    }

    @Test("Errno identity is backend-scoped")
    func errnoIdentity() throws {
        // Reading a closed fd must surface EBADF through the backend's own
        // platform table (never the host default): .invalidDescriptor.
        for platform in [VirtualIO.SimulatedPlatform.darwin, .linux] {
            let vio = VirtualIO(platform: platform)
            let backend = vio.makeBackend()
            let pipe = try IO.Pipe.make(nonBlocking: true, backend: backend)
            _ = backend.close(pipe.readEnd.rawFd)
            _ = backend.close(pipe.writeEnd.rawFd)
            var one = [UInt8](repeating: 0, count: 1)
            let bad = one.withUnsafeMutableBytes { backend.read(pipe.readEnd.rawFd, $0.baseAddress, 1) }
            #expect(bad < 0, "read on closed fd must fail on \(platform)")
            #expect(backend.lastError() == .invalidDescriptor, "EBADF identity on \(platform)")
        }
    }

    @Test("Spawned child is peekable, killable, and reaps with signal status")
    func processLifecycle() throws {
        // Held child trapping TERM: peek reports alive, TERM is ignored,
        // KILL exits, wait reaps .signaled(9) exactly once.
        for platform in [VirtualIO.SimulatedPlatform.darwin, .linux] {
            let vio = VirtualIO(platform: platform)
            vio.holdProcessesRunning = true
            vio.trappedSignals = [15]
            vio.registerProcessHandler(path: "/bin/sleeper") { _, _, _, _, _, _ in 0 }
            var child = try Subprocess.spawn(
                Configuration(executable: .at("/bin/sleeper")),
                backend: vio.makeBackend()
            )
            let pid = child.pid
            #expect(!vio.makeBackend().processPeekExited(pid), "held child must peek alive on \(platform)")
            _ = try? child.send(signal: .terminate)
            #expect(!vio.makeBackend().processPeekExited(pid), "trapped TERM must not exit on \(platform)")
            let status = try child.terminate(using: [])
            #expect(status == .signaled(9), "bare kill must signal on \(platform), got \(status)")
            #expect(vio.processes[pid] == nil, "reaped child must be gone on \(platform)")
        }
    }
}
