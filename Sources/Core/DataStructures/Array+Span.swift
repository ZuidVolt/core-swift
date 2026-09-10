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
