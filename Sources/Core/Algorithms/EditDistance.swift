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
// throughout — clients build release-checked and plain `+` costs ~15% in
// the hot loop for no safety (values cannot overflow by construction).

/// Byte-unit edit distance (substitution/insertion/deletion cost 1).
/// Total: always computes (Myers bit-parallel when the shorter side fits
/// in 64 bytes, naive 2-row DP past that). Byte units mean multibyte
/// scalars count per byte (`é`→`e` is 2, not 1); for text prefer
/// `editDistance`, which counts scalars.
public func editDistanceBytes(_ a: ByteSpan, _ b: ByteSpan) -> Int {
    if a.isEmpty { return b.count }
    if b.isEmpty { return a.count }
    if min(a.count, b.count) <= 64 {
        return myersBytes(a, b)
    }
    return naiveBytes(a, b)
}

/// Owned-bytes twin.
public func editDistanceBytes(_ a: [UInt8], _ b: [UInt8]) -> Int {
    a.withByteSpan { sa in b.withByteSpan { sb in editDistanceBytes(sa, sb) } }
}

/// Scalar-unit edit distance over mechanically decoded UTF-8 (no grapheme
/// segmentation, so this links nothing the embedded stdlib lacks).
/// Invalid bytes decode fail-soft per byte and count 1 each, mirroring
/// `Terminal.cellWidth`'s contract.
public func editDistance(_ a: String, _ b: String) -> Int {
    editDistanceScalars(decodeScalars(a), decodeScalars(b))
}

#if !hasFeature(Embedded)
    /// Grapheme-cluster edit distance for user-visible text (`"👨‍👩‍👧"` vs
    /// `"👨‍👩‍👦"` is 1, not the 4 its scalars differ by).
    ///
    /// Hosted-only: `Character` iteration links grapheme-break tables the
    /// embedded stdlib does not ship. Embedded callers use `editDistance`
    /// (scalar units) instead.
    public func editDistanceGraphemes(_ a: String, _ b: String) -> Int {
        editDistanceUnits(Array(a), Array(b))
    }
#endif

// MARK: - Engine (private)

// Myers single-word core over a 256-entry byte table. Caller guarantees
// 1 <= pattern count <= 64 (shorter side first).
private func myersBytes(_ a: ByteSpan, _ b: ByteSpan) -> Int {
    let (pat, txt) = a.count <= b.count ? (a, b) : (b, a)
    let m = pat.count
    runtimePrecondition(m >= 1 && m <= 64, "Myers single-word requires 1 <= pattern <= 64")
    if m == 0 { return txt.count }
    let mask: UInt64 = m == 64 ? ~UInt64(0) : (UInt64(1) << UInt64(m)) - 1
    let top: UInt64 = UInt64(1) << UInt64(m - 1)
    var pe = [UInt64](repeating: 0, count: 256)
    for i in 0..<m { pe[Int(pat[i])] |= UInt64(1) << UInt64(i) }
    var pv = mask
    var mv: UInt64 = 0
    var score = m
    for j in 0..<txt.count {
        let eq = pe[Int(txt[j])] & mask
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

// Myers core over any hashable unit (scalars, characters) via a sparse
// table: only present units pay. Same bit-parallel update as the byte
// door; the table is the only difference.
private func myersUnits<H: Hashable>(_ pat: [H], _ txt: [H]) -> Int {
    let m = pat.count
    runtimePrecondition(m >= 1 && m <= 64, "Myers single-word requires 1 <= pattern <= 64")
    if m == 0 { return txt.count }
    // Caller guarantees 1 <= m <= 64 (see editDistanceScalars).
    let mask: UInt64 = m == 64 ? ~UInt64(0) : (UInt64(1) << UInt64(m)) - 1
    let top: UInt64 = UInt64(1) << UInt64(m - 1)
    var pe = [H: UInt64]()
    for (i, c) in pat.enumerated() { pe[c, default: 0] |= UInt64(1) << UInt64(i) }
    var pv = mask
    var mv: UInt64 = 0
    var score = m
    for ch in txt {
        let eq = (pe[ch] ?? 0) & mask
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

// Naive 2-row DP with 32-bit cells (see file header for the bound).
private func naiveBytes(_ a: ByteSpan, _ b: ByteSpan) -> Int {
    var prev = (0...b.count).map { Int32($0) }
    var cur = [Int32](repeating: 0, count: b.count + 1)
    for i in 1...a.count {
        cur[0] = Int32(i)
        for j in 1...b.count {
            let cost: Int32 = a[i - 1] == b[j - 1] ? 0 : 1
            cur[j] = min(prev[j] &+ 1, cur[j - 1] &+ 1, prev[j - 1] &+ cost)
        }
        swap(&prev, &cur)
    }
    return Int(prev[b.count])
}

// Naive 2-row DP over any equatable units. The permanent oracle: simple
// enough to be obviously right, used by tests as the reference.
func naiveUnits<E: Equatable>(_ a: [E], _ b: [E]) -> Int {
    if a.isEmpty { return b.count }
    if b.isEmpty { return a.count }
    var prev = (0...b.count).map { Int32($0) }
    var cur = [Int32](repeating: 0, count: b.count + 1)
    for i in 1...a.count {
        cur[0] = Int32(i)
        for j in 1...b.count {
            let cost: Int32 = a[i - 1] == b[j - 1] ? 0 : 1
            cur[j] = min(prev[j] &+ 1, cur[j - 1] &+ 1, prev[j - 1] &+ cost)
        }
        swap(&prev, &cur)
    }
    return Int(prev[b.count])
}

private func editDistanceScalars(_ a: [UInt32], _ b: [UInt32]) -> Int {
    if a.isEmpty { return b.count }
    if b.isEmpty { return a.count }
    if min(a.count, b.count) <= 64 {
        let (pat, txt) = a.count <= b.count ? (a, b) : (b, a)
        return myersUnits(pat, txt)
    }
    return naiveUnits(a, b)
}

private func editDistanceUnits<H: Hashable & Equatable>(_ a: [H], _ b: [H]) -> Int {
    if a.isEmpty { return b.count }
    if b.isEmpty { return a.count }
    if min(a.count, b.count) <= 64 {
        let (pat, txt) = a.count <= b.count ? (a, b) : (b, a)
        return myersUnits(pat, txt)
    }
    return naiveUnits(a, b)
}

// Mechanical UTF-8 scalar decode (no grapheme segmentation, no tables:
// the embedded-safe shape). Invalid sequences fail soft per byte.
private func decodeScalars(_ text: String) -> [UInt32] {
    var out = [UInt32]()
    let bytes = Array(text.utf8)
    out.reserveCapacity(bytes.count)
    var i = 0
    while i < bytes.count {
        let b0 = UInt32(bytes[i])
        if b0 < 0x80 {
            out.append(b0)
            i += 1
            continue
        }
        if b0 < 0xC2 || i + 1 >= bytes.count {
            out.append(b0)
            i += 1
            continue
        }
        let b1 = UInt32(bytes[i + 1])
        if b0 < 0xE0 {
            if b1 & 0xC0 != 0x80 {
                out.append(b0)
                i += 1
                continue
            }
            out.append(((b0 & 0x1F) << 6) | (b1 & 0x3F))
            i += 2
            continue
        }
        if i + 2 >= bytes.count {
            out.append(b0)
            i += 1
            continue
        }
        let b2 = UInt32(bytes[i + 2])
        if b0 < 0xF0 {
            if b1 & 0xC0 != 0x80 || b2 & 0xC0 != 0x80 {
                out.append(b0)
                i += 1
                continue
            }
            out.append(((b0 & 0x0F) << 12) | ((b1 & 0x3F) << 6) | (b2 & 0x3F))
            i += 3
            continue
        }
        if i + 3 >= bytes.count {
            out.append(b0)
            i += 1
            continue
        }
        let b3 = UInt32(bytes[i + 3])
        if b0 < 0xF5, b1 & 0xC0 == 0x80, b2 & 0xC0 == 0x80, b3 & 0xC0 == 0x80 {
            out.append(((b0 & 0x07) << 18) | ((b1 & 0x3F) << 12) | ((b2 & 0x3F) << 6) | (b3 & 0x3F))
            i += 4
            continue
        }
        out.append(b0)
        i += 1
    }
    return out
}
