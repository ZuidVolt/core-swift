// Sources/Core/DataStructures/InlineString.swift
//
// Reading order: the type and its storage invariants, initialization, capacity
// state, the span-first writers and readers that form the core API, C string
// interop, formatting helpers, the always-available conformances, and finally
// the compile-time-gated extensions grouped at the end behind their gates.

/// An inline, stack-allocated string buffer with compile-time fixed storage capacity.
/// Zero heap allocations, full value semantics (`Copyable`, `Sendable`), zero ARC overhead.
/// Always maintains an implicit null terminator at index `count` for O(1) zero-copy C string interop.
///
/// `Capacity` counts raw byte slots; one slot is reserved for the terminator, so
/// `capacity` is `max(Capacity - 1, 0)` usable bytes. `count` is the source of truth
/// for content: it counts active bytes (excluding the terminator) and may include
/// interior NUL bytes, which the count-based readers preserve.
///
/// `InlineString` is unconditionally `Copyable` because its storage is always `UInt8`
/// (`BitwiseCopyable`) - bitwise copy is free, correct, and allocation-free.
public struct InlineString<let Capacity: Int>: Copyable, Sendable {
    /// Inline byte storage. Invariant: `storage[_count] == 0` whenever `_count < Capacity`,
    /// so `withCString` can hand out a valid C string without copying.
    @usableFromInline
    internal var storage: InlineArray<Capacity, UInt8>

    /// Number of active UTF-8 bytes, excluding the terminator.
    @usableFromInline
    internal var _count: Int

    // MARK: - Initialization

    /// Creates an empty string: zero bytes and, when `Capacity > 0`, a NUL at index 0.
    @inlinable
    public init() {
        self.storage = InlineArray(repeating: 0)
        self._count = 0
    }

    /// Creates a string by copying the bytes of `span` into inline storage.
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

    // MARK: - Capacity and state

    /// Number of active UTF-8 bytes currently stored.
    @inlinable
    public var count: Int {
        _count
    }

    /// Maximum number of UTF-8 bytes this string can hold: `Capacity - 1`, clamped at 0
    /// because one slot is reserved for the null terminator.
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

    /// Whether the string contains zero bytes.
    @inlinable
    public var isEmpty: Bool {
        _count == 0
    }

    /// Whether the string has reached its maximum usable capacity.
    @inlinable
    public var isFull: Bool {
        _count >= capacity
    }

    // MARK: - Writers

    /// Appends a single byte. Traps if capacity is exceeded.
    /// The terminator moves one slot forward with the count.
    @inlinable
    public mutating func append(_ byte: UInt8) {
        precondition(_count < capacity, "FixedString capacity exceeded")
        storage[_count] = byte
        _count += 1
        storage[_count] = 0
    }

    /// Attempts to append a single byte, returning `false` if capacity is exceeded
    /// (in which case the string is unchanged).
    @inlinable
    public mutating func tryAppend(_ byte: UInt8) -> Bool {
        guard _count < capacity else { return false }
        storage[_count] = byte
        _count += 1
        storage[_count] = 0
        return true
    }

    /// Appends a `StringSpan` byte by byte. Traps if the combined length exceeds capacity.
    @inlinable
    public mutating func writeString(_ span: StringSpan) {
        precondition(_count + span.count <= capacity, "FixedString capacity exceeded")
        for i in 0..<span.count {
            storage[_count + i] = span[i]
        }
        _count += span.count
        storage[_count] = 0
    }

    /// Attempts to append a `StringSpan`, returning `false` if capacity is exceeded
    /// (in which case the string is unchanged).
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

    /// Executes a mutating closure transactionally.
    ///
    /// The checkpoint is `count`. If the closure returns `false`, the count is
    /// restored and the terminator rewritten at the checkpoint - an O(1) rollback
    /// that does not scrub bytes; content past the restored count is stale but
    /// unreachable. If the closure returns `true`, its mutations are kept. A thrown
    /// error propagates unchanged and does *not* roll back.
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

    // MARK: - Reset and removal

    /// Resets the string to empty. Old bytes stay in storage but are unreachable.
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

    /// Removes and returns the last byte, or `nil` if empty. Re-terminates at the new count.
    @inlinable
    public mutating func popLast() -> UInt8? {
        guard _count > 0 else { return nil }
        _count -= 1
        let val = storage[_count]
        storage[_count] = 0
        return val
    }

    // MARK: - Span access

    /// Accesses the byte at the specified index, which must be in `0..<count`.
    @inlinable
    public subscript(index: Int) -> UInt8 {
        precondition(index >= 0 && index < _count, "FixedString index out of bounds")
        return storage[index]
    }

    /// Slices a sub-view over the specified byte range as a non-escapable `StringSpan`.
    /// The view borrows self, so self cannot be mutated while it is alive.
    @inlinable
    @_lifetime(borrow self)
    public subscript(range: Range<Int>) -> StringSpan {
        precondition(
            range.lowerBound >= 0 && range.upperBound <= _count,
            "FixedString range out of bounds"
        )
        return StringSpan(storage.span.extracting(range))
    }

    /// Lends a raw non-escapable `Span<UInt8>` over the active bytes, tied to self's lifetime.
    @inlinable
    @_lifetime(borrow self)
    public func asSpan() -> Span<UInt8> {
        storage.span.extracting(0..<_count)
    }

    /// Lends a non-escapable `StringSpan` over the active bytes tied to self's lifetime.
    @inlinable
    @_lifetime(borrow self)
    public func asStringSpan() -> StringSpan {
        StringSpan(storage.span.extracting(0..<_count))
    }

    /// Executes a closure with a borrowed read-only Span over the active bytes.
    ///
    /// The span is valid only for the duration of the call; it borrows self's
    /// storage and cannot be escaped. Zero heap.
    @inlinable
    public func withSpan<R, E: Error>(_ body: (Span<UInt8>) throws(E) -> R) throws(E) -> R {
        let activeSpan = storage.span.extracting(0..<_count)
        return try body(activeSpan)
    }

    /// Executes a closure with a borrowed read-only StringSpan over the active bytes.
    ///
    /// Same lifetime contract as `withSpan`: the span borrows self and dies with the call.
    @inlinable
    public func withStringSpan<R, E: Error>(_ body: (StringSpan) throws(E) -> R) throws(E) -> R {
        let activeSpan = storage.span.extracting(0..<_count)
        return try body(StringSpan(activeSpan))
    }

    // MARK: - C string interop

    /// Provides access to the null-terminated C string pointer without any dynamic allocation.
    ///
    /// The pointer refers to the inline storage (no copy) and is valid only for the
    /// duration of the call; do not escape it. C consumers stop at the first NUL, so
    /// interior NULs - legal content here - truncate what C sees. When storage has no
    /// base address (e.g. `Capacity == 0`), an empty string literal is used instead.
    @inlinable
    public func withCString<R, E: Error>(_ body: (UnsafePointer<CChar>) throws(E) -> R) throws(E) -> R {
        try storage.span.withUnsafeBufferPointer { buf throws(E) in
            guard let base = buf.baseAddress else {
                return try "".withCString { ptr throws(E) in
                    try body(ptr)
                }
            }
            return try body(UnsafeRawPointer(base).assumingMemoryBound(to: CChar.self))
        }
    }

    /// Runs `body` with a mutable NUL-terminated view of the full inline
    /// storage, then re-synchronizes `count` with the first NUL written.
    ///
    /// The C-write counterpart of `withCString`: a backend that fills a
    /// caller buffer writes through this pointer, and the resync afterwards
    /// makes the result readable through the normal span API. `body` may
    /// write at most `Capacity - 1` bytes plus the terminator.
    internal mutating func withMutableCString<R>(
        _ body: (UnsafeMutablePointer<CChar>) -> R
    ) -> R {
        let result = storage.span.withUnsafeBufferPointer { buf -> R in
            guard let base = buf.baseAddress else {
                // Capacity == 0: no storage exists, so hand C a stack
                // terminator instead of allocating an empty C string.
                var terminator: CChar = 0
                return withUnsafeMutablePointer(to: &terminator) { body($0) }
            }
            return body(
                UnsafeMutablePointer(mutating: UnsafeRawPointer(base).assumingMemoryBound(to: CChar.self)))
        }
        // Resync with the first NUL the C side wrote; the terminator
        // invariant must hold again before the span API is used.
        var length = 0
        while length < Capacity, storage[length] != 0 { length += 1 }
        _count = min(length, capacity)
        return result
    }

    // MARK: - Formatting

    /// Appends a formatted integer in the specified radix (default 10). Traps if capacity is exceeded.
    @inlinable
    public mutating func appendFormatted<I: BinaryInteger>(_ value: I, radix: Int = 10, uppercase: Bool = false) {
        precondition(tryAppendFormatted(value, radix: radix, uppercase: uppercase), "FixedString capacity exceeded")
    }

    /// Attempts to append a formatted integer in the specified radix (default 10).
    /// Returns `false` without modifying string if capacity is exceeded.
    ///
    /// Writes through `withTransaction`, so a value that does not fit rolls back
    /// instead of leaving a partial number. Signed values go through `Int64`,
    /// unsigned values through `UInt64`.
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
    /// The value is formatted as `UInt64`; rollback is transactional like `tryAppendFormatted`.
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

    /// Appends a formatted signed integer. Traps if capacity is exceeded.
    @inlinable
    public mutating func writeInt(_ value: Int64, radix: Int = 10, uppercase: Bool = false) {
        formatInt64(value, radix: radix, uppercase: uppercase) { byte in
            append(byte)
        }
    }

    /// Appends a formatted unsigned integer. Traps if capacity is exceeded.
    @inlinable
    public mutating func writeUInt(_ value: UInt64, radix: Int = 10, uppercase: Bool = false) {
        formatUInt64(value, radix: radix, uppercase: uppercase) { byte in
            append(byte)
        }
    }

    /// Appends a formatted hexadecimal integer. Traps if capacity is exceeded.
    @inlinable
    public mutating func writeHex(_ value: UInt64, prefix: Bool = false, uppercase: Bool = false) {
        formatHex(value, prefix: prefix, uppercase: uppercase) { byte in
            append(byte)
        }
    }

    /// Appends a boolean literal (`true` or `false`). Traps if capacity is exceeded.
    @inlinable
    public mutating func writeBool(_ value: Bool) {
        formatBool(value) { byte in
            append(byte)
        }
    }

    /// Appends a Unicode scalar as UTF-8 bytes. Traps if capacity is exceeded.
    @inlinable
    public mutating func writeRune(_ scalar: Unicode.Scalar) {
        formatRune(scalar) { byte in
            append(byte)
        }
    }

    /// Appends a quoted and escaped string representation. Traps if capacity is exceeded.
    @inlinable
    public mutating func writeQuotedString(_ span: StringSpan) {
        formatQuotedString(span) { byte in
            append(byte)
        }
    }
}

// MARK: - String literals

extension InlineString: ExpressibleByStringLiteral {
    /// Creates a string from a literal by copying its UTF-8 bytes (no heap).
    /// Traps if the literal exceeds capacity.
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

// MARK: - Equality, ordering and hashing
//
// All three go through `asStringSpan()`: count-based (interior NULs are
// significant) and byte-wise (StringSpan's own comparison rules).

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

// MARK: - Compile-time-gated extensions
//
// Two distinct predicates are in play; they are not equivalent and must not be
// merged:
//
// - `!Embedded` ("full stdlib"): the full Swift standard library is linked,
//   even without a hosted OS. Used for String conversion (`toString`,
//   `description`) and `init(_ String)`.
// - `CORE_HAS_HOST_OS || !Embedded` ("host OS or full stdlib"): a hosted
//   operating system, or a full stdlib anyway. Used for the String-writing
//   twins and `TextOutputStream`, which lean on the runtime's String and
//   printing machinery.
//
// InlineString stays zero-heap throughout: the String values live on the
// caller's side of the boundary, and these extensions only copy bytes in or out
// of the inline storage.

#if !Embedded
    // MARK: Full stdlib (`!Embedded`)

    extension InlineString {
        /// Initializes a string by copying the contents of a Swift `String`.
        /// Traps if `string.utf8.count` exceeds usable capacity.
        @inlinable
        public init(_ string: String) {
            self = string.withStringSpan { span in
                Self(span)
            }
        }
    }

    extension InlineString: CustomStringConvertible {
        /// Same as `toString()`.
        @inlinable
        public var description: String {
            toString()
        }

        /// Converts this string to a standard heap-allocated Swift String.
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

#if CORE_HAS_HOST_OS || !Embedded
    // MARK: Host OS or full stdlib (`CORE_HAS_HOST_OS || !Embedded`)

    extension InlineString {
        /// Appends the UTF-8 bytes of the given Swift `String`. Traps if capacity is exceeded.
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
    }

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
