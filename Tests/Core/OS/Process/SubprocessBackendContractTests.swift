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
    func processLifecycle() throws {        // Held child trapping TERM: peek reports alive, TERM is ignored,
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

    @Test("Bounded pipe reports wouldBlock at capacity and recovers")
    func boundedPipeBackpressure() throws {
        // Accounting half of pipeCapacity: full pipe fails fast with
        // wouldBlock (never truncates, never blocks), draining reopens room,
        // and every byte round-trips exactly.
        for platform in [VirtualIO.SimulatedPlatform.darwin, .linux] {
            let vio = VirtualIO(platform: platform)
            vio.pipeCapacity = 64
            let backend = vio.makeBackend()
            let pipe = try IO.Pipe.make(nonBlocking: true, backend: backend)
            let wfd = pipe.writeEnd.rawFd
            let rfd = pipe.readEnd.rawFd
            let payload = [UInt8](repeating: 65, count: 200)
            var done = 0
            payload.withUnsafeBytes { raw in
                while done < payload.count {
                    let n = backend.write(wfd, raw.baseAddress! + done, payload.count - done)
                    if n <= 0 { break }
                    done += n
                }
            }
            #expect(done == 64, "bounded pipe must stop at capacity on \(platform), wrote \(done)")
            var probe = [UInt8](repeating: 65, count: 1)
            let full = probe.withUnsafeMutableBytes { backend.write(wfd, $0.baseAddress!, 1) }
            #expect(full < 0, "full pipe must fail on \(platform)")
            #expect(backend.lastError() == .wouldBlock, "full pipe must report wouldBlock on \(platform)")
            // Drain 10: exactly 10 bytes of room reopen, no more.
            var head = [UInt8](repeating: 0, count: 10)
            let r = head.withUnsafeMutableBytes { backend.read(rfd, $0.baseAddress!, $0.count) }
            #expect(r == 10)
            #expect(head.allSatisfy { $0 == 65 })
            var topped = 0
            while topped < 64 {
                let n = probe.withUnsafeMutableBytes { backend.write(wfd, $0.baseAddress!, 1) }
                if n <= 0 { break }
                topped += n
            }
            #expect(topped == 10, "drained room must accept exactly 10 bytes on \(platform), took \(topped)")
            let again = probe.withUnsafeMutableBytes { backend.write(wfd, $0.baseAddress!, 1) }
            #expect(again < 0, "pipe must be full again on \(platform)")
            #expect(backend.lastError() == .wouldBlock)
            // Drain everything: the 64 bytes round-trip exactly.
            var rest: [UInt8] = []
            var chunk = [UInt8](repeating: 0, count: 32)
            while rest.count < 64 {
                let n = chunk.withUnsafeMutableBytes { backend.read(rfd, $0.baseAddress!, $0.count) }
                #expect(n > 0, "bytes must be available on \(platform)")
                rest.append(contentsOf: chunk[0..<n])
            }
            #expect(rest.count == 64 && rest.allSatisfy { $0 == 65 })
            _ = backend.close(rfd)
            _ = backend.close(wfd)
        }
    }

    @Test("Bounded pipes carry a full flood through runSync byte-exact")
    func boundedFloodRunSync() throws {
        // Hermetic flood: 300KB staged through 64B pipes via the drip
        // reservoir, drained by runSync's interleave loop. The pre-fix
        // sequential drain would wedge on the first full pipe; byte-exact
        // arrival on both streams proves every byte crossed. Fast: refills
        // are synchronous in the read path, no sleeps involved.
        for platform in [VirtualIO.SimulatedPlatform.darwin, .linux] {
            let vio = VirtualIO(platform: platform)
            vio.pipeCapacity = 64
            let bigOut = [UInt8](repeating: 65, count: 200_000)
            let bigErr = [UInt8](repeating: 66, count: 100_000)
            vio.registerProcessHandler(path: "/bin/flood") { io, _, _, _, stdoutFd, stderrFd in
                io.stageDrip(bigOut, to: stdoutFd)
                io.stageDrip(bigErr, to: stderrFd)
                return 0
            }
            let result = try Subprocess.runSync(
                Configuration(executable: .at("/bin/flood")),
                maxOutputBytes: 300_000,
                backend: vio.makeBackend()
            )
            #expect(result.terminationStatus == .exited(0), "flood child must exit cleanly on \\(platform)")
            #expect(result.standardOutput == bigOut, "stdout must arrive exact on \\(platform)")
            #expect(result.standardError == bigErr, "stderr must arrive exact on \\(platform)")
            #expect(vio.processes.isEmpty, "flood child must be reaped on \\(platform)")
        }
    }

    @Test("Sequential reader wedges on bounded pipes; interleave drains")
    func boundedPipeWedge() async throws {
        // Hermetic F24: writer must deliver A (256B through a 64B pipe) before
        // touching B. A sequential reader starting at B waits on an empty
        // pipe while the writer is parked on full A — the wedge, proven by a
        // bounded readBefore timeout (never a hang). Draining A unparks the
        // writer and everything completes byte-exact.
        for platform in [VirtualIO.SimulatedPlatform.darwin, .linux] {
            let vio = VirtualIO(platform: platform)
            vio.pipeCapacity = 64
            let backend = vio.makeBackend()
            let pipeA = try IO.Pipe.make(nonBlocking: true, backend: backend)
            let pipeB = try IO.Pipe.make(nonBlocking: true, backend: backend)
            let payloadA = [UInt8](repeating: 65, count: 256)
            let payloadB = [UInt8](repeating: 66, count: 128)
            let writer = Task {
                await writeAllVirtual(backend: backend, fd: pipeA.writeEnd.rawFd, bytes: payloadA)
                await writeAllVirtual(backend: backend, fd: pipeB.writeEnd.rawFd, bytes: payloadB)
                _ = backend.close(pipeA.writeEnd.rawFd)
                _ = backend.close(pipeB.writeEnd.rawFd)
            }
            // Head start: writer fills A and parks on wouldBlock. Even under
            // scheduling delay the wedge proof holds — B is empty until A
            // completes, strictly ordered.
            try? await Task.sleep(for: .milliseconds(200))
            // Phase 1: a B-first sequential reader observes nothing before the
            // deadline — the writer is parked on full A and never reaches B.
            // Bounded at 1s by construction; a hang here would fail, never wedge.
            let t0 = Instant.now()
            var sawData = false
            while Instant.now() < t0 + Duration.seconds(1) {
                var probe = [UInt8](repeating: 0, count: 64)
                let n = probe.withUnsafeMutableBytes {
                    backend.read(pipeB.readEnd.rawFd, $0.baseAddress!, $0.count)
                }
                if n > 0 { sawData = true; break }
                try? await Task.sleep(for: .milliseconds(10))
            }
            #expect(!sawData, "B-first read must wedge on \(platform)")
            // Phase 2: drain A (unparks writer), then B to EOF. All exact.
            let gotA = await drainExactlyVirtual(backend: backend, fd: pipeA.readEnd.rawFd, count: 256)
            #expect(gotA == payloadA, "A must drain exact on \(platform)")
            let gotB = await drainExactlyVirtual(backend: backend, fd: pipeB.readEnd.rawFd, count: 128)
            #expect(gotB == payloadB, "B must arrive after A on \(platform)")
            await writer.value
            _ = backend.close(pipeA.readEnd.rawFd)
            _ = backend.close(pipeB.readEnd.rawFd)
        }
    }
}

// MARK: - Bounded-pipe test helpers

/// Writes all bytes, sleeping through wouldBlock like a real nonblocking
/// writer. Iteration-capped so a broken pipe model fails fast, never hangs.
private func writeAllVirtual(backend: IO.Backend, fd: Int32, bytes: [UInt8]) async {
    var done = 0
    var rounds = 0
    while done < bytes.count, rounds < 10_000 {
        rounds += 1
        let n = bytes.withUnsafeBytes { backend.write(fd, $0.baseAddress! + done, bytes.count - done) }
        if n > 0 { done += n; continue }
        try? await Task.sleep(for: .milliseconds(10))
    }
    if done < bytes.count {
        Issue.record("writer stalled after \(rounds) rounds (\(done)/\(bytes.count) bytes)")
    }
}

/// Reads exactly `count` bytes from an open pipe, sleeping through wouldBlock.
/// Bounded like the writer: fails fast instead of hanging the runner.
private func drainExactlyVirtual(backend: IO.Backend, fd: Int32, count: Int) async -> [UInt8] {
    var out: [UInt8] = []
    var chunk = [UInt8](repeating: 0, count: 64)
    var rounds = 0
    while out.count < count, rounds < 10_000 {
        rounds += 1
        let n = chunk.withUnsafeMutableBytes { backend.read(fd, $0.baseAddress!, $0.count) }
        if n > 0 { out.append(contentsOf: chunk[0..<n]); continue }
        if n == 0 { break }  // EOF
        try? await Task.sleep(for: .milliseconds(10))
    }
    if out.count < count {
        Issue.record("drain stalled after \(rounds) rounds (\(out.count)/\(count) bytes)")
    }
    return out
}
