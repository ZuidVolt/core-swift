// Sources/Core/DataStructures/StringBuilder.swift

/// A dynamic UTF-8 string builder backed by an explicit procedural `Allocator`.
/// Amortizes growth geometrically with zero ARC and zero hidden heap allocation:
/// every byte is traceable to the allocator it was created with.
/// Strictly move-only (`~Copyable`) to ensure exclusive ownership over its buffer.
///
/// ### Allocation control vs Swift `String`
/// `String` exists in Embedded Swift too — but its storage is managed by the
/// Swift compiler/runtime (ARC, CoW, SSO), invisible to explicit allocators.
/// The builder inverts that: construction, formatting, and lending (`StringSpan`,
/// `finish()`, `toNullTerminatedCString()`) stay under your allocator's control.
/// The boundary is explicit — any API that takes or returns a Swift `String`
/// (`writeString(_: String)`, `write(_:)`, `toString()`, `description`) crosses
/// into compiler-controlled allocation. Build here, lend spans through your
/// pipeline, and materialize `String` only where you accept that trade.
public struct StringBuilder: ~Copyable {
    @usableFromInline
    internal var storage: List<UInt8>

    /// Initializes an empty builder using an explicit allocator
    /// (defaults to the active `Allocator.default`).
    @inlinable
    public init(capacity: Int = 32, allocator: Allocator = .default) {
        self.storage = List<UInt8>(capacity: capacity, allocator: allocator)
    }

    /// Convenience initializer allocating the builder within an Arena.
    @inlinable
    public init(in arena: inout Arena, initialCapacity: Int = 32) {
        var alloc: Allocator = .default
        arena.withAllocator { a in
            alloc = a
        }
        self.init(capacity: initialCapacity, allocator: alloc)
    }

    /// Convenience initializer allocating the builder using an Arena pointer.
    /// Uses the pointer directly (`arenaPtr.allocator`) — no temporary,
    /// no writeback window: the handle addresses the pointee itself.
    @inlinable
    public init(in arenaPtr: UnsafeMutablePointer<Arena>, initialCapacity: Int = 32) {
        self.init(capacity: initialCapacity, allocator: arenaPtr.allocator)
    }

    /// Number of active UTF-8 bytes currently in the builder.
    @inlinable
    public var count: Int {
        storage.count
    }

    /// Current allocated capacity in bytes.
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

    #if !Embedded
        /// Appends the UTF-8 bytes from a Swift `String`.
        /// - Note: The `String`'s own storage stays compiler-managed; only the
        ///   copied bytes enter this builder's allocator-controlled buffer.
        @inlinable
        public mutating func writeString(_ string: String) {
            for b in string.utf8 {
                storage.append(b)
            }
        }
    #endif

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

    /// Resets the builder length to zero, keeping allocated capacity for reuse.
    @inlinable
    public mutating func clear() {
        storage.removeAll(keepingCapacity: true)
    }

    /// Accesses the byte at the specified index.
    @inlinable
    public subscript(index: Int) -> UInt8 {
        storage.asSpan()[index]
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

    /// Seals and consumes the builder, returning a raw buffer pointer over the
    /// active bytes. The buffer is owned by this builder's allocator and stays
    /// valid until that allocator reclaims it (Arena reset, pool free, `free`).
    @inlinable
    public consuming func finish() -> UnsafeBufferPointer<UInt8> {
        let buf = storage.buffer
        let count = storage.count
        return UnsafeBufferPointer(start: buf.baseAddress, count: count)
    }

    /// Appends a null terminator `\0` in the buffer without incrementing `count`,
    /// returning a zero-copy C string pointer (Odin `strings.to_cstring` style).
    /// The pointer borrows from this builder's allocator-controlled storage:
    /// any subsequent mutation that grows the buffer relocates storage and
    /// dangles the pointer (verified by probe: 100 appends past capacity
    /// garble the read-back). The borrow cannot be compiler-enforced
    /// (`UnsafePointer` is `Escapable`, and this method mutates) — treat the
    /// pointer as valid only until the next mutating call. When the C string
    /// must outlive further appends, copy it out first.
    @inlinable
    public mutating func toNullTerminatedCString() -> UnsafePointer<CChar> {
        if storage.count == storage.capacity {
            // Ensures room for the terminator (also materializes storage
            // when capacity is still zero).
            storage.append(0)
            _ = storage.popLast()
        }
        guard let base = storage.buffer.baseAddress else {
            panic("StringBuilder: allocator could not provide C-string storage")
        }
        base.advanced(by: storage.count).pointee = 0
        return UnsafeRawPointer(base).assumingMemoryBound(to: CChar.self)
    }

    #if !Embedded
        /// Appends the UTF-8 bytes of the given string.
        /// - Note: Crossing into compiler-controlled allocation for the source;
        ///   see the type-level documentation.
        @inlinable
        public mutating func write(_ string: String) {
            writeString(string)
        }

        /// Converts the current contents to a Swift `String`.
        /// - Note: The returned `String` is compiler-managed (ARC/CoW/SSO) — this
        ///   is the explicit point where allocation control leaves your allocator.
        ///   Prefer lending `asStringSpan()` wherever the pipeline allows it.
        @inlinable
        public func toString() -> String {
            asStringSpan().toString()
        }

        /// Human-readable description.
        @inlinable
        public var description: String {
            toString()
        }
    #endif
}
