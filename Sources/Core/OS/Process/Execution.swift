// Sources/Core/OS/Process/Execution.swift

#if !Embedded

    import CoreCxx

    // MARK: - ChildProcess (Low-Level & Embedded ~Copyable Process Handle)

    /// A move-only (`~Copyable`) handle owning a spawned child process.
    ///
    /// Automatically tracks whether the child has been reaped. If the handle
    /// exits scope without being explicitly waited on, `deinit` ensures cleanup by
    /// terminating the child process to prevent orphan/zombie processes.
    @frozen
    public struct ChildProcess: ~Copyable {
        public let pid: Int32
        public let pidfd: Int32
        public let backend: IO.Backend
        public var stdin: FS.File?
        public var stdout: FS.File?
        public var stderr: FS.File?
        public internal(set) var hasBeenReaped: Bool
        /// Status observed at reap time, so repeated `wait()` calls re-observe
        /// the same termination instead of synthesizing a fresh one.
        internal var reapedStatus: TerminationStatus?

        @usableFromInline
        internal init(
            pid: Int32,
            pidfd: Int32,
            backend: IO.Backend = FS.File.backend,
            stdin: consuming FS.File?,
            stdout: consuming FS.File?,
            stderr: consuming FS.File?
        ) {
            self.pid = pid
            self.pidfd = pidfd
            self.backend = backend
            self.stdin = stdin
            self.stdout = stdout
            self.stderr = stderr
            self.hasBeenReaped = false
        }

        deinit {
            if !hasBeenReaped, pid > 0 {
                _ = backend.processKill(pid, pidfd, Signal.terminate.rawValue, 0)
                var status: Int32 = 0
                _ = backend.processWaitPid(pid, pidfd, &status, 1)  // WNOHANG
            }
        }

        // MARK: - Lifetime-Safe Borrowing

        /// Borrows the standard input pipe handle with non-escapable lifetime bound to this process.
        @inlinable
        @_lifetime(borrow self)
        public func borrowedStdin() -> FS.BorrowedFile? {
            switch stdin {
            case .some(let file): return file.asBorrowed()
            case .none: return nil
            }
        }

        /// Borrows the standard output pipe handle with non-escapable lifetime bound to this process.
        @inlinable
        @_lifetime(borrow self)
        public func borrowedStdout() -> FS.BorrowedFile? {
            switch stdout {
            case .some(let file): return file.asBorrowed()
            case .none: return nil
            }
        }

        /// Borrows the standard error pipe handle with non-escapable lifetime bound to this process.
        @inlinable
        @_lifetime(borrow self)
        public func borrowedStderr() -> FS.BorrowedFile? {
            switch stderr {
            case .some(let file): return file.asBorrowed()
            case .none: return nil
            }
        }

        // MARK: - Ownership Transfers

        /// Takes ownership of the child standard input pipe handle.
        public mutating func takeStdin() -> FS.File? {
            var taken: FS.File?
            Swift.swap(&self.stdin, &taken)
            return taken
        }

        /// Takes ownership of the child standard output pipe handle.
        public mutating func takeStdout() -> FS.File? {
            var taken: FS.File?
            Swift.swap(&self.stdout, &taken)
            return taken
        }

        /// Takes ownership of the child standard error pipe handle.
        public mutating func takeStderr() -> FS.File? {
            var taken: FS.File?
            Swift.swap(&self.stderr, &taken)
            return taken
        }

        // MARK: - Process Control

        /// Sends a signal to the child process.
        @inlinable
        public func send(signal: Signal, toProcessGroup: Bool = false) throws(IO.Error) {
            let rc = backend.processKill(pid, pidfd, signal.rawValue, toProcessGroup ? 1 : 0)
            if rc != 0 {
                throw IO.Error.fromErrno(backend.getErrno())
            }
        }

        /// Waits synchronously for the child process to exit and returns its termination status.
        ///
        /// Transparent retry on `EINTR`, matching the read/write drain discipline:
        /// a signal arriving mid-wait must not surface as a spurious failure.
        public mutating func wait() throws(IO.Error) -> TerminationStatus {
            if hasBeenReaped {
                return reapedStatus ?? .exited(0)
            }
            var rawStatus: Int32 = 0
            while true {
                let reaped = backend.processWaitPid(pid, pidfd, &rawStatus, 0)
                if reaped < 0 {
                    let err = IO.Error.fromErrno(backend.getErrno())
                    if err == .interrupted { continue }
                    throw err
                }
                break
            }
            hasBeenReaped = true

            // WIFEXITED: (status & 0x7f) == 0
            let status: TerminationStatus
            if (rawStatus & 0x7F) == 0 {
                let code = (rawStatus >> 8) & 0xFF
                status = .exited(code)
            } else {
                // WIFSIGNALED: ((status & 0x7f) + 1) >> 1 > 0
                status = .signaled(rawStatus & 0x7F)
            }
            reapedStatus = status
            return status
        }

        /// Waits cooperatively for the child process to exit and returns its
        /// termination status.
        ///
        /// Polling form of `wait()`: each poll suspends the calling task via
        /// `Clock.sleep` instead of blocking a cooperative thread in `waitpid`,
        /// so one task can supervise many children. The final reap delegates
        /// to `wait()`, sharing its EINTR retry and reaped-status bookkeeping.
        ///
        /// The handle never moves: cancellation suspends polling and
        /// propagates `CancellationError` without reaping, leaving a later
        /// sync `wait()` (or `waitAsync()`) fully functional. A kqueue
        /// `EVFILT_PROC` / pidfd fast path may replace the poll loop behind
        /// this signature later.
        public mutating func waitAsync(pollInterval: Duration = .milliseconds(10)) async throws
            -> TerminationStatus
        {
            try await backend.waitForExit(pid: pid, pollInterval: pollInterval)
            return try wait()
        }

        /// Runs a teardown sequence synchronously, mirroring `Execution.teardown`
        /// without a Concurrency runtime: each step sends its signal, then polls
        /// for exit until the step's duration elapses (`Clock.sleep` on monotonic
        /// `Instant` ticks). Always ends with SIGKILL. A no-op for empty
        /// sequences — unlike async scope-exit cleanup, straight-line sync code
        /// has no exit trigger, so lingering children are only touched on demand.
        public func teardownSync(using sequence: [TeardownStep]) {
            guard !sequence.isEmpty else { return }
            let killProcessGroup: Bool = {
                guard let last = sequence.last else { return false }
                switch last.storage {
                case .sendSignal(_, let toProcessGroup, _): return toProcessGroup
                case .gracefulShutDown(let toProcessGroup, _): return toProcessGroup
                case .kill: return false
                }
            }()
            for step in sequence + [TeardownStep.kill] {
                guard isPotentiallyStillAlive() else { return }
                switch step.storage {
                case .gracefulShutDown(let toProcessGroup, let allowedDuration):
                    try? send(signal: .terminate, toProcessGroup: toProcessGroup)
                    pollUntilExit(deadline: Instant.now() + Self.coreDuration(allowedDuration))
                case .sendSignal(let signal, let toProcessGroup, let allowedDuration):
                    try? send(signal: signal, toProcessGroup: toProcessGroup)
                    pollUntilExit(deadline: Instant.now() + Self.coreDuration(allowedDuration))
                case .kill:
                    try? send(signal: .kill, toProcessGroup: killProcessGroup)
                }
            }
        }

        private func isPotentiallyStillAlive() -> Bool {
            !backend.processPeekExited(pid)
        }

        private func pollUntilExit(deadline: Instant) {
            while isPotentiallyStillAlive(), Instant.now() < deadline {
                Clock.sleep(.milliseconds(10))
            }
        }

        private static func coreDuration(_ duration: Swift.Duration) -> Duration {
            let c = duration.components
            let (secNanos, overflow) = c.seconds.multipliedReportingOverflow(by: 1_000_000_000)
            guard !overflow else { return Duration(nanoseconds: .max) }
            let (total, overflow2) = secNanos.addingReportingOverflow(c.attoseconds / 1_000_000_000)
            return Duration(nanoseconds: overflow2 ? .max : total)
        }
    }

    // MARK: - Async Execution View (#if !Embedded)

    #if !Embedded

        extension IO.Backend {
            /// Suspends until `processPeekExited(pid)` reports the child gone,
            /// polling every `pollInterval`. Shared by cooperative supervision
            /// (`ChildProcess.waitAsync`) and teardown monitoring so the exit
            /// poll interval is a single contract, not a repeated literal.
            ///
            /// Never reaps: reaping stays with `wait()`, so cancellation
            /// propagates `CancellationError` with the handle fully intact.
            func waitForExit(pid: Int32, pollInterval: Duration) async throws {
                while !processPeekExited(pid) {
                    try await Clock.sleep(for: pollInterval)
                }
            }
        }

        /// A running asynchronous subprocess passed to the closure of `run`.
        ///
        /// Direct analog to `swift-subprocess`'s `Execution`.
        public struct Execution<
            Input: InputProtocol,
            Output: OutputProtocol,
            Error: OutputProtocol
        >: Sendable {
            /// The process identifier of this subprocess.
            public let processIdentifier: Int32
            public let backend: IO.Backend

            private let inputWriter: StandardInputWriter?
            private let outputStream: SubprocessOutputSequence?
            private let errorStream: SubprocessOutputSequence?

            public init(
                processIdentifier: Int32,
                backend: IO.Backend = FS.File.backend,
                inputWriter: StandardInputWriter?,
                outputStream: SubprocessOutputSequence?,
                errorStream: SubprocessOutputSequence?
            ) {
                self.processIdentifier = processIdentifier
                self.backend = backend
                self.inputWriter = inputWriter
                self.outputStream = outputStream
                self.errorStream = errorStream
            }

            /// Sends a signal to the running subprocess.
            public func send(
                signal: Signal,
                toProcessGroup: Bool = false
            ) throws(SubprocessError) {
                let rc = backend.processKill(processIdentifier, -1, signal.rawValue, toProcessGroup ? 1 : 0)
                if rc != 0 {
                    throw SubprocessError(
                        code: .processControlFailed,
                        underlyingError: IO.Error.fromErrno(backend.getErrno()),
                        reason: "Failed to send signal \(signal) to process \(processIdentifier)"
                    )
                }
            }
        }

        extension Execution where Input == CustomWriteInput {
            /// A writer that sends data to the subprocess's standard input.
            public var standardInputWriter: StandardInputWriter {
                inputWriter!
            }
        }

        extension Execution where Output == SequenceOutput {
            /// The standard output of the subprocess as an asynchronous sequence of buffers.
            public var standardOutput: SubprocessOutputSequence {
                outputStream!
            }
        }

        extension Execution where Error == SequenceOutput {
            /// The standard error of the subprocess as an asynchronous sequence of buffers.
            public var standardError: SubprocessOutputSequence {
                errorStream!
            }
        }

        extension Execution {
            @available(*, unavailable, message: "this property requires that the input is .inputWriter")
            public var standardInputWriter: StandardInputWriter {
                fatalError()
            }

            @available(*, unavailable, message: "this property requires that the output is .sequence")
            public var standardOutput: SubprocessOutputSequence {
                fatalError()
            }

            @available(*, unavailable, message: "this property requires that the error is .sequence")
            public var standardError: SubprocessOutputSequence {
                fatalError()
            }
        }

        private enum TeardownGroupResult: Sendable {
            case processMonitoringFinished
            case teardownFinished
        }

        private enum TeardownStepCompletion: Sendable {
            case processHasExited
            case processStillAlive
            case killedTheProcess
        }

        extension Execution {
            /// Performs a sequence of teardown steps on the subprocess.
            ///
            /// The teardown sequence always ends with a `.kill` signal.
            /// - Parameter sequence: The steps to perform.
            public func teardown(using sequence: some Sequence<TeardownStep> & Sendable) async {
                await withUncancelledTask {
                    await withTaskGroup(of: TeardownGroupResult.self) { group in
                        group.addTask {
                            try? await self.backend.waitForExit(
                                pid: self.processIdentifier, pollInterval: .milliseconds(10))
                            return .processMonitoringFinished
                        }

                        group.addTask {
                            await self.runTeardownSequence(sequence)
                            return .teardownFinished
                        }

                        let firstFinishedTask = await group.next()!
                        switch firstFinishedTask {
                        case .processMonitoringFinished:
                            group.cancelAll()
                        case .teardownFinished:
                            await group.waitForAll()
                        }
                    }
                }
            }

            private func gracefulShutDown(
                toProcessGroup: Bool,
                allowedDurationToNextStep duration: Swift.Duration
            ) {
                try? self.send(
                    signal: .terminate,
                    toProcessGroup: toProcessGroup
                )
            }

            private func runTeardownSequence(
                _ sequence: some Sequence<TeardownStep> & Sendable
            ) async {
                let steps = Array(sequence)
                let killProcessGroup: Bool = {
                    guard let last = steps.last else { return false }
                    switch last.storage {
                    case .sendSignal(_, let toProcessGroup, _): return toProcessGroup
                    case .gracefulShutDown(let toProcessGroup, _): return toProcessGroup
                    case .kill: return false
                    }
                }()
                let finalSequence = steps + [TeardownStep.kill]
                for step in finalSequence {
                    let stepCompletion: TeardownStepCompletion
                    guard self.isPotentiallyStillAlive() else {
                        return
                    }

                    switch step.storage {
                    case .gracefulShutDown(let toProcessGroup, let allowedDuration):
                        stepCompletion = await withTaskGroup(of: TeardownStepCompletion.self) { group in
                            group.addTask {
                                do {
                                    try await Task.sleep(for: allowedDuration)
                                    return .processStillAlive
                                } catch {
                                    return .processHasExited
                                }
                            }
                            self.gracefulShutDown(
                                toProcessGroup: toProcessGroup,
                                allowedDurationToNextStep: allowedDuration
                            )
                            return await group.next()!
                        }
                    case .sendSignal(let signal, let toProcessGroup, let allowedDuration):
                        stepCompletion = await withTaskGroup(of: TeardownStepCompletion.self) { group in
                            group.addTask {
                                do {
                                    try await Task.sleep(for: allowedDuration)
                                    return .processStillAlive
                                } catch {
                                    return .processHasExited
                                }
                            }
                            try? self.send(signal: signal, toProcessGroup: toProcessGroup)
                            return await group.next()!
                        }
                    case .kill:
                        try? self.send(signal: .kill, toProcessGroup: killProcessGroup)
                        stepCompletion = .killedTheProcess
                    }

                    switch stepCompletion {
                    case .killedTheProcess, .processHasExited:
                        return
                    case .processStillAlive:
                        break
                    }
                }
            }

            private func isPotentiallyStillAlive() -> Bool {
                !backend.processPeekExited(processIdentifier)
            }
        }

        func withUncancelledTask<Result: Sendable>(
            returning: Result.Type = Result.self,
            _ body: @Sendable @escaping () async -> Result
        ) async -> Result {
            await Task {
                await body()
            }.value
        }

    #endif
#endif
