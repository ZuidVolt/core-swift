// Sources/Core/DataStructures/Array+Span.swift

extension Array {
    /// Executes a closure with a borrowed read-only Span over the array's contiguous storage.
    @inlinable
    public func withSpan<R, E: Error>(_ body: (Span<Element>) throws(E) -> R) rethrows -> R {
        try self.withUnsafeBufferPointer { buf in
            try body(Span(_unsafeElements: buf))
        }
    }

    /// Executes a closure with an exclusive mutable Span over the array's contiguous storage.
    @inlinable
    public mutating func withMutableSpan<R, E: Error>(
        _ body: (inout MutableSpan<Element>) throws(E) -> R
    ) rethrows -> R {
        try self.withUnsafeMutableBufferPointer { buf in
            var span = MutableSpan(_unsafeElements: buf)
            return try body(&span)
        }
    }
}

extension ContiguousArray {
    /// Executes a closure with a borrowed read-only Span over the contiguous array's storage.
    @inlinable
    public func withSpan<R, E: Error>(_ body: (Span<Element>) throws(E) -> R) rethrows -> R {
        try self.withUnsafeBufferPointer { buf in
            try body(Span(_unsafeElements: buf))
        }
    }

    /// Executes a closure with an exclusive mutable Span over the contiguous array's storage.
    @inlinable
    public mutating func withMutableSpan<R, E: Error>(
        _ body: (inout MutableSpan<Element>) throws(E) -> R
    ) rethrows -> R {
        try self.withUnsafeMutableBufferPointer { buf in
            var span = MutableSpan(_unsafeElements: buf)
            return try body(&span)
        }
    }
}

extension Array where Element == UInt8 {
    /// Executes a closure with a borrowed read-only ByteSpan over the array's contiguous storage.
    @inlinable
    public func withByteSpan<R, E: Error>(_ body: (ByteSpan) throws(E) -> R) throws(E) -> R {
        try self.withUnsafeBufferPointer { (buf) throws(E) -> R in
            try body(ByteSpan(Span(_unsafeElements: buf)))
        }
    }

    /// Borrows this byte array as a zero-copy ByteSpan.
    @_unsafeNonescapableResult
    @inlinable
    @_lifetime(borrow self)
    public func asByteSpan() -> ByteSpan {
        let ptr = self.withUnsafeBufferPointer { $0 }
        return ByteSpan(Span(_unsafeElements: ptr))
    }

    /// Executes a closure with an exclusive mutable ByteSpan over the array's contiguous storage.
    @inlinable
    public mutating func withMutableByteSpan<R, E: Error>(
        _ body: (inout MutableByteSpan) throws(E) -> R
    ) throws(E) -> R {
        try self.withUnsafeMutableBufferPointer { (buf) throws(E) -> R in
            var span = MutableByteSpan(MutableSpan(_unsafeElements: buf))
            return try body(&span)
        }
    }

    /// Executes a closure with a sequential ByteWriter over the array's contiguous storage.
    @inlinable
    public mutating func withByteWriter<R, E: Error>(
        _ body: (inout ByteWriter) throws(E) -> R
    ) rethrows -> R {
        try self.withUnsafeMutableBufferPointer { buf in
            var writer = ByteWriter(MutableByteSpan(MutableSpan(_unsafeElements: buf)))
            return try body(&writer)
        }
    }

    /// Executes a closure with a sequential ByteReader over the array's contiguous storage.
    @inlinable
    public func withByteReader<R, E: Error>(_ body: (inout ByteReader) throws(E) -> R) rethrows -> R {
        try withByteSpan { span in
            var reader = ByteReader(span)
            return try body(&reader)
        }
    }
}

extension ContiguousArray where Element == UInt8 {
    /// Executes a closure with a borrowed read-only ByteSpan over the contiguous array's storage.
    @inlinable
    public func withByteSpan<R, E: Error>(_ body: (ByteSpan) throws(E) -> R) throws(E) -> R {
        try self.withUnsafeBufferPointer { (buf) throws(E) -> R in
            try body(ByteSpan(Span(_unsafeElements: buf)))
        }
    }

    /// Executes a closure with an exclusive mutable ByteSpan over the contiguous array's storage.
    @inlinable
    public mutating func withMutableByteSpan<R, E: Error>(
        _ body: (inout MutableByteSpan) throws(E) -> R
    ) throws(E) -> R {
        try self.withUnsafeMutableBufferPointer { (buf) throws(E) -> R in
            var span = MutableByteSpan(MutableSpan(_unsafeElements: buf))
            return try body(&span)
        }
    }

    /// Executes a closure with a sequential ByteWriter over the contiguous array's storage.
    @inlinable
    public mutating func withByteWriter<R, E: Error>(
        _ body: (inout ByteWriter) throws(E) -> R
    ) rethrows -> R {
        try self.withUnsafeMutableBufferPointer { buf in
            var writer = ByteWriter(MutableByteSpan(MutableSpan(_unsafeElements: buf)))
            return try body(&writer)
        }
    }

    /// Executes a closure with a sequential ByteReader over the array's contiguous storage.
    @inlinable
    public func withByteReader<R, E: Error>(_ body: (inout ByteReader) throws(E) -> R) rethrows -> R {
        try withByteSpan { span in
            var reader = ByteReader(span)
            return try body(&reader)
        }
    }
}

#if !Embedded
    extension Array where Element: BitwiseCopyable {
        /// Initializes a Swift `Array` by copying elements from a borrowed `List`.
        @inlinable
        public init(_ list: borrowing List<Element>) {
            self.init()
            self.reserveCapacity(list.count)
            list.withSpan { span in
                span.withUnsafeBufferPointer { buf in
                    self.append(contentsOf: buf)
                }
            }
        }
    }

    extension ContiguousArray where Element: BitwiseCopyable {
        /// Initializes a Swift `ContiguousArray` by copying elements from a borrowed `List`.
        @inlinable
        public init(_ list: borrowing List<Element>) {
            self.init()
            self.reserveCapacity(list.count)
            list.withSpan { span in
                span.withUnsafeBufferPointer { buf in
                    self.append(contentsOf: buf)
                }
            }
        }
    }
#endif

extension List where Element == UInt8 {
    /// Executes a closure with a borrowed read-only ByteSpan over the list's contiguous storage.
    @inlinable
    public func withByteSpan<R, E: Error>(_ body: (ByteSpan) throws(E) -> R) rethrows -> R {
        try withSpan { span in
            try body(ByteSpan(span))
        }
    }

    /// Executes a closure with an exclusive mutable ByteSpan over the list's contiguous storage.
    @inlinable
    public mutating func withMutableByteSpan<R, E: Error>(
        _ body: (inout MutableByteSpan) throws(E) -> R
    ) rethrows -> R {
        let active = UnsafeMutableBufferPointer(start: buffer.baseAddress, count: _count)
        var byteSpan = MutableByteSpan(MutableSpan(_unsafeElements: active))
        return try body(&byteSpan)
    }

    /// Executes a closure with a sequential ByteWriter over the list's contiguous storage.
    @inlinable
    public mutating func withByteWriter<R, E: Error>(
        _ body: (inout ByteWriter) throws(E) -> R
    ) rethrows -> R {
        let active = UnsafeMutableBufferPointer(start: buffer.baseAddress, count: _count)
        var writer = ByteWriter(MutableByteSpan(MutableSpan(_unsafeElements: active)))
        return try body(&writer)
    }

    /// Executes a closure with a sequential ByteReader over the list's contiguous storage.
    @inlinable
    public func withByteReader<R, E: Error>(_ body: (inout ByteReader) throws(E) -> R) rethrows -> R {
        try withByteSpan { span in
            var reader = ByteReader(span)
            return try body(&reader)
        }
    }
}
