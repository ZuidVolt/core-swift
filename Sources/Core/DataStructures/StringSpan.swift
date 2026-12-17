// Sources/Core/DataStructures/StringSpan.swift
public import CoreCxx

/// A non-escapable, zero-copy borrowed view over UTF-8 encoded bytes.
/// Layout: Exactly 16 bytes (pointer + length). Safe for Embedded Swift and bare-metal targets.
public struct StringSpan: ~Escapable, Copyable, BitwiseCopyable, Sendable {
    @usableFromInline
    internal var bytes: Span<UInt8>

    /// Creates an empty StringSpan with immortal lifetime.
    @inlinable
    @_lifetime(immortal)
    public init() {
        self.bytes = Span()
    }

    /// Creates a StringSpan wrapping a borrowed `Span<UInt8>`.
    @inlinable
    @_lifetime(copy bytes)
    public init(_ bytes: Span<UInt8>) {
        self.bytes = bytes
    }

    /// Number of bytes in the view.
    @inlinable
    public var count: Int {
        bytes.count
    }

    /// Whether the view contains zero bytes.
    @inlinable
    public var isEmpty: Bool {
        bytes.isEmpty
    }

    /// Returns the underlying raw `Span<UInt8>`.
    @inlinable
    @_lifetime(copy self)
    public func asSpan() -> Span<UInt8> {
        bytes
    }

    /// Borrows the underlying buffer pointer within a scoped closure.
    @inlinable
    public func withUnsafeBufferPointer<R, E: Error>(_ body: (UnsafeBufferPointer<UInt8>) throws(E) -> R) rethrows -> R {
        try bytes.withUnsafeBufferPointer(body)
    }

    /// Accesses the byte at the specified index.
    @inlinable
    public subscript(index: Int) -> UInt8 {
        precondition(index >= 0 && index < count, "StringSpan index out of bounds")
        return bytes[index]
    }

    /// Returns a zero-copy sub-view over the specified byte range.
    @inlinable
    @_lifetime(borrow self)
    public subscript(range: Range<Int>) -> Self {
        precondition(
            range.lowerBound >= 0 && range.upperBound <= count,
            "StringSpan range out of bounds"
        )
        return Self(bytes.extracting(range))
    }

    /// Returns a sub-view containing up to `maxLength` initial bytes.
    @inlinable
    @_lifetime(borrow self)
    public func prefix(_ maxLength: Int) -> Self {
        let n = min(max(maxLength, 0), count)
        return self[0..<n]
    }

    /// Returns a sub-view containing up to `maxLength` final bytes.
    @inlinable
    @_lifetime(borrow self)
    public func suffix(_ maxLength: Int) -> Self {
        let n = min(max(maxLength, 0), count)
        return self[(count - n)..<count]
    }

    /// Returns a sub-view with the first `k` bytes dropped.
    @inlinable
    @_lifetime(borrow self)
    public func dropFirst(_ k: Int = 1) -> Self {
        let n = min(max(k, 0), count)
        return self[n..<count]
    }

    /// Returns a sub-view with the last `k` bytes dropped.
    @inlinable
    @_lifetime(borrow self)
    public func dropLast(_ k: Int = 1) -> Self {
        let n = min(max(k, 0), count)
        return self[0..<(count - n)]
    }

    /// C++ std::string_view style modifier: removes the first `k` bytes in-place.
    @inlinable
    public mutating func removePrefix(_ k: Int) {
        self = dropFirst(k)
    }

    /// C++ std::string_view style modifier: removes the last `k` bytes in-place.
    @inlinable
    public mutating func removeSuffix(_ k: Int) {
        self = dropLast(k)
    }

    /// Checks if this view begins with the specified prefix.
    @inlinable
    public func hasPrefix(_ prefix: Self) -> Bool {
        if prefix.count > count {
            return false
        }
        return self.prefix(prefix.count) == prefix
    }

    /// Checks if this view ends with the specified suffix.
    @inlinable
    public func hasSuffix(_ suffix: Self) -> Bool {
        if suffix.count > count {
            return false
        }
        return self.suffix(suffix.count) == suffix
    }

    /// Finds the first index of the given byte, using SIMD word-at-a-time scanning where available.
    public func firstIndex(of byte: UInt8) -> Int? {
        if isEmpty {
            return nil
        }
        return bytes.withUnsafeBufferPointer { buf in
            guard let base = buf.baseAddress else { return nil }
            let idx = core_simd_find_byte(base, usize(buf.count), byte)
            return idx >= 0 ? Int(idx) : nil
        }
    }

    /// Checks whether this view contains the specified byte.
    @inlinable
    public func contains(_ byte: UInt8) -> Bool {
        firstIndex(of: byte) != nil
    }

    /// Finds the first index of the specified substring `needle`.
    @inlinable
    public func firstIndex(of needle: Self) -> Int? {
        if needle.isEmpty {
            return 0
        }
        if needle.count > count {
            return nil
        }
        let firstByte = needle[0]
        var offset = 0
        while offset + needle.count <= count {
            let rem = self.dropFirst(offset)
            guard let found = rem.firstIndex(of: firstByte) else {
                return nil
            }
            let candidateIdx = offset + found
            if candidateIdx + needle.count > count {
                return nil
            }
            if self[candidateIdx..<(candidateIdx + needle.count)] == needle {
                return candidateIdx
            }
            offset = candidateIdx + 1
        }
        return nil
    }

    /// Checks whether this view contains the specified substring `needle`.
    @inlinable
    public func contains(_ needle: Self) -> Bool {
        firstIndex(of: needle) != nil
    }

    /// Validates whether all bytes in this view are 7-bit ASCII (< 0x80) via SIMD word-parallel checks.
    @inlinable
    public var isASCII: Bool {
        if isEmpty {
            return true
        }
        return bytes.withUnsafeBufferPointer { buf in
            guard let base = buf.baseAddress else { return true }
            return core_simd_is_ascii(base, usize(buf.count)) != 0
        }
    }

    /// Returns a sub-view with leading and trailing whitespace stripped (` \t\r\n\v\f`).
    @inlinable
    @_lifetime(borrow self)
    public func trimWhitespace() -> Self {
        var start = 0
        while start < count, isWhitespaceByte(bytes[start]) {
            start += 1
        }
        var end = count
        while end > start, isWhitespaceByte(bytes[end - 1]) {
            end -= 1
        }
        return self[start..<end]
    }

    /// Returns a sub-view with leading and trailing bytes from `set` stripped.
    @inlinable
    @_lifetime(borrow self)
    public func trim(charactersIn set: Self) -> Self {
        var start = 0
        while start < count, set.contains(bytes[start]) {
            start += 1
        }
        var end = count
        while end > start, set.contains(bytes[end - 1]) {
            end -= 1
        }
        return self[start..<end]
    }

    /// Returns a sub-view with the given `prefix` removed if present.
    @inlinable
    @_lifetime(borrow self)
    public func trimPrefix(_ prefix: Self) -> Self {
        if hasPrefix(prefix) {
            return dropFirst(prefix.count)
        }
        return self
    }

    /// Returns a sub-view with the given `suffix` removed if present.
    @inlinable
    @_lifetime(borrow self)
    public func trimSuffix(_ suffix: Self) -> Self {
        if hasSuffix(suffix) {
            return dropLast(suffix.count)
        }
        return self
    }

    /// Traverses all sub-spans split by `separator`, preserving empty fields (Zig split style).
    @inlinable
    public func forEachSplit<E: Error>(separator: UInt8, _ body: (Self) throws(E) -> Void) rethrows {
        var start = 0
        for i in 0..<count {
            if bytes[i] == separator {
                try body(self[start..<i])
                start = i + 1
            }
        }
        try body(self[start..<count])
    }

    /// Traverses all non-empty tokens separated by any byte in `delimiters` (Zig tokenize style).
    @inlinable
    public func forEachToken<E: Error>(delimiters: Self, _ body: (Self) throws(E) -> Void) rethrows {
        var start: Int?
        for i in 0..<count {
            let isDelim = delimiters.contains(bytes[i])
            if !isDelim {
                if start == nil {
                    start = i
                }
            } else {
                if let s = start {
                    try body(self[s..<i])
                    start = nil
                }
            }
        }
        if let s = start {
            try body(self[s..<count])
        }
    }
}

// ============================================================================
// Protocol Conformances
// ============================================================================

extension StringSpan: Equatable {
    public static func == (lhs: StringSpan, rhs: StringSpan) -> Bool {
        if lhs.count != rhs.count {
            return false
        }
        if lhs.isEmpty {
            return true
        }
        return lhs.bytes.withUnsafeBufferPointer { b1 in
            rhs.bytes.withUnsafeBufferPointer { b2 in
                core_simd_memcmp(b1.baseAddress, b2.baseAddress, usize(b1.count)) == 0
            }
        }
    }

    /// Compares a borrowed StringSpan with a StaticString literal without heap allocations.
    @inlinable
    public static func == (lhs: StringSpan, rhs: StaticString) -> Bool {
        if lhs.count != rhs.utf8CodeUnitCount {
            return false
        }
        if lhs.isEmpty {
            return true
        }
        return lhs.withUnsafeBufferPointer { b1 in
            guard let p1 = b1.baseAddress else { return false }
            return core_simd_memcmp(p1, rhs.utf8Start, usize(lhs.count)) == 0
        }
    }

    /// Compares a StaticString literal with a borrowed StringSpan without heap allocations.
    @inlinable
    public static func == (lhs: StaticString, rhs: StringSpan) -> Bool {
        rhs == lhs
    }

    /// Nil-coalescing operator for non-escapable StringSpan.
    @inlinable
    @_lifetime(copy lhs, copy rhs)
    public static func ?? (lhs: StringSpan?, rhs: StringSpan) -> StringSpan {
        if let lhs { return lhs }
        return rhs
    }
}

/// Compares two optional StringSpan values without heap allocations.
@inlinable
public func == (lhs: StringSpan?, rhs: StringSpan?) -> Bool {
    switch (lhs, rhs) {
    case (nil, nil): return true
    case (let a?, let b?): return a == b
    default: return false
    }
}

extension StringSpan: Comparable {
    public static func < (lhs: StringSpan, rhs: StringSpan) -> Bool {
        let minLen = min(lhs.count, rhs.count)
        if minLen > 0 {
            let cmp = lhs.bytes.withUnsafeBufferPointer { b1 in
                rhs.bytes.withUnsafeBufferPointer { b2 in
                    core_simd_memcmp(b1.baseAddress, b2.baseAddress, usize(minLen))
                }
            }
            if cmp != 0 {
                return cmp < 0
            }
        }
        return lhs.count < rhs.count
    }
}

extension StringSpan: Hashable {
    @inlinable
    public func hash(into hasher: inout Hasher) {
        hasher.combine(count)
        for i in 0..<count {
            hasher.combine(bytes[i])
        }
    }
}

#if !Embedded
    extension StringSpan {
        /// String description when standard Swift String is available.
        public var description: String {
            bytes.withUnsafeBufferPointer { buf in
                String(decoding: buf, as: UTF8.self)
            }
        }
    }
#endif

// ============================================================================
// Numeric & Boolean Parsing
// ============================================================================

extension StringSpan {
    /// Parses the view as a 64-bit signed integer with overflow checking.
    @inlinable
    public func toInt64() -> Int64? {
        withUnsafeBufferPointer { buf in
            guard let ptr = buf.baseAddress else {
                return nil
            }
            var val: i64 = 0
            let ok = core_json_parse_i64(
                UnsafeRawPointer(ptr).assumingMemoryBound(to: CChar.self),
                usize(buf.count),
                &val
            )
            return ok ? Int64(val) : nil
        }
    }

    /// Parses the view as a platform Int with overflow checking.
    @inlinable
    public func toInt() -> Int? {
        guard let val = toInt64() else {
            return nil
        }
        return Int(exactly: val)
    }

    /// Parses the view as a 64-bit unsigned integer with overflow checking.
    @inlinable
    public func toUInt64() -> UInt64? {
        withUnsafeBufferPointer { buf in
            guard let ptr = buf.baseAddress else {
                return nil
            }
            var val: u64 = 0
            let ok = core_json_parse_u64(
                UnsafeRawPointer(ptr).assumingMemoryBound(to: CChar.self),
                usize(buf.count),
                &val
            )
            return ok ? UInt64(val) : nil
        }
    }

    /// Parses the view as a double-precision floating point number.
    @inlinable
    public func toDouble() -> Double? {
        withUnsafeBufferPointer { buf in
            guard let ptr = buf.baseAddress else {
                return nil
            }
            var val: Double = 0.0
            let ok = core_json_parse_double(
                UnsafeRawPointer(ptr).assumingMemoryBound(to: CChar.self),
                usize(buf.count),
                &val
            )
            return ok ? val : nil
        }
    }

    /// Parses boolean literals (`true` or `false`).
    @inlinable
    public func toBool() -> Bool? {
        if self == "true" {
            return true
        }
        if self == "false" {
            return false
        }
        return nil
    }
}

// ============================================================================
// Internal Helpers
// ============================================================================

@usableFromInline
@inline(__always)
internal func isWhitespaceByte(_ byte: UInt8) -> Bool {
    // Matches ASCII whitespace: space, tab, newline, CR, VT, FF (gb.h standard)
    byte == 32 || byte == 9 || byte == 10 || byte == 13 || byte == 11 || byte == 12
}
