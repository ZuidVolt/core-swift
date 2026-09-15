// Sources/Core/OS/Process/IO/Input.swift

import CoreCxx

#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#endif

// MARK: - Redirection (Embedded & Low-Level)

/// Standard stream redirection target.
///
/// Used for synchronous and low-level process execution.
public enum Redirection: ~Copyable {
    /// Inherits the parent process's standard descriptor (0, 1, or 2).
    case inherit
    /// Connects the child stream to `/dev/null`.
    case null
    /// Allocates an `IO.Pipe`, exposing the parent's end on the spawned `ChildProcess` handle.
    case pipe
    /// Redirects the child stream to an existing open file handle.
    case file(FS.File)
}

// MARK: - High-Level Async Input (#if !Embedded)

#if !Embedded

    /// A type that serves as the input source for an asynchronous subprocess.
    public protocol InputProtocol: Sendable, ~Copyable {
        /// Writes this input source's bytes to the subprocess's standard input.
        func write(with writer: StandardInputWriter) async throws
    }

    /// An input type that provides no input to the subprocess (redirects to `/dev/null`).
    public struct NoInput: InputProtocol {
        public init() {}

        public func write(with writer: StandardInputWriter) {
            // No-op
        }
    }

    /// An input type written incrementally from a body closure.
    public struct CustomWriteInput: InputProtocol {
        public init() {}

        public func write(with writer: StandardInputWriter) {
            // Body closure handles writes
        }
    }

    /// An input type that reads from an open file descriptor.
    public struct FileDescriptorInput: InputProtocol {
        public let rawFd: Int32
        public let closeWhenDone: Bool

        public init(rawFd: Int32, closeWhenDone: Bool = false) {
            self.rawFd = rawFd
            self.closeWhenDone = closeWhenDone
        }

        public func write(with writer: StandardInputWriter) {
            // Direct dup2 at spawn time
        }
    }

    /// An input type that writes a fixed array of bytes.
    public struct ArrayInput: InputProtocol {
        public let bytes: [UInt8]

        public init(_ bytes: [UInt8]) {
            self.bytes = bytes
        }

        public func write(with writer: StandardInputWriter) async throws {
            _ = try await writer.write(bytes)
            try writer.finish()
        }
    }

    /// An input type that writes a UTF-8 string.
    public struct StringInput: InputProtocol {
        public let string: String

        public init(_ string: String) {
            self.string = string
        }

        public func write(with writer: StandardInputWriter) async throws {
            _ = try await writer.write(string)
            try writer.finish()
        }
    }

    extension InputProtocol where Self == NoInput {
        public static var none: Self { NoInput() }
        public static var null: Self { NoInput() }
    }

    extension InputProtocol where Self == CustomWriteInput {
        public static var inputWriter: Self { CustomWriteInput() }
    }

    extension InputProtocol where Self == ArrayInput {
        public static func array(_ bytes: [UInt8]) -> Self {
            ArrayInput(bytes)
        }
    }

    extension InputProtocol where Self == StringInput {
        public static func string(_ string: String) -> Self {
            StringInput(string)
        }
    }

    extension InputProtocol where Self == FileDescriptorInput {
        public static func fileDescriptor(_ fd: Int32, closeWhenDone: Bool = false) -> Self {
            FileDescriptorInput(rawFd: fd, closeWhenDone: closeWhenDone)
        }
    }

    // MARK: - StandardInputWriter

    import Synchronization

    /// A thread-safe writer that asynchronously sends data to a child process's standard input.
    public final class StandardInputWriter: @unchecked Sendable {
        public let rawFd: Int32
        public let backend: IO.Backend
        private let isFinished = Atomic<Bool>(false)

        public init(rawFd: Int32, backend: IO.Backend = FS.File.backend) {
            self.rawFd = rawFd
            self.backend = backend
        }

        public convenience init(file: consuming FS.File, backend: IO.Backend = FS.File.backend) {
            self.init(rawFd: file.release(), backend: backend)
        }

        deinit {
            if !isFinished.load(ordering: .acquiring), rawFd >= 0 {
                _ = backend.close(rawFd)
            }
        }

        /// Writes a zero-copy ByteSpan to the subprocess's standard input.
        public func write(_ span: ByteSpan) async throws(SubprocessError) -> Int {
            guard !isFinished.load(ordering: .acquiring), rawFd >= 0 else {
                throw SubprocessError(
                    code: .failedToWriteToSubprocess,
                    underlyingError: nil,
                    reason: "StandardInputWriter has already finished"
                )
            }
            var written = 0
            while written < span.count {
                var attemptCount: Int = -1
                var attemptErr: IO.Error?
                span.withUnsafeBufferPointer { rawBuf in
                    guard let base = rawBuf.baseAddress else { return }
                    let n = backend.write(rawFd, base + written, rawBuf.count - written)
                    if n >= 0 {
                        attemptCount = n
                    } else {
                        attemptErr = IO.Error.fromErrno()
                    }
                }
                if attemptCount >= 0 {
                    if attemptCount == 0 { break }
                    written += attemptCount
                    continue
                }
                if let err = attemptErr {
                    if err == .interrupted { continue }
                    if err == .wouldBlock {
                        let driver = IO.Reactor.Driver.current ?? IO.Reactor.Driver.shared
                        do {
                            try await driver.waitForWrite(fd: rawFd)
                            continue
                        } catch {
                            throw SubprocessError(
                                code: .failedToWriteToSubprocess,
                                underlyingError: error,
                                reason: "Reactor wait for write failed"
                            )
                        }
                    }
                    throw SubprocessError(
                        code: .failedToWriteToSubprocess,
                        underlyingError: err,
                        reason: "Write to child stdin failed"
                    )
                }
            }
            return written
        }

        /// Writes a zero-copy StringSpan to the subprocess's standard input.
        public func write(_ span: StringSpan) async throws(SubprocessError) -> Int {
            try await write(span.asByteSpan())
        }

        /// Writes an array of bytes to the subprocess's standard input.
        @_disfavoredOverload
        public func write(_ bytes: [UInt8]) async throws(SubprocessError) -> Int {
            guard !bytes.isEmpty else { return 0 }
            return try await write(bytes.asByteSpan())
        }

        /// Writes a UTF-8 string to the subprocess's standard input.
        @_disfavoredOverload
        public func write(_ string: String) async throws(SubprocessError) -> Int {
            guard !string.isEmpty else { return 0 }
            return try await write(Array(string.utf8).asByteSpan())
        }

        /// Closes standard input so the subprocess sees EOF.
        public func finish() throws(SubprocessError) {
            let wasFinished = isFinished.exchange(true, ordering: .acquiringAndReleasing)
            if wasFinished { return }

            if rawFd >= 0 {
                let rc = backend.close(rawFd)
                if rc < 0 {
                    throw SubprocessError(
                        code: .failedToWriteToSubprocess,
                        underlyingError: IO.Error.fromErrno(),
                        reason: "Failed to close child stdin"
                    )
                }
            }
        }
    }

#endif
