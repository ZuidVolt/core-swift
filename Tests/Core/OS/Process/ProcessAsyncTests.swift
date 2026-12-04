// Tests/OS/Process/ProcessAsyncTests.swift
//
// Comprehensive async tests for Process matching swift-subprocess 1.0 ergonomics:
// - Process.run with CollectStringOutput and CollectBytesOutput
// - Custom StringInput and input writing
// - Streaming SubprocessOutputSequence with lines
// - Execution closure with takeClosureResult()

#if !Embedded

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

    @Suite("Process Async API Tests")
    struct ProcessAsyncTests {

        @Test("Process.run collects stdout and stderr as String")
        func testAsyncRunCollectString() async throws {
            let result = try await Subprocess.run(
                executable: .at("/bin/echo"),
                arguments: ["swift", "subprocess", "rocks"],
                output: .string(limit: 1024),
                error: .string(limit: 1024)
            )

            #expect(result.status == .exited(0))
            #expect(result.status.isSuccess)
            let out = result.standardOutput.trimmingCharacters(in: .whitespacesAndNewlines)
            #expect(out == "swift subprocess rocks")
        }

        @Test("Process.run sends String input to subprocess stdin")
        func testAsyncRunStringInput() async throws {
            let result = try await Subprocess.run(
                executable: .at("/bin/cat"),
                arguments: [],
                input: .string("piped_input_data\n"),
                output: .string(limit: 1024),
                error: .discarded
            )

            #expect(result.status == .exited(0))
            let out = result.standardOutput.trimmingCharacters(in: .whitespacesAndNewlines)
            #expect(out == "piped_input_data")
        }

        @Test("Process.run with execution closure yields custom return value")
        func testAsyncRunExecutionClosure() async throws {
            let executionResult = try await Subprocess.run(
                executable: .at("/bin/echo"),
                arguments: ["closure_yield_test"],
                output: .string(limit: 1024),
                error: .discarded
            ) { execution in
                #expect(execution.processIdentifier > 0)
                return 999
            }

            #expect(executionResult.status.isSuccess)
            #expect(executionResult.value == 999)
            let out = executionResult.standardOutput.trimmingCharacters(in: .whitespacesAndNewlines)
            #expect(out == "closure_yield_test")
        }

        @Test("Process.run captures exit failure codes")
        func testAsyncRunExitFailure() async throws {
            let result = try await Subprocess.run(
                executable: .at("/bin/sh"),
                arguments: ["-c", "exit 17"],
                output: .discarded,
                error: .discarded
            )

            #expect(result.status == .exited(17))
            #expect(!result.status.isSuccess)
            #expect(result.status.exitCode == 17)
        }

        @Test("Process.run inside VirtualIO executes asynchronously")
        func testAsyncRunVirtualIO() async throws {
            let vIO = VirtualIO()
            let backend = vIO.makeBackend()

            let result = try await Subprocess.run(
                executable: .at("/bin/echo"),
                arguments: ["virtual", "async"],
                output: .string(limit: 1024),
                error: .discarded,
                backend: backend
            )

            #expect(result.status == .exited(0))
            let out = result.standardOutput.trimmingCharacters(in: .whitespacesAndNewlines)
            #expect(out == "virtual async")
        }

        @Test("StandardInputWriter writes ByteSpan and StringSpan to subprocess")
        func testAsyncInputWriterByteSpanAndStringSpan() async throws {
            let execResult = try await Subprocess.run(
                executable: .at("/bin/cat"),
                arguments: [],
                input: .inputWriter,
                output: .string(limit: 1024),
                error: .discarded
            ) { execution in
                let text1: StaticString = "hello_bytespan "
                _ = try await execution.standardInputWriter.write(text1.asByteSpan())

                let text2: StaticString = "world_stringspan\n"
                _ = try await execution.standardInputWriter.write(text2.asStringSpan())

                try execution.standardInputWriter.finish()
                return "done"
            }

            #expect(execResult.status.isSuccess)
            #expect(execResult.value == "done")
            let out = execResult.standardOutput.trimmingCharacters(in: .whitespacesAndNewlines)
            #expect(out == "hello_bytespan world_stringspan")
        }

        @Test("SubprocessOutputSequence.Buffer exposes withByteSpan")
        func testAsyncSequenceBufferWithByteSpan() async throws {
            let execResult = try await Subprocess.run(
                executable: .at("/bin/echo"),
                arguments: ["span_output_test"],
                output: .sequence,
                error: .discarded
            ) { execution in
                var totalBytes = 0
                var matches = false
                for try await buffer in execution.standardOutput {
                    let span = buffer.asByteSpan()
                    totalBytes += span.count
                    span.withUnsafeBytes { raw in
                        let text = String(decoding: raw, as: UTF8.self)
                        if text.contains("span_output_test") {
                            matches = true
                        }
                    }
                }
                return (totalBytes: totalBytes, matches: matches)
            }

            #expect(execResult.status.isSuccess)
            #expect(execResult.value.matches)
            #expect(execResult.value.totalBytes > 0)
        }

        @Test("StandardInputWriter write after finish throws failedToWriteToSubprocess")
        func testFailedToWriteAfterFinish() async throws {
            // No withBackend scope: nothing here touches ambient state, and
            // skipping the scope avoids spawning a reactor thread (see
            // testFailedToWriteInvalidFd note below).
            let vIO = VirtualIO()
            let backend = vIO.makeBackend()
            let pipe = try IO.Pipe.make(nonBlocking: false, backend: backend)
            let writer = StandardInputWriter(
                rawFd: pipe.writeEnd.release(), backend: backend)
            try writer.finish()
            do {
                _ = try await writer.write([UInt8]("late".utf8))
                Issue.record("Expected failedToWriteToSubprocess after finish")
            } catch {
                #expect(error.code == .failedToWriteToSubprocess)
            }
        }

        @Test("StandardInputWriter write to invalid fd maps EBADF")
        func testFailedToWriteInvalidFd() async throws {
            // Ambient must be the VirtualIO backend for the EBADF mapping
            // (write resolves errno ambiently), so this keeps the async scope.
            // The scope spawns a reactor worker thread; the body performs no
            // fd-table writes under it (invalid fd touches nothing), keeping
            // the worker's table reads race-free by construction.
            let vIO = VirtualIO()
            let backend = vIO.makeBackend()
            let writer = StandardInputWriter(rawFd: 9_999, backend: backend)
            await FS.File.withBackend(backend) {
                do {
                    _ = try await writer.write([UInt8]("x".utf8))
                    Issue.record("Expected failedToWriteToSubprocess on invalid fd")
                } catch {
                    guard let subError = error as? SubprocessError else {
                        Issue.record("Wrong error type: \(error)")
                        return
                    }
                    #expect(subError.code == .failedToWriteToSubprocess)
                    #expect(subError.underlyingError == .invalidDescriptor)
                }
            }
        }

        @Test("StandardInputWriter write fault throws failedToWriteToSubprocess")
        func testWriteFaultThrows() async throws {
            // Write-side mirror of midStreamErrorThrows: a mid-stream errno
            // must throw instead of reporting a short write as success.
            let vIO = VirtualIO(platform: .linux)
            let backend = vIO.makeBackend()
            let pipe = try IO.Pipe.make(nonBlocking: true, backend: backend)
            let writer = StandardInputWriter(rawFd: pipe.writeEnd.rawFd, backend: backend)
            vIO.faultNextWriteErrno = 5
            do {
                _ = try await writer.write(Array("staged".utf8))
                Issue.record("write must throw on a mid-stream fault, not truncate")
            } catch {
                #expect(error.code == .failedToWriteToSubprocess)
            }
            _ = backend.close(pipe.readEnd.rawFd)
            _ = backend.close(pipe.writeEnd.rawFd)
        }

        @Test("StandardInputWriter survives sustained wouldBlock and EINTR retries")
        func testSustainedWriteRetrySurvives() async throws {
            // Write-side mirror of sustainedRetrySurvives: faultRepeatedWrite
            // faults the next N writes then auto-expires. wouldBlock×5 and
            // EINTR×5 per platform, writeCount proves the loop ran (5 faults
            // + data writes), payload intact. One-shot faultNextWriteErrno
            // cannot pin the loop — it fires once.
            for platform in [VirtualIO.SimulatedPlatform.darwin, .linux] {
                for errno in [VirtualIO(platform: platform).wouldBlockErrno, 4] {
                    let vio = VirtualIO(platform: platform)
                    let backend = vio.makeBackend()
                    let pipe = try IO.Pipe.make(nonBlocking: true, backend: backend)
                    let writer = StandardInputWriter(rawFd: pipe.writeEnd.rawFd, backend: backend)
                    let payload: [UInt8] = Array("hello\nworld\n".utf8)
                    vio.faultRepeatedWrite = (errno: errno, remaining: 5)
                    let before = vio.writeCount
                    let n = try await writer.write(payload)
                    #expect(n == payload.count)
                    #expect(vio.writeCount - before >= 6, "retry loop must run on \(platform) errno \(errno)")
                    var buf = [UInt8](repeating: 0, count: 64)
                    let r = buf.withUnsafeMutableBytes { backend.read(pipe.readEnd.rawFd, $0.baseAddress, $0.count) }
                    #expect(r == payload.count)
                    #expect(Array(buf[0..<r]) == payload)
                    _ = backend.close(pipe.readEnd.rawFd)
                    _ = backend.close(pipe.writeEnd.rawFd)
                }
            }
        }

        @Test("Execution.send failure surfaces processControlFailed with cause")
        func testProcessControlFailed() async throws {
            // No ambient scope (see testFailedToWriteInvalidFd note): the kill
            // hook fails deterministically, so the code path is exact; the
            // EPERM→permissionDenied mapping itself is pinned by
            // testKillHookFailure under a driver-free sync scope.
            let vIO = VirtualIO()
            let mock = MockBackend(base: vIO.makeBackend())
            mock.onProcessKill = { _, _, _, _ in
                mock.lastErrno = 1  // EPERM
                return -1
            }
            let backend = mock.makeBackend()
            do {
                _ = try await Subprocess.run(
                    executable: .at("/bin/echo"),
                    arguments: ["control_test"],
                    output: .bytes,
                    error: .discarded,
                    backend: backend
                ) { execution in
                    try execution.send(signal: .terminate)
                }
                Issue.record("Expected processControlFailed from EPERM kill")
            } catch let error as SubprocessError {
                #expect(error.code == .processControlFailed)
            }
        }

        @Test("run stages output captures in the caller arena allocator")
        func testRunOutputAllocatorArena() async throws {
            var arena = Arena(capacity: 256 * 1_024)
            let arenaAlloc: Allocator = arena.withAllocator { $0 }
            let vIO = VirtualIO()
            let result = try await Subprocess.run(
                executable: .at("/bin/echo"),
                arguments: ["arena", "staged"],
                output: .bytes,
                error: .discarded,
                allocator: arenaAlloc,
                backend: vIO.makeBackend()
            )
            #expect(result.status == .exited(0))
            let out = String(decoding: result.standardOutput, as: UTF8.self)
            #expect(out == "arena staged\n")
        }

        @Test("Async run uses span-typed working directory via sync-built config")
        func testAsyncRunPathSpanWorkdir() async throws {
            // Borrows cannot cross suspension points, so the span converts
            // inside a sync scope; the owned Configuration crosses the await.
            let config = "/tmp".withPathSpan { ps in
                Configuration(
                    executable: .at("/bin/echo"),
                    arguments: ["async", "span"],
                    workingDirectory: ps
                )
            }
            let result = try await Subprocess.run(
                config,
                output: .string(limit: 1024),
                error: .discarded
            )
            #expect(result.status == .exited(0))
            #expect(result.standardOutput.trimmingCharacters(in: .whitespacesAndNewlines) == "async span")
        }

        @Test("Async run accepts span-typed standard input")
        func testAsyncRunSpanInput() async throws {
            // Host backend: VirtualIO handlers run synchronously at spawn, so
            // post-spawn writes (span/body input) need a real blocking reader.
            // Batch stdin on VirtualIO goes through registerStdin fixtures.
            // Owned locally: the borrow lives across the await.
            let inputBytes = Array("span stdin payload".utf8)
            let result = try await Subprocess.run(
                .at("/bin/cat"),
                input: inputBytes.asByteSpan(),
                output: .bytes,
                error: .discarded
            )
            #expect(result.status.isSuccess)
            #expect(result.standardOutput == inputBytes)
        }

        @Test("String input transcodes to native-endian UTF-16")
        func testStringInputUTF16() async throws {
            let result = try await Subprocess.run(
                .at("/bin/cat"),
                input: .string("hi", using: UTF16.self),
                output: .bytes,
                error: .discarded
            )
            #expect(result.status.isSuccess)
            var expected: [UInt8] = []
            for unit in "hi".utf16 {
                var word = unit
                withUnsafeBytes(of: &word) { expected.append(contentsOf: $0) }
            }
            #expect(result.standardOutput == expected)
        }

        @Test("Unrepresentable ASCII input writes nothing and exits cleanly")
        func testStringInputASCIIFallback() async throws {
            let vIO = VirtualIO()
            let result = try await Subprocess.run(
                .at("/bin/cat"),
                input: .string("héllo", using: Unicode.ASCII.self),
                output: .bytes,
                error: .discarded,
                backend: vIO.makeBackend()
            )
            #expect(result.status.isSuccess)
            #expect(result.standardOutput.isEmpty)
        }

        @Test("Invalid environments throw spawnFailed with upstream reasons")
        func testRejectInvalidEnvironment() async throws {
            func runCase(environment: Environment, reason: String) async {
                let vIO = VirtualIO()
                do {
                    _ = try await Subprocess.run(
                        .at("/bin/echo"),
                        environment: environment,
                        output: .discarded,
                        backend: vIO.makeBackend()
                    )
                    Issue.record("Expected spawnFailed: \(reason)")
                } catch let error as SubprocessError {
                    #expect(error == SubprocessError(code: .spawnFailed, reason: reason))
                } catch {
                    Issue.record("Wrong error type for \(reason): \(error)")
                }
            }
            await runCase(
                environment: .inherit.updating(["key=": "value"]),
                reason: "Environment key 'key=' must not contain '=' or null bytes.")
            await runCase(
                environment: .inherit.updating(["key\0": "value"]),
                reason: "Environment key 'key\0' must not contain '=' or null bytes.")
            await runCase(
                environment: .inherit.updating(["0key": "value"]),
                reason: "Environment key '0key' must not begin with a digit.")
            await runCase(
                environment: .inherit.updating(["key": "value\0"]),
                reason: "Environment value 'value\0' must not contain null bytes.")
            await runCase(
                environment: .custom([Array("key=va\0lue".utf8)]),
                reason: "Environment entry 'key=va\0lue' must not contain null bytes.")
            await runCase(
                environment: .custom([Array("keyvalue\0".utf8)]),
                reason: "Environment entry 'keyvalue' must contain '='.")
            await runCase(
                environment: .custom([Array("0key=value\0".utf8)]),
                reason: "Environment key '0key' must not begin with a digit.")
        }

        @Test("Upstream newline corpus splits on all eight boundaries")
        func testUpstreamNewlineCorpus() async throws {
            let cases: [(String, [String])] = [
                ("1\n2\n\n3", ["1", "2", "", "3"]),
                ("a\rb\rc", ["a", "b", "c"]),
                ("a\r\nb", ["a", "b"]),
                ("a\u{0B}b\u{0C}c", ["a", "b", "c"]),
                ("a\u{85}b\u{2028}c\u{2029}d", ["a", "b", "c", "d"]),
                ("no-trailing-newline", ["no-trailing-newline"]),
                ("café\nnaïve", ["café", "naïve"]),
                ("100°C", ["100°C"]),
            ]
            for (text, expected) in cases {
                let vIO = VirtualIO()
                vIO.registerStdin(Array(text.utf8), forPath: "/bin/cat")
                let result = try await Subprocess.run(
                    .at("/bin/cat"),
                    input: .array([]),
                    output: .sequence,
                    error: .discarded,
                    backend: vIO.makeBackend()
                ) { execution in
                    var lines: [String] = []
                    for try await line in execution.standardOutput.lines {
                        lines.append(line)
                    }
                    return lines
                }
                if result.value != expected {
                    Issue.record("Corpus mismatch for \(text.debugDescription): got \(result.value)")
                }
            }
        }

        @Test("Upstream custom separators split NUL, multi-scalar, multibyte")
        func testUpstreamCustomSeparators() async throws {
            let nul = "\0" as Unicode.Scalar
            let cases: [(String, [Unicode.Scalar], [String])] = [
                ("1\02\03", [nul], ["1", "2", "3"]),
                ("x?y:z", ["?" as Unicode.Scalar, ":" as Unicode.Scalar], ["x", "y", "z"]),
                ("a•b", ["•" as Unicode.Scalar], ["a", "b"]),
            ]
            for (text, scalars, expected) in cases {
                let vIO = VirtualIO()
                vIO.registerStdin(Array(text.utf8), forPath: "/bin/cat")
                let result = try await Subprocess.run(
                    .at("/bin/cat"),
                    input: .array([]),
                    output: .sequence,
                    error: .discarded,
                    backend: vIO.makeBackend()
                ) { execution in
                    var lines: [String] = []
                    for try await line in execution.standardOutput.lines(
                        using: .unicodeScalarSequence(scalars)
                    ) {
                        lines.append(line)
                    }
                    return lines
                }
                if result.value != expected {
                    Issue.record("Separator mismatch for \(text.debugDescription): got \(result.value)")
                }
            }
        }

        @Test("Streaming stdout and stderr concurrently")
        func testStreamingBothStreams() async throws {
            let vIO = VirtualIO()
            vIO.registerProcessHandler(path: "/bin/duet_probe") { io, _, _, _, stdoutFd, stderrFd in
                writeText("out1\n", to: stdoutFd, on: io)
                writeText("err1\n", to: stderrFd, on: io)
                return 0
            }
            let result = try await Subprocess.run(
                .at("/bin/duet_probe"),
                output: .sequence,
                error: .sequence,
                backend: vIO.makeBackend()
            ) { execution in
                var outLines: [String] = []
                for try await line in execution.standardOutput.lines {
                    outLines.append(line)
                }
                var errLines: [String] = []
                for try await line in execution.standardError.lines {
                    errLines.append(line)
                }
                return (outLines, errLines)
            }
            #expect(result.status.isSuccess)
            #expect(result.value.0 == ["out1"])
            #expect(result.value.1 == ["err1"])
        }

        @Test("Streaming stdout while capturing stderr")
        func testStreamingOutputCapturedError() async throws {
            let vIO = VirtualIO()
            vIO.registerProcessHandler(path: "/bin/duet_probe") { io, _, _, _, stdoutFd, stderrFd in
                writeText("out1\n", to: stdoutFd, on: io)
                writeText("e1\n", to: stderrFd, on: io)
                return 0
            }
            let result = try await Subprocess.run(
                .at("/bin/duet_probe"),
                output: .sequence,
                error: .string,
                backend: vIO.makeBackend()
            ) { execution in
                var outLines: [String] = []
                for try await line in execution.standardOutput.lines {
                    outLines.append(line)
                }
                return outLines
            }
            #expect(result.status.isSuccess)
            #expect(result.value == ["out1"])
            #expect(result.standardError == "e1\n")
        }

        struct BodyError: Error {}

        @Test("Throwing body propagates and tears down")
        func testBodyClosureThrows() async throws {
            let vIO = VirtualIO()
            let backend = vIO.makeBackend()
            do {
                _ = try await Subprocess.run(
                    .at("/bin/echo"),
                    arguments: ["x"],
                    output: .discarded,
                    error: .discarded,
                    backend: backend
                ) { _ in
                    throw BodyError()
                }
                Issue.record("Expected BodyError to propagate")
            } catch is BodyError {
            } catch {
                Issue.record("Wrong error type: \(error)")
            }
            #expect(vIO.processes.isEmpty)
        }

        @Test("Throwing body with open writer finishes without hang")
        func testBodyThrowsWithWriter() async throws {
            let vIO = VirtualIO()
            let backend = vIO.makeBackend()
            do {
                _ = try await Subprocess.run(
                    .at("/bin/echo"),
                    arguments: ["x"],
                    input: .inputWriter,
                    output: .discarded,
                    error: .discarded,
                    backend: backend
                ) { execution in
                    _ = try await execution.standardInputWriter.write(Array("partial".utf8))
                    throw BodyError()
                }
                Issue.record("Expected BodyError to propagate")
            } catch is BodyError {
            } catch {
                Issue.record("Wrong error type: \(error)")
            }
            #expect(vIO.processes.isEmpty)
        }

        @Test("Combined error output merges stderr into stdout")
        func testCombinedErrorOutputMerges() async throws {
            for platform in [VirtualIO.SimulatedPlatform.darwin, .linux] {
                let vIO = VirtualIO(platform: platform)
                vIO.registerProcessHandler(path: "/bin/both_probe") { io, _, _, _, stdoutFd, stderrFd in
                    writeText("out-line\n", to: stdoutFd, on: io)
                    writeText("err-line\n", to: stderrFd, on: io)
                    return 0
                }
                let result = try await Subprocess.run(
                    .at("/bin/both_probe"),
                    output: .bytes,
                    error: .combinedWithOutput,
                    backend: vIO.makeBackend()
                )
                #expect(result.status.isSuccess)
                // Same pipe, single-threaded handler: write order is preserved.
                #expect(result.standardOutput == Array("out-line\nerr-line\n".utf8))
            }
        }

        @Test("Async capture throws outputLimitExceeded past the limit")
        func testOutputLimitExceeded() async throws {
            let vIO = VirtualIO()
            let backend = vIO.makeBackend()
            // Exactly at the limit: collected normally.
            let exact = try await Subprocess.run(
                .at("/bin/echo"),
                arguments: ["1234567"],
                output: .bytes(limit: 8),
                error: .discarded,
                backend: backend
            )
            #expect(exact.status.isSuccess)
            #expect(exact.standardOutput == Array("1234567\n".utf8))
            // One byte over: throws with the limit code.
            do {
                _ = try await Subprocess.run(
                    .at("/bin/echo"),
                    arguments: ["12345678"],
                    output: .bytes(limit: 8),
                    error: .discarded,
                    backend: backend
                )
                Issue.record("Expected outputLimitExceeded for 9 bytes over limit 8")
            } catch let error as SubprocessError {
                #expect(error.code == .outputLimitExceeded)
            }
        }

        @Test("Combined error output with discarded stdout exits cleanly")
        func testCombinedErrorOutputDiscarded() async throws {
            let vIO = VirtualIO()
            vIO.registerProcessHandler(path: "/bin/both_probe") { _, _, _, _, _, _ in 0 }
            let result = try await Subprocess.run(
                .at("/bin/both_probe"),
                output: .discarded,
                error: .combinedWithOutput,
                backend: vIO.makeBackend()
            )
            #expect(result.status.isSuccess)
        }

        @Test("Async run uses inline-buffer working directory across await")
        func testAsyncRunPathBufferWorkdir() async throws {
            // The owned buffer crosses the suspension point freely — the
            // shape PathSpan cannot take. Built sync, consumed async.
            let workdir = PathBuffer<64>("/tmp")
            let config = Configuration(
                executable: .at("/bin/echo"),
                arguments: ["async", "buffer"],
                workingDirectory: workdir
            )
            #expect(config.workingDirectory == "/tmp")
            let result = try await Subprocess.run(
                config,
                output: .string(limit: 1024),
                error: .discarded
            )
            #expect(result.status == .exited(0))
            #expect(result.standardOutput.trimmingCharacters(in: .whitespacesAndNewlines) == "async buffer")
        }

        @Test("lines(using:) splits on a custom scalar across chunk boundaries")
        func testLinesUsingCustomSeparator() async throws {
            let vIO = VirtualIO()
            vIO.registerProcessHandler(path: "/bin/records_probe") { io, _, _, _, stdoutFd, _ in
                if stdoutFd >= 0 {
                    // No trailing separator: last field exercises the EOF remainder path.
                    // Loop like the builtins: maxChunkSize shortens writes too.
                    let text = "alpha\u{1E}beta\u{1E}gamma"
                    let bytes = Array(text.utf8)
                    bytes.withUnsafeBytes { raw in
                        guard let base = raw.baseAddress else { return }
                        var done = 0
                        while done < raw.count {
                            let n = io.write(fd: stdoutFd, buf: base.advanced(by: done), count: raw.count - done)
                            if n <= 0 { break }
                            done += n
                        }
                    }
                }
                return 0
            }
            vIO.maxChunkSize = 3
            let result = try await Subprocess.run(
                .at("/bin/records_probe"),
                output: .sequence,
                error: .discarded,
                backend: vIO.makeBackend()
            ) { execution in
                var lines: [String] = []
                for try await line in execution.standardOutput.lines(
                    using: .unicodeScalarSequence(["\u{1E}"])
                ) {
                    lines.append(line)
                }
                return lines
            }
            #expect(result.status.isSuccess)
            #expect(result.value == ["alpha", "beta", "gamma"])
        }

        @Test("lines(using:) matches multi-byte scalars among alternatives")
        func testLinesUsingMultibyteSeparator() async throws {
            let vIO = VirtualIO()
            vIO.registerProcessHandler(path: "/bin/multi_probe") { io, _, _, _, stdoutFd, _ in
                // U+2028 is 3 UTF-8 bytes; "a" splits ASCII, U+2028 splits the rest.
                writeText("xaby\u{2028}z", to: stdoutFd, on: io)
                return 0
            }
            let result = try await Subprocess.run(
                .at("/bin/multi_probe"),
                output: .sequence,
                error: .discarded,
                backend: vIO.makeBackend()
            ) { execution in
                var lines: [String] = []
                let separator: Core::AsyncLineSequence.Separator = .unicodeScalarSequence([
                    "a" as Unicode.Scalar, "\u{2028}" as Unicode.Scalar,
                ])
                for try await line in execution.standardOutput.lines(using: separator) {
                    lines.append(line)
                }
                return lines
            }
            #expect(result.status.isSuccess)
            #expect(result.value == ["x", "by", "z"])
        }
    }

#endif
