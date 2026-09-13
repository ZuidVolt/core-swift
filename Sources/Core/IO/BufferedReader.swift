// Sources/Core/IO/BufferedReader.swift

/// Default 4KB buffered reader typealias.
public typealias DefaultBufferedReader = BufferedReader<4_096>

/// A zero-heap, stack-buffered reader wrapping a borrowed file descriptor.
///
/// Direct analog to Rust's `std::io::BufReader`.
/// Maintains an internal inline stack buffer of `BufferSize` bytes (default 4096)
/// to eliminate $O(N)$ single-byte system call context switches when reading streams.
///
/// Conforms to `~Copyable, ~Escapable`, statically guaranteeing at compile time
/// that the buffered reader cannot outlive the underlying file descriptor.
public struct BufferedReader<let BufferSize: Int>: ~Copyable, ~Escapable {
    @usableFromInline
    internal var rawFd: CInt

    @usableFromInline
    internal var storage: InlineArray<BufferSize, UInt8>

    @usableFromInline
    internal var cursor: Int

    @usableFromInline
    internal var limit: Int

    /// Creates a buffered reader borrowing an owning `FileDescriptor`.
    @inlinable
    @_lifetime(borrow descriptor)
    public init(_ descriptor: borrowing FileDescriptor) {
        self.rawFd = descriptor.rawFd
        self.storage = InlineArray(repeating: 0)
        self.cursor = 0
        self.limit = 0
    }

    /// Creates a buffered reader borrowing a `BorrowedFileDescriptor`.
    @inlinable
    @_lifetime(borrow descriptor)
    public init(_ descriptor: borrowing BorrowedFileDescriptor) {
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
        cursor = min(cursor + max(0, amt), limit)
    }

    /// Refills the internal buffer if depleted.
    @usableFromInline
    mutating func fillBuf() throws(FileError) -> Int {
        if cursor < limit {
            return limit - cursor
        }
        cursor = 0
        limit = 0
        var readErr: FileError?
        var n = 0
        withUnsafeMutableBytes(of: &storage) { raw in
            while true {
                let bytesRead = FileDescriptor.backend.read(rawFd, raw.baseAddress, raw.count)
                if bytesRead >= 0 {
                    n = bytesRead
                    return
                }
                let err = FileError.fromErrno()
                if err == .interrupted { continue }
                readErr = err
                return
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
    public mutating func readByte() throws(FileError) -> UInt8? {
        if cursor >= limit {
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
    public mutating func read(into buffer: inout MutableByteSpan) throws(FileError) -> Int {
        guard !buffer.isEmpty else { return 0 }

        // If buffer is empty, refill or read directly
        if cursor >= limit {
            // Bypass internal buffer for large reads
            if buffer.count >= BufferSize {
                let borrowed = BorrowedFileDescriptor(immortalRaw: rawFd)
                return try borrowed.read(into: &buffer)
            }
            let n = try fillBuf()
            if n == 0 { return 0 }
        }

        let available = limit - cursor
        let toCopy = min(available, buffer.count)
        for i in 0..<toCopy {
            buffer[i] = storage[cursor + i]
        }
        cursor += toCopy
        return toCopy
    }

    /// Reads exact bytes until `buffer` is completely filled.
    ///
    /// - Throws: `FileError.ioFailure` if EOF is reached before filling `buffer`.
    @inlinable
    public mutating func readExact(into buffer: inout MutableByteSpan) throws(FileError) {
        var offset = 0
        while offset < buffer.count {
            if cursor >= limit {
                let n = try fillBuf()
                if n == 0 {
                    throw FileError.ioFailure
                }
            }
            let available = limit - cursor
            let needed = buffer.count - offset
            let toCopy = min(available, needed)
            for i in 0..<toCopy {
                buffer[offset + i] = storage[cursor + i]
            }
            cursor += toCopy
            offset += toCopy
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
    ) throws(FileError) -> Bool {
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
    public mutating func readAll(into list: inout List<UInt8>) throws(FileError) -> Int {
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
                total += available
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
    public mutating func readAll(into arena: inout Arena) throws(FileError) -> UnsafeBufferPointer<UInt8> {
        var list = List<UInt8>(in: &arena)
        _ = try readAll(into: &list)
        let base = list.buffer.baseAddress.map { UnsafePointer($0) }
        return UnsafeBufferPointer(start: base, count: list.count)
    }

    #if !Embedded
        /// Reads a UTF-8 string line until `\n` or EOF.
        ///
        /// - Parameter strippingNewline: If `true`, strips trailing `\r` and `\n` characters, matching
        ///   Swift's standard library `readLine()`. Default is `false` (preserving trailing newline delimiters).
        /// - Returns: The line as a `String`, or `nil` on EOF.
        @inlinable
        public mutating func readLine(strippingNewline: Bool = false) throws(FileError) -> String? {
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
        public mutating func readAll() throws(FileError) -> [UInt8] {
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
        public mutating func readString() throws(FileError) -> String {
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

extension BorrowedFileDescriptor {
    /// Creates a zero-heap 4KB buffered reader borrowing this file descriptor.
    @inlinable
    @_lifetime(borrow self)
    public func buffered() -> DefaultBufferedReader {
        DefaultBufferedReader(self)
    }

    /// Creates a custom-sized stack-buffered reader borrowing this file descriptor.
    @inlinable
    @_lifetime(borrow self)
    public func buffered<let N: Int>() -> BufferedReader<N> {
        BufferedReader<N>(self)
    }
}

extension FileDescriptor {
    /// Creates a zero-heap 4KB buffered reader borrowing this file descriptor.
    @inlinable
    @_lifetime(borrow self)
    public func buffered() -> DefaultBufferedReader {
        DefaultBufferedReader(self)
    }

    /// Creates a custom-sized stack-buffered reader borrowing this file descriptor.
    @inlinable
    @_lifetime(borrow self)
    public func buffered<let N: Int>() -> BufferedReader<N> {
        BufferedReader<N>(self)
    }
}
