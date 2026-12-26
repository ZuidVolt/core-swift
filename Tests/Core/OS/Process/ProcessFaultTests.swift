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
    final class LockedProbe: @unchecked Sendable {
        private var value = 0
        private let lock = NSLock()
        func increment() {
            lock.lock()
            defer { lock.unlock() }
            value += 1
        }
        var count: Int {
            lock.lock()
            defer { lock.unlock() }
            return value
        }
    }

    @Test("Hermetic executable resolution uses only its supplied probe")
    func testHermeticResolution() throws {
        let preparation = ProcessPreparation(
            inheritedEnvironment: [Array("PATH=/phase5-only".utf8)],
            executableProbe: { $0 == "/phase5-only/present" }
        )
        #expect(
            try Executable.name("present").resolveExecutablePath(in: .inherit, preparation: preparation)
                == "/phase5-only/present"
        )
        do {
            _ = try Executable.name("absent").resolveExecutablePath(in: .inherit, preparation: preparation)
            Issue.record("Expected executableNotFound")
        } catch {
            #expect(error.code == .executableNotFound)
        }
    }

    @Test("Explicit preparation composes inherited bytes with overrides and preserves duplicates")
    func testPreparationInheritedBytesAndDuplicates() throws {
        let vIO = VirtualIO()
        let mock = MockBackend(base: vIO.makeBackend())
        var capturedEntries: [String] = []
        mock.onProcessSpawn = { outPid, outPidFd, path, argv, envp, actions in
            if let envp {
                var cur = envp
                while let ptr = cur.pointee {
                    capturedEntries.append(String(cString: ptr))
                    cur += 1
                }
            }
            return vIO.processSpawn(
                path: path, argv: argv, envp: envp, actions: actions,
                outPid: outPid, outPidFd: outPidFd)
        }
        let backend = mock.makeBackend()
        try FS.File.withBackend(backend) {
            let preparation = vIO.processPreparation(
                inheritedEnvironment: [
                    Array("A=1".utf8),
                    Array("PATH=/phase5-first".utf8),
                    Array("D=1".utf8),
                    Array("A=2".utf8),
                    Array("PATH=/phase5-second".utf8),
                    Array("AB=keep".utf8),
                    Array("D=2".utf8),
                ]
            )
            let configuration = Configuration(
                executable: .at("/bin/echo"),
                arguments: ["x"],
                environment: .inherit([Environment.Key("A"): "9", .path: nil, "NEW": "once", "ABSENT": nil]),
                preparation: preparation
            )
            var child = try Subprocess.spawn(configuration, backend: backend)
            _ = try child.wait()
        }
        #expect(capturedEntries == ["A=9", "D=1", "A=9", "AB=keep", "D=2", "NEW=once"])
    }

    @Test(
        "Malformed inherited rows are rejected before overrides can erase them",
        arguments: [
            Array("A".utf8), Array("A=bad\0value".utf8), Array("A=bad\0\0".utf8), Array("0A=value".utf8),
        ])
    func testMalformedInheritedRows(entry: [UInt8]) {
        let vIO = VirtualIO()
        let mock = MockBackend(base: vIO.makeBackend())
        var spawnCalls = 0
        mock.onProcessSpawn = { _, _, _, _, _, _ in
            spawnCalls += 1
            return 22
        }
        let backend = mock.makeBackend()
        for value: String? in [nil, "replacement"] {
            let configuration = Configuration(
                executable: .path("/bin/echo"),
                environment: .inherit(["A": value]),
                preparation: vIO.processPreparation(inheritedEnvironment: [entry])
            )
            do {
                _ = try Subprocess.spawn(configuration, backend: backend)
                Issue.record("Expected invalidArgument for malformed inherited row")
            } catch {
                #expect(error == .invalidArgument)
            }
        }
        #expect(spawnCalls == 0)
    }

    @Test("Duplicate inherited PATH rows resolve using the first row and honor removal")
    func testDuplicateInheritedPathResolution() throws {
        let preparation = ProcessPreparation(
            inheritedEnvironment: [Array("PATH=/first\0".utf8), Array("PATH=/second".utf8)],
            fallbackPathValue: "/fallback",
            executableProbe: { _ in true }
        )
        let executable = Executable.name("tool")
        #expect(try executable.resolveExecutablePath(in: .inherit, preparation: preparation) == "/first/tool")
        #expect(
            try executable.resolveExecutablePath(in: .inherit([.path: "/override"]), preparation: preparation)
                == "/override/tool")
        #expect(
            try Executable.name("tool").resolveExecutablePath(in: .inherit([.path: nil]), preparation: preparation)
                == "/fallback/tool")
    }

    @Test("pathValue(fallbackPathValue:) distinguishes explicit nil from ambient lookup")
    func testPathValueFallbackSemantics() {
        #expect(Environment.inherit([.path: nil]).pathValue(fallbackPathValue: "/fb") == "/fb")
        #expect(Environment.inherit([.path: "X"]).pathValue(fallbackPathValue: "/fb") == "X")
        #expect(Environment.inherit([:]).pathValue(fallbackPathValue: nil) == nil)
        #expect(Environment.custom([:]).pathValue(fallbackPathValue: nil) == nil)
        #expect(Environment.custom([.path: "C"]).pathValue(fallbackPathValue: nil) == "C")
        #expect(Environment.custom([Array("PATH=/raw".utf8)]).pathValue(fallbackPathValue: "/fb") == "/raw")
        #expect(Environment.custom([]).pathValue(fallbackPathValue: nil) == nil)
        let rawPath = Environment.custom([Array("PATH=/first\0".utf8), Array("PATH=/second".utf8)])
        #expect(rawPath.pathValue(fallbackPathValue: "/fb") == "/first")
        #expect(rawPath.pathValue() == "/first")
        #expect(Environment.custom([Array("PATH=\0".utf8)]).pathValue() == "")
        #expect(Environment.inherit([.path: nil]).pathValue() == Environment.inherit.pathValue())
    }

    @Test("Explicit preparation with nil PATH fallback never reads ambient environment")
    func testPreparationNoAmbientPathFallback() throws {
        let preparation = ProcessPreparation(
            inheritedEnvironment: [],
            fallbackPathValue: nil,
            executableProbe: { _ in false }
        )
        do {
            _ = try Executable.name("echo").resolveExecutablePath(in: .custom([:]), preparation: preparation)
            Issue.record("Expected executableNotFound without ambient PATH")
        } catch {
            #expect(error.code == .executableNotFound)
        }
    }

    @Test("Explicit fallbackPathValue resolves candidates through the probe only")
    func testPreparationFallbackPathValue() throws {
        let preparation = ProcessPreparation(
            inheritedEnvironment: [],
            fallbackPathValue: "/fallback-only",
            executableProbe: { $0 == "/fallback-only/tool" }
        )
        #expect(
            try Executable.name("tool").resolveExecutablePath(in: .custom([:]), preparation: preparation)
                == "/fallback-only/tool"
        )
    }

    @Test("Explicit .path executable bypasses probe and ambient environment")
    func testPreparationPathStorageSkipsProbe() throws {
        let probeCalls = LockedProbe()
        let preparation = ProcessPreparation(
            inheritedEnvironment: [],
            fallbackPathValue: nil,
            executableProbe: { _ in
                probeCalls.increment()
                return false
            }
        )
        let environment = Environment.custom([:])
        #expect(
            try Executable.path("/direct/tool").resolveExecutablePath(in: environment, preparation: preparation)
                == "/direct/tool"
        )
        #expect(probeCalls.count == 0)
    }

    @Test("Explicit vector paths bypass the executable probe", arguments: [false, true])
    func testVectorPathSkipsProbe(hasPreparation: Bool) throws {
        let vIO = VirtualIO()
        let backend = vIO.makeBackend()
        let probeCalls = LockedProbe()
        let preparation = ProcessPreparation(fallbackPathValue: "/unused") { _ in
            probeCalls.increment()
            return false
        }
        try FS.File.withBackend(backend) {
            var child = try Subprocess.spawn(
                .path("/bin/echo"),
                arguments: OwnedArgs(),
                environment: OwnedEnv(),
                preparation: hasPreparation ? preparation : nil,
                backend: backend
            )
            #expect(try child.wait() == .exited(0))
        }
        #expect(probeCalls.count == 0)
    }

    @Test("Virtual preparation resolves handler-only names via its own probe")
    func testVirtualPreparationNamedResolve() throws {
        let vIO = VirtualIO()
        vIO.registerProcessHandler(path: "vtool") { _, _, _, _, _, _ in 0 }
        let preparation = vIO.processPreparation(fallbackPathValue: "/nonexistent-v5")
        #expect(preparation.executableProbe("/nonexistent-v5/vtool"))
        #expect(preparation.executableProbe("/nowhere/at/all/echo"))
        #expect(!preparation.executableProbe("/usr/bin/absent-v5-tool"))
        let backend = vIO.makeBackend()
        try FS.File.withBackend(backend) {
            var child = try Subprocess.spawn(
                .name("vtool"),
                arguments: OwnedArgs(),
                environment: OwnedEnv(),
                workingDirectory: nil,
                platformOptions: PlatformOptions(),
                preparation: preparation,
                backend: backend
            )
            let status = try child.wait()
            #expect(status == .exited(0))
        }
    }

    // MARK: - Phase 5: preparation hermeticity + env packing fail-closed

    @Test("Hermetic empty vector environment spawns with non-nil empty envp")
    func testHermeticEmptyEnvVectorSpawn() throws {
        let vIO = VirtualIO()
        let mock = MockBackend(base: vIO.makeBackend())
        var seenEnvpNonNil = false
        mock.onProcessSpawn = { outPid, outPidFd, path, argv, envp, actions in
            seenEnvpNonNil = envp != nil && envp!.pointee == nil
            return vIO.processSpawn(
                path: path, argv: argv, envp: envp, actions: actions,
                outPid: outPid, outPidFd: outPidFd)
        }
        let backend = mock.makeBackend()
        try FS.File.withBackend(backend) {
            let preparation = vIO.processPreparation(fallbackPathValue: "/bin")
            let env = OwnedEnv()
            var child = try Subprocess.spawn(
                .name("echo"),
                arguments: OwnedArgs(),
                environment: env,
                preparation: preparation,
                backend: backend
            )
            let status = try child.wait()
            #expect(status == .exited(0))
            #expect(seenEnvpNonNil)
        }
    }

    @Test("Legacy inherit spawn passes nil envp to the spawn hook")
    func testLegacyInheritEnvpNil() throws {
        let vIO = VirtualIO()
        let mock = MockBackend(base: vIO.makeBackend())
        var seenEnvpNil = false
        mock.onProcessSpawn = { outPid, outPidFd, path, argv, envp, actions in
            seenEnvpNil = envp == nil
            return vIO.processSpawn(
                path: path, argv: argv, envp: envp, actions: actions,
                outPid: outPid, outPidFd: outPidFd)
        }
        let backend = mock.makeBackend()
        try FS.File.withBackend(backend) {
            var child = try Subprocess.spawn(
                Configuration(executable: .at("/bin/echo"), arguments: ["x"]),
                backend: backend
            )
            _ = try child.wait()
            #expect(seenEnvpNil)
        }
    }

    @Test("Failed env-packing allocation fails closed without spawning")
    func testEnvPackingOOMFailsClosed() throws {
        let vIO = VirtualIO()
        let mock = MockBackend(base: vIO.makeBackend())
        var spawnInvocations = 0
        mock.onProcessSpawn = { outPid, outPidFd, path, argv, envp, actions in
            spawnInvocations += 1
            return vIO.processSpawn(
                path: path, argv: argv, envp: envp, actions: actions,
                outPid: outPid, outPidFd: outPidFd)
        }
        let backend = mock.makeBackend()
        struct CallState {
            var count = 0
        }
        var state = CallState()
        let argvOnly = withUnsafeMutablePointer(to: &state) { statePtr in
            Allocator(
                proc: { ctx, _, bytes, _, _, _ in
                    guard let ctx else { return nil }
                    let box = ctx.assumingMemoryBound(to: CallState.self)
                    box.pointee.count += 1
                    if box.pointee.count >= 2 { return nil }
                    return malloc(bytes)
                },
                context: UnsafeMutableRawPointer(statePtr)
            )
        }
        try FS.File.withBackend(backend) {
            do {
                _ = try Subprocess.spawn(
                    Configuration(
                        executable: .at("/bin/echo"), arguments: ["x"],
                        environment: .custom(["K": "V"])),
                    allocator: argvOnly,
                    backend: backend
                )
                Issue.record("Expected ENOMEM from second packing allocation")
            } catch let error as IO.Error {
                #expect(error == .other(12))
            }
            #expect(spawnInvocations == 0)
        }
    }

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

    // MARK: - SubprocessError audit (parity bless)

    @Test("All nine error codes are distinct with non-empty descriptions")
    func testErrorCodeInventory() {
        let codes: [SubprocessError.Code] = [
            .spawnFailed, .executableNotFound, .failedToChangeWorkingDirectory,
            .failedToMonitorProcess, .failedToReadFromSubprocess, .failedToWriteToSubprocess,
            .outputLimitExceeded, .asyncIOFailed, .processControlFailed,
        ]
        #expect(Set(codes.map(\.storage)).count == codes.count)
        for code in codes {
            let err = SubprocessError(code: code)
            #expect(!err.description.isEmpty)
            #expect(err.underlyingError == nil)
            #expect(err.reason == nil)
            let aliased: ProcessError = err
            #expect(String(describing: aliased) == err.description)
        }
    }

    @Test("Executable name with separators throws spawnFailed")
    func testSpawnFailedOnSeparators() {
        let invalid = Executable.name("usr/bin/echo")
        do {
            _ = try invalid.resolveExecutablePath(withPathValue: nil)
            Issue.record("Expected spawnFailed for name with separators")
        } catch {
            #expect(error.code == .spawnFailed)
            #expect(error.underlyingError == nil)
            #expect(error.reason?.contains("path separators") == true)
        }
    }

    @Test("Unresolvable executable throws executableNotFound")
    func testExecutableNotFoundResolve() {
        do {
            _ = try Executable.name("definitely_missing_xyz").resolveExecutablePath(withPathValue: "")
            Issue.record("Expected executableNotFound")
        } catch {
            #expect(error.code == .executableNotFound)
        }
    }

    @Test("Sync spawn surfaces resolve failure as IO.Error.notFound")
    func testSyncSpawnSurfacesNotFound() {
        // Audit ruling: the sync layer reports resolve failures as IO.Error,
        // not SubprocessError — spawn never launches, so no child exists to blame.
        let vIO = VirtualIO()
        #expect(throws: IO.Error.self) {
            try Subprocess.runSync(
                executable: .at("/nonexistent_dir_xyz/tool"),
                backend: vIO.makeBackend()
            )
        }
    }

    // MARK: - Zero-alloc verification

    @Test("Failing allocator must fail every spawn path (no direct malloc)")
    func testFailingAllocatorMustThrow() throws {
        let failing = Allocator(proc: { _, _, _, _, _, _ in nil }, context: nil)
        let vIO = VirtualIO()
        let backend = vIO.makeBackend()
        try FS.File.withBackend(backend) {
            do {
                _ = try Subprocess.runSync(
                    executable: .at("/bin/echo"),
                    arguments: ["x"],
                    allocator: failing,
                    backend: backend
                )
                Issue.record("Hosted runSync must throw with failing allocator")
            } catch let error as IO.Error {
                #expect(error == .other(12))
            }
            var args = OwnedArgs()
            "x".withStringSpan { args.append($0) }
            let env = OwnedEnv()
            do {
                _ = try Subprocess.runSync(
                    executable: .at("/bin/echo"),
                    arguments: args,
                    environment: env,
                    allocator: failing,
                    backend: backend
                )
                Issue.record("Vector runSync must throw with failing allocator")
            } catch let error as IO.Error {
                #expect(error == .other(12))
            }
            #expect(vIO.descriptors.isEmpty)
        }
    }

    @Test("Counting allocator observes the exact single argv block")
    func testCountingAllocatorExactBlock() throws {
        final class ByteCounter: @unchecked Sendable { var total = 0 }
        let counter = ByteCounter()
        let ctx = Unmanaged.passUnretained(counter).toOpaque()
        let counting = Allocator(
            proc: { ctx, mode, size, alignment, oldPtr, _ in
                if mode == AllocatorMode.alloc.rawValue {
                    if let ctx {
                        Unmanaged<ByteCounter>.fromOpaque(ctx).takeUnretainedValue().total += size
                    }
                    guard size > 0 else { return nil }
                    return UnsafeMutableRawPointer.allocate(byteCount: size, alignment: alignment)
                }
                if mode == AllocatorMode.free.rawValue {
                    oldPtr?.deallocate()
                }
                return nil
            }, context: ctx)
        let vIO = VirtualIO()
        let backend = vIO.makeBackend()
        try FS.File.withBackend(backend) {
            // argv block for /bin/echo ["hi"], inherit env (envp skipped):
            // ptr table (2 + 1) * 8 = 24, strings 10 + 3 = 13 -> 37 bytes.
            // Sync drain stages stdout into the allocator (List init 16 bytes,
            // no growth for 3-byte "hi\n" output; empty stderr allocates 0) -> +16.
            let first = try Subprocess.runSync(
                executable: .at("/bin/echo"),
                arguments: ["hi"],
                allocator: counting,
                backend: backend
            )
            #expect(first.status == .exited(0))
            #expect(counter.total == 53)
            let second = try Subprocess.runSync(
                executable: .at("/bin/echo"),
                arguments: ["hi"],
                allocator: counting,
                backend: backend
            )
            #expect(second.status == .exited(0))
            #expect(counter.total == 106)
        }
    }

    @Test("Arena packing is deterministic across identical vector runs")
    func testArenaPackingDeterministic() throws {
        let vIO = VirtualIO()
        let backend = vIO.makeBackend()
        var firstDelta = 0
        var secondDelta = 0
        for round in 0..<2 {
            var arena = Arena(capacity: 64 * 1_024)
            var args = OwnedArgs(in: &arena)
            "pack".withStringSpan { args.append($0) }
            "me".withStringSpan { args.append($0) }
            let env = OwnedEnv(in: &arena)
            let arenaAlloc: Allocator = arena.withAllocator { $0 }
            let before = arena.remainingBytes
            let result = try Subprocess.runSync(
                executable: .at("/bin/echo"),
                arguments: args,
                environment: env,
                allocator: arenaAlloc,
                backend: backend
            )
            #expect(result.status == .exited(0))
            let delta = before - arena.remainingBytes
            #expect(delta > 0)
            if round == 0 {
                firstDelta = delta
            } else {
                secondDelta = delta
            }
        }
        #expect(firstDelta == secondDelta)
    }
}
