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
            backend: IO.Backend = FS.File.backend
        ) throws(IO.Error) -> SyncExecutionResult {
            let allocator = configuration.effectiveAllocator(allocator)
            var child = try Self.spawn(
                configuration,
                stdin: stdin,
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
                teardownSequence: configuration.platformOptions.teardownSequence
            )
        }

        /// Drains a spawned child to completion: piped stdout, piped stderr, wait,
        /// result construction. Shared tail of every `runSync` overload.
        static func runSyncDraining(
            _ child: inout ChildProcess,
            backend: IO.Backend,
            maxOutputBytes: Int,
            allocator: Allocator,
            teardownSequence: [TeardownStep] = []
        ) throws(IO.Error) -> SyncExecutionResult {
            let (outBytes, errBytes) = try Self.drainChildSync(
                &child, backend: backend, maxOutputBytes: maxOutputBytes, allocator: allocator)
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
        static func runSyncDrainingBounded<let OutCap: Int, let ErrCap: Int>(
            _ child: inout ChildProcess,
            stdoutBuffer: inout InlineByteBuffer<OutCap>,
            stderrBuffer: inout InlineByteBuffer<ErrCap>,
            backend: IO.Backend,
            teardownSequence: [TeardownStep] = []
        ) throws(IO.Error) -> (processIdentifier: Int32, terminationStatus: TerminationStatus) {
            try Self.drainChildSyncBounded(
                &child, stdoutBuffer: &stdoutBuffer, stderrBuffer: &stderrBuffer, backend: backend)
            child.teardownSync(using: teardownSequence)
            let status = try child.wait()
            return (child.pid, status)
        }

        /// Drains one piped fd to EOF into a fixed stack buffer via a stack chunk.
        static func drainFdSyncBounded<let C: Int>(
            _ rawFd: Int32,
            into buffer: inout InlineByteBuffer<C>,
            backend: IO.Backend
        ) throws(IO.Error) {
            defer { _ = backend.close(rawFd) }
            while !buffer.isFull {
                let toRead = min(512, buffer.remainingCapacity)
                var n = -1
                var readErr: IO.Error?
                withUnsafeTemporaryAllocation(of: UInt8.self, capacity: toRead) { chunk in
                    guard let base = chunk.baseAddress else { return }
                    let r = backend.read(rawFd, base, toRead)
                    if r < 0 {
                        readErr = IO.Error.fromErrno(backend.getErrno())
                        return
                    }
                    n = r
                    for i in 0..<r { buffer.append(chunk[i]) }
                }
                if n == 0 { break }
                if n < 0, let err = readErr {
                    if err == .interrupted { continue }
                    throw err
                }
            }
        }

        /// Drains piped stdout then stderr into fixed stack buffers via a stack chunk.
        static func drainChildSyncBounded<let OutCap: Int, let ErrCap: Int>(
            _ child: inout ChildProcess,
            stdoutBuffer: inout InlineByteBuffer<OutCap>,
            stderrBuffer: inout InlineByteBuffer<ErrCap>,
            backend: IO.Backend
        ) throws(IO.Error) {
            if let out = child.takeStdout() {
                try Self.drainFdSyncBounded(out.release(), into: &stdoutBuffer, backend: backend)
            }
            if let errFile = child.takeStderr() {
                try Self.drainFdSyncBounded(errFile.release(), into: &stderrBuffer, backend: backend)
            }
        }

        /// Drains one piped fd to EOF, staging into `allocator` (no heap `Array`
        /// traffic); truncates at maxOutputBytes. Mirrors async `captureOutput`
        /// staging (`IO/Output.swift`): the returned array is the only heap
        /// allocation, matching `BytesOutput` conversion semantics.
        static func drainFdSync(
            _ rawFd: Int32,
            maxOutputBytes: Int,
            backend: IO.Backend,
            allocator: Allocator
        ) throws(IO.Error) -> [UInt8] {
            defer { _ = backend.close(rawFd) }
            var collected = List<UInt8>(allocator: allocator)
            while collected.count < maxOutputBytes {
                var n = -1
                var readErr: IO.Error?
                withUnsafeTemporaryAllocation(of: UInt8.self, capacity: 4_096) { chunk in
                    guard let base = chunk.baseAddress else { return }
                    let toRead = min(chunk.count, maxOutputBytes - collected.count)
                    let r = backend.read(rawFd, base, toRead)
                    if r >= 0 {
                        n = r
                    } else {
                        readErr = IO.Error.fromErrno(backend.getErrno())
                    }
                    if n > 0 {
                        let toTake = min(n, maxOutputBytes - collected.count)
                        let read = UnsafeBufferPointer(start: base, count: toTake)
                        collected.append(contentsOf: Span(_unsafeElements: read))
                    }
                }
                if n == 0 { break }
                if n < 0, let err = readErr {
                    if err == .interrupted { continue }
                    throw err
                }
            }
            return collected.withSpan { span in
                span.withUnsafeBufferPointer { Array($0) }
            }
        }

        /// Drains piped stdout then stderr from a spawned child.
        static func drainChildSync(
            _ child: inout ChildProcess,
            backend: IO.Backend,
            maxOutputBytes: Int,
            allocator: Allocator
        ) throws(IO.Error) -> ([UInt8], [UInt8]) {
            var outBytes: [UInt8] = []
            var errBytes: [UInt8] = []

            // Read stdout if pipe was requested
            if let out = child.takeStdout() {
                outBytes = try Self.drainFdSync(
                    out.release(), maxOutputBytes: maxOutputBytes, backend: backend, allocator: allocator)
            }

            // Read stderr if pipe was requested
            if let err = child.takeStderr() {
                errBytes = try Self.drainFdSync(
                    err.release(), maxOutputBytes: maxOutputBytes, backend: backend, allocator: allocator)
            }

            return (outBytes, errBytes)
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
            backend: IO.Backend = FS.File.backend
        ) throws(IO.Error) -> SyncExecutionResult {
            var child = try Self.spawn(
                executable,
                arguments: args,
                environment: env,
                argv0Override: argv0Override,
                workingDirectory: workingDirectory,
                platformOptions: platformOptions,
                preparation: preparation,
                stdin: stdin,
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
                teardownSequence: platformOptions.teardownSequence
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
            backend: IO.Backend = FS.File.backend
        ) throws(IO.Error) -> (processIdentifier: Int32, terminationStatus: TerminationStatus) {
            var child = try Self.spawn(
                configuration,
                stdin: stdin,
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
                teardownSequence: configuration.platformOptions.teardownSequence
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
            backend: IO.Backend = FS.File.backend
        ) throws(IO.Error) -> (processIdentifier: Int32, terminationStatus: TerminationStatus) {
            var child = try Self.spawn(
                executable,
                arguments: args,
                environment: env,
                argv0Override: argv0Override,
                workingDirectory: workingDirectory,
                platformOptions: platformOptions,
                preparation: preparation,
                stdin: stdin,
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
                teardownSequence: platformOptions.teardownSequence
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
