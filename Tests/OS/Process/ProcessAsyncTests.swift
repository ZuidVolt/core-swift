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
    }

#endif
