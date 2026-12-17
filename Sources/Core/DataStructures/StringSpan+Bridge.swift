// Sources/Core/DataStructures/StringSpan+Bridge.swift

extension Span where Element == UInt8 {
    /// Zero-copy projection from a byte Span to a StringSpan.
    @inlinable
    @_lifetime(copy self)
    public func asStringSpan() -> StringSpan {
        StringSpan(self)
    }
}

extension InlineList where Element == UInt8 {
    /// Borrows the active bytes of an InlineVector as a zero-copy StringSpan in a scoped closure.
    @inlinable
    public func withStringSpan<R, E: Error>(_ body: (StringSpan) throws(E) -> R) rethrows -> R {
        try withSpan { span in
            try body(StringSpan(span))
        }
    }
}

extension FixedList where Element == UInt8 {
    /// Borrows the active bytes of an allocated FixedList as a zero-copy StringSpan in a scoped closure.
    @inlinable
    public func withStringSpan<R, E: Error>(_ body: (StringSpan) throws(E) -> R) rethrows -> R {
        try withSpan { span in
            try body(StringSpan(span))
        }
    }
}

extension List where Element == UInt8 {
    /// Borrows the active bytes of an allocated List as a zero-copy StringSpan in a scoped closure.
    @inlinable
    public func withStringSpan<R, E: Error>(_ body: (StringSpan) throws(E) -> R) rethrows -> R {
        try withSpan { span in
            try body(StringSpan(span))
        }
    }
}

#if CORE_HAS_HOST_OS || !Embedded
    extension String {
        /// Borrows the contiguous UTF-8 storage of this String as a zero-copy StringSpan.
        @inlinable
        public func withStringSpan<R, E: Error>(_ body: (StringSpan) throws(E) -> R) rethrows -> R {
            try self.utf8.withContiguousStorageIfAvailable { buf in
                try body(StringSpan(Span(_unsafeElements: buf)))
            }
                ?? {
                    var str = self
                    return try str.withUTF8 { buf in
                        try body(StringSpan(Span(_unsafeElements: buf)))
                    }
                }()
        }
    }
#endif

extension StaticString {
    /// Borrows the static UTF-8 bytes of this StaticString as a zero-copy StringSpan.
    @inlinable
    public func withStringSpan<R, E: Error>(_ body: (StringSpan) throws(E) -> R) rethrows -> R {
        if self.utf8CodeUnitCount == 0 {
            return try body(StringSpan())
        }
        let buf = UnsafeBufferPointer(start: self.utf8Start, count: self.utf8CodeUnitCount)
        let span = Span(_unsafeElements: buf)
        return try body(StringSpan(span))
    }

    /// Zero-copy projection of static string bytes to StringSpan.
    @_unsafeNonescapableResult
    @inlinable
    @_lifetime(borrow self)
    public func asStringSpan() -> StringSpan {
        if self.utf8CodeUnitCount == 0 {
            return StringSpan()
        }
        let buf = UnsafeBufferPointer(start: self.utf8Start, count: self.utf8CodeUnitCount)
        return StringSpan(Span(_unsafeElements: buf))
    }

    /// Zero-copy projection of static string bytes to ByteSpan.
    @_unsafeNonescapableResult
    @inlinable
    @_lifetime(borrow self)
    public func asByteSpan() -> ByteSpan {
        asStringSpan().asByteSpan()
    }
}

extension StringSpan {
    #if CORE_HAS_HOST_OS || !Embedded
        /// Converts this StringSpan to a standard heap-allocated Swift String
        @inlinable
        public func toString() -> String {
            bytes.withUnsafeBufferPointer { buf in
                String(decoding: buf, as: UTF8.self)
            }
        }
    #endif

    /// Zero-copy projection from a StringSpan to a ByteSpan.
    @inlinable
    @_lifetime(copy self)
    public func asByteSpan() -> ByteSpan {
        ByteSpan(self.bytes)
    }
}

extension Span where Element == UInt8 {
    /// Zero-copy projection from a byte Span to a ByteSpan.
    @inlinable
    @_lifetime(copy self)
    public func asByteSpan() -> ByteSpan {
        ByteSpan(self)
    }
}
