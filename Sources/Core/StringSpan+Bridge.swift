// Sources/Core/StringSpan+Bridge.swift

extension Span where Element == UInt8 {
    /// Zero-copy projection from a byte Span to a StringSpan.
    @inlinable
    @_lifetime(copy self)
    public func asStringSpan() -> StringSpan {
        StringSpan(self)
    }
}

extension FixedArray where Element == UInt8 {
    /// Zero-copy projection of the active bytes in an inline FixedArray to a StringSpan.
    @inlinable
    @_lifetime(borrow self)
    public func asStringSpan() -> StringSpan {
        StringSpan(self.asSpan())
    }
}

extension String {
    /// Borrows the contiguous UTF-8 storage of this String as a zero-copy StringSpan.
    @inlinable
    public func withStringSpan<R>(_ body: (StringSpan) throws -> R) rethrows -> R {
        var str = self
        return try str.withUTF8 { buf in
            let span = Span(_unsafeElements: buf)
            return try body(StringSpan(span))
        }
    }
}

extension StaticString {
    /// Borrows the static UTF-8 bytes of this StaticString as a zero-copy StringSpan.
    @inlinable
    public func withStringSpan<R>(_ body: (StringSpan) throws -> R) rethrows -> R {
        if self.utf8CodeUnitCount == 0 {
            return try body(StringSpan())
        }
        let buf = UnsafeBufferPointer(start: self.utf8Start, count: self.utf8CodeUnitCount)
        let span = Span(_unsafeElements: buf)
        return try body(StringSpan(span))
    }
}

extension StringSpan {
    /// Converts this StringSpan to a standard heap-allocated Swift String
    @inlinable
    public func toString() -> String {
        bytes.withUnsafeBufferPointer { buf in
            String(decoding: buf, as: UTF8.self)
        }
    }
}
