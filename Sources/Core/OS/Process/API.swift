// Sources/Core/OS/Process/API.swift

import CoreCxx

#if !Embedded

    extension Process {
        /// Runs a subprocess asynchronously and collects its output.
        ///
        /// Direct analog to `swift-subprocess`'s `Subprocess.run(...)`.
        public static func run<
            Input: InputProtocol,
            Output: OutputProtocol,
            Error: ErrorOutputProtocol
        >(
            _ configuration: Configuration,
            input: Input = .none,
            output: Output,
            error: Error = .discarded,
            backend: IO.Backend = FS.File.backend
        ) async throws -> ExecutionResult<Void, Output, Error> {
            try await run(configuration, input: input, output: output, error: error, backend: backend) { _ in
                ()
            }
        }

        /// Runs an executable asynchronously with the given arguments and collects its output.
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
            input: Input = .none,
            output: Output,
            error: Error = .discarded,
            backend: IO.Backend = FS.File.backend
        ) async throws -> ExecutionResult<Void, Output, Error> {
            let config = Configuration(
                executable: executable,
                arguments: arguments,
                environment: environment,
                workingDirectory: workingDirectory,
                platformOptions: platformOptions
            )
            return try await run(config, input: input, output: output, error: error, backend: backend)
        }

        /// Runs an executable asynchronously with the given arguments and collects its output.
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
            input: Input = .none,
            output: Output,
            error: Error = .discarded,
            backend: IO.Backend = FS.File.backend
        ) async throws -> ExecutionResult<Void, Output, Error> {
            try await run(
                executable,
                arguments: arguments,
                environment: environment,
                workingDirectory: workingDirectory,
                platformOptions: platformOptions,
                input: input,
                output: output,
                error: error,
                backend: backend
            )
        }

        /// Runs an executable asynchronously with a body closure interacting with the execution.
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
            input: Input,
            output: Output,
            error: Error,
            backend: IO.Backend = FS.File.backend,
            body: (Execution<Input, Output, Error>) async throws -> Result
        ) async throws -> ExecutionResult<Result, Output, Error> {
            let config = Configuration(
                executable: executable,
                arguments: arguments,
                environment: environment,
                workingDirectory: workingDirectory,
                platformOptions: platformOptions
            )
            return try await run(
                config,
                input: input,
                output: output,
                error: error,
                backend: backend,
                body: body
            )
        }

        /// Runs an executable asynchronously with a body closure (defaulting input to .none).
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
            output: Output,
            error: Error,
            backend: IO.Backend = FS.File.backend,
            body: (Execution<NoInput, Output, Error>) async throws -> Result
        ) async throws -> ExecutionResult<Result, Output, Error> {
            try await run(
                executable: executable,
                arguments: arguments,
                environment: environment,
                workingDirectory: workingDirectory,
                platformOptions: platformOptions,
                input: .none,
                output: output,
                error: error,
                backend: backend,
                body: body
            )
        }

        /// Runs an executable asynchronously with a body closure interacting with the execution.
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
            input: Input,
            output: Output,
            error: Error,
            backend: IO.Backend = FS.File.backend,
            body: (Execution<Input, Output, Error>) async throws -> Result
        ) async throws -> ExecutionResult<Result, Output, Error> {
            try await run(
                executable: executable,
                arguments: arguments,
                environment: environment,
                workingDirectory: workingDirectory,
                platformOptions: platformOptions,
                input: input,
                output: output,
                error: error,
                backend: backend,
                body: body
            )
        }

        /// Runs an executable asynchronously with a body closure (defaulting input to .none).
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
            output: Output,
            error: Error,
            backend: IO.Backend = FS.File.backend,
            body: (Execution<NoInput, Output, Error>) async throws -> Result
        ) async throws -> ExecutionResult<Result, Output, Error> {
            try await run(
                executable: executable,
                arguments: arguments,
                environment: environment,
                workingDirectory: workingDirectory,
                platformOptions: platformOptions,
                input: .none,
                output: output,
                error: error,
                backend: backend,
                body: body
            )
        }

        /// Runs a subprocess asynchronously and allows a closure to interact with it while running.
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
            backend: IO.Backend = FS.File.backend,
            body: (Execution<Input, Output, Error>) async throws -> Result
        ) async throws -> ExecutionResult<Result, Output, Error> {
            // 1. Determine standard redirections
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
            if output is DiscardedOutput {
                stdoutRedir = .null
            } else if let fdOutput = output as? FileDescriptorOutput {
                let file = FS.File(raw: fdOutput.rawFd)
                stdoutRedir = .file(file)
            } else {
                stdoutRedir = .pipe
            }

            var stderrRedir: Redirection = .inherit
            if error is DiscardedOutput {
                stderrRedir = .null
            } else if error is StandardErrorRedirectOutput {
                stderrRedir = .null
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
                backend: backend
            )

            // 3. Prepare handles
            var stdinWriter: StandardInputWriter?
            if let stdinPipe = child.takeStdin() {
                stdinWriter = StandardInputWriter(rawFd: stdinPipe.release(), backend: backend)
            }

            var stdoutFd: Int32? = child.takeStdout()?.release()
            var stderrFd: Int32? = child.takeStderr()?.release()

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

            // 4. Concurrently run body, input feeder, and stream collectors
            var resultBox: Result?
            var stdoutBytes: [UInt8] = []
            var stderrBytes: [UInt8] = []

            try await withThrowingTaskGroup(of: _TaskResult.self) { group in
                // Feeder task
                if let writer = stdinWriter {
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
                        var collected: [UInt8] = []
                        var chunk = [UInt8](repeating: 0, count: 4_096)
                        while collected.count < output.maxSize {
                            var n = -1
                            var readErr: IO.Error?
                            chunk.withUnsafeMutableBytes { rawBuf in
                                guard let base = rawBuf.baseAddress else { return }
                                let res = backend.read(outFd, base, rawBuf.count)
                                if res >= 0 {
                                    n = res
                                } else {
                                    readErr = IO.Error.fromErrno()
                                }
                            }
                            if n >= 0 {
                                if n == 0 { break }
                                let toTake = min(n, output.maxSize - collected.count)
                                collected.append(contentsOf: chunk[0..<toTake])
                                continue
                            }
                            if let err = readErr {
                                if err == .interrupted { continue }
                                if err == .wouldBlock {
                                    let driver = IO.Reactor.Driver.current ?? IO.Reactor.Driver.shared
                                    try await driver.waitForRead(fd: outFd)
                                    continue
                                }
                                break
                            }
                        }
                        return .stdoutDone(collected)
                    }
                }

                // Stderr collection task
                if let errFd = stderrFd {
                    group.addTask {
                        defer { _ = backend.close(errFd) }
                        var collected: [UInt8] = []
                        var chunk = [UInt8](repeating: 0, count: 4_096)
                        while collected.count < error.maxSize {
                            var n = -1
                            var readErr: IO.Error?
                            chunk.withUnsafeMutableBytes { rawBuf in
                                guard let base = rawBuf.baseAddress else { return }
                                let res = backend.read(errFd, base, rawBuf.count)
                                if res >= 0 {
                                    n = res
                                } else {
                                    readErr = IO.Error.fromErrno()
                                }
                            }
                            if n >= 0 {
                                if n == 0 { break }
                                let toTake = min(n, error.maxSize - collected.count)
                                collected.append(contentsOf: chunk[0..<toTake])
                                continue
                            }
                            if let err = readErr {
                                if err == .interrupted { continue }
                                if err == .wouldBlock {
                                    let driver = IO.Reactor.Driver.current ?? IO.Reactor.Driver.shared
                                    try await driver.waitForRead(fd: errFd)
                                    continue
                                }
                                break
                            }
                        }
                        return .stderrDone(collected)
                    }
                }

                // Execute body closure
                resultBox = try await body(execution)

                // Gather completed stream outputs
                for try await taskResult in group {
                    switch taskResult {
                    case .inputDone:
                        break
                    case .stdoutDone(let bytes):
                        stdoutBytes = bytes
                    case .stderrDone(let bytes):
                        stderrBytes = bytes
                    }
                }
            }

            // Wait for child to exit
            let status = try child.wait()

            let outResult = try output.output(from: stdoutBytes)
            let errResult = try error.output(from: stderrBytes)

            guard let closureVal = resultBox else {
                throw SubprocessError(
                    code: .spawnFailed, underlyingError: nil, reason: "Process body closure did not complete")
            }

            return ExecutionResult(
                processIdentifier: child.pid,
                terminationStatus: status,
                closureResult: closureVal,
                standardOutput: outResult,
                standardError: errResult
            )
        }
    }

    private enum _TaskResult: Sendable {
        case inputDone
        case stdoutDone([UInt8])
        case stderrDone([UInt8])
    }

#endif
