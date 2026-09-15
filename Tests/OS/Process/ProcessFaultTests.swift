// Tests/OS/Process/ProcessFaultTests.swift
//
// Fault-injection and state-machine tests for subprocess execution.
// Uses MockBackend over VirtualIO to force hook failures (spawn/wait/kill
// errno), plus direct VirtualIO table manipulation for external-reap and
// tiny-allocator ENOMEM paths. No host syscalls.

import Core
import Foundation
import Testing

@Suite("Process Fault Injection & State Machine Tests")
struct ProcessFaultTests {

    // MARK: - wait() EINTR discipline

    @Test("ChildProcess.wait retries transparently after EINTR")
    func testWaitRetriesEINTR() throws {
        let vIO = VirtualIO()
        let mock = MockBackend(base: vIO.makeBackend())
        var waits = 0
        mock.onProcessWaitPid = { pid, pidfd, status, options in
            waits += 1
            if waits == 1 {
                mock.lastErrno = 4  // EINTR
                return -1
            }
            return vIO.processWaitPid(pid: pid, pidfd: pidfd, status: status, options: options)
        }
        let backend = mock.makeBackend()
        try FS.File.withBackend(backend) {
            var child = try Subprocess.spawn(
                Configuration(executable: .at("/bin/echo"), arguments: ["hi"]),
                stdout: .pipe,
                backend: backend
            )
            let status = try child.wait()
            #expect(status == .exited(0))
            #expect(waits == 2)
        }
    }

    // MARK: - Spawn errno mapping + fd-leak check

    @Test("Spawn hook failures map errno and leak no descriptors")
    func testSpawnErrnoMapping() throws {
        let cases: [(errno: Int32, expected: IO.Error)] = [
            (2, .notFound),
            (13, .permissionDenied),
            (1, .permissionDenied),
            (22, .invalidArgument),
            (12, .other(12)),
        ]
        for (errno, expected) in cases {
            let vIO = VirtualIO()
            let mock = MockBackend(base: vIO.makeBackend())
            mock.onProcessSpawn = { _, _, _, _, _, _ in
                mock.lastErrno = errno
                return errno
            }
            let backend = mock.makeBackend()
            try FS.File.withBackend(backend) {
                do {
                    _ = try Subprocess.spawn(
                        Configuration(executable: .at("/bin/echo"), arguments: ["x"]),
                        stdout: .pipe,
                        stderr: .pipe,
                        backend: backend
                    )
                    Issue.record("Expected throw for errno \(errno)")
                } catch let error as IO.Error {
                    #expect(error == expected)
                }
                #expect(
                    vIO.descriptors.isEmpty,
                    "Leaked descriptors after failed spawn (errno \(errno)): \(vIO.descriptors.keys.sorted())"
                )
            }
        }
    }

    // MARK: - Allocator exhaustion

    @Test("Spawn with an exhausted allocator throws and leaks nothing")
    func testSpawnAllocatorExhaustion() throws {
        let vIO = VirtualIO()
        let backend = vIO.makeBackend()
        let failing = Allocator(proc: { _, _, _, _, _, _ in nil }, context: nil)
        try FS.File.withBackend(backend) {
            do {
                _ = try Subprocess.spawn(
                    Configuration(executable: .at("/bin/echo"), arguments: ["x"]),
                    stdout: .pipe,
                    stderr: .pipe,
                    allocator: failing,
                    backend: backend
                )
                Issue.record("Expected ENOMEM throw from exhausted allocator")
            } catch let error as IO.Error {
                #expect(error == .other(12))
            }
            #expect(vIO.descriptors.isEmpty, "Leaked descriptors after ENOMEM spawn")
        }
    }

    // MARK: - ChildProcess state machine

    @Test("Double wait returns exited(0) without touching the backend")
    func testDoubleWait() throws {
        let vIO = VirtualIO()
        let backend = vIO.makeBackend()
        try FS.File.withBackend(backend) {
            var child = try Subprocess.spawn(
                Configuration(executable: .at("/bin/echo"), arguments: ["x"]),
                backend: backend
            )
            let first = try child.wait()
            #expect(first == .exited(0))
            let reaped = child.hasBeenReaped
            #expect(reaped)
            let second = try child.wait()
            #expect(second == .exited(0))
        }
    }

    @Test("Wait after external reap surfaces ECHILD")
    func testWaitAfterExternalReap() throws {
        let vIO = VirtualIO()
        let backend = vIO.makeBackend()
        try FS.File.withBackend(backend) {
            var child = try Subprocess.spawn(
                Configuration(executable: .at("/bin/echo"), arguments: ["x"]),
                backend: backend
            )
            vIO.processes.removeAll()  // Simulate reap by another waiter.
            do {
                _ = try child.wait()
                Issue.record("Expected ECHILD throw after external reap")
            } catch let error as IO.Error {
                #expect(error == .other(10))
            }
        }
    }

    @Test("Send after reap throws ESRCH")
    func testSendAfterReap() throws {
        let vIO = VirtualIO()
        let backend = vIO.makeBackend()
        try FS.File.withBackend(backend) {
            var child = try Subprocess.spawn(
                Configuration(executable: .at("/bin/echo"), arguments: ["x"]),
                backend: backend
            )
            _ = try child.wait()  // Entry removed; pid is gone.
            do {
                try child.send(signal: .kill)
                Issue.record("Expected ESRCH throw for send after reap")
            } catch let error as IO.Error {
                #expect(error == .other(3))
            }
        }
    }

    @Test("Dropping a ChildProcess without wait reaps it with no residue")
    func testDropWithoutWaitReaps() throws {
        let vIO = VirtualIO()
        let backend = vIO.makeBackend()
        try FS.File.withBackend(backend) {
            _ = try Subprocess.spawn(
                Configuration(executable: .at("/bin/echo"), arguments: ["x"]),
                stdout: .pipe,
                backend: backend
            )
            // deinit: terminate + WNOHANG reap + fd close.
        }
        #expect(vIO.processes.isEmpty)
        #expect(vIO.descriptors.isEmpty)
    }

    // MARK: - MockBackend over VirtualIO dispatch

    @Test("MockBackend layered over VirtualIO keeps non-overridden hooks on base state")
    func testMockOverVirtualIODispatch() throws {
        // Regression: makeBackend used to inherit base hook implementations while
        // stamping the shared context with the mock's pointer, so VirtualIO's
        // vPipe cast MockBackend* to VirtualIO* and segfaulted on first pipe().
        let vIO = VirtualIO()
        let mock = MockBackend(base: vIO.makeBackend())
        mock.onProcessWaitPid = { pid, pidfd, status, options in
            vIO.processWaitPid(pid: pid, pidfd: pidfd, status: status, options: options)
        }
        let backend = mock.makeBackend()
        try FS.File.withBackend(backend) {
            let result = try Subprocess.runSync(
                executable: .at("/bin/echo"),
                arguments: ["mock", "layer"],
                backend: backend
            )
            #expect(result.status == .exited(0))
            let out = String(decoding: result.standardOutput, as: UTF8.self)
            #expect(out == "mock layer\n")
        }
        #expect(vIO.descriptors.isEmpty)
    }

    // MARK: - MockBackend wait/kill failure mapping

    @Test("Wait hook ECHILD maps to typed error")
    func testWaitHookFailure() throws {
        let vIO = VirtualIO()
        let mock = MockBackend(base: vIO.makeBackend())
        mock.onProcessWaitPid = { _, _, _, _ in
            mock.lastErrno = 10  // ECHILD
            return -1
        }
        let backend = mock.makeBackend()
        try FS.File.withBackend(backend) {
            var child = try Subprocess.spawn(
                Configuration(executable: .at("/bin/echo"), arguments: ["x"]),
                backend: backend
            )
            do {
                _ = try child.wait()
                Issue.record("Expected ECHILD throw from wait hook")
            } catch let error as IO.Error {
                #expect(error == .other(10))
            }
        }
    }

    @Test("Kill hook EPERM maps to permissionDenied")
    func testKillHookFailure() throws {
        let vIO = VirtualIO()
        let mock = MockBackend(base: vIO.makeBackend())
        mock.onProcessKill = { _, _, _, _ in
            mock.lastErrno = 1  // EPERM
            return -1
        }
        let backend = mock.makeBackend()
        try FS.File.withBackend(backend) {
            var child = try Subprocess.spawn(
                Configuration(executable: .at("/bin/echo"), arguments: ["x"]),
                backend: backend
            )
            do {
                try child.send(signal: .terminate)
                Issue.record("Expected EPERM throw from kill hook")
            } catch let error as IO.Error {
                #expect(error == .permissionDenied)
            }
            // Cleanup still works through the mock kill hook? No — kill always
            // fails, but wait reaps via the base VirtualIO table.
            let status = try child.wait()
            #expect(status == .exited(0))
        }
    }
}
