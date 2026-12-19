#if FS
    // Sources/Core/OS/BufferedReader.swift

    extension IO {
        /// Default stack-buffered reader typealias.
        ///
        /// The reader keeps its whole buffer inline on the stack, so `BufferSize`
        /// is a stack budget, not a heap budget (frame = buffer + 12 B on 32-bit,
        /// + 24 B on 64-bit):
        ///
        /// - Embedded: 512 B buffer, 524 B frame on rv32. An MCU has 4-8 KiB of
        ///   stack in total, so the old 4 KiB default was the entire stack.
        ///   Matches `DefaultCopyBuffer`'s embedded budget; measured line-reading
        ///   throughput is within ~25% of the 1024 B optimum, with one driver read
        ///   per 512 bytes. Use `IO.BufferedReader<N>` explicitly for a different
        ///   trade-off.
        /// - Hosted: 4 KiB buffer, 4120 B frame on 64-bit hosts. Kept for bulk
        ///   reads and page-sized kernel transfers; line-scanning measurements
        ///   favour 512-1024 B, so this is a conservative status quo, not the
        ///   measured optimum.
        #if Embedded
            public typealias DefaultBufferedReader = BufferedReader<512>
        #else
            public typealias DefaultBufferedReader = BufferedReader<4_096>
        #endif

        /// A zero-heap, stack-buffered reader wrapping a borrowed file descriptor.
        ///
        /// Direct analog to Rust's `std::io::BufReader`.
        /// Maintains an internal inline stack buffer of `BufferSize` bytes
        /// (see `DefaultBufferedReader` for the default: 512 embedded, 4096 hosted)
        /// to eliminate $O(N)$ single-byte system call context switches when reading streams.
        ///
        /// Conforms to `~Copyable, ~Escapable`, statically guaranteeing at compile time
        /// that the buffered reader cannot outlive the underlying file descriptor.
        public struct BufferedReader<let BufferSize: Int>: ~Copyable, ~Escapable {
            @usableFromInline
            internal var rawFd: Int32

            @usableFromInline
            internal var storage: InlineArray<BufferSize, UInt8>

            @usableFromInline
            internal var cursor: Int

            @usableFromInline
            internal var limit: Int

            /// Creates a buffered reader borrowing an owning `FS.File`.
            @inlinable
            @_lifetime(borrow descriptor)
            public init(_ descriptor: borrowing FS.File) {
                self.rawFd = descriptor.rawFd
                self.storage = InlineArray(repeating: 0)
                self.cursor = 0
                self.limit = 0
            }

            /// Creates a buffered reader borrowing a `FS.BorrowedFile`.
            @inlinable
            @_lifetime(borrow descriptor)
            public init(_ descriptor: borrowing FS.BorrowedFile) {
                self.rawFd = descriptor.rawFd
                self.storage = InlineArray(repeating: 0)
                self.cursor = 0
                self.limit = 0
            }

            /// Maximum capacity of the internal buffer.
            @inlinable
            public var capacity: Int {
                BufferSize
            }

            /// Number of buffered bytes currently available without performing a system call.
            @inlinable
            public var bufferedBytes: Int {
                limit - cursor
            }

            /// Consumes / discards up to `amt` bytes from the internal buffer.
            @inlinable
            public mutating func consume(_ amt: Int) {
                cursor += min(max(0, amt), limit - cursor)
            }

            @usableFromInline
            internal static func readFromFd(rawFd: Int32, _ ptr: UnsafeMutableRawPointer?, _ count: Int) throws(IO
                .Error)
                -> Int {
                let backend = IO.Backend.current
                while true {
                    let bytesRead = backend.read(rawFd, ptr, count)
                    if bytesRead >= 0 {
                        return bytesRead
                    }
                    let err = backend.lastError()
                    if err == .interrupted { continue }
                    throw err
                }
            }

            /// Refills the internal buffer if depleted.
            @usableFromInline
            mutating func fillBuf() throws(IO.Error) -> Int {
                if cursor < limit {
                    return limit - cursor
                }
                cursor = 0
                limit = 0
                let fd = rawFd
                var readErr: IO.Error?
                var n = 0
                withUnsafeMutableBytes(of: &storage) { raw in
                    do throws(IO.Error) {
                        n = try Self.readFromFd(rawFd: fd, raw.baseAddress, raw.count)
                    } catch {
                        readErr = error
                    }
                }
                if let readErr {
                    throw readErr
                }
                limit = n
                return n
            }

            /// Reads a single byte from the stream.
            ///
            /// - Returns: The next byte, or `nil` if End-Of-File has been reached.
            @inlinable
            public mutating func readByte() throws(IO.Error) -> UInt8? {
                if _slowPath(cursor >= limit) {
                    let n = try fillBuf()
                    if n == 0 { return nil }
                }
                let byte = storage[cursor]
                cursor += 1
                return byte
            }

            /// Reads up to `buffer.count` bytes into the provided mutable byte span.
            ///
            /// - Returns: The number of bytes read (0 on EOF).
            @inlinable
            public mutating func read(into buffer: inout MutableByteSpan) throws(IO.Error) -> Int {
                guard !buffer.isEmpty else { return 0 }

                // If buffer is empty, refill or read directly
                if _slowPath(cursor >= limit) {
                    // Bypass internal buffer for large reads
                    if buffer.count >= BufferSize {
                        let fd = rawFd
                        var n = 0
                        var readErr: IO.Error?
                        buffer.withUnsafeMutableBufferPointer { ptr in
                            do throws(IO.Error) {
                                n = try Self.readFromFd(rawFd: fd, ptr.baseAddress, ptr.count)
                            } catch {
                                readErr = error
                            }
                        }
                        if let readErr {
                            throw readErr
                        }
                        return n
                    }
                    let n = try fillBuf()
                    if n == 0 { return 0 }
                }

                let available = limit - cursor
                let toCopy = min(available, buffer.count)
                if _fastPath(toCopy > 0) {
                    buffer.withUnsafeMutableBufferPointer { dst in
                        withUnsafeBytes(of: storage) { src in
                            UnsafeMutableRawPointer(dst.baseAddress!).copyMemory(
                                from: src.baseAddress! + cursor, byteCount: toCopy)
                        }
                    }
                    cursor += toCopy
                }
                return toCopy
            }

            /// Reads exact bytes until `buffer` is completely filled.
            ///
            /// - Throws: `IO.Error.unexpectedEOF` if EOF is reached before filling `buffer`.
            @inlinable
            public mutating func readExact(into buffer: inout MutableByteSpan) throws(IO.Error) {
                var offset = 0
                while offset < buffer.count {
                    if _slowPath(cursor >= limit) {
                        let n = try fillBuf()
                        if n == 0 {
                            throw IO.Error.unexpectedEOF
                        }
                    }
                    let available = limit - cursor
                    let needed = buffer.count - offset
                    let toCopy = min(available, needed)
                    if _fastPath(toCopy > 0) {
                        buffer.withUnsafeMutableBufferPointer { dst in
                            withUnsafeBytes(of: storage) { src in
                                UnsafeMutableRawPointer(dst.baseAddress! + offset).copyMemory(
                                    from: src.baseAddress! + cursor, byteCount: toCopy)
                            }
                        }
                        cursor += toCopy
                        offset += toCopy
                    }
                }
            }

            @inlinable
            internal func stripTrailingNewline(from list: inout List<UInt8>) {
                if !list.isEmpty, list[list.count - 1] == 0x0A {
                    _ = list.removeLast()
                    if !list.isEmpty, list[list.count - 1] == 0x0D {
                        _ = list.removeLast()
                    }
                }
            }

            /// Reads bytes until a newline byte (`\n`, `0x0A`) is encountered or EOF is reached,
            /// appending read bytes into `list`.
            ///
            /// Uses 64-bit SWAR vector scanning (`core_bytes_find_byte`) to accelerate search across the buffer window.
            ///
            /// - Parameters:
            ///   - list: The list buffer to append line bytes into.
            ///   - strippingNewline: If `true`, strips trailing `\r` and `\n` characters before returning. Default is `false`
            ///     (preserving trailing delimiter bytes, matching Rust's `std::io::BufRead::read_line`).
            /// - Returns: `true` if at least one byte was read; `false` if EOF was reached with 0 bytes read.
            @inlinable
            public mutating func readLine(
                into list: inout List<UInt8>,
                strippingNewline: Bool = false
            ) throws(IO.Error) -> Bool {
                var anyRead = false
                while true {
                    if cursor >= limit {
                        let n = try fillBuf()
                        if n == 0 {
                            if anyRead, strippingNewline {
                                stripTrailingNewline(from: &list)
                            }
                            return anyRead
                        }
                    }

                    let available = limit - cursor
                    // 64-bit SWAR vector search for 0x0A ('\n') via ByteSpan
                    let foundIndex: Int? = withUnsafeBytes(of: storage) { raw in
                        guard let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return nil }
                        let span = ByteSpan(Span(_unsafeStart: base.advanced(by: cursor), count: available))
                        return span.firstIndex(of: 0x0A)
                    }

                    if let offset = foundIndex {
                        let countToAppend = offset + 1
                        withUnsafeBytes(of: storage) { raw in
                            if let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) {
                                let span = Span(_unsafeStart: base.advanced(by: cursor), count: countToAppend)
                                list.append(contentsOf: span)
                            }
                        }
                        cursor += countToAppend
                        if strippingNewline {
                            stripTrailingNewline(from: &list)
                        }
                        return true
                    }
                    withUnsafeBytes(of: storage) { raw in
                        if let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) {
                            let span = Span(_unsafeStart: base.advanced(by: cursor), count: available)
                            list.append(contentsOf: span)
                        }
                    }
                    cursor = limit
                    anyRead = true
                }
            }

            /// Reads all remaining bytes from this buffered stream until EOF into `list`.
            ///
            /// Available on all platforms including bare-metal embedded targets. Zero-heap
            /// when `list` is backed by an `Arena` or pre-allocated storage.
            ///
            /// - Parameter list: The list buffer to append all stream bytes into.
            /// - Returns: Total number of bytes read and appended.
            @inlinable
            @discardableResult
            public mutating func readAll(into list: inout List<UInt8>) throws(IO.Error) -> Int {
                var total = 0
                while true {
                    let available = limit - cursor
                    if available > 0 {
                        withUnsafeBytes(of: storage) { raw in
                            if let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) {
                                let span = Span(_unsafeStart: base.advanced(by: cursor), count: available)
                                list.append(contentsOf: span)
                            }
                        }
                        let (advanced, overflow) = total.addingReportingOverflow(available)
                        guard !overflow else { throw IO.Error.ioFailure }
                        total = advanced
                        cursor = limit
                    }
                    let n = try fillBuf()
                    if n == 0 { break }
                }
                return total
            }

            /// Reads all remaining bytes from this buffered stream until EOF into an `Arena`.
            ///
            /// Guarantees zero heap allocation by bump-allocating the required capacity in `arena`.
            ///
            /// - Parameter arena: The memory arena to allocate storage from.
            /// - Returns: A buffer pointer over the arena-allocated bytes.
            @inlinable
            public mutating func readAll(into arena: inout Arena) throws(IO.Error) -> UnsafeBufferPointer<UInt8> {
                let borrowed = FS.BorrowedFile(immortalRaw: rawFd)
                if let meta = try? borrowed.metadata(), meta.isFile, meta.size > 0 {
                    let currentKernelPos = (try? borrowed.seek(offset: 0, whence: .current)) ?? -1
                    if currentKernelPos >= 0 {
                        let remainingInFile = max(0, Int(meta.size) - Int(currentKernelPos))
                        let totalToRead = bufferedBytes + remainingInFile
                        guard let mem = arena.allocateRaw(bytes: totalToRead, alignment: 1) else {
                            throw IO.Error.noSpace
                        }
                        let dst = mem.assumingMemoryBound(to: UInt8.self)
                        let avail = bufferedBytes
                        if avail > 0 {
                            withUnsafeBytes(of: storage) { raw in
                                if let base = raw.baseAddress {
                                    let src = base.assumingMemoryBound(to: UInt8.self).advanced(by: cursor)
                                    dst.update(from: src, count: avail)
                                }
                            }
                            cursor = limit
                        }
                        if remainingInFile > 0 {
                            var slice = MutableByteSpan(
                                MutableSpan(_unsafeStart: dst.advanced(by: avail), count: remainingInFile))
                            try borrowed.readExact(into: &slice)
                        }
                        return UnsafeBufferPointer(start: UnsafePointer(dst), count: totalToRead)
                    }
                }

                // Fallback for streams of unknown length (pipes, sockets)
                var list = List<UInt8>(allocator: .system)
                _ = try readAll(into: &list)
                guard let mem = arena.allocateRaw(bytes: list.count, alignment: 1) else {
                    throw IO.Error.noSpace
                }
                let dst = mem.assumingMemoryBound(to: UInt8.self)
                list.withSpan { span in
                    span.withUnsafeBufferPointer { buf in
                        if let src = buf.baseAddress, !buf.isEmpty {
                            dst.update(from: src, count: buf.count)
                        }
                    }
                }
                return UnsafeBufferPointer(start: UnsafePointer(dst), count: list.count)
            }

            #if !Embedded
                /// Reads a UTF-8 string line until `\n` or EOF.
                ///
                /// - Parameter strippingNewline: If `true`, strips trailing `\r` and `\n` characters, matching
                ///   Swift's standard library `readLine()`. Default is `false` (preserving trailing newline delimiters).
                /// - Returns: The line as a `String`, or `nil` on EOF.
                @inlinable
                public mutating func readLine(strippingNewline: Bool = false) throws(IO.Error) -> String? {
                    var list = List<UInt8>()
                    let readSomething = try readLine(into: &list, strippingNewline: strippingNewline)
                    guard readSomething else { return nil }
                    return list.withSpan { span in
                        span.withUnsafeBufferPointer { ptr in
                            String(decoding: ptr, as: UTF8.self)
                        }
                    }
                }

                /// Reads all remaining bytes until EOF into a newly allocated Swift array.
                @inlinable
                @diagnose(ReturnTypeImplicitCopy, as: ignored, reason: "Cold-path scripting API returning owned bytes")
                public mutating func readAll() throws(IO.Error) -> [UInt8] {
                    var list = List<UInt8>()
                    _ = try readAll(into: &list)
                    var result = [UInt8]()
                    result.reserveCapacity(list.count)
                    list.withSpan { span in
                        span.withUnsafeBufferPointer { buf in
                            result.append(contentsOf: buf)
                        }
                    }
                    return result
                }

                /// Reads all remaining bytes as a UTF-8 decoded string until EOF.
                @inlinable
                public mutating func readString() throws(IO.Error) -> String {
                    var list = List<UInt8>()
                    _ = try readAll(into: &list)
                    return list.withSpan { span in
                        span.withUnsafeBufferPointer { ptr in
                            String(decoding: ptr, as: UTF8.self)
                        }
                    }
                }
            #endif
        }
    }

    extension FS.BorrowedFile {
        /// Creates a zero-heap default-sized buffered reader borrowing this file descriptor.
        /// The default inline buffer is 512 bytes on Embedded and 4 KiB on hosted targets.
        @inlinable
        @_lifetime(borrow self)
        public func buffered() -> IO.DefaultBufferedReader {
            IO.DefaultBufferedReader(self)
        }

        /// Creates a custom-sized stack-buffered reader borrowing this file descriptor.
        @inlinable
        @_lifetime(borrow self)
        public func buffered<let N: Int>() -> IO.BufferedReader<N> {
            IO.BufferedReader<N>(self)
        }
    }

    extension FS.File {
        /// Creates a zero-heap default-sized buffered reader borrowing this file descriptor.
        /// The default inline buffer is 512 bytes on Embedded and 4 KiB on hosted targets.
        @inlinable
        @_lifetime(borrow self)
        public func buffered() -> IO.DefaultBufferedReader {
            IO.DefaultBufferedReader(self)
        }

        /// Creates a custom-sized stack-buffered reader borrowing this file descriptor.
        @inlinable
        @_lifetime(borrow self)
        public func buffered<let N: Int>() -> IO.BufferedReader<N> {
            IO.BufferedReader<N>(self)
        }
    }
#endif
