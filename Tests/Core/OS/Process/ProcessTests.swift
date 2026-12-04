// Tests/OS/Process/ProcessTests.swift
//
// Comprehensive unit tests for Process and ChildProcess:
// - Embedded / Synchronous Process.runSync
// - ChildProcess move-only lifetime and borrowed stream handles
// - Environment, argument, working directory, and exit code propagation
// - VirtualIO in-memory subprocess simulation with zero host syscalls

import Core
import Foundation
import Testing

#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#elseif canImport(Musl)
    import Musl
#endif

@Suite("Process Synchronous & ChildProcess Unit Tests")
struct ProcessTests {

    // MARK: - Basic Execution Tests

    @Test("Process.runSync executes /bin/echo and captures stdout")
    func testRunSyncEcho() throws {
        let result = try Subprocess.runSync(
            executable: .at("/bin/echo"),
            arguments: ["hello", "world"]
        )

        #expect(result.status == .exited(0))
        #expect(result.status.isSuccess)
        let outputString = String(decoding: result.standardOutput, as: UTF8.self)
        #expect(outputString.trimmingCharacters(in: .whitespacesAndNewlines) == "hello world")
        #expect(result.standardError.isEmpty)
    }

    @Test("Process.runSync executes /bin/sh and verifies exit codes")
    func testRunSyncExitCodes() throws {
        // Exit code 0
        let success = try Subprocess.runSync(
            executable: .at("/bin/sh"),
            arguments: ["-c", "exit 0"]
        )
        #expect(success.status == .exited(0))
        #expect(success.status.isSuccess)

        // Exit code 42
        let failure = try Subprocess.runSync(
            executable: .at("/bin/sh"),
            arguments: ["-c", "exit 42"]
        )
        #expect(failure.status == .exited(42))
        #expect(!failure.status.isSuccess)
        #expect(failure.status.exitCode == 42)
    }

    @Test("Process.runSync captures standard error separately")
    func testRunSyncStderr() throws {
        let result = try Subprocess.runSync(
            executable: .at("/bin/sh"),
            arguments: ["-c", "echo error_out >&2; echo normal_out"]
        )

        #expect(result.status == .exited(0))
        let stdout = String(decoding: result.standardOutput, as: UTF8.self)
        let stderr = String(decoding: result.standardError, as: UTF8.self)
        #expect(stdout.contains("normal_out"))
        #expect(stderr.contains("error_out"))
    }

    @Test("Process.runSync propagates custom environment variables")
    func testRunSyncEnvironment() throws {
        let result = try Subprocess.runSync(
            executable: .at("/bin/sh"),
            arguments: ["-c", "echo $CUSTOM_CORE_VAR"],
            environment: .inherit(["CUSTOM_CORE_VAR": "HELLO_PROCESS"])
        )

        #expect(result.status == .exited(0))
        let output = String(decoding: result.standardOutput, as: UTF8.self)
        #expect(output.trimmingCharacters(in: .whitespacesAndNewlines) == "HELLO_PROCESS")
    }

    @Test("Process.runSync throws notFound for nonexistent executable")
    func testRunSyncNotFound() {
        #expect(throws: IO.Error.self) {
            try Subprocess.runSync(
                executable: .at("/usr/bin/nonexistent_core_executable_404"),
                arguments: []
            )
        }
    }

    // MARK: - ChildProcess Lifetime & Borrowing Tests

    @Test("ChildProcess move-only handle borrows stdout and reaps explicitly")
    func testChildProcessBorrowing() throws {
        var child = try Subprocess.spawn(
            Configuration(
                executable: .at("/bin/echo"),
                arguments: ["borrow_test"]
            ),
            stdout: .pipe
        )

        #expect(child.pid > 0)
        let reapedBefore = child.hasBeenReaped
        #expect(!reapedBefore)

        // Borrow stdout with non-escapable lifetime
        if let stdout = child.borrowedStdout() {
            var buf = [UInt8](repeating: 0, count: 64)
            let readBytes = try buf.withMutableByteSpan { span in
                try stdout.read(into: &span)
            }
            #expect(readBytes > 0)
            let text = String(decoding: buf[0..<readBytes], as: UTF8.self)
            #expect(text.contains("borrow_test"))
        }

        // Wait explicitly
        let status = try child.wait()
        #expect(status.isSuccess)
        let reapedAfter = child.hasBeenReaped
        #expect(reapedAfter)
    }

    @Test("ChildProcess sends signal to process")
    func testChildProcessSignal() throws {
        var child = try Subprocess.spawn(
            Configuration(
                executable: .at("/bin/sleep"),
                arguments: ["10"]
            )
        )

        #expect(child.pid > 0)
        try child.send(signal: .kill)
        let status = try child.wait()
        let reaped = child.hasBeenReaped
        #expect(reaped)
        #expect(!status.isSuccess)
    }

    // MARK: - VirtualIO Subprocess Simulation Tests

    @Test("Process.runSync inside VirtualIO without kernel syscalls")
    func testVirtualIORunSyncEcho() throws {
        let vIO = VirtualIO()
        let backend = vIO.makeBackend()

        let result = try Subprocess.runSync(
            executable: .at("/bin/echo"),
            arguments: ["virtual", "world"],
            backend: backend
        )

        #expect(result.status == .exited(0))
        #expect(result.status.isSuccess)
        let output = String(decoding: result.standardOutput, as: UTF8.self)
        #expect(output.trimmingCharacters(in: .whitespacesAndNewlines) == "virtual world")
    }

    @Test("VirtualIO custom process handler execution")
    func testVirtualIOCustomHandler() throws {
        let vIO = VirtualIO()
        vIO.registerProcessHandler(path: "/bin/my_tool") { io, args, env, stdinFd, stdoutFd, stderrFd in
            writeText("custom_tool_output\n", to: stdoutFd, on: io)
            return 7
        }
        let backend = vIO.makeBackend()

        let result = try Subprocess.runSync(
            executable: .at("/bin/my_tool"),
            arguments: ["arg1", "arg2"],
            backend: backend
        )

        #expect(result.status == .exited(7))
        #expect(!result.status.isSuccess)
        #expect(result.status.exitCode == 7)
        let output = String(decoding: result.standardOutput, as: UTF8.self)
        #expect(output.trimmingCharacters(in: .whitespacesAndNewlines) == "custom_tool_output")
    }

    // MARK: - Configuration & Parity Tests

    @Test("Environment.Key supports comparison, encoding, and decoding")
    func testEnvironmentKeyParity() throws {
        let keyA: Environment.Key = "ALPHA"
        let keyB: Environment.Key = "BETA"
        #expect(keyA < keyB)
        #expect(keyA == Environment.Key("ALPHA"))
        #expect(keyA.description == "ALPHA")

        let lossless = Environment.Key(keyA.description)
        #expect(lossless == keyA)

        let encoder = JSONEncoder()
        let data = try encoder.encode(keyA)
        let decoder = JSONDecoder()
        let decoded = try decoder.decode(Environment.Key.self, from: data)
        #expect(decoded == keyA)
    }

    @Test("Arguments handles raw byte arrays and executable overrides")
    func testArgumentsRawBytesAndOverrides() throws {
        let rawArgs: [[UInt8]] = [
            Array("arg1".utf8),
            Array("arg2".utf8),
        ]
        let args = Arguments(rawArgs)
        #expect(args.count == 2)
        #expect(args.storage == ["arg1", "arg2"])

        let overrideBytes = Array("custom_name".utf8)
        let customArgs = Arguments(executablePathOverride: overrideBytes, remainingValues: rawArgs)
        #expect(customArgs.count == 2)
        #expect(customArgs.executablePathOverride == .rawBytes(overrideBytes))

        // Execute /bin/echo using Arguments with raw bytes
        let result = try Subprocess.runSync(
            executable: .at("/bin/echo"),
            arguments: args
        )
        #expect(result.status.isSuccess)
        let out = String(decoding: result.standardOutput, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        #expect(out == "arg1 arg2")
    }

    @Test("Environment raw bytes configuration, updating, and PATH lookup")
    func testEnvironmentRawBytes() throws {
        let rawEnv: [[UInt8]] = [
            Array("TEST_A=value_a".utf8),
            Array("TEST_B=value_b\0".utf8),
            Array("PATH=/custom/bin:/usr/bin".utf8),
        ]
        let env = Environment.custom(rawEnv)
        #expect(env.pathValue() == "/custom/bin:/usr/bin")

        let updated = env.updating(["TEST_A": "new_a", "TEST_C": "value_c"])
        if case .rawBytes(let entries) = updated.config {
            let strEntries = entries.map { String(decoding: $0, as: UTF8.self) }
            #expect(strEntries.contains("TEST_A=new_a"))
            #expect(strEntries.contains("TEST_C=value_c"))
            #expect(!strEntries.contains("TEST_A=value_a"))
        } else {
            Issue.record("Expected rawBytes environment configuration")
        }

        let result = try Subprocess.runSync(
            executable: .at("/bin/sh"),
            arguments: ["-c", "echo $TEST_VAR"],
            environment: .custom([Array("TEST_VAR=raw_hello".utf8)])
        )
        #expect(result.status.isSuccess)
        let out = String(decoding: result.standardOutput, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        #expect(out == "raw_hello")
    }

    @Test("Executable.name rejects path separators with spawnFailed")
    func testExecutableNameValidation() {
        let invalid = Executable.name("usr/bin/echo")
        #expect(throws: SubprocessError.self) {
            try invalid.resolveExecutablePath(withPathValue: nil)
        }

        do {
            _ = try invalid.resolveExecutablePath(withPathValue: nil)
        } catch {
            #expect(error.code == .spawnFailed)
        }
    }

    @Test("Executable resolves path via PathSpan and Environment")
    func testExecutablePathSpanAndResolve() throws {
        let path: StaticString = "/bin/echo"
        let exec = Executable.path(PathSpan(path.asStringSpan()))
        let resolved = try exec.resolveExecutablePath(in: .inherit)
        #expect(resolved == "/bin/echo")

        let nameExec = Executable.name("echo")
        let resolvedFromPath = try nameExec.resolveExecutablePath(in: .inherit)
        #expect(resolvedFromPath.hasSuffix("/echo"))
    }

    @Test("Arguments span appends copy into owned rawBytes")
    func testArgumentsSpanAppends() throws {
        var args = Arguments(reservingCapacity: 4)
        #expect(args.isEmpty)

        let raw: [UInt8] = Array("span_arg".utf8)
        raw.withUnsafeBufferPointer { buf in
            args.append(Span(_unsafeElements: buf))
        }
        "second".withStringSpan { span in
            args.append(span)
        }
        let bytes: [UInt8] = Array("third".utf8)
        bytes.withByteSpan { span in
            args.append(span)
        }
        #expect(args.count == 3)
        #expect(args.storage == ["span_arg", "second", "third"])

        let single = raw.withUnsafeBufferPointer { buf in
            Arguments(copying: Span(_unsafeElements: buf))
        }
        #expect(single.storage == ["span_arg"])

        let result = try Subprocess.runSync(
            executable: .at("/bin/echo"),
            arguments: args
        )
        #expect(result.status.isSuccess)
        let out = String(decoding: result.standardOutput, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        #expect(out == "span_arg second third")
    }

    @Test("OwnedArgs arena-backed runSync on VirtualIO reuses vectors")
    func testArgVectorArenaRunSyncVirtualIO() throws {
        var arena = Arena(capacity: 64 * 1_024)
        var args = OwnedArgs(in: &arena)
        "hello".withStringSpan { args.append($0) }
        "vectors".withStringSpan { args.append($0) }
        let argCount = args.count
        #expect(argCount == 2)
        let env = OwnedEnv(in: &arena)
        let envEmpty = env.isEmpty
        #expect(envEmpty)

        let vIO = VirtualIO()
        let backend = vIO.makeBackend()
        let arenaAlloc: Allocator = {
            var a: Allocator = .system
            arena.withAllocator { a = $0 }
            return a
        }()

        let first = try Subprocess.runSync(
            executable: .at("/bin/echo"),
            arguments: args,
            environment: env,
            allocator: arenaAlloc,
            backend: backend
        )
        #expect(first.status.isSuccess)
        let out1 = String(decoding: first.standardOutput, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        #expect(out1 == "hello vectors")

        // Borrowed vectors are reusable for a second spawn.
        let second = try Subprocess.runSync(
            executable: .at("/bin/echo"),
            arguments: args,
            environment: env,
            allocator: arenaAlloc,
            backend: backend
        )
        let out2 = String(decoding: second.standardOutput, as: UTF8.self).trimmingCharacters(
            in: .whitespacesAndNewlines)
        #expect(out2 == "hello vectors")
    }

    @Test("OwnedEnv key/value reaches VirtualIO env builtin")
    func testEnvVectorKeyValueVirtualIO() throws {
        var arena = Arena(capacity: 64 * 1_024)
        let args = OwnedArgs(in: &arena)
        var env = OwnedEnv(in: &arena)
        let key: [UInt8] = Array("VECTOR_VAR".utf8)
        let value: [UInt8] = Array("vector_hello".utf8)
        key.withUnsafeBufferPointer { kb in
            value.withUnsafeBufferPointer { vb in
                env.append(key: Span(_unsafeElements: kb), value: Span(_unsafeElements: vb))
            }
        }
        let envCount = env.count
        #expect(envCount == 1)

        let vIO = VirtualIO()
        let backend = vIO.makeBackend()
        let result = try Subprocess.runSync(
            executable: .at("/usr/bin/env"),
            arguments: args,
            environment: env,
            backend: backend
        )
        #expect(result.status.isSuccess)
        let out = String(decoding: result.standardOutput, as: UTF8.self)
        #expect(out.contains("VECTOR_VAR=vector_hello"))
    }

    @Test("OwnedArgs tryAppend rolls back on arena exhaustion")
    func testArgVectorTryAppendExhaustion() throws {
        var arena = Arena(capacity: 4_096)
        var vec = OwnedArgs(in: &arena)
        "small".withStringSpan { _ = vec.tryAppend($0) }
        let smallCount = vec.count
        #expect(smallCount == 1)

        let big = [UInt8](repeating: UInt8(ascii: "x"), count: 8_192)
        let ok = big.withUnsafeBufferPointer { buf in
            vec.tryAppend(Span(_unsafeElements: buf))
        }
        #expect(!ok)
        let finalCount = vec.count
        #expect(finalCount == 1)
    }

    @Test("runSync captures exactly into stack InlineByteBuffers")
    func testRunSyncInlineBuffersExact() throws {
        let vIO = VirtualIO()
        let backend = vIO.makeBackend()
        var out = InlineByteBuffer<64>()
        var err = InlineByteBuffer<64>()
        let (pid, status) = try Subprocess.runSync(
            executable: .at("/bin/echo"),
            arguments: ["stack", "capture"],
            stdoutBuffer: &out,
            stderrBuffer: &err,
            backend: backend
        )
        #expect(pid > 0)
        #expect(status == .exited(0))
        let outText = out.asSpan().withUnsafeBufferPointer { String(decoding: $0, as: UTF8.self) }
        #expect(outText == "stack capture\n")
        let errEmpty = err.isEmpty
        #expect(errEmpty)
    }

    @Test("runSync truncates silently at InlineByteBuffer capacity")
    func testRunSyncInlineBuffersTruncate() throws {
        let vIO = VirtualIO()
        let backend = vIO.makeBackend()
        var out = InlineByteBuffer<8>()
        var err = InlineByteBuffer<8>()
        let (_, status) = try Subprocess.runSync(
            executable: .at("/bin/echo"),
            arguments: ["this output is far too long"],
            stdoutBuffer: &out,
            stderrBuffer: &err,
            backend: backend
        )
        #expect(status == .exited(0))
        let outCount = out.count
        #expect(outCount == 8)
        let outFull = out.isFull
        #expect(outFull)
    }

    @Test("Vector runSync captures into stack buffers with arena args")
    func testVectorRunSyncInlineBuffers() throws {
        var arena = Arena(capacity: 64 * 1_024)
        var args = OwnedArgs(in: &arena)
        "zero".withStringSpan { args.append($0) }
        "alloc".withStringSpan { args.append($0) }
        let env = OwnedEnv(in: &arena)
        let arenaAlloc: Allocator = arena.withAllocator { $0 }

        let vIO = VirtualIO()
        var out = InlineByteBuffer<64>()
        var err = InlineByteBuffer<16>()
        let (_, status) = try Subprocess.runSync(
            executable: .at("/bin/echo"),
            arguments: args,
            environment: env,
            stdoutBuffer: &out,
            stderrBuffer: &err,
            allocator: arenaAlloc,
            backend: vIO.makeBackend()
        )
        #expect(status == .exited(0))
        let outText = out.asSpan().withUnsafeBufferPointer { String(decoding: $0, as: UTF8.self) }
        #expect(outText == "zero alloc\n")
        let errEmpty2 = err.isEmpty
        #expect(errEmpty2)
    }

    @Test("Configuration init resolves span-typed working directory")
    func testConfigurationPathSpanWorkdir() throws {
        let config = "/tmp".withPathSpan { ps in
            Configuration(executable: .at("/bin/echo"), workingDirectory: ps)
        }
        #expect(config.workingDirectory == "/tmp")
    }

    @Test("Configuration init resolves inline-buffer working directory")
    func testConfigurationPathBufferWorkdir() throws {
        let config = Configuration(
            executable: .at("/bin/echo"), workingDirectory: PathBuffer<64>("/tmp"))
        #expect(config.workingDirectory == "/tmp")
    }

    @Test("runSync accepts inline-buffer working directory on host")
    func testRunSyncPathBufferWorkdir() throws {
        let result = try Subprocess.runSync(
            executable: .at("/bin/echo"),
            arguments: ["buffer", "workdir"],
            workingDirectory: PathBuffer<64>("/tmp")
        )
        #expect(result.status == .exited(0))
        #expect(result.utf8Output == "buffer workdir\n")
    }

    @Test("runSync accepts span-typed working directory on host")
    func testRunSyncPathSpanWorkdir() throws {
        let result = try "/tmp".withPathSpan { ps in
            try Subprocess.runSync(
                executable: .at("/bin/echo"),
                arguments: ["span", "workdir"],
                workingDirectory: ps
            )
        }
        #expect(result.status == .exited(0))
        #expect(result.utf8Output == "span workdir\n")
    }

    @Test("Sync mergeIntoStdout captures both streams in stdout")
    func testSyncMergeIntoStdout() throws {
        for platform in [VirtualIO.SimulatedPlatform.darwin, .linux] {
            let vIO = VirtualIO(platform: platform)
            vIO.registerProcessHandler(path: "/bin/both_probe") { io, _, _, _, stdoutFd, stderrFd in
                writeText("out\n", to: stdoutFd, on: io)
                writeText("err\n", to: stderrFd, on: io)
                return 0
            }
            let result = try Subprocess.runSync(
                executable: .at("/bin/both_probe"),
                stdin: .null,
                stdout: .pipe,
                stderr: .mergeIntoStdout,
                backend: vIO.makeBackend()
            )
            #expect(result.status.isSuccess)
            #expect(result.standardOutput == Array("out\nerr\n".utf8))
            #expect(result.standardError.isEmpty)
        }
    }

    @Test("Staged stdin feeds the cat builtin on VirtualIO")
    func testStagedStdinCatRoundtrip() throws {
        for platform in [VirtualIO.SimulatedPlatform.darwin, .linux] {
            let vIO = VirtualIO(platform: platform)
            vIO.registerStdin(Array("staged input bytes".utf8), forPath: "/bin/cat")
            let result = try Subprocess.runSync(
                executable: .at("/bin/cat"),
                stdin: .pipe,
                backend: vIO.makeBackend()
            )
            #expect(result.status == .exited(0))
            #expect(result.utf8Output == "staged input bytes")
        }
    }

    @Test("Staged stdin survives 1-byte chunked reads")
    func testStagedStdinChunked() throws {
        let vIO = VirtualIO()
        vIO.maxChunkSize = 1
        vIO.registerStdin(Array("chunked".utf8), forPath: "/bin/cat")
        let result = try Subprocess.runSync(
            executable: .at("/bin/cat"),
            stdin: .pipe,
            backend: vIO.makeBackend()
        )
        #expect(result.status == .exited(0))
        #expect(result.utf8Output == "chunked")
    }

    @Test("Staged stdin composes with hold mode and sync teardown", .timeLimit(.minutes(1)))
    func testStagedStdinHoldTeardown() throws {
        let vIO = VirtualIO()
        vIO.holdProcessesRunning = true
        vIO.registerStdin(Array("held input".utf8), forPath: "/bin/cat")
        let options = PlatformOptions(teardownSequence: [.kill])
        let result = try Subprocess.runSync(
            executable: .at("/bin/cat"),
            platformOptions: options,
            stdin: .pipe,
            backend: vIO.makeBackend()
        )
        // The builtin echoed the fixture before lingering; teardown killed it.
        #expect(result.utf8Output == "held input")
        #expect(result.status == .signaled(9))
    }

    @Test("Staged stdin persists across spawns until cleared")
    func testStagedStdinPersistence() throws {
        let vIO = VirtualIO()
        vIO.registerStdin(Array("kept".utf8), forPath: "/bin/cat")
        for _ in 0..<2 {
            let result = try Subprocess.runSync(
                executable: .at("/bin/cat"),
                stdin: .pipe,
                backend: vIO.makeBackend()
            )
            #expect(result.status == .exited(0))
            #expect(result.utf8Output == "kept")
        }
        vIO.clearStdin(forPath: "/bin/cat")
        let cleared = try Subprocess.runSync(
            executable: .at("/bin/cat"),
            stdin: .pipe,
            backend: vIO.makeBackend()
        )
        #expect(cleared.status == .exited(0))
        #expect(cleared.utf8Output.isEmpty)
    }

    @Test("Merge with inherited stdout falls back to inherit")
    func testMergeIntoStdoutInheritFallback() throws {
        var arena = Arena(capacity: 64 * 1_024)
        var args = OwnedArgs(in: &arena)
        "hi".withStringSpan { args.append($0) }
        let env = OwnedEnv(in: &arena)
        let vIO = VirtualIO()
        // Default inherit stdout + merge stderr: nothing owned to duplicate.
        var child = try Subprocess.spawn(
            .at("/bin/echo"),
            arguments: args,
            environment: env,
            stderr: .mergeIntoStdout,
            backend: vIO.makeBackend()
        )
        #expect(try child.wait() == .exited(0))
    }

    @Test("currentStandardInput pins fd 0 without closing")
    func testCurrentStandardInputPin() {
        let input = FileDescriptorInput.currentStandardInput
        #expect(input.rawFd == 0)
        #expect(!input.closeAfterSpawningProcess)
    }

    @Test("Vector spawn accepts span-typed working directory on VirtualIO")
    func testVectorSpawnPathSpanWorkdir() throws {
        for platform in [VirtualIO.SimulatedPlatform.darwin, .linux] {
            var arena = Arena(capacity: 64 * 1_024)
            var args = OwnedArgs(in: &arena)
            "hi".withStringSpan { args.append($0) }
            let env = OwnedEnv(in: &arena)
            let vIO = VirtualIO(platform: platform)
            // wait() runs inside the span scope: ChildProcess is move-only
            // and cannot be returned through the generic withPathSpan closure.
            try "/tmp".withPathSpan { ps in
                var child = try Subprocess.spawn(
                    .at("/bin/echo"),
                    arguments: args,
                    environment: env,
                    workingDirectory: ps,
                    backend: vIO.makeBackend()
                )
                let status = try child.wait()
                #expect(status == .exited(0))
            }
            var child = try Subprocess.spawn(
                .at("/bin/echo"),
                arguments: args,
                environment: env,
                workingDirectory: PathBuffer<64>("/tmp"),
                backend: vIO.makeBackend()
            )
            #expect(try child.wait() == .exited(0))
        }
    }
}
