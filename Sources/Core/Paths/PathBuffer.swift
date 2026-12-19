// Sources/Core/Paths/PathBuffer.swift

/// An owned, fixed-capacity path builder over `InlineString` (Rust `PathBuf`
/// shape, stack-resident). Implicit NUL terminator maintained at all times —
/// `withCString` hands directly to syscalls with zero copies.
///
/// Overflow policy mirrors `InlineString`: trapping appends for builder
/// ergonomics, `try`-prefixed fallible twins returning `Bool`, and `Result`
/// spellings where pipelines compose. On `.capacityExceeded` the buffer
/// holds a prefix of the intended output (documented partial state).
/// Unbounded work escapes via `toList()` / `List<UInt8>`.
///
/// `Copyable` but deliberately not `BitwiseCopyable`: lending interior
/// borrows (`toPathSpan`) is incompatible with bitwise relocation — the
/// compiler rejects the combination. Collections of paths should use one
/// `List<UInt8>` blob plus offsets, or `toList()` per path.
public struct PathBuffer<let Capacity: Int>: Copyable, Sendable, Equatable, Hashable, Comparable {
    @usableFromInline
    internal var text: InlineString<Capacity>

    /// Empty buffer.
    @inlinable
    public init() {
        self.text = InlineString()
    }

    /// Copies `path`. Traps on overflow (like `InlineString.init`).
    @inlinable
    public init(_ path: PathSpan) {
        self.text = InlineString()
        path.asStringSpan().withUnsafeBufferPointer { buf in
            if let base = buf.baseAddress {
                for i in 0..<buf.count {
                    text.append(base[i])
                }
            }
        }
    }

    /// Copies two joined paths with one separator. Traps on overflow.
    @inlinable
    public init(_ base: PathSpan, joining other: PathSpan) {
        self.init(base)
        appendPath(other)
    }

    /// Fallible copy: `nil` on overflow instead of trapping.
    @inlinable
    public static func tryMake(_ path: PathSpan) -> Self? {
        var buf = Self()
        return buf.trySet(path) ? buf : nil
    }

    @inlinable
    public var byteCount: Int { text.count }

    @inlinable
    public var isEmpty: Bool { text.isEmpty }

    @inlinable
    public var capacity: Int { Capacity }

    @inlinable
    public static func == (lhs: PathBuffer<Capacity>, rhs: PathBuffer<Capacity>) -> Bool {
        lhs.text == rhs.text
    }

    /// Byte-lexicographic ordering for sorted listings.
    @inlinable
    public static func < (lhs: PathBuffer<Capacity>, rhs: PathBuffer<Capacity>) -> Bool {
        lhs.withPathSpan { l in rhs.withPathSpan { r in l < r } }
    }

    @inlinable
    public func hash(into hasher: inout Hasher) {
        text.hash(into: &hasher)
    }

    /// Borrows the buffer as a path view. Built directly on the inline
    /// storage (a `withStringSpan` closure cannot vend the view: generic
    /// bodies require `Escapable` results).
    @inlinable
    @_lifetime(borrow self)
    public func toPathSpan() -> PathSpan {
        PathSpan(StringSpan(text.storage.span.extracting(0..<text.count)))
    }

    /// Lends the buffer as a path view inside a scoped closure. The preferred
    /// spelling wherever lifetimes fight back: the borrow region is the
    /// closure body, so callers never juggle borrow scopes by hand.
    @inlinable
    public func withPathSpan<R, E: Error>(_ body: (PathSpan) throws(E) -> R) throws(E) -> R {
        try body(toPathSpan())
    }

    #if !Embedded
        /// Lossy `String` escape hatch (Foundation `.string` parity, hosted-only).
        @inlinable
        public func toString() -> String {
            withPathSpan { $0.toString() }
        }

        /// One-line debug rendering (see `PathSpan.debugSummary`).
        @inlinable
        public func debugSummary() -> String {
            withPathSpan { $0.debugSummary() }
        }
    #endif

    /// Lends the NUL-terminated bytes to a syscall closure. Zero copies.
    @inlinable
    public func withCString<R, E: Error>(_ body: (UnsafePointer<CChar>) throws(E) -> R) rethrows -> R {
        try text.withCString(body)
    }

    /// Clears all bytes (keeps capacity).
    @inlinable
    public mutating func removeAll() {
        text.removeAll()
    }

    /// Replaces the contents. Returns `false` (buffer cleared) on overflow.
    @inlinable
    public mutating func trySet(_ path: PathSpan) -> Bool {
        let span = path.asStringSpan()
        guard span.count <= text.capacity else {
            text.removeAll()
            return false
        }
        text.removeAll()
        var i = 0
        while i < span.count {
            text.append(span[i])
            i += 1
        }
        return true
    }

    /// Appends one raw byte. Returns `false` on overflow.
    @inlinable
    public mutating func tryAppendByte(_ byte: UInt8) -> Bool {
        text.tryAppend(byte)
    }

    /// Appends a span's bytes. Returns `false` (no partial write) on overflow.
    /// Check-then-write: capacity is verified up front, so the loop cannot
    /// trap and no transactional rollback is needed.
    @inlinable
    public mutating func tryAppendSpan(_ span: StringSpan) -> Bool {
        guard text.count + span.count <= text.capacity else { return false }
        var i = 0
        while i < span.count {
            text.append(span[i])
            i += 1
        }
        return true
    }

    /// Appends the two-dot segment (`..`). Returns `false` on overflow.
    @inlinable
    public mutating func tryAppendDotDot() -> Bool {
        guard text.count + 2 <= text.capacity else { return false }
        text.append(pathDotByte)
        text.append(pathDotByte)
        return true
    }

    /// Appends the single-dot segment (`.`). Returns `false` on overflow.
    @inlinable
    public mutating func tryAppendDot() -> Bool {
        text.tryAppend(pathDotByte)
    }

    /// Appends `component` with a joining separator (no duplicate separators).
    /// Traps on overflow; `appending` is the `Result` spelling.
    @inlinable
    public mutating func appendPath(_ component: PathSpan) {
        precondition(tryAppendPath(component), "PathBuffer capacity exceeded")
    }

    /// Fallible append: `false` with no partial write on overflow.
    /// Check-then-write over a raw pointer core shared with the
    /// `StaticString` overload — separator insertion lives in exactly one
    /// place (`appendJoinedBytes`).
    @inlinable
    public mutating func tryAppendPath(_ component: PathSpan) -> Bool {
        let full = component.asStringSpan()
        return full.withUnsafeBufferPointer { buf in
            guard let base = buf.baseAddress else { return true }
            return appendJoinedBytes(base, buf.count)
        }
    }

    /// Shared join core: skips leading separators, inserts exactly one
    /// joining separator, verifies capacity up front, then writes. Operates
    /// on a raw pointer so both `StringSpan` and `StaticString` sources
    /// funnel through identical logic with no borrowed values captured.
    @inlinable
    internal mutating func appendJoinedBytes(_ base: UnsafePointer<UInt8>, _ count: Int) -> Bool {
        var skip = 0
        while skip < count, base[skip] == 0x2F { skip += 1 }
        let segLen = count - skip
        if segLen == 0 { return true }
        let needsSep = !text.isEmpty && text[text.count - 1] != 0x2F
        guard text.count + (needsSep ? 1 : 0) + segLen <= text.capacity else { return false }
        if needsSep { text.append(pathSeparatorByte) }
        var i = skip
        while i < count {
            text.append(base[i])
            i += 1
        }
        return true
    }

    /// Appends with `Result` for pipeline composition.
    @inlinable
    public mutating func appending(_ component: PathSpan) -> Result<Void, PathError> {
        tryAppendPath(component) ? .success(()) : .failure(.capacityExceeded)
    }

    /// Removes the final component. Returns `false` when empty or root-only.
    /// Root (`/`) is never removed.
    @inlinable
    @discardableResult
    public mutating func removeLastComponent() -> Bool {
        if text.isEmpty { return false }
        let isAbs = !text.isEmpty && text[0] == UInt8(0x2F)
        var end = text.count
        while end > 0 {
            let b = text[end - 1]
            if b != 0x2F { break }
            end -= 1
        }
        if end == 0 { return false }  // root-only ("/", "///")
        if end == 1, isAbs { return false }  // "/x" would erase to root? No: "/x" → "/"
        var i = end
        while i > 0 {
            let b = text[i - 1]
            if b == 0x2F { break }
            i -= 1
        }
        // Truncate to the component start, then strip separators past root.
        var j = i
        while j > 1, text[j - 1] == UInt8(0x2F) { j -= 1 }
        if j == 0 {
            // Relative single component ("foo" → "").
            text.removeAll()
            return true
        }
        // Absolute single component ("/x" → "/").
        if j == 1, isAbs {
            while text.count > 1 { _ = text.popLast() }
            return true
        }
        while text.count > j { _ = text.popLast() }
        return true
    }

    /// Replaces the file extension per Rust `set_extension` rules:
    /// `foo.rs`+`txt` → `foo.txt`, `foo`+`rs` → `foo.rs`, `+""` removes,
    /// `.config`+`toml` → `.config.toml`. Returns `false` (no change) when
    /// there is no file name. The split offset is resolved to a plain `Int`
    /// in a borrow-confined helper first — borrowed spans never cross the
    /// mutation boundary (the borrow checker forbids it).
    @inlinable
    public mutating func trySetExtension(_ ext: StringSpan) -> Bool {
        guard let keepEnd = extensionKeepEnd() else { return false }
        // New tail: kept bytes + dot (unless removing) + ext bytes.
        let tailExtra = (ext.isEmpty ? 0 : 1) + ext.count
        guard keepEnd + tailExtra <= text.capacity else { return false }
        while text.count > keepEnd { _ = text.popLast() }
        if !ext.isEmpty {
            text.append(pathDotByte)
            var i = 0
            while i < ext.count {
                text.append(ext[i])
                i += 1
            }
        }
        return true
    }

    /// Byte offset to keep when replacing the extension (`nil` = no file
    /// name). Borrow-confined: the returned `Int` carries no lifetime.
    @inlinable
    internal func extensionKeepEnd() -> Int? {
        // Bind the intermediate: chaining borrows off a temporary dangles.
        let path = toPathSpan()
        guard let name = path.fileName() else { return nil }
        let nameStart = text.count - name.count
        return pathSplitDot(name).map { nameStart + $0 } ?? text.count
    }

    /// `Result` spelling of `trySetExtension`.
    @inlinable
    public mutating func settingExtension(_ ext: StringSpan) -> Result<Void, PathError> {
        // Scope the borrow: `path` must die before `trySetExtension` mutates.
        let hasName: Bool = {
            let path = toPathSpan()
            return path.fileName() != nil
        }()
        if !hasName { return .failure(.emptyPath) }
        return trySetExtension(ext) ? .success(()) : .failure(.capacityExceeded)
    }

    /// Replaces the final component per Rust `with_file_name` rules:
    /// `foo.png`+`bar` → `foo/bar`-style joins after dropping the old name
    /// (`/tmp/foo.png`+`bar` → `/tmp/bar`, `foo/`+`bar` → `bar`,
    /// `/tmp/foo`+`""` → `/tmp/`), pushing when there is no file name
    /// (`..`+`x` → `../x`, `/`+`bar` → `/bar`). No Rust-style absolute
    /// replace: an absolute `name` joins like any other segment (the pinned
    /// `joined` fork applies here too). Every row of the oracle test below
    /// was observed from rustc 1.100.
    @inlinable
    public mutating func trySetFileName(_ name: PathSpan) -> Bool {
        // Bind the intermediate: chaining borrows off a temporary dangles.
        let hasName: Bool = {
            let path = toPathSpan()
            return path.fileName() != nil
        }()
        if hasName {
            guard removeLastComponent() else { return false }
        }
        if name.isEmpty {
            // Rust `push("")`: separator unless empty or trailing already.
            if text.isEmpty || text[text.count - 1] == pathSeparatorByte { return true }
            return text.tryAppend(pathSeparatorByte)
        }
        return tryAppendPath(name)
    }

    /// `Result` spelling of `trySetFileName`. No `.emptyPath` case: without
    /// a file name the operation degrades to a push, which always succeeds
    /// within capacity.
    @inlinable
    public mutating func settingFileName(_ name: PathSpan) -> Result<Void, PathError> {
        trySetFileName(name) ? .success(()) : .failure(.capacityExceeded)
    }

    /// Normalizes in place through the single shared engine
    /// (`normalizeStaging`: linear reverse pass). All-or-nothing like every
    /// fallible path write in this layer — streaming writes stage in a local
    /// first, so on `.capacityExceeded` the buffer is untouched. (Uniform
    /// rule: no path API leaves partial output on failure.)
    @inlinable
    public mutating func normalize() -> Result<Void, PathError> {
        let n = text.count
        let absolute = n > 0 && text[0] == 0x2F
        let trailing = n > 1 && text[n - 1] == 0x2F
        let staged: (buf: Self, ok: Bool) = text.withStringSpan { s in
            s.withUnsafeBufferPointer { src in
                normalizeStaging(src, absolute: absolute, trailing: trailing)
            }
        }
        if staged.ok {
            self = staged.buf
            return .success(())
        }
        return .failure(.capacityExceeded)
    }

    /// Whether the buffer is already in normalized form.
    @inlinable
    public var isNormalized: Bool { toPathSpan().isNormalized() }

    /// Whether the buffer holds an absolute path.
    @inlinable
    public var isAbsolute: Bool { toPathSpan().isAbsolute }

    /// Escapes to an unbounded byte list.
    @inlinable
    public func toList(allocator: Allocator = .default) -> List<UInt8> {
        var list = List<UInt8>(capacity: max(text.count, 16), allocator: allocator)
        text.withStringSpan { s in
            s.withUnsafeBufferPointer { buf in
                if let base = buf.baseAddress {
                    for i in 0..<buf.count {
                        list.append(base[i])
                    }
                }
            }
        }
        return list
    }

    /// Copies a `StaticString` literal. Traps on overflow. Explicit init
    /// (not `ExpressibleByStringLiteral`): copies are never silent borrows.
    @inlinable
    public init(_ value: StaticString) {
        self.init()
        value.withUTF8Buffer { src in
            for i in 0..<src.count {
                text.append(src[i])
            }
        }
    }
}

// MARK: - Join operator

/// Joins a component onto a buffer, preserving its capacity:
/// `var p: PathBuffer<64> = "a"; p = p / "b" / "c"`.
/// Traps on overflow (like `appendPath`); `tryAppendPath` is the fallible twin.
///
/// Only `PathBuffer` appears on the left: a `PathSpan / PathSpan` overload
/// would need an arbitrary magic capacity with nowhere to report overflow,
/// so it deliberately does not exist — use `joined(with:)` (context-inferred
/// capacity) or `appending` (explicit `Result`) instead.
@inlinable
public func / <let C: Int>(lhs: PathBuffer<C>, rhs: PathSpan) -> PathBuffer<C> {
    var copy = lhs
    copy.appendPath(rhs)
    return copy
}

/// `buffer / "literal"` — same join semantics as `appendPath` (separator
/// inserted, leading separators skipped), trapping twin of the fallible
/// path. Copies out of the scoped literal buffer: no borrow escapes.
@inlinable
public func / <let C: Int>(lhs: PathBuffer<C>, rhs: StaticString) -> PathBuffer<C> {
    var copy = lhs
    rhs.withUTF8Buffer { src in
        guard let base = src.baseAddress else { return }
        precondition(copy.appendJoinedBytes(base, src.count), "PathBuffer capacity exceeded")
    }
    return copy
}
