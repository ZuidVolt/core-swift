#if AsyncIO
    // Sources/Core/OS/IO/AsyncLineSequence.swift

    #if !Embedded
        import Synchronization

        /// An asynchronous sequence of lines streamed from a non-blocking file descriptor,
        /// driven by `IO.Reactor.Driver` with typed throws `throws(IO.Error)`.
        public struct AsyncLineSequence: AsyncSequence, Sendable {
            public typealias Element = String

            /// A line delimiter set, mirroring swift-subprocess `StringSequence.Separator`.
            public enum Separator: Sendable, Hashable {
                /// Unicode line boundaries: LF, VT, FF, CR, CR+LF, NEL, LS, PS
                /// (matching upstream's documented set). CR+LF matches as one
                /// unit via longest-match; lone CR splits on its own.
                case lineBreaks
                /// Custom delimiters as Unicode scalars, matched by UTF-8 bytes.
                /// Units are excluded from returned lines.
                /// An empty list never splits: the whole stream is one line.
                case unicodeScalarSequence([Unicode.Scalar])
            }

            @usableFromInline
            final class DescriptorState: @unchecked Sendable {
                let rawFd: Int32
                let maxLineLength: Int
                let backend: IO.Backend
                /// Pre-encoded UTF-8 patterns; the full line-break set for `.lineBreaks`.
                let separatorPatterns: [[UInt8]]
                private let isIterating = Atomic<Bool>(false)

                init(rawFd: Int32, maxLineLength: Int, backend: IO.Backend, separator: Separator) {
                    self.rawFd = rawFd
                    self.maxLineLength = maxLineLength
                    self.backend = backend
                    switch separator {
                    case .lineBreaks:
                        // LF, VT, FF, CR, CR+LF, NEL, LS, PS. The matcher takes
                        // the longest match, so CR+LF wins over lone CR.
                        self.separatorPatterns = [
                            [10], [11], [12], [13], [13, 10],
                            [0xC2, 0x85], [0xE2, 0x80, 0xA8], [0xE2, 0x80, 0xA9],
                        ]
                    case .unicodeScalarSequence(let scalars):
                        // Encoded with the canonical scalar emitter; one small
                        // array per scalar either way.
                        var patterns: [[UInt8]] = []
                        patterns.reserveCapacity(scalars.count)
                        for scalar in scalars {
                            var bytes: [UInt8] = []
                            formatRune(scalar) { bytes.append($0) }
                            patterns.append(bytes)
                        }
                        self.separatorPatterns = patterns
                    }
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

            private let state: DescriptorState

            public init(
                owningFd: Int32,
                maxLineLength: Int = 65_536,
                backend: IO.Backend = IO.Backend.current,
                separator: Separator = .lineBreaks
            ) {
                self.state = DescriptorState(
                    rawFd: owningFd, maxLineLength: maxLineLength, backend: backend, separator: separator)
            }

            public func makeAsyncIterator() -> AsyncIterator {
                let claimed = state.claimIteration()
                return AsyncIterator(state: state, isAuthorized: claimed)
            }

            public final class AsyncIterator: AsyncIteratorProtocol, @unchecked Sendable {
                public typealias Element = String

                private let state: DescriptorState
                private let isAuthorized: Bool
                private var buffer: [UInt8]
                private var cursor: Int
                private var limit: Int
                private var isEOF: Bool

                fileprivate init(state: DescriptorState, isAuthorized: Bool) {
                    self.state = state
                    self.isAuthorized = isAuthorized
                    self.buffer = [UInt8](repeating: 0, count: 4_096)
                    self.cursor = 0
                    self.limit = 0
                    self.isEOF = false
                }

                /// Length of the longest separator pattern matching at `index`, or nil.
                /// Patterns were pre-encoded at init; empty patterns never match.
                private func matchLength(after index: Int) -> Int? {
                    var best = 0
                    for pattern in state.separatorPatterns {
                        guard !pattern.isEmpty, index + pattern.count <= limit else { continue }
                        var matches = true
                        for j in 0..<pattern.count where buffer[index + j] != pattern[j] {
                            matches = false
                            break
                        }
                        if matches {
                            best = Swift.max(best, pattern.count)
                        }
                    }
                    return best > 0 ? best : nil
                }

                public func next() async throws(IO.Error) -> String? {
                    guard isAuthorized else {
                        throw IO.Error.busy
                    }
                    let rawFd = state.rawFd
                    let backend = state.backend
                    let maxLineLength = state.maxLineLength

                    while true {
                        // 1. Search for a separator in currently buffered bytes.
                        // Leftmost position wins; longest pattern wins ties (so
                        // CR+LF matches as one unit, lone CR on its own).
                        let match: (lineEnd: Int, nextCursor: Int)? = {
                            var idx = cursor
                            while idx < limit {
                                if let len = matchLength(after: idx) {
                                    return (idx, idx + len)
                                }
                                idx += 1
                            }
                            return nil
                        }()
                        if let match {
                            let line = String(decoding: buffer[cursor..<match.lineEnd], as: UTF8.self)
                            cursor = match.nextCursor
                            return line
                        }

                        // 2. If EOF was reached, return remainder or finish
                        if isEOF {
                            if cursor < limit {
                                let remainder = String(decoding: buffer[cursor..<limit], as: UTF8.self)
                                cursor = limit
                                return remainder
                            }
                            return nil
                        }

                        // 3. Compact unconsumed bytes to buffer head
                        if cursor > 0 {
                            let remaining = limit - cursor
                            for i in 0..<remaining {
                                buffer[i] = buffer[cursor + i]
                            }
                            cursor = 0
                            limit = remaining
                        }

                        // 4. Expand buffer capacity if line exceeds current buffer size
                        if limit >= buffer.count {
                            if buffer.count >= maxLineLength {
                                throw IO.Error.noSpace
                            }
                            buffer.append(contentsOf: repeatElement(0, count: buffer.count))
                        }

                        // 5. Read more bytes from descriptor
                        var n = -1
                        var err: IO.Error?
                        let start = limit
                        let maxRead = buffer.count - start

                        buffer.withUnsafeMutableBytes { rawBuf in
                            guard let base = rawBuf.baseAddress else { return }
                            let dest = base.advanced(by: start)
                            let ret = backend.read(rawFd, dest, maxRead)
                            if ret >= 0 {
                                n = ret
                            } else {
                                err = backend.lastError()
                            }
                        }

                        if n == 0 {
                            isEOF = true
                            continue
                        }

                        if n > 0 {
                            limit += n
                            continue
                        }

                        if let err {
                            if err == .interrupted {
                                continue
                            }
                            if err == .wouldBlock {
                                try await IO.Reactor.Driver.waitForRead(fd: rawFd, backend: backend)
                                continue
                            }
                            throw err
                        }
                    }
                }
            }
        }

        #if FS
            extension FS.File {
                /// Consumes this file descriptor and returns an `AsyncLineSequence` streaming lines.
                ///
                /// For event-driven non-blocking behavior, ensure the file was opened with `Flags.nonBlocking`
                /// or configured via `setNonBlocking(true)`. A sequence admits a single
                /// live iterator: a second concurrent iterator throws `IO.Error.busy`
                /// instead of interleaving. (Contrast `SubprocessOutputSequence.lines`,
                /// which duplicates the descriptor per call with a shared file offset.)
                public consuming func lines(maxLineLength: Int = 65_536) -> AsyncLineSequence {
                    let fd = release()
                    return AsyncLineSequence(owningFd: fd, maxLineLength: maxLineLength, backend: Self.backend)
                }
            }
        #endif

        #if Net
            extension Net.Socket {
                /// Consumes this socket and returns an `AsyncLineSequence` streaming lines.
                public consuming func lines(maxLineLength: Int = 65_536) -> AsyncLineSequence {
                    let fd = release()
                    return AsyncLineSequence(owningFd: fd, maxLineLength: maxLineLength, backend: IO.Backend.current)
                }
            }
        #endif

        extension IO {
            public typealias AsyncLineSequence = Core.AsyncLineSequence
        }

    #endif

#endif
