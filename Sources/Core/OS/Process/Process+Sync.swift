#if Process
    // Sources/Core/OS/Process/Process+Sync.swift

    #if !Embedded

        import CoreCxx

        extension Subprocess {
            /// Runs a process synchronously to completion, capturing standard output and standard error.
            ///
            /// This function is freestanding and fully Embedded Swift compliant, requiring no Swift
            /// Concurrency runtime, task groups, or background dispatch threads.
            ///
            /// - Parameters:
            ///   - configuration: The execution configuration (executable, arguments, environment, cwd).
            ///   - stdin: The redirection for standard input (defaults to `.null`).
            ///   - stdout: The redirection for standard output (defaults to `.pipe`).
            ///   - stderr: The redirection for standard error (defaults to `.pipe`).
            ///   - maxOutputBytes: Maximum output bytes to capture before truncating (defaults to 128 KB).
            /// - Returns: A `SyncExecutionResult` containing the exit status and captured outputs.
            public static func runSync(
                _ configuration: Configuration,
                stdin: consuming Redirection = .null,
                stdout: consuming Redirection = .pipe,
                stderr: consuming Redirection = .pipe,
                maxOutputBytes: Int = 128 * 1_024,
                allocator: Allocator = .default,
                backend: IO.Backend = FS.File.backend,
                deadline: Instant? = nil,
                isCancelled: () -> Bool = { false }
            ) throws(IO.Error) -> SyncExecutionResult {
                // Piped stdin on a host backend is never written nor closed
                // during a sync drain, so a child reading stdin would block
                // forever: fail fast. VirtualIO backends may pre-stage stdin
                // (registerStdin), so the check is host-only.
                let stdinRedir = try Self.resolveSyncStdin(stdin, backend: backend)
                let allocator = configuration.effectiveAllocator(allocator)
                var child = try Self.spawn(
                    configuration,
                    stdin: stdinRedir,
                    stdout: stdout,
                    stderr: stderr,
                    allocator: allocator,
                    backend: backend
                )

                return try Self.runSyncDraining(
                    &child,
                    backend: backend,
                    maxOutputBytes: maxOutputBytes,
                    allocator: allocator,
                    teardownSequence: configuration.platformOptions.teardownSequence,
                    deadline: deadline,
                    isCancelled: isCancelled
                )
            }

            /// Drains a spawned child to completion: piped stdout, piped stderr, wait,
            /// result construction. Shared tail of every `runSync` overload.
            /// Checks `isCancelled` and `deadline` every pass; on abort the child
            /// is torn down (kill-guaranteed) and reaped before rethrowing.
            static func runSyncDraining(
                _ child: inout ChildProcess,
                backend: IO.Backend,
                maxOutputBytes: Int,
                allocator: Allocator,
                teardownSequence: [TeardownStep] = [],
                deadline: Instant? = nil,
                isCancelled: () -> Bool = { false }
            ) throws(IO.Error) -> SyncExecutionResult {
                let outBytes: [UInt8]
                let errBytes: [UInt8]
                do {
                    (outBytes, errBytes) = try Self.drainChildSync(
                        &child, backend: backend, maxOutputBytes: maxOutputBytes, allocator: allocator,
                        deadline: deadline, isCancelled: isCancelled)
                } catch {
                    // Never leave a child behind an error: terminate() runs the
                    // kill-guaranteed teardown and reaps (ECHILD-safe via wait()).
                    _ = try? child.terminate(using: teardownSequence)
                    throw error
                }
                // Wait-with-teardown: lingering children run the sequence, then wait.
                // Empty sequences no-op inside teardownSync — the fast path is one peek.
                child.teardownSync(using: teardownSequence)
                let status = try child.wait()
                return SyncExecutionResult(
                    processIdentifier: child.pid,
                    terminationStatus: status,
                    standardOutput: outBytes,
                    standardError: errBytes
                )
            }

            /// Drains a spawned child into caller-provided stack buffers, then waits.
            /// Truncates silently at capacity (mirrors `maxOutputBytes`). Zero heap allocation.
            /// Same per-pass cancel/deadline contract as `runSyncDraining`.
            static func runSyncDrainingBounded<let OutCap: Int, let ErrCap: Int>(
                _ child: inout ChildProcess,
                stdoutBuffer: inout InlineByteBuffer<OutCap>,
                stderrBuffer: inout InlineByteBuffer<ErrCap>,
                backend: IO.Backend,
                teardownSequence: [TeardownStep] = [],
                deadline: Instant? = nil,
                isCancelled: () -> Bool = { false }
            ) throws(IO.Error) -> (processIdentifier: Int32, terminationStatus: TerminationStatus) {
                do {
                    try Self.drainChildSyncBounded(
                        &child, stdoutBuffer: &stdoutBuffer, stderrBuffer: &stderrBuffer, backend: backend,
                        deadline: deadline, isCancelled: isCancelled)
                } catch {
                    // Same unwind guarantee as runSyncDraining, via terminate().
                    _ = try? child.terminate(using: teardownSequence)
                    throw error
                }
                child.teardownSync(using: teardownSequence)
                let status = try child.wait()
                return (child.pid, status)
            }

            /// Single non-blocking read attempt for the sync drains.
            ///
            /// Returns the byte count, `.eof`, `.wait` (wouldBlock/interrupted:
            /// silence, the caller sleeps and retries), or `.failure` for any
            /// other error. The failure-as-value shape keeps the caller's stack
            /// chunk closure non-throwing; the drain loop rethrows. Shared by
            /// both sync drains so their EINTR discipline, error identity, and
            /// wouldBlock handling cannot drift apart.
            private enum DrainStep {
                case bytes(Int)
                case eof
                case wait
                case failure(IO.Error)
            }

            private static func drainOnceSync(
                _ rawFd: Int32,
                into chunk: UnsafeMutableRawBufferPointer,
                backend: IO.Backend
            ) -> DrainStep {
                guard let base = chunk.baseAddress, !chunk.isEmpty else { return .wait }
                let r = backend.read(rawFd, base, chunk.count)
                if r > 0 { return .bytes(r) }
                if r == 0 { return .eof }
                let err = backend.lastError()
                if err == .interrupted || err == .wouldBlock { return .wait }
                return .failure(err)
            }

            /// Rejects piped stdin on host backends (nobody writes or closes it
            /// during a sync drain, so a child reading stdin would block forever).
            /// VirtualIO backends may pre-stage stdin (`registerStdin`), so the
            /// check is host-only. Threaded through every direct-spawning sync
            /// overload; the config funnels share it.
            static func resolveSyncStdin(_ stdin: consuming Redirection, backend: IO.Backend) throws(IO.Error)
                -> Redirection {
                switch consume stdin {
                case .pipe where backend.usesHostReactor:
                    throw IO.Error.invalidArgument
                case .pipe:
                    return .pipe
                case .inherit:
                    return .inherit
                case .null:
                    return .null
                case .file(let file):
                    return .file(file)
                case .mergeIntoStdout:
                    return .mergeIntoStdout
                }
            }

            /// Marks a drained fd non-blocking. Failing fast (instead of
            /// silently blocking below) keeps a misconfigured backend loud.
            private static func requireNonBlocking(_ rawFd: Int32, backend: IO.Backend) throws(IO.Error) {
                if backend.setNonBlocking(rawFd, 1) != 0 {
                    throw backend.lastError()
                }
            }

            /// Single interleave engine for the three sync drains. Both fds are
            /// drained in one loop: draining one side to completion first deadlocks
            /// when the child fills the other past the pipe buffer while this side
            /// stays open-but-silent (the ffmpeg shape). Either side stops at its
            /// sink's cap or EOF; a pass with no progress sleeps 10ms.
            ///
            /// The sinks own bytes-vs-cap and EOF policy (truncate, stage,
            /// split lines); cancel and deadline are checked every pass
            /// (`.interrupted` / `.timedOut`).
            /// Sink errors surface as values, not throws: a `try` of a typed-throws
            /// call inside a non-trailing closure literal infers `any Error` and
            /// fails conversion to the parameter's `throws(IO.Error)`, so the
            /// sinks report `IO.Error?` (`nil` = ok) instead.
            private static func drainInterleaved(
                outFd: Int32?,
                errFd: Int32?,
                chunkCapacity: Int,
                backend: IO.Backend,
                deadline: Instant?,
                isCancelled: () -> Bool,
                onOutBytes: (UnsafeRawBufferPointer) -> IO.Error?,
                onOutEof: () -> IO.Error?,
                onErrBytes: (UnsafeRawBufferPointer) -> IO.Error?,
                onErrEof: () -> IO.Error?
            ) throws(IO.Error) {
                if let outFd { try Self.requireNonBlocking(outFd, backend: backend) }
                if let errFd { try Self.requireNonBlocking(errFd, backend: backend) }
                defer {
                    if let outFd { _ = backend.close(outFd) }
                    if let errFd { _ = backend.close(errFd) }
                }
                var outDone = outFd == nil
                var errDone = errFd == nil
                while !outDone || !errDone {
                    if isCancelled() { throw IO.Error.interrupted }
                    if let deadline, Instant.now() >= deadline { throw IO.Error.timedOut }
                    var progressed = false
                    if let outFd, !outDone {
                        var stepErr: IO.Error?
                        let madeProgress = withUnsafeTemporaryAllocation(of: UInt8.self, capacity: chunkCapacity) {
                            chunk in
                            guard let base = chunk.baseAddress else { return false }
                            switch Self.drainOnceSync(
                                outFd, into: UnsafeMutableRawBufferPointer(start: base, count: chunk.count),
                                backend: backend) {
                            case .bytes(let n):
                                if let err = onOutBytes(UnsafeRawBufferPointer(start: base, count: n)) {
                                    stepErr = err
                                    return false
                                }
                                return true
                            case .eof:
                                outDone = true
                                if let err = onOutEof() {
                                    stepErr = err
                                }
                                return false
                            case .wait:
                                return false
                            case .failure(let err):
                                stepErr = err
                                return false
                            }
                        }
                        if let err = stepErr { throw err }
                        progressed = madeProgress
                    }
                    if let errFd, !errDone {
                        var stepErr: IO.Error?
                        let madeProgress = withUnsafeTemporaryAllocation(of: UInt8.self, capacity: chunkCapacity) {
                            chunk in
                            guard let base = chunk.baseAddress else { return false }
                            switch Self.drainOnceSync(
                                errFd, into: UnsafeMutableRawBufferPointer(start: base, count: chunk.count),
                                backend: backend) {
                            case .bytes(let n):
                                if let err = onErrBytes(UnsafeRawBufferPointer(start: base, count: n)) {
                                    stepErr = err
                                    return false
                                }
                                return true
                            case .eof:
                                errDone = true
                                if let err = onErrEof() {
                                    stepErr = err
                                }
                                return false
                            case .wait:
                                return false
                            case .failure(let err):
                                stepErr = err
                                return false
                            }
                        }
                        if let err = stepErr { throw err }
                        progressed = progressed || madeProgress
                    }
                    if !progressed {
                        Clock.sleep(.milliseconds(10))
                    }
                }
            }

            /// Drains piped stdout and stderr concurrently into fixed stack buffers.
            /// Truncates silently at capacity (mirrors `maxOutputBytes`). Zero heap allocation.
            ///
            /// Both fds are drained in one loop: draining stdout to completion
            /// first deadlocks when the child fills stderr past the pipe buffer
            /// while stdout stays open-but-silent (the ffmpeg shape). Either side
            /// stops at capacity or EOF; a pass with no progress sleeps 10ms.
            static func drainChildSyncBounded<let OutCap: Int, let ErrCap: Int>(
                _ child: inout ChildProcess,
                stdoutBuffer: inout InlineByteBuffer<OutCap>,
                stderrBuffer: inout InlineByteBuffer<ErrCap>,
                backend: IO.Backend,
                deadline: Instant?,
                isCancelled: () -> Bool
            ) throws(IO.Error) {
                let outFd = child.takeStdout()?.release()
                let errFd = child.takeStderr()?.release()
                try Self.drainInterleaved(
                    outFd: outFd,
                    errFd: errFd,
                    chunkCapacity: 512,
                    backend: backend,
                    deadline: deadline,
                    isCancelled: isCancelled,
                    onOutBytes: { buf in
                        for i in 0..<min(buf.count, stdoutBuffer.remainingCapacity) {
                            stdoutBuffer.append(buf[i])
                        }
                        return nil
                    },
                    onOutEof: { nil },
                    onErrBytes: { buf in
                        for i in 0..<min(buf.count, stderrBuffer.remainingCapacity) {
                            stderrBuffer.append(buf[i])
                        }
                        return nil
                    },
                    onErrEof: { nil }
                )
            }

            /// Drains piped stdout and stderr concurrently, staging into `allocator`
            /// (no heap `Array` traffic); truncates each stream at maxOutputBytes.
            /// Mirrors async `captureOutput` staging (`IO/Output.swift`): the returned
            /// array is the only heap allocation, matching `BytesOutput` conversion
            /// semantics.
            ///
            /// Both fds are drained in one loop for the same reason as the bounded
            /// drain: sequential stdout-first draining deadlocks on stderr-flooding
            /// children. Either side stops at its cap or EOF; a pass with no
            /// progress sleeps 10ms.
            @diagnose(
                ReturnTypeImplicitCopy, as: ignored, reason: "Collected output must be owned; bridge to owned arrays")
            static func drainChildSync(
                _ child: inout ChildProcess,
                backend: IO.Backend,
                maxOutputBytes: Int,
                allocator: Allocator,
                deadline: Instant?,
                isCancelled: () -> Bool
            ) throws(IO.Error) -> ([UInt8], [UInt8]) {
                let outFd = child.takeStdout()?.release()
                let errFd = child.takeStderr()?.release()
                var collectedOut = List<UInt8>(allocator: allocator)
                var collectedErr = List<UInt8>(allocator: allocator)
                try Self.drainInterleaved(
                    outFd: outFd,
                    errFd: errFd,
                    chunkCapacity: 4_096,
                    backend: backend,
                    deadline: deadline,
                    isCancelled: isCancelled,
                    onOutBytes: { buf in
                        let toTake = min(buf.count, maxOutputBytes - collectedOut.count)
                        collectedOut.append(contentsOf: buf.prefix(toTake))
                        return nil
                    },
                    onOutEof: { nil },
                    onErrBytes: { buf in
                        let toTake = min(buf.count, maxOutputBytes - collectedErr.count)
                        collectedErr.append(contentsOf: buf.prefix(toTake))
                        return nil
                    },
                    onErrEof: { nil }
                )
                let outBytes = collectedOut.withSpan { span in
                    span.withUnsafeBufferPointer { Array($0) }
                }
                let errBytes = collectedErr.withSpan { span in
                    span.withUnsafeBufferPointer { Array($0) }
                }
                return (outBytes, errBytes)
            }

            /// Drains piped stdout and stderr concurrently, delivering complete
            /// lines to the callbacks instead of staging bytes. Checks `deadline`
            /// alongside `isCancelled` every pass (`.timedOut` / `.interrupted`).
            /// Same interleave engine as every sync drain (`drainInterleaved`):
            /// draining stdout first would deadlock when the child fills stderr
            /// past the pipe buffer while stdout stays open-but-silent (the
            /// ffmpeg shape).
            /// Either side stops at EOF; a pass with no progress sleeps 10ms.
            /// Trailing partial lines flush at EOF. Polls `isCancelled` every
            /// pass and throws `.interrupted` promptly (the caller tears down).
            static func drainChildSyncStreaming(
                _ child: inout ChildProcess,
                backend: IO.Backend,
                maxLineLength: Int,
                deadline: Instant?,
                isCancelled: () -> Bool,
                onOutputLine: (String) -> Void,
                onErrorLine: (String) -> Void
            ) throws(IO.Error) {
                let outFd = child.takeStdout()?.release()
                let errFd = child.takeStderr()?.release()
                var outSplitter = SyncLineSplitter()
                var errSplitter = SyncLineSplitter()
                try Self.drainInterleaved(
                    outFd: outFd,
                    errFd: errFd,
                    chunkCapacity: 4_096,
                    backend: backend,
                    deadline: deadline,
                    isCancelled: isCancelled,
                    onOutBytes: { buf in
                        do {
                            for line in try outSplitter.append(buf, maxLineLength: maxLineLength) {
                                onOutputLine(line)
                            }
                        } catch {
                            return error as? IO.Error ?? .ioFailure
                        }
                        return nil
                    },
                    onOutEof: {
                        if let tail = outSplitter.finish() { onOutputLine(tail) }
                        return nil
                    },
                    onErrBytes: { buf in
                        do {
                            for line in try errSplitter.append(buf, maxLineLength: maxLineLength) {
                                onErrorLine(line)
                            }
                        } catch {
                            return error as? IO.Error ?? .ioFailure
                        }
                        return nil
                    },
                    onErrEof: {
                        if let tail = errSplitter.finish() { onErrorLine(tail) }
                        return nil
                    }
                )
            }

            /// Drains a spawned child with line streaming, then teardowns and waits.
            /// On drain failure (including cancellation) the child is torn down
            /// and reaped before rethrowing — never left live behind the error.
            static func runSyncStreamingDraining(
                _ child: inout ChildProcess,
                backend: IO.Backend,
                maxLineLength: Int,
                teardownSequence: [TeardownStep] = [],
                deadline: Instant? = nil,
                isCancelled: () -> Bool,
                onOutputLine: (String) -> Void,
                onErrorLine: (String) -> Void
            ) throws(IO.Error) -> SyncStreamedResult {
                do {
                    try Self.drainChildSyncStreaming(
                        &child, backend: backend, maxLineLength: maxLineLength,
                        deadline: deadline, isCancelled: isCancelled,
                        onOutputLine: onOutputLine, onErrorLine: onErrorLine)
                } catch {
                    // Prompt unwind via terminate(): kill-guaranteed teardown
                    // plus reap, so no live child survives an error.
                    _ = try? child.terminate(using: teardownSequence)
                    throw error
                }
                child.teardownSync(using: teardownSequence)
                let status = try child.wait()
                return SyncStreamedResult(processIdentifier: child.pid, terminationStatus: status)
            }

            /// Runs a process synchronously, streaming standard output and error
            /// as lines to the callbacks while the child runs.
            ///
            /// Sync counterpart to `run` with `.sequence` output: per-line
            /// delivery is live (chunks stream during the run, not at reaping),
            /// with no Concurrency runtime — the drain is the same interleave
            /// loop as `runSync`, so it composes with VirtualIO backends and
            /// virtual clocks deterministically.
            ///
            /// - Parameters:
            ///   - stdin: Piped stdin is rejected (`.invalidArgument`): nobody
            ///     writes it during a sync drain, so a child reading stdin would
            ///     wedge. Use `.null` (or pre-stage input another way).
            ///   - maxLineLength: lines longer than this throw `.noSpace`
            ///     (after teardown) instead of growing without bound.
            ///   - isCancelled: polled every drain pass; on true the child runs
            ///     the teardown sequence and `.interrupted` is thrown.
            public static func runSyncStreaming(
                _ configuration: Configuration,
                stdin: consuming Redirection = .null,
                stdout: consuming Redirection = .pipe,
                stderr: consuming Redirection = .pipe,
                maxLineLength: Int = 65_536,
                allocator: Allocator = .default,
                backend: IO.Backend = FS.File.backend,
                deadline: Instant? = nil,
                isCancelled: () -> Bool = { false },
                onOutputLine: (String) -> Void,
                onErrorLine: (String) -> Void
            ) throws(IO.Error) -> SyncStreamedResult {
                // Fail fast instead of wedging: a piped stdin is never written
                // nor closed during a sync drain, so a child reading stdin
                // on a host backend would block forever. VirtualIO backends
                // may pre-stage stdin, so the check is host-only.
                // `if case` would consume the move-only enum, so switch-consume
                // and rebuild it.
                let stdinRedir = try Self.resolveSyncStdin(stdin, backend: backend)
                let allocator = configuration.effectiveAllocator(allocator)
                var child = try Self.spawn(
                    configuration,
                    stdin: stdinRedir,
                    stdout: stdout,
                    stderr: stderr,
                    allocator: allocator,
                    backend: backend
                )

                return try Self.runSyncStreamingDraining(
                    &child,
                    backend: backend,
                    maxLineLength: maxLineLength,
                    teardownSequence: configuration.platformOptions.teardownSequence,
                    deadline: deadline,
                    isCancelled: isCancelled,
                    onOutputLine: onOutputLine,
                    onErrorLine: onErrorLine
                )
            }

            /// Runs an executable synchronously with line streaming.
            public static func runSyncStreaming(
                executable: Executable,
                arguments: Arguments = [],
                environment: Environment = .inherit,
                workingDirectory: String? = nil,
                platformOptions: PlatformOptions = PlatformOptions(),
                preparation: ProcessPreparation? = nil,
                stdin: consuming Redirection = .null,
                stdout: consuming Redirection = .pipe,
                stderr: consuming Redirection = .pipe,
                maxLineLength: Int = 65_536,
                allocator: Allocator = .default,
                backend: IO.Backend = FS.File.backend,
                isCancelled: () -> Bool = { false },
                onOutputLine: (String) -> Void,
                onErrorLine: (String) -> Void
            ) throws(IO.Error) -> SyncStreamedResult {
                let config = Configuration(
                    executable: executable,
                    arguments: arguments,
                    environment: environment,
                    workingDirectory: workingDirectory,
                    platformOptions: platformOptions,
                    preparation: preparation
                )
                return try runSyncStreaming(
                    config,
                    stdin: stdin,
                    stdout: stdout,
                    stderr: stderr,
                    maxLineLength: maxLineLength,
                    allocator: allocator,
                    backend: backend,
                    isCancelled: isCancelled,
                    onOutputLine: onOutputLine,
                    onErrorLine: onErrorLine
                )
            }

            /// Runs a command by executable name and arguments synchronously with line streaming.
            public static func runSyncStreaming(
                _ executable: String,
                arguments: [String] = [],
                environment: Environment = .inherit,
                workingDirectory: String? = nil,
                platformOptions: PlatformOptions = PlatformOptions(),
                preparation: ProcessPreparation? = nil,
                stdin: consuming Redirection = .null,
                stdout: consuming Redirection = .pipe,
                stderr: consuming Redirection = .pipe,
                maxLineLength: Int = 65_536,
                allocator: Allocator = .default,
                backend: IO.Backend = FS.File.backend,
                isCancelled: () -> Bool = { false },
                onOutputLine: (String) -> Void,
                onErrorLine: (String) -> Void
            ) throws(IO.Error) -> SyncStreamedResult {
                let config = Configuration(
                    executable: .name(executable),
                    arguments: Arguments(arguments),
                    environment: environment,
                    workingDirectory: workingDirectory,
                    platformOptions: platformOptions,
                    preparation: preparation
                )
                return try runSyncStreaming(
                    config,
                    stdin: stdin,
                    stdout: stdout,
                    stderr: stderr,
                    maxLineLength: maxLineLength,
                    allocator: allocator,
                    backend: backend,
                    isCancelled: isCancelled,
                    onOutputLine: onOutputLine,
                    onErrorLine: onErrorLine
                )
            }

            /// Runs a process synchronously with explicit parameters.
            public static func runSync(
                executable: Executable,
                arguments: Arguments = [],
                environment: Environment = .inherit,
                workingDirectory: String? = nil,
                platformOptions: PlatformOptions = PlatformOptions(),
                preparation: ProcessPreparation? = nil,
                stdin: consuming Redirection = .null,
                stdout: consuming Redirection = .pipe,
                stderr: consuming Redirection = .pipe,
                maxOutputBytes: Int = 128 * 1_024,
                allocator: Allocator = .default,
                backend: IO.Backend = FS.File.backend
            ) throws(IO.Error) -> SyncExecutionResult {
                let config = Configuration(
                    executable: executable,
                    arguments: arguments,
                    environment: environment,
                    workingDirectory: workingDirectory,
                    platformOptions: platformOptions,
                    preparation: preparation
                )
                return try runSync(
                    config,
                    stdin: stdin,
                    stdout: stdout,
                    stderr: stderr,
                    maxOutputBytes: maxOutputBytes,
                    allocator: allocator,
                    backend: backend
                )
            }

            /// Runs a process synchronously with a span-typed working directory.
            ///
            /// The span is resolved to an owned `String` immediately (it cannot be
            /// stored); hosted-only like `Executable.at(PathSpan)`.
            public static func runSync(
                executable: Executable,
                arguments: Arguments = [],
                environment: Environment = .inherit,
                workingDirectory: borrowing PathSpan,
                platformOptions: PlatformOptions = PlatformOptions(),
                preparation: ProcessPreparation? = nil,
                stdin: consuming Redirection = .null,
                stdout: consuming Redirection = .pipe,
                stderr: consuming Redirection = .pipe,
                maxOutputBytes: Int = 128 * 1_024,
                allocator: Allocator = .default,
                backend: IO.Backend = FS.File.backend
            ) throws(IO.Error) -> SyncExecutionResult {
                try runSync(
                    executable: executable,
                    arguments: arguments,
                    environment: environment,
                    workingDirectory: workingDirectory.toString(),
                    platformOptions: platformOptions,
                    preparation: preparation,
                    stdin: stdin,
                    stdout: stdout,
                    stderr: stderr,
                    maxOutputBytes: maxOutputBytes,
                    allocator: allocator,
                    backend: backend
                )
            }

            /// Runs a process synchronously with an inline-buffer working directory.
            ///
            /// `PathBuffer` is owned, so unlike `PathSpan` this composes anywhere
            /// (including across suspension points); stored as an owned `String`.
            public static func runSync<let N: Int>(
                executable: Executable,
                arguments: Arguments = [],
                environment: Environment = .inherit,
                workingDirectory: PathBuffer<N>,
                platformOptions: PlatformOptions = PlatformOptions(),
                preparation: ProcessPreparation? = nil,
                stdin: consuming Redirection = .null,
                stdout: consuming Redirection = .pipe,
                stderr: consuming Redirection = .pipe,
                maxOutputBytes: Int = 128 * 1_024,
                allocator: Allocator = .default,
                backend: IO.Backend = FS.File.backend
            ) throws(IO.Error) -> SyncExecutionResult {
                try runSync(
                    executable: executable,
                    arguments: arguments,
                    environment: environment,
                    workingDirectory: workingDirectory.toString(),
                    platformOptions: platformOptions,
                    preparation: preparation,
                    stdin: stdin,
                    stdout: stdout,
                    stderr: stderr,
                    maxOutputBytes: maxOutputBytes,
                    allocator: allocator,
                    backend: backend
                )
            }

            /// Runs a command by executable name and arguments synchronously.
            public static func runSync(
                _ executable: String,
                arguments: [String] = [],
                environment: Environment = .inherit,
                workingDirectory: String? = nil,
                platformOptions: PlatformOptions = PlatformOptions(),
                preparation: ProcessPreparation? = nil,
                stdin: consuming Redirection = .null,
                stdout: consuming Redirection = .pipe,
                stderr: consuming Redirection = .pipe,
                maxOutputBytes: Int = 128 * 1_024,
                allocator: Allocator = .default,
                backend: IO.Backend = FS.File.backend
            ) throws(IO.Error) -> SyncExecutionResult {
                let config = Configuration(
                    executable: .name(executable),
                    arguments: Arguments(arguments),
                    environment: environment,
                    workingDirectory: workingDirectory,
                    platformOptions: platformOptions,
                    preparation: preparation
                )
                return try runSync(
                    config,
                    stdin: stdin,
                    stdout: stdout,
                    stderr: stderr,
                    maxOutputBytes: maxOutputBytes,
                    allocator: allocator,
                    backend: backend
                )
            }

            /// Runs a process synchronously from allocator-backed vectors, borrowing them.
            ///
            /// The vectors stay caller-owned (reusable across spawns); argv/envp are packed
            /// into a single `allocator` block with no heap `String`/`Array` traffic beyond
            /// the vectors themselves.
            public static func runSync(
                executable: Executable,
                arguments args: borrowing OwnedArgs,
                environment env: borrowing OwnedEnv,
                argv0Override: [UInt8]? = nil,
                workingDirectory: String? = nil,
                platformOptions: PlatformOptions = PlatformOptions(),
                preparation: ProcessPreparation? = nil,
                stdin: consuming Redirection = .null,
                stdout: consuming Redirection = .pipe,
                stderr: consuming Redirection = .pipe,
                maxOutputBytes: Int = 128 * 1_024,
                allocator: Allocator = .default,
                backend: IO.Backend = FS.File.backend,
                deadline: Instant? = nil,
                isCancelled: () -> Bool = { false }
            ) throws(IO.Error) -> SyncExecutionResult {
                let stdinRedir = try Self.resolveSyncStdin(stdin, backend: backend)
                var child = try Self.spawn(
                    executable,
                    arguments: args,
                    environment: env,
                    argv0Override: argv0Override,
                    workingDirectory: workingDirectory,
                    platformOptions: platformOptions,
                    preparation: preparation,
                    stdin: stdinRedir,
                    stdout: stdout,
                    stderr: stderr,
                    allocator: allocator,
                    backend: backend
                )

                return try Self.runSyncDraining(
                    &child,
                    backend: backend,
                    maxOutputBytes: maxOutputBytes,
                    allocator: allocator,
                    teardownSequence: platformOptions.teardownSequence,
                    deadline: deadline,
                    isCancelled: isCancelled
                )
            }

            /// Runs a process synchronously, capturing into caller-provided stack buffers.
            ///
            /// Zero heap allocation: output truncates silently at buffer capacity.
            /// Returns the pid alongside the status since output lives in the buffers.
            public static func runSync<let OutCap: Int, let ErrCap: Int>(
                _ configuration: Configuration,
                stdin: consuming Redirection = .null,
                stdout: consuming Redirection = .pipe,
                stderr: consuming Redirection = .pipe,
                stdoutBuffer: inout InlineByteBuffer<OutCap>,
                stderrBuffer: inout InlineByteBuffer<ErrCap>,
                allocator: Allocator = .default,
                backend: IO.Backend = FS.File.backend,
                deadline: Instant? = nil,
                isCancelled: () -> Bool = { false }
            ) throws(IO.Error) -> (processIdentifier: Int32, terminationStatus: TerminationStatus) {
                let stdinRedir = try Self.resolveSyncStdin(stdin, backend: backend)
                var child = try Self.spawn(
                    configuration,
                    stdin: stdinRedir,
                    stdout: stdout,
                    stderr: stderr,
                    allocator: allocator,
                    backend: backend
                )

                return try Self.runSyncDrainingBounded(
                    &child,
                    stdoutBuffer: &stdoutBuffer,
                    stderrBuffer: &stderrBuffer,
                    backend: backend,
                    teardownSequence: configuration.platformOptions.teardownSequence,
                    deadline: deadline,
                    isCancelled: isCancelled
                )
            }

            /// Runs a process synchronously with explicit parameters into stack buffers.
            public static func runSync<let OutCap: Int, let ErrCap: Int>(
                executable: Executable,
                arguments: Arguments = [],
                environment: Environment = .inherit,
                workingDirectory: String? = nil,
                platformOptions: PlatformOptions = PlatformOptions(),
                preparation: ProcessPreparation? = nil,
                stdin: consuming Redirection = .null,
                stdout: consuming Redirection = .pipe,
                stderr: consuming Redirection = .pipe,
                stdoutBuffer: inout InlineByteBuffer<OutCap>,
                stderrBuffer: inout InlineByteBuffer<ErrCap>,
                allocator: Allocator = .default,
                backend: IO.Backend = FS.File.backend
            ) throws(IO.Error) -> (processIdentifier: Int32, terminationStatus: TerminationStatus) {
                let config = Configuration(
                    executable: executable,
                    arguments: arguments,
                    environment: environment,
                    workingDirectory: workingDirectory,
                    platformOptions: platformOptions,
                    preparation: preparation
                )
                return try runSync(
                    config,
                    stdin: stdin,
                    stdout: stdout,
                    stderr: stderr,
                    stdoutBuffer: &stdoutBuffer,
                    stderrBuffer: &stderrBuffer,
                    allocator: allocator,
                    backend: backend
                )
            }

            /// Runs a process synchronously from allocator-backed vectors into stack buffers.
            ///
            /// The arena + fixed-buffer combo: zero heap allocation end to end.
            public static func runSync<let OutCap: Int, let ErrCap: Int>(
                executable: Executable,
                arguments args: borrowing OwnedArgs,
                environment env: borrowing OwnedEnv,
                argv0Override: [UInt8]? = nil,
                workingDirectory: String? = nil,
                platformOptions: PlatformOptions = PlatformOptions(),
                preparation: ProcessPreparation? = nil,
                stdin: consuming Redirection = .null,
                stdout: consuming Redirection = .pipe,
                stderr: consuming Redirection = .pipe,
                stdoutBuffer: inout InlineByteBuffer<OutCap>,
                stderrBuffer: inout InlineByteBuffer<ErrCap>,
                allocator: Allocator = .default,
                backend: IO.Backend = FS.File.backend,
                deadline: Instant? = nil,
                isCancelled: () -> Bool = { false }
            ) throws(IO.Error) -> (processIdentifier: Int32, terminationStatus: TerminationStatus) {
                let stdinRedir = try Self.resolveSyncStdin(stdin, backend: backend)
                var child = try Self.spawn(
                    executable,
                    arguments: args,
                    environment: env,
                    argv0Override: argv0Override,
                    workingDirectory: workingDirectory,
                    platformOptions: platformOptions,
                    preparation: preparation,
                    stdin: stdinRedir,
                    stdout: stdout,
                    stderr: stderr,
                    allocator: allocator,
                    backend: backend
                )

                return try Self.runSyncDrainingBounded(
                    &child,
                    stdoutBuffer: &stdoutBuffer,
                    stderrBuffer: &stderrBuffer,
                    backend: backend,
                    teardownSequence: platformOptions.teardownSequence,
                    deadline: deadline,
                    isCancelled: isCancelled
                )
            }

            /// Runs a command by executable name and arguments synchronously into stack buffers.
            public static func runSync<let OutCap: Int, let ErrCap: Int>(
                _ executable: String,
                arguments: [String] = [],
                environment: Environment = .inherit,
                workingDirectory: String? = nil,
                platformOptions: PlatformOptions = PlatformOptions(),
                preparation: ProcessPreparation? = nil,
                stdin: consuming Redirection = .null,
                stdout: consuming Redirection = .pipe,
                stderr: consuming Redirection = .pipe,
                stdoutBuffer: inout InlineByteBuffer<OutCap>,
                stderrBuffer: inout InlineByteBuffer<ErrCap>,
                allocator: Allocator = .default,
                backend: IO.Backend = FS.File.backend
            ) throws(IO.Error) -> (processIdentifier: Int32, terminationStatus: TerminationStatus) {
                try runSync(
                    executable: .name(executable),
                    arguments: Arguments(arguments),
                    environment: environment,
                    workingDirectory: workingDirectory,
                    platformOptions: platformOptions,
                    preparation: preparation,
                    stdin: stdin,
                    stdout: stdout,
                    stderr: stderr,
                    stdoutBuffer: &stdoutBuffer,
                    stderrBuffer: &stderrBuffer,
                    allocator: allocator,
                    backend: backend
                )
            }
        }
    #endif

#endif
