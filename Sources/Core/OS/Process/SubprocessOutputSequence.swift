#if Process
    // Sources/Core/OS/Process/SubprocessOutputSequence.swift

    import CoreCxx
    import Synchronization

    #if !Embedded

        /// An asynchronous sequence that streams output chunks from a child process.
        ///
        /// Driven by `IO.Reactor.Driver` via `backend.read` on a non-blocking pipe.
        public struct SubprocessOutputSequence: AsyncSequence, @unchecked Sendable {
            public typealias Element = Buffer

            /// An immutable collection of bytes yielded by `SubprocessOutputSequence`.
            public struct Buffer: Sendable, RandomAccessCollection, ExpressibleByArrayLiteral {
                public typealias Element = UInt8
                public typealias Index = Int
                public typealias ArrayLiteralElement = UInt8

                public let data: [UInt8]

                public init(data: [UInt8]) {
                    self.data = data
                }

                public init(arrayLiteral elements: UInt8...) {
                    self.data = elements
                }

                public var startIndex: Int { data.startIndex }
                public var endIndex: Int { data.endIndex }
                public subscript(position: Int) -> UInt8 { data[position] }

                public var count: Int { data.count }
                public var isEmpty: Bool { data.isEmpty }

                public func withUnsafeBytes<R, E: Error>(_ body: (UnsafeRawBufferPointer) throws(E) -> R) rethrows -> R {
                    try data.withUnsafeBytes(body)
                }

                /// Executes a closure with a borrowed read-only ByteSpan over the buffer's contiguous storage.
                @inlinable
                public func withByteSpan<R, E: Error>(_ body: (ByteSpan) throws(E) -> R) rethrows -> R {
                    try data.withByteSpan(body)
                }

                /// A read-only ByteSpan over the buffer's contiguous storage.
                @_unsafeNonescapableResult
                @inlinable
                @_lifetime(borrow self)
                public func asByteSpan() -> ByteSpan {
                    data.asByteSpan()
                }

                /// Borrows the underlying Span<UInt8>.
                @_unsafeNonescapableResult
                @inlinable
                @_lifetime(borrow self)
                public func asSpan() -> Span<UInt8> {
                    asByteSpan().asSpan()
                }
            }

            fileprivate final class State: @unchecked Sendable {
                let rawFd: Int32
                let backend: IO.Backend
                let processIdentifier: Int32
                private let isIterating = Atomic<Bool>(false)

                init(rawFd: Int32, backend: IO.Backend, processIdentifier: Int32) {
                    self.rawFd = rawFd
                    self.backend = backend
                    self.processIdentifier = processIdentifier
                }

                deinit {
                    if rawFd >= 0 {
                        _ = backend.close(rawFd)
                    }
                }

                func claimIteration() -> Bool {
                    isIterating.compareExchange(
                        expected: false,
                        desired: true,
                        ordering: .acquiringAndReleasing
                    ).exchanged
                }
            }

            private let state: State

            public init(rawFd: Int32, backend: IO.Backend = FS.File.backend, processIdentifier: Int32) {
                self.state = State(rawFd: rawFd, backend: backend, processIdentifier: processIdentifier)
            }

            public init(file: consuming FS.File, backend: IO.Backend = FS.File.backend, processIdentifier: Int32) {
                self.init(rawFd: file.release(), backend: backend, processIdentifier: processIdentifier)
            }

            public func makeAsyncIterator() -> AsyncIterator {
                let claimed = state.claimIteration()
                return AsyncIterator(state: state, isAuthorized: claimed)
            }

            /// Exposes this output sequence as a line-by-line stream.
            ///
            /// Each call duplicates the underlying descriptor, so concurrent
            /// iterations do not share a cursor — but duplicates of one open file
            /// description share its offset, and concurrent line iterators will
            /// interleave rather than each receiving a full copy of the stream.
            public var lines: AsyncLineSequence {
                lines()
            }

            /// Exposes this output sequence as a line-by-line stream split on a
            /// custom separator (default `.lineBreaks`, matching `.lines`).
            ///
            /// Same duplication contract as `lines`: one duplicated descriptor per
            /// call, shared file offset across duplicates — do not iterate two
            /// line sequences from one output concurrently and expect two full
            /// streams.
            public func lines(using separator: AsyncLineSequence.Separator = .lineBreaks) -> AsyncLineSequence {
                let dupFd = state.rawFd >= 0 ? state.backend.duplicate(state.rawFd) : -1
                return AsyncLineSequence(owningFd: dupFd, backend: state.backend, separator: separator)
            }

            public struct AsyncIterator: AsyncIteratorProtocol {
                public typealias Element = Buffer

                private let state: State
                private let isAuthorized: Bool
                private var isEOF: Bool = false
                private var buffer: [UInt8]

                fileprivate init(state: State, isAuthorized: Bool) {
                    self.state = state
                    self.isAuthorized = isAuthorized
                    self.buffer = [UInt8](repeating: 0, count: 8_192)
                }

                public mutating func next() async -> Buffer? {
                    guard isAuthorized, !isEOF, state.rawFd >= 0 else { return nil }

                    while true {
                        var attemptCount: Int = -1
                        var attemptErr: IO.Error?

                        buffer.withUnsafeMutableBytes { rawBuf in
                            guard let base = rawBuf.baseAddress else { return }
                            let n = state.backend.read(state.rawFd, base, rawBuf.count)
                            if n >= 0 {
                                attemptCount = n
                            } else {
                                attemptErr = state.backend.lastError()
                            }
                        }

                        if attemptCount >= 0 {
                            if attemptCount == 0 {
                                isEOF = true
                                return nil
                            }
                            return Buffer(data: Array(buffer[0..<attemptCount]))
                        }

                        if let err = attemptErr {
                            if err == .interrupted { continue }
                            if err == .wouldBlock {
                                do {
                                    try await IO.Reactor.Driver.waitForRead(fd: state.rawFd, backend: state.backend)
                                    continue
                                } catch {
                                    isEOF = true
                                    return nil
                                }
                            }
                            // A non-throwing iterator cannot surface I/O errors:
                            // callers see a clean EOF instead (F23). Mid-stream
                            // failures therefore truncate silently; prefer
                            // `captureOutput` when error identity matters.
                            isEOF = true
                            return nil
                        }
                    }
                }
            }
        }

    #endif

#endif
