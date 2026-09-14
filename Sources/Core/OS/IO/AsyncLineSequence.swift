// Sources/Core/OS/IO/AsyncLineSequence.swift

#if !Embedded

    /// An asynchronous sequence of lines streamed from a non-blocking file descriptor,
    /// driven by `IO.Reactor.Driver` with typed throws `throws(IO.Error)`.
    public struct AsyncLineSequence: AsyncSequence, Sendable {
        public typealias Element = String

        private let rawFd: CInt
        private let maxLineLength: Int

        public init(owningFd: CInt, maxLineLength: Int = 65_536) {
            self.rawFd = owningFd
            self.maxLineLength = maxLineLength
        }

        public func makeAsyncIterator() -> AsyncIterator {
            AsyncIterator(rawFd: rawFd, maxLineLength: maxLineLength)
        }

        public final class AsyncIterator: AsyncIteratorProtocol, @unchecked Sendable {
            public typealias Element = String

            private var rawFd: CInt
            private var buffer: [UInt8]
            private var cursor: Int
            private var limit: Int
            private let maxLineLength: Int
            private var isEOF: Bool

            fileprivate init(rawFd: CInt, maxLineLength: Int) {
                self.rawFd = rawFd
                self.buffer = [UInt8](repeating: 0, count: 4_096)
                self.cursor = 0
                self.limit = 0
                self.maxLineLength = maxLineLength
                self.isEOF = false
            }

            deinit {
                if rawFd >= 0 {
                    _ = FS.File.backend.close(rawFd)
                }
            }

            public func next() async throws(IO.Error) -> String? {
                while true {
                    // 1. Search for newline in currently buffered bytes
                    if let newlineIdx = buffer[cursor..<limit].firstIndex(of: 10) {  // \n
                        var lineEnd = newlineIdx
                        // Trim trailing \r if \r\n
                        if lineEnd > cursor, buffer[lineEnd - 1] == 13 {
                            lineEnd -= 1
                        }
                        let lineBytes = Array(buffer[cursor..<lineEnd])
                        cursor = newlineIdx + 1
                        return String(decoding: lineBytes, as: UTF8.self)
                    }

                    // 2. If EOF was reached, return remainder or finish
                    if isEOF {
                        if cursor < limit {
                            let remainder = Array(buffer[cursor..<limit])
                            cursor = limit
                            return String(decoding: remainder, as: UTF8.self)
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
                        let ret = FS.File.backend.read(rawFd, dest, maxRead)
                        if ret >= 0 {
                            n = ret
                        } else {
                            err = IO.Error.fromErrno()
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
                            let driver = IO.Reactor.Driver.current ?? IO.Reactor.Driver.shared
                            try await driver.waitForRead(fd: rawFd)
                            continue
                        }
                        throw err
                    }
                }
            }
        }
    }

    extension FS.File {
        /// Consumes this file descriptor and returns an `AsyncLineSequence` streaming lines.
        ///
        /// For event-driven non-blocking behavior, ensure the file was opened with `Flags.nonBlocking`
        /// or configured via `setNonBlocking(true)`.
        public consuming func lines(maxLineLength: Int = 65_536) -> AsyncLineSequence {
            let fd = release()
            return AsyncLineSequence(owningFd: fd, maxLineLength: maxLineLength)
        }
    }

    extension IO.Socket {
        /// Consumes this socket and returns an `AsyncLineSequence` streaming lines.
        public consuming func lines(maxLineLength: Int = 65_536) -> AsyncLineSequence {
            let fd = release()
            return AsyncLineSequence(owningFd: fd, maxLineLength: maxLineLength)
        }
    }

#endif
