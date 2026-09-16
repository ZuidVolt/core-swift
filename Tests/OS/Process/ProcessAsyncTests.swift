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
    }

#endif
