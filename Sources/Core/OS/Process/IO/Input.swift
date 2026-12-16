#if Process
    // Sources/Core/OS/Process/IO/Input.swift

    #if !Embedded

        import CoreCxx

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
            /// Merges the child stream into the sibling standard output (2>&1).
            /// Only meaningful for standard error: the spawn duplicates stdout's
            /// child descriptor. If stdout was inherited (no owned descriptor),
            /// stderr inherits too; otherwise both write to the same pipe or file.
            case mergeIntoStdout
        }

        // MARK: - High-Level Async Input (#if !Embedded)

        #if !Embedded

            /// A type that serves as the input source for an asynchronous subprocess.
            public protocol InputProtocol: Sendable, ~Copyable {
                /// Writes this input source's bytes to the subprocess's standard input.
                @diagnose(UntypedThrows, as: ignored, reason: "Protocol requirement; conformers throw unrelated errors")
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
                public let closeAfterSpawningProcess: Bool

                public init(rawFd: Int32, closeAfterSpawningProcess: Bool = false) {
                    self.rawFd = rawFd
                    self.closeAfterSpawningProcess = closeAfterSpawningProcess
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

                @diagnose(
                    UntypedThrows, as: ignored,
                    reason: "Throws its own IO errors in addition to the body's; cannot unify into one typed throws")
                public func write(with writer: StandardInputWriter) async throws {
                    _ = try await writer.write(bytes)
                    try writer.finish()
                }
            }

            /// An input type that writes a string in the given encoding.
            ///
            /// Specify the encoding to use when converting the string to bytes.
            /// The default encoding is UTF-8. Mirrors swift-subprocess `StringInput`:
            /// ASCII, UTF-8, and UTF-16 transcode from the standard library; anything
            /// else yields no bytes (same graceful degradation as upstream).
            public struct StringInput<
                InputString: StringProtocol & Sendable,
                Encoding: Unicode.Encoding
            >: InputProtocol {
                private let string: InputString

                @diagnose(
                    UntypedThrows, as: ignored,
                    reason: "Throws its own IO errors in addition to the body's; cannot unify into one typed throws")
                public func write(with writer: StandardInputWriter) async throws {
                    guard let array = string.byteArray(using: Encoding.self) else {
                        return
                    }
                    _ = try await writer.write(array)
                    try writer.finish()
                }

                internal init(string: InputString, encoding: Encoding.Type) {
                    self.string = string
                }
            }

            extension StringProtocol {
                /// Transcodes this string to bytes, or nil when unrepresentable.
                @diagnose(
                    ReturnTypeImplicitCopy, as: ignored,
                    reason: "Tiny encoding conversion; allocation inherent to bridging"
                )
                func byteArray<Encoding: Unicode.Encoding>(using encoding: Encoding.Type) -> [UInt8]? {
                    if Encoding.self == Unicode.ASCII.self {
                        guard utf8.allSatisfy({ $0 < 0x80 }) else { return nil }
                        return Array(utf8)
                    }
                    if Encoding.self == UTF8.self {
                        return Array(utf8)
                    }
                    if Encoding.self == UTF16.self {
                        // Native endianness, matching upstream byte-exactly.
                        // Single bulk copy instead of per-unit closure calls.
                        return Array(utf16).withUnsafeBytes { Array($0) }
                    }
                    return nil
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

            extension InputProtocol {
                /// Creates a subprocess input from a string (UTF-8).
                public static func string<InputString: StringProtocol & Sendable>(
                    _ string: InputString
                ) -> Self where Self == StringInput<InputString, UTF8> {
                    .init(string: string, encoding: UTF8.self)
                }

                /// Creates a subprocess input from a string in the given encoding.
                public static func string<InputString: StringProtocol & Sendable, Encoding: Unicode.Encoding>(
                    _ string: InputString,
                    using encoding: Encoding.Type
                ) -> Self where Self == StringInput<InputString, Encoding> {
                    .init(string: string, encoding: encoding)
                }
            }

            extension InputProtocol where Self == FileDescriptorInput {
                public static func fileDescriptor(_ fd: Int32, closeAfterSpawningProcess: Bool = false) -> Self {
                    FileDescriptorInput(rawFd: fd, closeAfterSpawningProcess: closeAfterSpawningProcess)
                }

                /// Creates a subprocess input that reads from the current process's standard input.
                ///
                /// The file descriptor isn't closed afterward.
                public static var currentStandardInput: Self {
                    Self.fileDescriptor(0, closeAfterSpawningProcess: false)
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
                                attemptErr = backend.lastError()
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
                                do {
                                    try await IO.Reactor.Driver.waitForWrite(fd: rawFd, backend: backend)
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

                /// Writes a string to the subprocess's standard input in the given encoding.
                ///
                /// Unrepresentable input yields zero bytes written (same graceful
                /// degradation as upstream). The concrete `String` overload above
                /// keeps winning for plain strings.
                public func write<Encoding: Unicode.Encoding>(
                    _ string: some StringProtocol,
                    using encoding: Encoding.Type = UTF8.self
                ) async throws(SubprocessError) -> Int {
                    if let array = string.byteArray(using: encoding) {
                        return try await self.write(array)
                    }
                    return 0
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
                                underlyingError: backend.lastError(),
                                reason: "Failed to close child stdin"
                            )
                        }
                    }
                }
            }

        #endif
    #endif

#endif
