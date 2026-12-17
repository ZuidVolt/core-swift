#if Process
    // Sources/Core/OS/Process/API.swift

    import CoreCxx

    #if !Embedded

        extension Subprocess {
            /// Runs a subprocess asynchronously and collects its output.
            ///
            /// Direct analog to `swift-subprocess`'s `Subprocess.run(...)`.
            @diagnose(
                UntypedThrows, as: ignored,
                reason: "Heterogeneous async errors (spawn IO, cancellation, domain); untyped by design")
            public static func run<
                Input: InputProtocol,
                Output: OutputProtocol,
                Error: ErrorOutputProtocol
            >(
                _ configuration: Configuration,
                input: Input = .none,
                output: Output,
                error: Error = .discarded,
                allocator: Allocator = .default,
                backend: IO.Backend = FS.File.backend
            ) async throws -> ExecutionResult<Void, Output, Error> {
                try await run(
                    configuration, input: input, output: output, error: error, allocator: allocator, backend: backend
                ) { _ in
                    ()
                }
            }

            /// Runs an executable asynchronously with the given arguments and collects its output.
            @diagnose(
                UntypedThrows, as: ignored,
                reason: "Heterogeneous async errors (spawn IO, cancellation, domain); untyped by design")
            public static func run<
                Input: InputProtocol,
                Output: OutputProtocol,
                Error: ErrorOutputProtocol
            >(
                _ executable: Executable,
                arguments: Arguments = [],
                environment: Environment = .inherit,
                workingDirectory: String? = nil,
                platformOptions: PlatformOptions = PlatformOptions(),
                preparation: ProcessPreparation? = nil,
                input: Input = .none,
                output: Output,
                error: Error = .discarded,
                allocator: Allocator = .default,
                backend: IO.Backend = FS.File.backend
            ) async throws -> ExecutionResult<Void, Output, Error> {
                let config = Configuration(
                    executable: executable,
                    arguments: arguments,
                    environment: environment,
                    workingDirectory: workingDirectory,
                    platformOptions: platformOptions,
                    preparation: preparation
                )
                return try await run(
                    config, input: input, output: output, error: error, allocator: allocator, backend: backend)
            }

            /// Runs an executable asynchronously with span-typed standard input.
            ///
            /// The span is borrowed for the call and written before the run
            /// completes; like upstream, this routes through `CustomWriteInput`.
            @diagnose(
                UntypedThrows, as: ignored,
                reason: "Heterogeneous async errors (spawn IO, cancellation, domain); untyped by design")
            public static func run<Output: OutputProtocol, Error: ErrorOutputProtocol>(
                _ executable: Executable,
                arguments: Arguments = [],
                environment: Environment = .inherit,
                workingDirectory: String? = nil,
                platformOptions: PlatformOptions = PlatformOptions(),
                preparation: ProcessPreparation? = nil,
                input: borrowing ByteSpan,
                output: Output,
                error: Error = .discarded,
                allocator: Allocator = .default,
                backend: IO.Backend = FS.File.backend
            ) async throws -> ExecutionResult<Void, Output, Error> {
                let configuration = Configuration(
                    executable: executable,
                    arguments: arguments,
                    environment: environment,
                    workingDirectory: workingDirectory,
                    platformOptions: platformOptions,
                    preparation: preparation
                )
                return try await run(
                    configuration,
                    input: input,
                    output: output,
                    error: error,
                    allocator: allocator,
                    backend: backend
                )
            }

            /// Runs a subprocess with span-typed standard input.
            ///
            /// The span is borrowed for the call and written before the run
            /// completes; like upstream, this routes through `CustomWriteInput`.
            @diagnose(
                UntypedThrows, as: ignored,
                reason: "Heterogeneous async errors (spawn IO, cancellation, domain); untyped by design")
            public static func run<Output: OutputProtocol, Error: ErrorOutputProtocol>(
                _ configuration: Configuration,
                input: borrowing ByteSpan,
                output: Output,
                error: Error = .discarded,
                allocator: Allocator = .default,
                backend: IO.Backend = FS.File.backend
            ) async throws -> ExecutionResult<Void, Output, Error> {
                try await run(
                    configuration,
                    input: CustomWriteInput(),
                    output: output,
                    error: error,
                    allocator: allocator,
                    backend: backend
                ) { execution in
                    _ = try await execution.standardInputWriter.write(input)
                    try execution.standardInputWriter.finish()
                }
            }

            /// Runs an executable asynchronously with the given arguments and collects its output.
            ///
            /// NOTE: there is deliberately no `workingDirectory: PathBuffer<N>`
            /// overload here. Value-generic inference does not resolve inside this
            /// overload set on the current toolchain (no async value-generic
            /// function resolves anywhere in the codebase), and `borrowing
            /// PathSpan` cannot cross suspension points — so span-flavored async
            /// working directories compose through a sync-built `Configuration`
            /// (see `Configuration.init(workingDirectory:)`), whose owned values
            /// cross `await` freely.
            @diagnose(
                UntypedThrows, as: ignored,
                reason: "Heterogeneous async errors (spawn IO, cancellation, domain); untyped by design")
            public static func run<
                Input: InputProtocol,
                Output: OutputProtocol,
                Error: ErrorOutputProtocol
            >(
                executable: Executable,
                arguments: Arguments = [],
                environment: Environment = .inherit,
                workingDirectory: String? = nil,
                platformOptions: PlatformOptions = PlatformOptions(),
                preparation: ProcessPreparation? = nil,
                input: Input = .none,
                output: Output,
                error: Error = .discarded,
                allocator: Allocator = .default,
                backend: IO.Backend = FS.File.backend
            ) async throws -> ExecutionResult<Void, Output, Error> {
                try await run(
                    executable,
                    arguments: arguments,
                    environment: environment,
                    workingDirectory: workingDirectory,
                    platformOptions: platformOptions,
                    preparation: preparation,
                    input: input,
                    output: output,
                    error: error,
                    allocator: allocator,
                    backend: backend
                )
            }

            /// Runs an executable asynchronously with a body closure interacting with the execution.
            @diagnose(
                UntypedThrows, as: ignored,
                reason: "Heterogeneous async errors (spawn IO, cancellation, domain); untyped by design")
            public static func run<
                Result: ~Copyable,
                Input: InputProtocol,
                Output: OutputProtocol,
                Error: ErrorOutputProtocol
            >(
                executable: Executable,
                arguments: Arguments = [],
                environment: Environment = .inherit,
                workingDirectory: String? = nil,
                platformOptions: PlatformOptions = PlatformOptions(),
                preparation: ProcessPreparation? = nil,
                input: Input,
                output: Output,
                error: Error,
                allocator: Allocator = .default,
                backend: IO.Backend = FS.File.backend,
                body: (Execution<Input, Output, Error>) async throws -> Result
            ) async throws -> ExecutionResult<Result, Output, Error> {
                let config = Configuration(
                    executable: executable,
                    arguments: arguments,
                    environment: environment,
                    workingDirectory: workingDirectory,
                    platformOptions: platformOptions,
                    preparation: preparation
                )
                return try await run(
                    config,
                    input: input,
                    output: output,
                    error: error,
                    allocator: allocator,
                    backend: backend,
                    body: body
                )
            }

            /// Runs an executable asynchronously with a body closure (defaulting input to .none).
            @diagnose(
                UntypedThrows, as: ignored,
                reason: "Heterogeneous async errors (spawn IO, cancellation, domain); untyped by design")
            public static func run<
                Result: ~Copyable,
                Output: OutputProtocol,
                Error: ErrorOutputProtocol
            >(
                executable: Executable,
                arguments: Arguments = [],
                environment: Environment = .inherit,
                workingDirectory: String? = nil,
                platformOptions: PlatformOptions = PlatformOptions(),
                preparation: ProcessPreparation? = nil,
                output: Output,
                error: Error,
                allocator: Allocator = .default,
                backend: IO.Backend = FS.File.backend,
                body: (Execution<NoInput, Output, Error>) async throws -> Result
            ) async throws -> ExecutionResult<Result, Output, Error> {
                try await run(
                    executable: executable,
                    arguments: arguments,
                    environment: environment,
                    workingDirectory: workingDirectory,
                    platformOptions: platformOptions,
                    preparation: preparation,
                    input: .none,
                    output: output,
                    error: error,
                    allocator: allocator,
                    backend: backend,
                    body: body
                )
            }

            /// Runs an executable asynchronously with a body closure interacting with the execution.
            @diagnose(
                UntypedThrows, as: ignored,
                reason: "Heterogeneous async errors (spawn IO, cancellation, domain); untyped by design")
            public static func run<
                Result: ~Copyable,
                Input: InputProtocol,
                Output: OutputProtocol,
                Error: ErrorOutputProtocol
            >(
                _ executable: Executable,
                arguments: Arguments = [],
                environment: Environment = .inherit,
                workingDirectory: String? = nil,
                platformOptions: PlatformOptions = PlatformOptions(),
                preparation: ProcessPreparation? = nil,
                input: Input,
                output: Output,
                error: Error,
                allocator: Allocator = .default,
                backend: IO.Backend = FS.File.backend,
                body: (Execution<Input, Output, Error>) async throws -> Result
            ) async throws -> ExecutionResult<Result, Output, Error> {
                try await run(
                    executable: executable,
                    arguments: arguments,
                    environment: environment,
                    workingDirectory: workingDirectory,
                    platformOptions: platformOptions,
                    preparation: preparation,
                    input: input,
                    output: output,
                    error: error,
                    allocator: allocator,
                    backend: backend,
                    body: body
                )
            }

            /// Runs an executable asynchronously with a body closure (defaulting input to .none).
            @diagnose(
                UntypedThrows, as: ignored,
                reason: "Heterogeneous async errors (spawn IO, cancellation, domain); untyped by design")
            public static func run<
                Result: ~Copyable,
                Output: OutputProtocol,
                Error: ErrorOutputProtocol
            >(
                _ executable: Executable,
                arguments: Arguments = [],
                environment: Environment = .inherit,
                workingDirectory: String? = nil,
                platformOptions: PlatformOptions = PlatformOptions(),
                preparation: ProcessPreparation? = nil,
                output: Output,
                error: Error,
                allocator: Allocator = .default,
                backend: IO.Backend = FS.File.backend,
                body: (Execution<NoInput, Output, Error>) async throws -> Result
            ) async throws -> ExecutionResult<Result, Output, Error> {
                try await run(
                    executable: executable,
                    arguments: arguments,
                    environment: environment,
                    workingDirectory: workingDirectory,
                    platformOptions: platformOptions,
                    preparation: preparation,
                    input: .none,
                    output: output,
                    error: error,
                    allocator: allocator,
                    backend: backend,
                    body: body
                )
            }

            /// Runs a subprocess asynchronously and allows a closure to interact with it while running.
            ///
            /// One-shot contract: the subprocess must terminate before this method
            /// returns — `body` runs concurrently with the child, then collection
            /// drains and `wait()` reaps it. A persistent stdio server (language
            /// servers, REPLs, ACP adapters) never self-exits, so awaiting one
            /// here hangs by design; supervise such children with `spawn` plus
            /// `takeStdin`/`takeStdout`, explicit signaling, and `wait()` instead.
            ///
            /// - Parameter allocator: Staging allocator for spawn packing and output
            ///   capture. The stdout/stderr collectors run concurrently: this allocator
            ///   must be thread-safe (e.g. `.system`) when both streams are captured.
            ///   Arena-backed allocators are safe for `runSync` and single-stream capture.
            @diagnose(
                UntypedThrows, as: ignored,
                reason: "Heterogeneous async errors (spawn IO, cancellation, domain); untyped by design")
            @diagnose(
                ExistentialType, as: ignored, reason: "Task-group handles fixed by structured-concurrency API shape")
            public static func run<
                Result: ~Copyable,
                Input: InputProtocol,
                Output: OutputProtocol,
                Error: ErrorOutputProtocol
            >(
                _ configuration: Configuration,
                input: Input,
                output: Output,
                error: Error,
                allocator: Allocator = .default,
                backend: IO.Backend = FS.File.backend,
                body: (Execution<Input, Output, Error>) async throws -> Result
            ) async throws -> ExecutionResult<Result, Output, Error> {
                let allocator = configuration.effectiveAllocator(allocator)
                // Environment validation first: exact SubprocessError parity
                // (spawnFailed + upstream reason strings) for async callers.
                try configuration.environment.validate()
                // CustomWriteInput owns the writer lifecycle itself (the body
                // closure writes); auto-finishing in the feeder would race it.
                let bodyOwnsStdin = input is CustomWriteInput
                // 1. Determine standard redirections
                // (The `...IsPipe` flags mirror the .pipe arms below: only
                // spawn-created pipes get flipped non-blocking later. Never
                // mutate caller-owned .file descriptors.)
                let stdinIsPipe = !(input is NoInput) && !(input is FileDescriptorInput)
                var stdinRedir: Redirection = .inherit
                if input is NoInput {
                    stdinRedir = .null
                } else if let fdInput = input as? FileDescriptorInput {
                    let file = FS.File(raw: fdInput.rawFd)
                    stdinRedir = .file(file)
                } else {
                    stdinRedir = .pipe
                }

                var stdoutRedir: Redirection = .inherit
                let stdoutIsPipe = !(output is DiscardedOutput) && !(output is FileDescriptorOutput)
                if output is DiscardedOutput {
                    stdoutRedir = .null
                } else if let fdOutput = output as? FileDescriptorOutput {
                    let file = FS.File(raw: fdOutput.rawFd)
                    stdoutRedir = .file(file)
                } else {
                    stdoutRedir = .pipe
                }

                var stderrRedir: Redirection = .inherit
                let stderrIsPipe =
                    !(error is DiscardedOutput) && !(error is CombinedErrorOutput) && !(error is FileDescriptorOutput)
                if error is DiscardedOutput {
                    stderrRedir = .null
                } else if error is CombinedErrorOutput {
                    stderrRedir = .mergeIntoStdout
                } else if let fdError = error as? FileDescriptorOutput {
                    let file = FS.File(raw: fdError.rawFd)
                    stderrRedir = .file(file)
                } else {
                    stderrRedir = .pipe
                }

                // 2. Spawn child process
                var child = try Self.spawn(
                    configuration,
                    stdin: stdinRedir,
                    stdout: stdoutRedir,
                    stderr: stderrRedir,
                    allocator: allocator,
                    backend: backend
                )

                // 3. Prepare handles
                var stdinWriter: StandardInputWriter?
                if let stdinPipe = child.takeStdin() {
                    let rawFd = stdinPipe.release()
                    // Non-blocking parent ends only: children keep blocking fds.
                    // Gated on spawn-created pipes so caller-owned .file
                    // descriptors are never mutated. Failing fast (rather than
                    // silently blocking) keeps the async capture contract — and
                    // its cancellation — intact.
                    if stdinIsPipe, backend.setNonBlocking(rawFd, 1) != 0 {
                        _ = backend.close(rawFd)
                        throw backend.lastError()
                    }
                    stdinWriter = StandardInputWriter(rawFd: rawFd, backend: backend)
                }

                var stdoutFd: Int32? = child.takeStdout()?.release()
                if let fd = stdoutFd, stdoutIsPipe, backend.setNonBlocking(fd, 1) != 0 {
                    _ = backend.close(fd)
                    stdoutFd = nil
                    throw backend.lastError()
                }
                var stderrFd: Int32? = child.takeStderr()?.release()
                if let fd = stderrFd, stderrIsPipe, backend.setNonBlocking(fd, 1) != 0 {
                    _ = backend.close(fd)
                    stderrFd = nil
                    throw backend.lastError()
                }

                let stdoutSeq: SubprocessOutputSequence?
                if let outFd = stdoutFd, output is SequenceOutput {
                    stdoutSeq = SubprocessOutputSequence(rawFd: outFd, backend: backend, processIdentifier: child.pid)
                    stdoutFd = nil
                } else {
                    stdoutSeq = nil
                }

                let stderrSeq: SubprocessOutputSequence?
                if let errFd = stderrFd, error is SequenceOutput {
                    stderrSeq = SubprocessOutputSequence(rawFd: errFd, backend: backend, processIdentifier: child.pid)
                    stderrFd = nil
                } else {
                    stderrSeq = nil
                }

                let execution = Execution<Input, Output, Error>(
                    processIdentifier: child.pid,
                    backend: backend,
                    inputWriter: stdinWriter,
                    outputStream: stdoutSeq,
                    errorStream: stderrSeq
                )

                var resultBox: Result?
                var stdoutValue: Output.OutputType?
                var stderrValue: Error.OutputType?

                // Teardown must race the unwind, not follow it: capture tasks can
                // block on pipes that EOF only once the child dies, so a
                // sequential post-unwind teardown (e.g. SE-0493 async defer)
                // deadlocks behind the gather loop it is supposed to unblock.
                // Two mechanisms, mirroring swift-subprocess: the body catch
                // below tears down inline on throw (kill unblocks readers via
                // EOF/EPIPE before the gather loop runs), and the watcher runs
                // teardown CONCURRENTLY on external cancellation. Never on
                // success (a lingering-but-healthy child must not be killed).
                do {
                    try await withAsyncTaskCleanupHandler {
                        try await withThrowingTaskGroup(of: _TaskResult<Output.OutputType, Error.OutputType>.self) {
                            group in
                            // Feeder task (skipped when the body owns stdin).
                            if let writer = stdinWriter, !bodyOwnsStdin {
                                group.addTask {
                                    do {
                                        try await input.write(with: writer)
                                        try writer.finish()
                                    } catch {
                                        try? writer.finish()
                                    }
                                    return .inputDone
                                }
                            }

                            // Stdout collection task
                            if let outFd = stdoutFd {
                                group.addTask {
                                    defer { _ = backend.close(outFd) }
                                    let captured = try await output.captureOutput(
                                        fromFd: outFd, backend: backend, allocator: allocator)
                                    return .stdoutDone(captured)
                                }
                            }

                            // Stderr collection task
                            if let errFd = stderrFd {
                                group.addTask {
                                    defer { _ = backend.close(errFd) }
                                    let captured = try await error.captureOutput(
                                        fromFd: errFd, backend: backend, allocator: allocator)
                                    return .stderrDone(captured)
                                }
                            }

                            // Execute body closure. On throw, tear down FIRST so the
                            // gather loop below can drain: killing the child EOFs
                            // the pipes (and EPIPEs a wedged feeder), which is
                            // the only thing that unblocks the capture tasks.
                            // Teardown after the drain would deadlock behind it.
                            do {
                                resultBox = try await body(execution)
                            } catch {
                                await execution.teardown(using: configuration.platformOptions.teardownSequence)
                                throw error
                            }
                            if bodyOwnsStdin {
                                // Finish now that body writes are done (mirrors
                                // upstream; idempotent).
                                try? stdinWriter?.finish()
                            }

                            // Gather completed stream outputs
                            for try await taskResult in group {
                                switch taskResult {
                                case .inputDone:
                                    break
                                case .stdoutDone(let res):
                                    stdoutValue = res
                                case .stderrDone(let res):
                                    stderrValue = res
                                }
                            }
                        }
                    } onCleanup: {
                        await execution.teardown(using: configuration.platformOptions.teardownSequence)
                    }
                } catch {
                    if bodyOwnsStdin {
                        try? stdinWriter?.finish()
                    }
                    // Whatever tore the child down (body, cleanup, or a
                    // body-initiated teardown) recorded the reap in the
                    // Execution's shared box; honor it so teardown-then-wait
                    // never double-reaps into ECHILD.
                    _ = try? child.wait(reapedElsewhere: execution.reapedStatus)
                    throw error
                }

                // Wait for child to exit
                let status = try child.wait(reapedElsewhere: execution.reapedStatus)

                guard let closureVal = resultBox else {
                    throw SubprocessError(
                        code: .spawnFailed, underlyingError: nil, reason: "Process body closure did not complete")
                }

                let outResult = try (stdoutValue ?? output.output(from: ByteSpan()))
                let errResult = try (stderrValue ?? error.output(from: ByteSpan()))

                return ExecutionResult(
                    processIdentifier: child.pid,
                    terminationStatus: status,
                    closureResult: closureVal,
                    standardOutput: outResult,
                    standardError: errResult
                )
            }
        }

        @diagnose(
            UntypedThrows, as: ignored,
            reason: "Heterogeneous async errors (spawn IO, cancellation, domain); untyped by design")
        @diagnose(ExistentialType, as: ignored, reason: "Task-group handles fixed by structured-concurrency API shape")
        internal func withAsyncTaskCleanupHandler(
            _ body: () async throws -> Void,
            onCleanup handler: @Sendable @escaping () async -> Void
        ) async throws {
            let (stream, continuation) = AsyncThrowingStream.makeStream(of: Void.self)
            try await withThrowingTaskGroup(
                of: Void.self,
                returning: Void.self
            ) { group in
                group.addTask {
                    do {
                        while true {
                            try await Task.sleep(nanoseconds: 1_000_000_000)
                        }
                    } catch {}
                    continuation.finish(throwing: CancellationError())
                }

                group.addTask {
                    await withUncancelledTask {
                        do {
                            var iterator = stream.makeAsyncIterator()
                            while (try await iterator.next()) != nil {}
                        } catch {
                            await handler()
                        }
                    }
                }

                defer {
                    group.cancelAll()
                }

                do {
                    try await body()
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                    throw error
                }
            }
        }

        private enum _TaskResult<Stdout: Sendable, Stderr: Sendable>: Sendable {
            case inputDone
            case stdoutDone(Stdout)
            case stderrDone(Stderr)
        }

    #endif

#endif
