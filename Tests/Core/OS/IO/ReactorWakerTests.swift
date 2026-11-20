import Core
import Testing

/// Regression tests for the reactor's single-waiter contract: the second
/// concurrent waiter on one fd+direction must fail loudly with `.busy`,
/// never silently displace the first into an unresumable hang.
@Suite("Reactor single-waiter contract")
struct ReactorWakerTests {
    @Test("Second concurrent read waiter is rejected with .busy", .timeLimit(.minutes(1)))
    func secondReadWaiterBusy() async throws {
        let pipe = try IO.Pipe.make(nonBlocking: true)
        let readFd = pipe.readEnd.rawFd
        let writeFd = pipe.writeEnd.rawFd
        let backend = FS.File.backend
        let driver = try IO.Reactor.Driver.host()

        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask {
                try await driver.waitForRead(fd: readFd)
            }
            // Let the first waiter register (registration itself is fast;
            // the margin is for full-suite scheduling contention).
            try? await Task.sleep(for: .milliseconds(500))

            do {
                try await driver.waitForRead(fd: readFd)
                Issue.record("second read waiter must throw .busy, not displace the first")
            } catch let err as IO.Error {
                #expect(err == .busy)
            }

            // Release the first waiter with real I/O: proves its slot was
            // never disturbed by the rejected second waiter.
            var byte: UInt8 = 0xAB
            let written = withUnsafeBytes(of: &byte) { ptr in
                backend.write(writeFd, ptr.baseAddress, 1)
            }
            #expect(written == 1)
            try? await group.next()
            group.cancelAll()
        }
    }

    @Test("Second concurrent write waiter is rejected with .busy", .timeLimit(.minutes(1)))
    func secondWriteWaiterBusy() async throws {
        let pipe = try IO.Pipe.make(nonBlocking: true)
        let readFd = pipe.readEnd.rawFd
        let writeFd = pipe.writeEnd.rawFd
        let backend = FS.File.backend
        let driver = try IO.Reactor.Driver.host()

        // Fill the pipe so the first write-waiter parks on a full buffer.
        var filler = [UInt8](repeating: 0xCD, count: 4_096)
        var filled = false
        while !filled {
            let n = filler.withUnsafeMutableBufferPointer { ptr in
                backend.write(writeFd, ptr.baseAddress, ptr.count)
            }
            if n < 0 {
                #expect(IO.Error.fromErrno(backend.getErrno()) == .wouldBlock)
                filled = true
            }
        }

        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask {
                try await driver.waitForWrite(fd: writeFd)
            }
            try? await Task.sleep(for: .milliseconds(500))

            do {
                try await driver.waitForWrite(fd: writeFd)
                Issue.record("second write waiter must throw .busy, not displace the first")
            } catch let err as IO.Error {
                #expect(err == .busy)
            }

            // Drain to free buffer space; the first waiter must complete.
            var drain = [UInt8](repeating: 0, count: 65_536)
            _ = drain.withUnsafeMutableBufferPointer { ptr in
                backend.read(readFd, ptr.baseAddress, ptr.count)
            }
            try? await group.next()
            group.cancelAll()
        }
    }
}
