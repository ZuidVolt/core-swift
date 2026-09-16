// Sources/Core/OS/Process/IO/Output.swift

import CoreCxx

#if !Embedded

    // MARK: - OutputProtocol

    /// A type that serves as the output target for an asynchronous subprocess.
    public protocol OutputProtocol: Sendable, ~Copyable {
        /// The Swift value this output type produces after collecting subprocess output.
        associatedtype OutputType: Sendable

        /// Converts the collected output bytes into `OutputType`.
        func output(from span: ByteSpan) throws -> OutputType

        /// The maximum number of bytes to collect.
        var maxSize: Int { get }
    }

    extension OutputProtocol {
        public var maxSize: Int { 16 * 1_024 * 1_024 }  // 16 MB default

        /// Backward compatibility helper for [UInt8].
        public func output(from bytes: [UInt8]) throws -> OutputType {
            try bytes.withByteSpan { try self.output(from: $0) }
        }

        /// Captures output from a descriptor using the swappable I/O backend and reactor driver.
        public func captureOutput(
            fromFd rawFd: Int32,
            backend: IO.Backend = FS.File.backend
        ) async throws -> OutputType {
            try await captureOutput(fromFd: rawFd, backend: backend, allocator: .system)
        }

        /// Captures output staging into caller-provided allocator memory.
        ///
        /// The byte staging buffer lives in `allocator` (e.g. an arena); only the
        /// final `OutputType` conversion may heap-allocate (e.g. `BytesOutput`).
        public func captureOutput(
            fromFd rawFd: Int32,
            backend: IO.Backend = FS.File.backend,
            allocator: Allocator
        ) async throws -> OutputType {
            var collected = List<UInt8>(allocator: allocator)
            while collected.count < self.maxSize {
                var n = -1
                var readErr: IO.Error?
                withUnsafeTemporaryAllocation(of: UInt8.self, capacity: 4_096) { chunk in
                    guard let base = chunk.baseAddress else { return }
                    let res = backend.read(rawFd, base, chunk.count)
                    if res >= 0 {
                        n = res
                    } else {
                        readErr = IO.Error.fromErrno()
                    }
                    if n > 0 {
                        let toTake = min(n, self.maxSize - collected.count)
                        let read = UnsafeBufferPointer(start: base, count: toTake)
                        collected.append(contentsOf: Span(_unsafeElements: read))
                    }
                }
                if n == 0 { break }
                if n < 0, let err = readErr {
                    if err == .interrupted { continue }
                    if err == .wouldBlock {
                        let driver = IO.Reactor.Driver.current ?? IO.Reactor.Driver.shared
                        try await driver.waitForRead(fd: rawFd)
                        continue
                    }
                    break
                }
            }
            return try collected.withSpan { span in try self.output(from: ByteSpan(span)) }
        }
    }

    extension OutputProtocol where OutputType == Void {
        public func output(from span: ByteSpan) {}

        public func captureOutput(
            fromFd rawFd: Int32,
            backend: IO.Backend = FS.File.backend
        ) {
            // Void output does not collect bytes
        }
    }

    /// A type that serves as the standard error target for an asynchronous subprocess.
    public protocol ErrorOutputProtocol: OutputProtocol {}

    // MARK: - Output Implementations

    /// An output type that discards child process output (redirects to `/dev/null`).
    public struct DiscardedOutput: OutputProtocol, ErrorOutputProtocol {
        public typealias OutputType = Void

        public init() {}
    }

    /// An output type that writes child process output directly to a file descriptor.
    public struct FileDescriptorOutput: OutputProtocol, ErrorOutputProtocol {
        public typealias OutputType = Void

        public let rawFd: Int32
        public let closeWhenDone: Bool

        public init(rawFd: Int32, closeWhenDone: Bool = false) {
            self.rawFd = rawFd
            self.closeWhenDone = closeWhenDone
        }
    }

    /// An output type that collects child process output as an array of bytes.
    public struct BytesOutput: OutputProtocol, ErrorOutputProtocol {
        public typealias OutputType = [UInt8]

        public let maxSize: Int

        public init(limit: Int = 16 * 1_024 * 1_024) {
            self.maxSize = limit
        }

        public func output(from span: ByteSpan) -> [UInt8] {
            span.withUnsafeBufferPointer { Array($0) }
        }
    }

    public typealias CollectBytesOutput = BytesOutput

    /// An output type that collects child process output as a decoded string.
    public struct StringOutput<Encoding: Unicode.Encoding>: OutputProtocol, ErrorOutputProtocol {
        public typealias OutputType = String

        public let maxSize: Int

        public init(limit: Int = 16 * 1_024 * 1_024, encoding: Encoding.Type = UTF8.self) {
            self.maxSize = limit
        }

        public func output(from span: ByteSpan) -> String {
            span.withUnsafeBufferPointer { ptr in
                UnsafeRawBufferPointer(ptr).withMemoryRebound(to: Encoding.CodeUnit.self) { rebound in
                    String(decoding: rebound, as: Encoding.self)
                }
            }
        }
    }

    public typealias CollectStringOutput = StringOutput<UTF8>

    /// An output type that exposes standard output as an asynchronous sequence of buffers.
    public struct SequenceOutput: OutputProtocol, ErrorOutputProtocol {
        public typealias OutputType = Void

        public init() {}
    }

    /// An error output type that redirects standard error into standard output.
    public struct StandardErrorRedirectOutput: ErrorOutputProtocol {
        public typealias OutputType = Void

        public init() {}
    }

    // MARK: - Ergonomic Static Helpers

    extension OutputProtocol where Self == DiscardedOutput {
        public static var discarded: Self { DiscardedOutput() }
    }

    extension ErrorOutputProtocol where Self == DiscardedOutput {
        public static var discarded: Self { DiscardedOutput() }
    }

    extension OutputProtocol where Self == BytesOutput {
        public static var bytes: Self { BytesOutput() }
        public static func bytes(limit: Int) -> Self { BytesOutput(limit: limit) }
        public static var collect: Self { BytesOutput() }
        public static func collect(limit: Int) -> Self { BytesOutput(limit: limit) }
    }

    extension ErrorOutputProtocol where Self == BytesOutput {
        public static var bytes: Self { BytesOutput() }
        public static func bytes(limit: Int) -> Self { BytesOutput(limit: limit) }
        public static var collect: Self { BytesOutput() }
        public static func collect(limit: Int) -> Self { BytesOutput(limit: limit) }
    }

    extension OutputProtocol where Self == StringOutput<UTF8> {
        public static var string: Self { StringOutput() }
        public static func string(limit: Int) -> Self { StringOutput(limit: limit) }
        public static func collect(as type: String.Type = String.self, limit: Int = 16 * 1_024 * 1_024) -> Self {
            StringOutput(limit: limit)
        }
    }

    extension ErrorOutputProtocol where Self == StringOutput<UTF8> {
        public static var string: Self { StringOutput() }
        public static func string(limit: Int) -> Self { StringOutput(limit: limit) }
        public static func collect(as type: String.Type = String.self, limit: Int = 16 * 1_024 * 1_024) -> Self {
            StringOutput(limit: limit)
        }
    }

    extension OutputProtocol where Self == SequenceOutput {
        public static var sequence: Self { SequenceOutput() }
    }

    extension ErrorOutputProtocol where Self == SequenceOutput {
        public static var sequence: Self { SequenceOutput() }
    }

    extension OutputProtocol where Self == FileDescriptorOutput {
        public static func fileDescriptor(_ fd: Int32, closeWhenDone: Bool = false) -> Self {
            FileDescriptorOutput(rawFd: fd, closeWhenDone: closeWhenDone)
        }
        public static var currentStandardOutput: Self {
            FileDescriptorOutput(rawFd: 1, closeWhenDone: false)
        }
        public static var currentStandardError: Self {
            FileDescriptorOutput(rawFd: 2, closeWhenDone: false)
        }
    }

    extension ErrorOutputProtocol where Self == FileDescriptorOutput {
        public static func fileDescriptor(_ fd: Int32, closeWhenDone: Bool = false) -> Self {
            FileDescriptorOutput(rawFd: fd, closeWhenDone: closeWhenDone)
        }
        public static var currentStandardOutput: Self {
            FileDescriptorOutput(rawFd: 1, closeWhenDone: false)
        }
        public static var currentStandardError: Self {
            FileDescriptorOutput(rawFd: 2, closeWhenDone: false)
        }
    }

    extension ErrorOutputProtocol where Self == StandardErrorRedirectOutput {
        public static var redirectedToStandardOutput: Self { StandardErrorRedirectOutput() }
    }

#endif
