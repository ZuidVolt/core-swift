// Sources/Core/OS/Process/Execution.swift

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
            throw IO.Error.fromErrno()
        }
    }

    /// Waits synchronously for the child process to exit and returns its termination status.
    public mutating func wait() throws(IO.Error) -> TerminationStatus {
        if hasBeenReaped {
            return .exited(0)
        }
        var rawStatus: Int32 = 0
        let reaped = backend.processWaitPid(pid, pidfd, &rawStatus, 0)
        if reaped < 0 {
            throw IO.Error.fromErrno()
        }
        hasBeenReaped = true

        // WIFEXITED: (status & 0x7f) == 0
        if (rawStatus & 0x7F) == 0 {
            let code = (rawStatus >> 8) & 0xFF
            return .exited(code)
        }
        // WIFSIGNALED: ((status & 0x7f) + 1) >> 1 > 0
        let sig = rawStatus & 0x7F
        return .signaled(sig)
    }
}

// MARK: - Async Execution View (#if !Embedded)

#if !Embedded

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
                    underlyingError: IO.Error.fromErrno(),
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

#endif
