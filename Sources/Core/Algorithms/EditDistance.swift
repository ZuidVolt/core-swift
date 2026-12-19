// Sources/Core/Algorithms/EditDistance.swift - Levenshtein edit distance.
//
// Two doors, one engine: byte units for constrained contexts (embedded-safe,
// vectorization-ready) and Unicode-scalar units for text, plus a
// grapheme-cluster spelling on hosted targets (grapheme breaking needs
// tables the embedded stdlib does not ship).
//
// Engine: Myers' bit-parallel algorithm while the shorter side fits in 64
// units (~10-15x over naive DP on realistic inputs, measured), naive 2-row
// DP past that. The fallback uses 32-bit cells: cell values never exceed
// max(len) and inputs large enough to overflow Int32 would take centuries
// to compare, so the bound is physical, not hopeful. Wrapping arithmetic
// throughout - clients build release-checked and plain `+` costs ~15% in
// the hot loop for no safety (values cannot overflow by construction).
//
// Embedded: the byte engine is available through
// `editDistanceBytes(_:_:using:)`, which takes the caller's Arena for the
// DP rows on inputs whose shorter side exceeds 64 units (zero heap, nil on
// arena exhaustion). The owned-String, scalar-unit and grapheme APIs stay
// hosted-only.

/// Byte-unit edit distance (substitution/insertion/deletion cost 1).
/// Total: always computes (Myers bit-parallel when the shorter side fits
/// in 64 bytes, naive 2-row DP past that). Byte units mean multibyte
/// scalars count per byte (`é`→`e` is 2, not 1); for text prefer
/// `editDistance`, which counts scalars.
#if !Embedded
    public func editDistanceBytes(_ a: ByteSpan, _ b: ByteSpan) -> Int {
        if a.isEmpty { return b.count }
        if b.isEmpty { return a.count }
        if min(a.count, b.count) <= 64 { return myersBytes(a, b) }
        return naiveCore(n: a.count, m: b.count) { a[$0] == b[$1] }
    }
#endif

/// Arena-backed byte-unit edit distance, available on every platform and
/// the only byte-distance entry point in Embedded builds. Short inputs use
/// the inline Myers table and never touch the arena; longer inputs borrow
/// two DP rows (`2 * (min(a.count, b.count) + 1)` Int32 cells) from it.
/// Returns nil only when the arena cannot supply those rows.
public func editDistanceBytes(_ a: ByteSpan, _ b: ByteSpan, using arena: inout Arena) -> Int? {
    if a.isEmpty { return b.count }
    if b.isEmpty { return a.count }
    if min(a.count, b.count) <= 64 { return myersBytes(a, b) }
    let (long, short) = a.count >= b.count ? (a, b) : (b, a)
    guard let rows = arena.allocate(Int32.self, count: 2 * (short.count + 1)) else { return nil }
    return naiveCore(n: long.count, m: short.count, rows: rows) { long[$0] == short[$1] }
}

#if !Embedded
    /// Owned-bytes twin.
    public func editDistanceBytes(_ a: [UInt8], _ b: [UInt8]) -> Int {
        a.withByteSpan { sa in b.withByteSpan { sb in editDistanceBytes(sa, sb) } }
    }

    /// Scalar-unit edit distance over mechanically decoded UTF-8 (no grapheme
    /// segmentation, so this links nothing the embedded stdlib lacks).
    /// Invalid bytes decode fail-soft per byte and count 1 each, mirroring
    /// `Terminal.cellWidth`'s contract.
    public func editDistance(_ a: String, _ b: String) -> Int {
        editDistanceUnits(decodeScalars(a), decodeScalars(b))
    }

    #if !hasFeature(Embedded)
        /// Grapheme-cluster edit distance for user-visible text (`"🇫🇷"` vs
        /// `"🇩🇪"` is 1, not the 2 its scalars differ by).
        ///
        /// Hosted-only: `Character` iteration links grapheme-break tables the
        /// embedded stdlib does not ship. Embedded callers use `editDistance`
        /// (scalar units) instead.
        public func editDistanceGraphemes(_ a: String, _ b: String) -> Int {
            editDistanceUnits(Array(a), Array(b))
        }
    #endif
#endif

// MARK: - Engine (not public API; naiveUnits doubles as the test oracle)

/// Single-word Myers over bytes with an inline 256-entry pattern table.
/// `InlineArray` keeps the 2 KiB table on the stack (a quarter to half of a
/// small MCU task stack, so avoid deep recursion around this call); the table is built
/// before the closure exists so the lookup closure only reads it.
private func myersBytes(_ a: ByteSpan, _ b: ByteSpan) -> Int {
    let (pat, txt) = a.count <= b.count ? (a, b) : (b, a)
    var pe = InlineArray<256, UInt64>(repeating: 0)
    for i in 0..<pat.count { pe[Int(pat[i])] |= UInt64(1) << UInt64(i) }
    return myersCore(m: pat.count, n: txt.count) { pe[Int(txt[$0])] }
}

// Shared Myers single-word update. The table is built by the caller
// (dense array for bytes, sparse dictionary for hashable units); the
// bit-parallel core is identical, so it lives here once. `@inlinable`
// isn't needed: same-module local closures inline at -O (measured
// zero-cost vs hand-specialized loops, 63B: unified == specialized).
private func myersCore(m: Int, n: Int, eqAt: (Int) -> UInt64) -> Int {
    runtimePrecondition(m >= 1 && m <= 64, "Myers single-word requires 1 <= pattern <= 64")
    let mask: UInt64 = m == 64 ? ~UInt64(0) : (UInt64(1) << UInt64(m)) - 1
    let top: UInt64 = UInt64(1) << UInt64(m - 1)
    var pv = mask
    var mv: UInt64 = 0
    var score = m
    for j in 0..<n {
        let eq = eqAt(j) & mask
        let xv = (eq | mv) & mask
        let xh = ((((eq & pv) &+ pv) ^ pv) | eq) & mask
        let ph = (mv | ~(xh | pv)) & mask
        let mh = (pv & xh) & mask
        if ph & top != 0 { score += 1 } else if mh & top != 0 { score -= 1 }
        let ph2 = ((ph << 1) | 1) & mask
        let mh2 = (mh << 1) & mask
        pv = (mh2 | ~(xv | ph2)) & mask
        mv = (ph2 & xv) & mask
    }
    return score
}

// Naive 2-row DP over caller-provided rows (see file header for the bound).
// `rows` must hold `2 * (m + 1)` Int32 cells. Element equality is the only
// varying part. This is the permanent oracle: simple enough to be obviously
// right, used by tests as the reference.
private func naiveCore(
    n: Int,
    m: Int,
    rows: UnsafeMutableBufferPointer<Int32>,
    eq: (Int, Int) -> Bool
) -> Int {
    runtimePrecondition(rows.count >= 2 * (m + 1), "naiveCore rows too small")
    var prev = rows.baseAddress!
    var cur = prev + (m + 1)
    for j in 0...m { prev[j] = Int32(j) }
    for i in 1...n {
        cur[0] = Int32(i)
        for j in 1...m {
            let cost: Int32 = eq(i - 1, j - 1) ? 0 : 1
            cur[j] = min(prev[j] &+ 1, cur[j - 1] &+ 1, prev[j - 1] &+ cost)
        }
        swap(&prev, &cur)
    }
    return Int(prev[m])
}

#if !Embedded
    // Hosted array-row spelling; the pointer version above is the shared engine.
    func naiveCore(n: Int, m: Int, eq: (Int, Int) -> Bool) -> Int {
        let rows = UnsafeMutableBufferPointer<Int32>.allocate(capacity: 2 * (m + 1))
        defer { rows.deallocate() }
        return naiveCore(n: n, m: m, rows: rows, eq: eq)
    }

    func naiveUnits<E: Equatable>(_ a: [E], _ b: [E]) -> Int {
        if a.isEmpty { return b.count }
        if b.isEmpty { return a.count }
        return naiveCore(n: a.count, m: b.count) { a[$0] == b[$1] }
    }

    private func editDistanceUnits<H: Hashable & Equatable>(_ a: [H], _ b: [H]) -> Int {
        if a.isEmpty { return b.count }
        if b.isEmpty { return a.count }
        if min(a.count, b.count) <= 64 {
            let (pat, txt) = a.count <= b.count ? (a, b) : (b, a)
            var pe = [H: UInt64]()
            for (i, c) in pat.enumerated() { pe[c, default: 0] |= UInt64(1) << UInt64(i) }
            return myersCore(m: pat.count, n: txt.count) { pe[txt[$0]] ?? 0 }
        }
        return naiveUnits(a, b)
    }

    // Scalar decode shared with Terminal's measuring walks (single
    // implementation - decode once, never fork the transition table).
    @diagnose(
        ReturnTypeImplicitCopy, as: ignored, reason: "Caller needs two owned buffers; no cross-call reuse to amortize")
    private func decodeScalars(_ text: String) -> [UInt32] {
        text.withStringSpan { span in
            var out = [UInt32]()
            out.reserveCapacity(span.count)
            var i = 0
            while i < span.count {
                let (s, n) = decodeUTF8Scalar(span, i)
                out.append(s)
                i = n
            }
            return out
        }
    }
#endif
