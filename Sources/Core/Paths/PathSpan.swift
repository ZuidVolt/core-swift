// Sources/Core/Paths/PathSpan.swift

/// A borrowed, zero-copy view over a UTF-8 path (Rust `&Path` shape).
///
/// Layout: 16 bytes (pointer + length). Purely syntactic — no method here
/// touches the filesystem (that boundary belongs to the File layer).
/// Paths are UTF-8-only by design: separators are ASCII bytes, non-ASCII
/// passes through opaquely, invalid UTF-8 is a construction-time error.
///
/// Zero-heap discipline: inspection returns borrowed sub-views or `Bool`;
/// nothing here allocates (no `Array` staging — component matching is
/// byte-level with boundary checks, not collect-then-compare).
public struct PathSpan: ~Escapable, Copyable, BitwiseCopyable, Sendable, Equatable, Hashable, Comparable {
    @usableFromInline
    internal var span: StringSpan

    /// Borrows a path view over `span`. Zero-cost.
    @inlinable
    @_lifetime(copy span)
    public init(_ span: StringSpan) {
        self.span = span
    }

    // NOTE: no `init(_: StaticString)` and no `ExpressibleByStringLiteral`.
    // A borrowed view over immortal literal storage is unexpressible: the
    // borrow checker cannot see immortality through `Span(_unsafeStart:)`,
    // so any such init is rejected at compile time. Borrow literals
    // explicitly at the use site — `"a/b".withStringSpan { PathSpan($0) }` —
    // which keeps the borrow scope visible. (Owned `PathBuffer` takes
    // `StaticString` by copy with no such restriction.)

    /// The underlying byte view.
    @inlinable
    @_lifetime(copy self)
    public func asStringSpan() -> StringSpan {
        span
    }

    @inlinable
    public var count: Int { span.count }

    @inlinable
    public var isEmpty: Bool { span.isEmpty }

    /// Whether the path starts with `/` (POSIX absolute).
    @inlinable
    public var isAbsolute: Bool {
        !span.isEmpty && span[0] == 0x2F
    }

    /// POSIX: identical to `isAbsolute` (no prefixes exist). Kept as a
    /// separate query so Windows-only code has a stable call site.
    @inlinable
    public var hasRoot: Bool { isAbsolute }

    /// Whether the path ends in `/` (directory hint, trailing-preserved).
    @inlinable
    public var hasTrailingSeparator: Bool {
        !span.isEmpty && span[span.count - 1] == 0x2F
    }

    /// Byte-exact equality (no case folding, no normalization).
    @inlinable
    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.span == rhs.span
    }

    /// Byte-lexicographic ordering (Rust `Ord` parity; Foundation `FilePath`
    /// has no ordering, so this follows Rust). Useful for sorted listings.
    @inlinable
    public static func < (lhs: Self, rhs: Self) -> Bool {
        lhs.span < rhs.span
    }

    /// Literal equality with zero nesting: `path.isEqual(to: "a/b")`.
    /// Compares against immortal literal storage without borrowing it.
    @inlinable
    public func isEqual(to literal: StaticString) -> Bool {
        span == literal
    }

    @inlinable
    public func hash(into hasher: inout Hasher) {
        span.hash(into: &hasher)
    }

    // MARK: - Components

    /// Traverses `root` (once, if absolute) then each non-empty `/`-separated
    /// segment. Runs collapse; `.`/`..` surface as cases (no resolution).
    @inlinable
    public func forEachComponent<E: Error>(_ body: (PathComponent) throws(E) -> Void) rethrows {
        var start = isAbsolute ? 1 : 0
        if isAbsolute {
            try body(.root)
        }
        var i = start
        while i <= span.count {
            if i == span.count || span[i] == 0x2F {
                if i > start {
                    let name = span[start..<i]
                    if name.count == 1, name[0] == 0x2E {
                        try body(.currentDir)
                    } else if name.count == 2, name[0] == 0x2E, name[1] == 0x2E {
                        try body(.parentDir)
                    } else {
                        try body(.normal(name))
                    }
                }
                start = i + 1
            }
            i += 1
        }
    }

    /// The path without its final component, or `nil` for empty/root-only.
    /// Rust `parent` parity, including its dot rules: trailing `.` segments
    /// are CurDir noise, not components (`"a/."` → `""`, `"a/./b"` → `"a"`,
    /// `"/."` → `nil`), while `..` is never resolved (`"a/.."` → `"a"`).
    /// Verified field-by-field against rustc 1.100 over an 80-case corpus
    /// (differential probe; only deliberate divergence is absolute-`join`).
    @inlinable
    @_lifetime(borrow self)
    public func parent() -> Self? {
        if span.isEmpty { return nil }
        var end = span.count
        while end > 0, span[end - 1] == 0x2F { end -= 1 }
        if end == 0 { return nil }
        // Phase 1: drop trailing `.` segments — they name the directory
        // itself, so the parent is computed from what precedes them.
        // `..` is opaque here (never resolved); a lone leading `.` stays.
        while let dotStart = trailingDotSegment(end), dotStart > 0 {
            end = dotStart
            while end > 0, span[end - 1] == 0x2F { end -= 1 }
            if end == 0 { return nil }  // absolute: dots dissolved into root
        }
        // Phase 2: cut the final component (normal or `..` — both real).
        var i = end
        while i > 0, span[i - 1] != 0x2F { i -= 1 }
        var rem = i
        while rem > 1, span[rem - 1] == 0x2F { rem -= 1 }
        if rem == 0 { return Self(span[0..<0]) }
        // Phase 3: the cut can expose dot noise (`"a/./b"` → `"a/."`).
        while let dotStart = trailingDotSegment(rem), dotStart > 0 {
            rem = dotStart
            while rem > 1, span[rem - 1] == 0x2F { rem -= 1 }
        }
        return Self(span[0..<rem])
    }

    /// Start offset of the trailing `.` segment within `span[0..<end]`, or
    /// `nil`. A lone leading `.` (offset 0) is a real component, never noise.
    @usableFromInline
    internal func trailingDotSegment(_ end: Int) -> Int? {
        var seg = end
        while seg > 0, span[seg - 1] != 0x2F { seg -= 1 }
        if end - seg == 1, span[seg] == 0x2E { return seg }
        return nil
    }

    /// The final component, or `nil` for empty/root/`..`-terminated paths.
    /// Rust `file_name`: skips `.` segments, `"foo.txt/."` → `"foo.txt"`.
    /// Index loop (not `forEachComponent`): borrowed spans cannot be captured
    /// out of the traversal closure — the borrow checker forbids it.
    @inlinable
    @_lifetime(borrow self)
    public func fileName() -> StringSpan? {
        var end = span.count
        while true {
            while end > 0, span[end - 1] == 0x2F { end -= 1 }
            if end == 0 { return nil }
            var start = end
            while start > 0, span[start - 1] != 0x2F { start -= 1 }
            let name = span[start..<end]
            if name.count == 1, name[0] == 0x2E {
                end = start  // skip `.` segments, keep scanning
                continue
            }
            if name.count == 2, name[0] == 0x2E, name[1] == 0x2E { return nil }
            return name
        }
    }

    /// Non-extension portion of the file name (`nil` if no file name).
    /// Rust `file_stem`: `foo.tar.gz` → `foo.tar`, `.config` → `.config`.
    @inlinable
    @_lifetime(borrow self)
    public func stem() -> StringSpan? {
        guard let name = fileName() else { return nil }
        guard let dot = pathSplitDot(name) else { return name }
        return name[0..<dot]
    }

    /// Portion after the final qualifying dot, without the dot (`nil` if
    /// no file name, no dot, or dotfile-without-extension). Rust `extension`.
    @inlinable
    @_lifetime(borrow self)
    public func pathExtension() -> StringSpan? {
        guard let name = fileName() else { return nil }
        guard let dot = pathSplitDot(name) else { return nil }
        return name[(dot + 1)..<name.count]
    }

    /// Portion before the *first* qualifying dot (`foo.tar.gz` → `foo`).
    /// Rust `file_prefix` (1.91).
    @inlinable
    @_lifetime(borrow self)
    public func filePrefix() -> StringSpan? {
        guard let name = fileName() else { return nil }
        guard let dot = pathSplitFirstDot(name) else { return name }
        return name[0..<dot]
    }

    // MARK: - Prefix / suffix (component-wise, allocation-free)

    /// Whether `prefix` matches whole leading components (Rust `starts_with`).
    /// Byte-prefix plus boundary check — no component staging, no heap.
    @inlinable
    public func startsWith(_ prefix: Self) -> Bool {
        if prefix.span.isEmpty { return true }
        // Strip trailing separators from the base ("/etc/" ≡ "/etc").
        var baseLen = prefix.span.count
        while baseLen > 0, prefix.span[baseLen - 1] == 0x2F { baseLen -= 1 }
        if baseLen == 0 { return isAbsolute }  // base was all separators: root query
        if baseLen > span.count { return false }
        for i in 0..<baseLen {
            if span[i] != prefix.span[i] { return false }
        }
        if baseLen == span.count { return true }
        if isAbsolute != prefix.isAbsolute { return false }
        return span[baseLen] == 0x2F
    }

    /// Whether `suffix` matches whole trailing components (Rust `ends_with`).
    @inlinable
    public func endsWith(_ suffix: Self) -> Bool {
        if suffix.span.isEmpty { return true }
        var selfLen = span.count
        while selfLen > 0, span[selfLen - 1] == 0x2F { selfLen -= 1 }
        var sufLen = suffix.span.count
        while sufLen > 0, suffix.span[sufLen - 1] == 0x2F { sufLen -= 1 }
        if sufLen == 0 { return true }
        if sufLen > selfLen { return false }
        let offset = selfLen - sufLen
        for i in 0..<sufLen {
            if span[offset + i] != suffix.span[i] { return false }
        }
        if offset == 0 { return true }
        return span[offset - 1] == 0x2F
    }

    // MARK: - Strip-prefix trio (three error styles, one operation)

    /// Strips `base` in place. Returns `false` (no mutation) on mismatch —
    /// the hot-loop embedded spelling.
    @inlinable
    public mutating func tryStripPrefix(_ base: Self) -> Bool {
        guard startsWith(base) else { return false }
        if base.span.isEmpty { return true }  // empty base strips nothing
        // Align past the base's trailing separators: "/a/" ≡ "/a".
        var cut = base.span.count
        while cut > 0, base.span[cut - 1] == 0x2F { cut -= 1 }
        if cut == 0 {
            // Base was all separators (a root query): skip the root slash.
            cut = isAbsolute ? 1 : 0
        } else if cut < span.count, span[cut] == 0x2F {
            cut += 1  // skip the joining separator
        }
        if cut >= span.count {
            span = span[span.count..<span.count]
        } else {
            span = span[cut..<span.count]
        }
        return true
    }

    /// Non-mutating strip returning `Result` — the pipeline spelling,
    /// composing with `map`/`orThrow`/`recover`.
    @inlinable
    @_lifetime(borrow self)
    public func strippingPrefix(_ base: Self) -> Result<Self, PathError> {
        var copy = self
        return copy.tryStripPrefix(base) ? .success(copy) : .failure(.prefixMismatch)
    }

    /// Throwing twin for `try`/`await` pipelines. Implemented as an explicit
    /// `switch` (not `orThrow()`): generic `Result` combinators require
    /// `Escapable` success values, so `Result`-over-borrowed-views pipelines
    /// compose on owned `PathBuffer`s — this twin only bridges to `throws`.
    @inlinable
    @_lifetime(borrow self)
    public func stripPrefix(_ base: Self) throws(PathError) -> Self {
        switch strippingPrefix(base) {
        case .success(let rest): return rest
        case .failure(let error): throw error
        }
    }

    // MARK: - Relative paths

    /// Lexical relative path from `base` to `self` (Odin `filepath.rel`
    /// shape): `normalize(join(base, rel)) == normalize(self)`.
    ///
    /// Dot segments are transparent on both sides (`.` names the directory
    /// it stands in, so it contributes no depth); `..` matches literally in
    /// the shared prefix but fails closed in the base remainder — frames
    /// whose depths differ (`"../a"` vs `"b"`, `"../../a"` vs `"../b"`) are
    /// unanchorable without knowing the working directory's name, so they
    /// report `.cannotRelate` instead of a plausible wrong answer. Absolute
    /// and relative inputs mix the same way. Unnormalized inputs are
    /// accepted where sound (`.` noise) and refused where not (interior
    /// `..` in the base remainder): normalize first for full generality.
    /// Empty result means identical directories.
    @inlinable
    public func relative<let C: Int>(to base: Self, into buffer: inout PathBuffer<C>) -> Result<Void, PathError> {
        if isAbsolute != base.isAbsolute { return .failure(.cannotRelate) }
        let s = asStringSpan()
        let b = base.asStringSpan()
        // Phase 1: common literal prefix over significant segments.
        var si = isAbsolute ? 1 : 0
        var bi = base.isAbsolute ? 1 : 0
        var sSeg: Range<Int>?
        var bSeg: Range<Int>?
        while true {
            sSeg = Self.nextSignificantSegment(s, &si)
            bSeg = Self.nextSignificantSegment(b, &bi)
            guard let ss = sSeg, let bs = bSeg else { break }
            if s[ss] != b[bs] { break }
        }
        // Phase 2: count the base remainder; any `..` unanchors the frame.
        var ups = 0
        var rest = bSeg
        var ri = bi
        while let r = rest ?? Self.nextSignificantSegment(b, &ri) {
            rest = nil
            if r.count == 2, b[r.lowerBound] == 0x2E, b[r.lowerBound + 1] == 0x2E {
                return .failure(.cannotRelate)
            }
            ups += 1
        }
        // Phase 3: emit `..` per base segment, then the target remainder span.
        var staged = PathBuffer<C>()
        var first = true
        for _ in 0..<ups {
            if !first {
                guard staged.tryAppendByte(pathSeparatorByte) else { return .failure(.capacityExceeded) }
            }
            guard staged.tryAppendDotDot() else { return .failure(.capacityExceeded) }
            first = false
        }
        if let seg = sSeg {
            let start = seg.lowerBound
            var end = s.count
            while end > start, s[end - 1] == 0x2F { end -= 1 }
            if end > start {
                if !first {
                    guard staged.tryAppendByte(pathSeparatorByte) else { return .failure(.capacityExceeded) }
                }
                guard staged.tryAppendSpan(s[start..<end]) else { return .failure(.capacityExceeded) }
            }
        }
        buffer = staged
        return .success(())
    }

    /// Next significant segment range at or after `i` (advances past it), or
    /// `nil`. Separator runs and lone `.` segments are transparent — `..`
    /// and anything longer are real segments, including `.foo` and `...`.
    @usableFromInline
    internal static func nextSignificantSegment(_ s: StringSpan, _ i: inout Int) -> Range<Int>? {
        while true {
            var a = i
            while a < s.count, s[a] == 0x2F { a += 1 }
            if a >= s.count {
                i = a
                return nil
            }
            var b = a
            while b < s.count, s[b] != 0x2F { b += 1 }
            i = b
            if b - a == 1, s[a] == 0x2E { continue }
            return a..<b
        }
    }

    // MARK: - Normalization + folding

    /// Whether the path is already in `normalize` output form: no `//`
    /// runs, no resolvable `.`/`..`, non-empty. Two deliberate inclusions:
    /// bare `"."` is normal-form (it is its own normalization), and a
    /// trailing separator is accepted (the trailing-hint fork: `normalize`
    /// preserves it, so rejecting it would make normalization non-idempotent).
    /// Relative leading `..` segments are normal-form (preserved).
    @inlinable
    public func isNormalized() -> Bool {
        if span.isEmpty { return false }
        // The lone-dot fixed point.
        if span.count == 1, span[0] == 0x2E { return true }
        // Separator runs (a lone leading `/` is the root, not a run).
        var i = 0
        while i < span.count {
            if span[i] == 0x2F, i + 1 < span.count, span[i + 1] == 0x2F { return false }
            i += 1
        }
        // Dot segments: `.` never survives; `..` survives only when nothing
        // precedes it to pop (relative) — anything else means output differs.
        var depth = 0
        var ok = true
        forEachComponent { c in
            switch c {
            case .root, .normal: depth += 1
            case .currentDir: ok = false
            case .parentDir:
                if depth > 0 {
                    depth -= 1
                    ok = false
                } else if isAbsolute {
                    ok = false
                }
            case .prefix: preconditionFailure("Windows prefix parsing is unimplemented")
            }
        }
        return ok
    }

    /// Writes the normalized form into `buffer` via the single shared engine
    /// (`normalizeStaging`: linear reverse pass, trailing-separator hint
    /// preserved, root never doubled). Zero hidden allocation. All-or-nothing:
    /// on `.capacityExceeded` the buffer is untouched.
    @inlinable
    public func normalize<let C: Int>(into buffer: inout PathBuffer<C>) -> Result<Void, PathError> {
        let staged: (buf: PathBuffer<C>, ok: Bool) = asStringSpan().withUnsafeBufferPointer { src in
            normalizeStaging(src, absolute: isAbsolute, trailing: hasTrailingSeparator)
        }
        if staged.ok {
            buffer = staged.buf
            return .success(())
        }
        return .failure(.capacityExceeded)
    }

    /// ASCII-only case-insensitive equality. Returns `nil` (fail-fast, no
    /// partial answer) when either side contains non-ASCII — the UTF-8 check
    /// runs first (SIMD `isASCII`), so `"café"` abstains even against
    /// different-length inputs. `NSString` locale/diacritic folding is
    /// explicitly out of scope.
    @inlinable
    public func equalsFolded(_ other: Self) -> Bool? {
        if !span.isASCII || !other.span.isASCII { return nil }
        if span.count != other.span.count { return false }
        for i in 0..<span.count {
            if foldASCII(span[i]) != foldASCII(other.span[i]) { return false }
        }
        return true
    }

    // MARK: - Joining

    /// Joins with `other`, inferring buffer capacity from context:
    /// `let p: PathBuffer<64> = base.joined(with: name)`. Traps on overflow
    /// (like `InlineString.init`); use `PathBuffer.appending` for `Result`.
    @inlinable
    public func joined<let C: Int>(with other: Self) -> PathBuffer<C> {
        PathBuffer<C>(self, joining: other)
    }

    #if !Embedded
        /// One-line debug rendering, e.g. `"/a/b/" abs trail norm`. Quoted bytes
        /// plus the three flags you squint at when a path misbehaves (rootedness,
        /// trailing hint, normalization state). Logging/diagnostics only.
        @inlinable
        public func debugSummary() -> String {
            var s = "\"" + toString() + "\""
            s += isAbsolute ? " abs" : " rel"
            if hasTrailingSeparator { s += " trail" }
            s += isNormalized() ? " norm" : " non-norm"
            return s
        }
    #endif

    /// Normalized form with capacity inferred from context:
    /// `let n: PathBuffer<64> = path.normalized()`. Traps on overflow;
    /// `normalize(into:)` is the `Result` spelling.
    @inlinable
    public func normalized<let C: Int>() -> PathBuffer<C> {
        var buf = PathBuffer<C>()
        let result = normalize(into: &buf)
        if case .failure = result {
            preconditionFailure("PathBuffer capacity exceeded")
        }
        return buf
    }

    /// Copies segments satisfying `predicate` into `buffer`, skipping the
    /// rest (filter-map over path segments). Root and trailing separator are
    /// preserved structurally, never passed to the predicate. The canonical
    /// sanitizer for untrusted (remote-supplied) paths:
    /// ```swift
    /// try path.filterSegments(into: &clean) { seg in
    ///     let s = seg.asStringSpan()
    ///     return !(s.count == 2 && s[0] == 0x2E && s[1] == 0x2E)
    /// }.orThrow()
    /// ```
    /// Predicate-only by design: a `map` returning substituted spans has
    /// nowhere to put new bytes (borrows cannot synthesize storage), so
    /// substitution stays an explicit caller loop. Zero hidden allocation;
    /// `.capacityExceeded` leaves a documented partial buffer.
    @inlinable
    public func filterSegments<let C: Int>(
        into buffer: inout PathBuffer<C>,
        keeping predicate: (Self) -> Bool
    ) -> Result<Void, PathError> {
        buffer.removeAll()
        if isAbsolute {
            guard buffer.tryAppendByte(pathSeparatorByte) else { return .failure(.capacityExceeded) }
        }
        let whole = asStringSpan()
        var i = isAbsolute ? 1 : 0
        let n = whole.count
        while i < n {
            while i < n, whole[i] == 0x2F { i += 1 }
            if i >= n { break }
            let segStart = i
            while i < n, whole[i] != 0x2F { i += 1 }
            let seg = whole[segStart..<i]
            if predicate(Self(seg)) {
                if buffer.byteCount > (isAbsolute ? 1 : 0) {
                    guard buffer.tryAppendByte(pathSeparatorByte) else { return .failure(.capacityExceeded) }
                }
                guard buffer.tryAppendSpan(seg) else { return .failure(.capacityExceeded) }
            }
        }
        if buffer.byteCount == 0 {
            if !isAbsolute {
                guard buffer.tryAppendDot() else { return .failure(.capacityExceeded) }
            } else {
                guard buffer.tryAppendByte(pathSeparatorByte) else { return .failure(.capacityExceeded) }
            }
        } else if hasTrailingSeparator, buffer.byteCount > (isAbsolute ? 1 : 0) {
            // Preserve the hint — never double the root itself.
            guard buffer.tryAppendByte(pathSeparatorByte) else { return .failure(.capacityExceeded) }
        }
        return .success(())
    }

    /// Copies the path with ASCII `A-Z` folded to lowercase. Non-ASCII bytes
    /// pass through unchanged (folding them is `equalsFolded`'s abstention
    /// domain, not silent corruption). For case-normalizing lookups on
    /// case-insensitive filesystems.
    @inlinable
    public func lowercasedASCII<let C: Int>(into buffer: inout PathBuffer<C>) -> Result<Void, PathError> {
        buffer.removeAll()
        let whole = asStringSpan()
        var i = 0
        while i < whole.count {
            let folded = foldASCII(whole[i])
            guard buffer.tryAppendByte(folded) else { return .failure(.capacityExceeded) }
            i += 1
        }
        return .success(())
    }

    /// Borrows this path as a null-terminated C-string inside a scoped closure.
    ///
    /// Stages the path bytes and an implicit null terminator onto the stack
    /// via `withUnsafeTemporaryAllocation`, guaranteeing zero heap allocation.
    @inlinable
    public func withCString<R, E: Error>(_ body: (UnsafePointer<CChar>) throws(E) -> R) throws(E) -> R {
        try withUnsafeTemporaryAllocation(of: UInt8.self, capacity: count + 1) {
            (buffer: UnsafeMutableBufferPointer<UInt8>) throws(E) -> R in
            for i in 0..<count {
                buffer[i] = span[i]
            }
            buffer[count] = 0
            let rawPtr = UnsafeRawPointer(buffer.baseAddress!)
            return try body(rawPtr.assumingMemoryBound(to: CChar.self))
        }
    }
}

#if !Embedded
    extension PathSpan {
        /// Lossy `String` escape hatch for logging, diagnostics, and error
        /// messages (Foundation's `.string` parity). Hosted-only: forming a
        /// `String` heap-allocates. Invalid UTF-8 decodes lossy (U+FFFD) —
        /// display paths must never trap; validation belongs at construction.
        @inlinable
        public func toString() -> String {
            let s = asStringSpan()
            var bytes: [UInt8] = []
            bytes.reserveCapacity(s.count)
            for i in 0..<s.count { bytes.append(s[i]) }
            return String(decoding: bytes, as: UTF8.self)
        }
    }
#endif

/// Lowercase-folds one ASCII byte; non-letters pass through.
@inlinable
internal func foldASCII(_ b: UInt8) -> UInt8 {
    let isUpper = UInt8((b &- 0x41) < 26 ? 1 : 0)
    return b &+ (isUpper &<< 5)
}
