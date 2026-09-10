// Sources/Core/DataStructures/StringBuilder.swift

/// A dynamic string builder allocated inside an explicit Arena.
/// Amortizes growth in the arena with zero ARC and zero standard heap allocation.
/// Strictly move-only (~Copyable) to ensure exclusive ownership over its arena buffer.
public struct StringBuilder: ~Copyable {
    @usableFromInline
    internal var storage: ArenaArray<UInt8>

    /// Initializes a StringBuilder allocated within the provided Arena.
    @inlinable
    public init(in arena: UnsafeMutablePointer<Arena>, initialCapacity: Int = 32) {
        self.storage = ArenaArray<UInt8>(in: arena, initialCapacity: initialCapacity)
    }

    /// Number of active UTF-8 bytes currently in the builder.
    @inlinable
    public var count: Int {
        storage.count
    }

    /// Current capacity allocated in the arena.
    @inlinable
    public var capacity: Int {
        storage.capacity
    }

    /// Whether the builder contains zero bytes.
    @inlinable
    public var isEmpty: Bool {
        storage.isEmpty
    }

    /// Appends a single byte, growing the arena buffer if necessary.
    @inlinable
    public mutating func append(_ byte: UInt8) {
        storage.append(byte)
    }

    /// Attempts to append a single byte, returning `false` if the arena is exhausted.
    @inlinable
    public mutating func tryAppend(_ byte: UInt8) -> Bool {
        storage.tryAppend(byte)
    }

    /// Appends the bytes from a `StringSpan`.
    @inlinable
    public mutating func writeString(_ span: StringSpan) {
        for i in 0..<span.count {
            storage.append(span[i])
        }
    }

    /// Appends the UTF-8 bytes from a Swift `String`.
    @inlinable
    public mutating func writeString(_ string: String) {
        for b in string.utf8 {
            storage.append(b)
        }
    }

    /// Appends a single byte (Odin `write_byte` alias).
    @inlinable
    public mutating func writeByte(_ byte: UInt8) {
        append(byte)
    }

    /// Appends a Unicode scalar as UTF-8 bytes (Odin `write_rune`).
    @inlinable
    public mutating func writeRune(_ scalar: Unicode.Scalar) {
        formatRune(scalar) { byte in
            append(byte)
        }
    }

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

    /// Appends a quoted and escaped string representation.
    @inlinable
    public mutating func writeQuotedString(_ span: StringSpan) {
        formatQuotedString(span) { byte in
            append(byte)
        }
    }

    /// Resets the builder length to zero without deallocating arena storage.
    @inlinable
    public mutating func clear() {
        storage.removeAll()
    }

    /// Accesses the byte at the specified index.
    @inlinable
    public subscript(index: Int) -> UInt8 {
        storage[index]
    }

    /// Lends a non-escapable `StringSpan` over the active bytes tied to self's lifetime.
    @inlinable
    @_lifetime(borrow self)
    public func asStringSpan() -> StringSpan {
        StringSpan(storage.asSpan())
    }

    /// Lends a raw non-escapable `Span<UInt8>` over the active bytes.
    @inlinable
    @_lifetime(borrow self)
    public func asSpan() -> Span<UInt8> {
        storage.asSpan()
    }

    /// Seals and consumes the builder, returning an arena-allocated raw buffer pointer
    /// that outlives the builder and remains valid until the Arena is reset or freed.
    @inlinable
    public consuming func finish() -> UnsafeBufferPointer<UInt8> {
        let buf = storage.buffer
        let count = storage.count
        return UnsafeBufferPointer(start: buf.baseAddress, count: count)
    }

    /// Appends a null terminator `\0` in the arena buffer without incrementing `count`,
    /// returning a zero-copy C string pointer (Odin `strings.to_cstring` style).
    @inlinable
    public mutating func toNullTerminatedCString() -> UnsafePointer<CChar> {
        if storage.count == storage.capacity {
            storage.append(0)
            _ = storage.popLast()
        }
        guard let base = storage.buffer.baseAddress else {
            return "".withCString { $0 }
        }
        base.advanced(by: storage.count).pointee = 0
        return UnsafeRawPointer(base).assumingMemoryBound(to: CChar.self)
    }

    /// Appends the UTF-8 bytes of the given string.
    @inlinable
    public mutating func write(_ string: String) {
        writeString(string)
    }

    /// Converts the current contents to a standard heap-allocated Swift String.
    @inlinable
    public func toString() -> String {
        asStringSpan().toString()
    }

    /// Human-readable description.
    @inlinable
    public var description: String {
        toString()
    }
}
