// Sources/Core/DataStructures/InlineString.swift

/// An inline, stack-allocated string buffer with compile-time fixed storage capacity.
/// Zero heap allocations, full value semantics (`Copyable`, `Sendable`), zero ARC overhead.
/// Always maintains an implicit null terminator at index `count` for O(1) zero-copy C string interop.
///
/// `InlineString` is unconditionally `Copyable` because its storage is always `UInt8`
/// (`BitwiseCopyable`) — bitwise copy is free, correct, and allocation-free.
/// See the `extension InlineString: Copyable` block for details.
public struct InlineString<let Capacity: Int>: Copyable, Sendable {
    @usableFromInline
    internal var storage: InlineArray<Capacity, UInt8>

    @usableFromInline
    internal var _count: Int

    /// Initializes an empty FixedString.
    @inlinable
    public init() {
        self.storage = InlineArray(repeating: 0)
        self._count = 0
    }

    /// Initializes a FixedString by copying the contents of a `StringSpan`.
    /// Traps if `span.count` exceeds usable capacity.
    @inlinable
    public init(_ span: StringSpan) {
        precondition(span.count <= max(Capacity - 1, 0), "StringSpan exceeds FixedString capacity")
        self.storage = InlineArray(repeating: 0)
        self._count = span.count
        for i in 0..<span.count {
            self.storage[i] = span[i]
        }
        if Capacity > 0 {
            self.storage[_count] = 0
        }
    }

    /// Initializes a FixedString by copying the contents of a Swift `String`.
    /// Traps if `string.utf8.count` exceeds usable capacity.
    #if !Embedded
        @inlinable
        public init(_ string: String) {
            self = string.withStringSpan { span in
                Self(span)
            }
        }
    #endif

    /// Number of active UTF-8 bytes currently stored.
    @inlinable
    public var count: Int {
        _count
    }

    /// Maximum number of UTF-8 characters this FixedString can hold (Capacity - 1 reserved for null terminator).
    @inlinable
    public var capacity: Int {
        max(Capacity - 1, 0)
    }

    /// Total raw bytes allocated inline (including the null terminator slot).
    @inlinable
    public var totalStorageBytes: Int {
        Capacity
    }

    /// Number of additional bytes that can be appended before reaching capacity.
    @inlinable
    public var remainingCapacity: Int {
        capacity - _count
    }

    /// Whether the string contains zero characters.
    @inlinable
    public var isEmpty: Bool {
        _count == 0
    }

    /// Whether the string has reached its maximum usable capacity.
    @inlinable
    public var isFull: Bool {
        _count >= capacity
    }

    /// Appends a single byte. Traps if capacity is exceeded.
    @inlinable
    public mutating func append(_ byte: UInt8) {
        precondition(_count < capacity, "FixedString capacity exceeded")
        storage[_count] = byte
        _count += 1
        storage[_count] = 0
    }

    /// Attempts to append a single byte, returning `false` if capacity is exceeded.
    @inlinable
    public mutating func tryAppend(_ byte: UInt8) -> Bool {
        guard _count < capacity else { return false }
        storage[_count] = byte
        _count += 1
        storage[_count] = 0
        return true
    }

    /// Executes a mutating closure transactionally.
    /// If the closure returns `false` or throws, all changes made inside the closure are atomically rolled back.
    @inlinable
    public mutating func withTransaction<E: Error>(_ body: (inout Self) throws(E) -> Bool) rethrows -> Bool {
        let checkpoint = _count
        if try body(&self) {
            return true
        }
        _count = checkpoint
        storage[_count] = 0
        return false
    }

    /// Appends a formatted integer in the specified radix (default 10). Traps if capacity is exceeded.
    @inlinable
    public mutating func appendFormatted<I: BinaryInteger>(_ value: I, radix: Int = 10, uppercase: Bool = false) {
        precondition(tryAppendFormatted(value, radix: radix, uppercase: uppercase), "FixedString capacity exceeded")
    }

    /// Attempts to append a formatted integer in the specified radix (default 10).
    /// Returns `false` without modifying string if capacity is exceeded.
    @inlinable
    public mutating func tryAppendFormatted<I: BinaryInteger>(_ value: I, radix: Int = 10, uppercase: Bool = false)
        -> Bool
    {
        withTransaction { str in
            var ok = true
            if I.isSigned {
                formatInt64(Int64(value), radix: radix, uppercase: uppercase) { byte in
                    ok = ok && str.tryAppend(byte)
                }
            } else {
                formatUInt64(UInt64(value), radix: radix, uppercase: uppercase) { byte in
                    ok = ok && str.tryAppend(byte)
                }
            }
            return ok
        }
    }

    /// Appends a formatted hexadecimal number. Traps if capacity is exceeded.
    @inlinable
    public mutating func appendHex<I: BinaryInteger>(_ value: I, prefix: Bool = false, uppercase: Bool = false) {
        precondition(tryAppendHex(value, prefix: prefix, uppercase: uppercase), "FixedString capacity exceeded")
    }

    /// Attempts to append a formatted hexadecimal number.
    /// Returns `false` without modifying string if capacity is exceeded.
    @inlinable
    public mutating func tryAppendHex<I: BinaryInteger>(_ value: I, prefix: Bool = false, uppercase: Bool = false)
        -> Bool
    {
        withTransaction { str in
            var ok = true
            formatHex(UInt64(value), prefix: prefix, uppercase: uppercase) { byte in
                ok = ok && str.tryAppend(byte)
            }
            return ok
        }
    }

    /// Appends a `StringSpan`. Traps if the combined length exceeds capacity.
    @inlinable
    public mutating func writeString(_ span: StringSpan) {
        precondition(_count + span.count <= capacity, "FixedString capacity exceeded")
        for i in 0..<span.count {
            storage[_count + i] = span[i]
        }
        _count += span.count
        storage[_count] = 0
    }

    /// Attempts to append a `StringSpan`, returning `false` if capacity is exceeded.
    @inlinable
    public mutating func tryWriteString(_ span: StringSpan) -> Bool {
        guard _count + span.count <= capacity else { return false }
        for i in 0..<span.count {
            storage[_count + i] = span[i]
        }
        _count += span.count
        storage[_count] = 0
        return true
    }

    #if CORE_HAS_HOST_OS || !Embedded
        /// Appends the UTF-8 bytes of the given Swift `String`.
        @inlinable
        public mutating func writeString(_ string: String) {
            write(string)
        }

        /// Attempts to append the UTF-8 bytes of the given Swift `String`, returning `false` if capacity is exceeded.
        @inlinable
        public mutating func tryWriteString(_ string: String) -> Bool {
            guard _count + string.utf8.count <= capacity else { return false }
            for b in string.utf8 {
                storage[_count] = b
                _count += 1
            }
            storage[_count] = 0
            return true
        }
    #endif

    /// Appends a formatted signed integer.
    @inlinable
    public mutating func writeInt(_ value: Int64, radix: Int = 10, uppercase: Bool = false) {
        formatInt64(value, radix: radix, uppercase: uppercase) { byte in
            append(byte)
        }
    }

    /// Appends a formatted unsigned integer.
    @inlinable
    public mutating func writeUInt(_ value: UInt64, radix: Int = 10, uppercase: Bool = false) {
        formatUInt64(value, radix: radix, uppercase: uppercase) { byte in
            append(byte)
        }
    }

    /// Appends a formatted hexadecimal integer.
    @inlinable
    public mutating func writeHex(_ value: UInt64, prefix: Bool = false, uppercase: Bool = false) {
        formatHex(value, prefix: prefix, uppercase: uppercase) { byte in
            append(byte)
        }
    }

    /// Appends a boolean literal (`true` or `false`).
    @inlinable
    public mutating func writeBool(_ value: Bool) {
        formatBool(value) { byte in
            append(byte)
        }
    }

    /// Appends a Unicode scalar as UTF-8 bytes.
    @inlinable
    public mutating func writeRune(_ scalar: Unicode.Scalar) {
        formatRune(scalar) { byte in
            append(byte)
        }
    }

    /// Appends a quoted and escaped string representation.
    @inlinable
    public mutating func writeQuotedString(_ span: StringSpan) {
        formatQuotedString(span) { byte in
            append(byte)
        }
    }

    /// Resets the string to empty.
    @inlinable
    public mutating func clear() {
        _count = 0
        if Capacity > 0 {
            storage[0] = 0
        }
    }

    /// Resets the string to empty (alias for clear).
    @inlinable
    public mutating func removeAll() {
        clear()
    }

    /// Removes and returns the last byte, or `nil` if empty.
    @inlinable
    public mutating func popLast() -> UInt8? {
        guard _count > 0 else { return nil }
        _count -= 1
        let val = storage[_count]
        storage[_count] = 0
        return val
    }

    /// Accesses the byte at the specified index.
    @inlinable
    public subscript(index: Int) -> UInt8 {
        precondition(index >= 0 && index < _count, "FixedString index out of bounds")
        return storage[index]
    }

    /// Slices a sub-view over the specified byte range as a non-escapable `StringSpan`.
    @inlinable
    @_lifetime(borrow self)
    public subscript(range: Range<Int>) -> StringSpan {
        precondition(
            range.lowerBound >= 0 && range.upperBound <= _count,
            "FixedString range out of bounds"
        )
        return StringSpan(storage.span.extracting(range))
    }

    /// Lends a non-escapable `StringSpan` over the active bytes tied to self's lifetime.
    @inlinable
    @_lifetime(borrow self)
    public func asStringSpan() -> StringSpan {
        StringSpan(storage.span.extracting(0..<_count))
    }

    /// Lends a raw non-escapable `Span<UInt8>` over the active bytes.
    @inlinable
    @_lifetime(borrow self)
    public func asSpan() -> Span<UInt8> {
        storage.span.extracting(0..<_count)
    }

    /// Executes a closure with a borrowed read-only Span over the active bytes.
    @inlinable
    public func withSpan<R, E: Error>(_ body: (Span<UInt8>) throws(E) -> R) rethrows -> R {
        let activeSpan = storage.span.extracting(0..<_count)
        return try body(activeSpan)
    }

    /// Executes a closure with a borrowed read-only StringSpan over the active bytes.
    @inlinable
    public func withStringSpan<R, E: Error>(_ body: (StringSpan) throws(E) -> R) rethrows -> R {
        let activeSpan = storage.span.extracting(0..<_count)
        return try body(StringSpan(activeSpan))
    }

    /// Provides access to the null-terminated C string pointer without any dynamic allocation.
    @inlinable
    public func withCString<R, E: Error>(_ body: (UnsafePointer<CChar>) throws(E) -> R) rethrows -> R {
        try storage.span.withUnsafeBufferPointer { buf in
            guard let base = buf.baseAddress else {
                return try "".withCString(body)
            }
            return try body(UnsafeRawPointer(base).assumingMemoryBound(to: CChar.self))
        }
    }
}

#if CORE_HAS_HOST_OS || !Embedded
    extension InlineString: TextOutputStream {
        /// Appends the UTF-8 bytes of the given string. Traps if capacity is exceeded.
        @inlinable
        public mutating func write(_ string: String) {
            precondition(_count + string.utf8.count <= capacity, "FixedString capacity exceeded")
            for b in string.utf8 {
                storage[_count] = b
                _count += 1
            }
            storage[_count] = 0
        }
    }
#endif

extension InlineString: ExpressibleByStringLiteral {
    /// Creates a FixedString from a string literal. Traps if the literal exceeds capacity.
    @inlinable
    public init(stringLiteral value: StaticString) {
        precondition(
            value.utf8CodeUnitCount <= max(Capacity - 1, 0),
            "String literal exceeds FixedString capacity"
        )
        self.storage = InlineArray(repeating: 0)
        self._count = value.utf8CodeUnitCount
        if _count > 0 {
            let src = value.utf8Start
            for i in 0..<_count {
                self.storage[i] = src[i]
            }
        }
        if Capacity > 0 {
            self.storage[_count] = 0
        }
    }
}

#if !Embedded
    extension InlineString: CustomStringConvertible {
        @inlinable
        public var description: String {
            toString()
        }

        /// Converts this FixedString to a standard heap-allocated Swift String.
        ///
        /// Count-based, not NUL-terminated: interior NUL bytes (e.g. from
        /// percent-decoded `%00`) are preserved, and ill-formed UTF-8 repairs
        /// per byte to U+FFFD — matching the span machinery (`==` compares
        /// `asStringSpan()`) instead of silently truncating at the first NUL
        /// the way a `String(cString:)` render would. Use `withCString` only
        /// for actual C interop, where NUL-termination is inherent.
        @inlinable
        public func toString() -> String {
            withStringSpan { sp in
                sp.withUnsafeBufferPointer { String(decoding: $0, as: UTF8.self) }
            }
        }
    }
#endif

extension InlineString: Equatable {
    @inlinable
    public static func == (lhs: InlineString<Capacity>, rhs: InlineString<Capacity>) -> Bool {
        lhs.asStringSpan() == rhs.asStringSpan()
    }
}

extension InlineString: Comparable {
    @inlinable
    public static func < (lhs: InlineString<Capacity>, rhs: InlineString<Capacity>) -> Bool {
        lhs.asStringSpan() < rhs.asStringSpan()
    }
}

extension InlineString: Hashable {
    @inlinable
    public func hash(into hasher: inout Hasher) {
        asStringSpan().hash(into: &hasher)
    }
}
