// Sources/Core/DataStructures/Array+Span.swift

extension Array {
    /// Executes a closure with a borrowed read-only Span over the array's contiguous storage.
    @inlinable
    public func withSpan<R>(_ body: (Span<Element>) throws -> R) rethrows -> R {
        try self.withUnsafeBufferPointer { buf in
            try body(Span(_unsafeElements: buf))
        }
    }

    /// Executes a closure with an exclusive mutable Span over the array's contiguous storage.
    @inlinable
    public mutating func withMutableSpan<R>(
        _ body: (inout MutableSpan<Element>) throws -> R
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
    public func withSpan<R>(_ body: (Span<Element>) throws -> R) rethrows -> R {
        try self.withUnsafeBufferPointer { buf in
            try body(Span(_unsafeElements: buf))
        }
    }

    /// Executes a closure with an exclusive mutable Span over the contiguous array's storage.
    @inlinable
    public mutating func withMutableSpan<R>(
        _ body: (inout MutableSpan<Element>) throws -> R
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
    public func withByteSpan<R>(_ body: (ByteSpan) throws -> R) rethrows -> R {
        try self.withUnsafeBufferPointer { buf in
            try body(ByteSpan(Span(_unsafeElements: buf)))
        }
    }

    /// Executes a closure with an exclusive mutable ByteSpan over the array's contiguous storage.
    @inlinable
    public mutating func withMutableByteSpan<R>(
        _ body: (inout MutableByteSpan) throws -> R
    ) rethrows -> R {
        try self.withUnsafeMutableBufferPointer { buf in
            var span = MutableByteSpan(MutableSpan(_unsafeElements: buf))
            return try body(&span)
        }
    }

    /// Executes a closure with a sequential ByteWriter over the array's contiguous storage.
    @inlinable
    public mutating func withByteWriter<R>(
        _ body: (inout ByteWriter) throws -> R
    ) rethrows -> R {
        try self.withUnsafeMutableBufferPointer { buf in
            var writer = ByteWriter(MutableByteSpan(MutableSpan(_unsafeElements: buf)))
            return try body(&writer)
        }
    }

    /// Executes a closure with a sequential ByteReader over the array's contiguous storage.
    @inlinable
    public func withByteReader<R>(_ body: (inout ByteReader) throws -> R) rethrows -> R {
        try withByteSpan { span in
            var reader = ByteReader(span)
            return try body(&reader)
        }
    }
}

extension ContiguousArray where Element == UInt8 {
    /// Executes a closure with a borrowed read-only ByteSpan over the contiguous array's storage.
    @inlinable
    public func withByteSpan<R>(_ body: (ByteSpan) throws -> R) rethrows -> R {
        try self.withUnsafeBufferPointer { buf in
            try body(ByteSpan(Span(_unsafeElements: buf)))
        }
    }

    /// Executes a closure with an exclusive mutable ByteSpan over the contiguous array's storage.
    @inlinable
    public mutating func withMutableByteSpan<R>(
        _ body: (inout MutableByteSpan) throws -> R
    ) rethrows -> R {
        try self.withUnsafeMutableBufferPointer { buf in
            var span = MutableByteSpan(MutableSpan(_unsafeElements: buf))
            return try body(&span)
        }
    }

    /// Executes a closure with a sequential ByteWriter over the contiguous array's storage.
    @inlinable
    public mutating func withByteWriter<R>(
        _ body: (inout ByteWriter) throws -> R
    ) rethrows -> R {
        try self.withUnsafeMutableBufferPointer { buf in
            var writer = ByteWriter(MutableByteSpan(MutableSpan(_unsafeElements: buf)))
            return try body(&writer)
        }
    }

    /// Executes a closure with a sequential ByteReader over the array's contiguous storage.
    @inlinable
    public func withByteReader<R>(_ body: (inout ByteReader) throws -> R) rethrows -> R {
        try withByteSpan { span in
            var reader = ByteReader(span)
            return try body(&reader)
        }
    }
}
