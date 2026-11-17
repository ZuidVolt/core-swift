// Sources/Core/Paths/PathComponent.swift

/// Path separator selection. POSIX (`/`) is the working flavor; Windows
/// (`\`) exists as compiled scaffolding (cases, constants, dispatch) with
/// parsing deferred — see `PathError.windowsUnimplemented`.
public enum PathFlavor: Sendable {
    case posix
    case windows

    /// The active flavor for this build.
    @inlinable
    public static var current: Self {
        #if os(Windows)
            return .windows
        #else
            return .posix
        #endif
    }
}

/// Path separator byte, typed to defeat overload ambiguity.
///
/// WARNING (measured footgun): `InlineString` overloads `append(_: UInt8)`
/// against `append(_: Int)` (integer formatting). A bare `0x2F` literal binds
/// to `Int` and formats the *decimal string* `"47"` into the buffer — silent
/// corruption. Always route byte appends through these typed constants (or
/// explicitly-typed values), never bare literals.
@usableFromInline
internal let pathSeparatorByte: UInt8 = 0x2F

/// Dot byte, same overload-ambiguity warning as above.
@usableFromInline
internal let pathDotByte: UInt8 = 0x2E

/// Stem/ext split point inside a file name: the last `.` that is not first.
/// A trailing dot qualifies (`foo.` splits to stem `foo` and an empty
/// extension) — Rust parity, where `extension()` returns `Some("")`.
/// Leading dots never split (`.config` has no extension).
/// Single rule shared by `stem`, `pathExtension`, `filePrefix` (first-dot
/// variant below), and `PathBuffer.extensionKeepEnd`.
@inlinable
internal func pathSplitDot(_ name: StringSpan) -> Int? {
    var dot: Int?
    for i in 0..<name.count {
        if name[i] == 0x2E, i > 0 {
            dot = i
        }
    }
    return dot
}

/// First qualifying dot (for `file_prefix`); same qualification rule.
@inlinable
internal func pathSplitFirstDot(_ name: StringSpan) -> Int? {
    for i in 0..<name.count {
        if name[i] == 0x2E, i > 0 {
            return i
        }
    }
    return nil
}

/// Shared normalization engine: linear-time reverse pass over raw bytes.
///
/// Reads `src[0..<n]` right-to-left with a `..`-skip counter, staging bytes
/// back-to-front into a fixed `InlineArray`, then copies forward into `out`.
/// Single backward scan + single forward copy = O(n) total with O(1) state
/// (no pop-scans, no depth stack): the old forward-with-pops formulation was
/// O(n²) worst-case on adversarial `..` runs. Stack cost is ~2×Capacity
/// bytes (staging + output); time is input-length-proportional regardless of
/// nesting shape or depth.
///
/// Semantics (single owner — all three normalize spellings funnel here):
/// runs collapse, `.` drops, inner `..` absorbs the preceding name, leading
/// `..` clamps at root / survives when relative, empty resolves to `.` (or
/// `/`), and the caller's trailing separator is preserved as the directory
/// hint (never doubling a root-only result). Total absorption drops the hint
/// (`"a/../"` → `"."`, not `"./"`): normalization canonicalizes, and the
/// current directory gets one spelling so absorbed paths compare equal.
@inlinable
internal func normalizeStaging<let C: Int>(
    _ src: UnsafeBufferPointer<UInt8>,
    absolute: Bool,
    trailing: Bool
) -> (buf: PathBuffer<C>, ok: Bool) {
    var out = PathBuffer<C>()
    if C == 0 { return (out, false) }  // degenerate: every output needs ≥1 byte
    let n = src.count
    // Walk bound: strip trailing separators for segmenting (the hint is
    // re-applied from `trailing`, never re-derived).
    var e = n
    while e > 0, src[e - 1] == pathSeparatorByte { e -= 1 }
    if e == 0 {
        // Empty input (or all separators past the root): fixed points.
        if absolute {
            return out.tryAppendByte(pathSeparatorByte) ? (out, true) : (out, false)
        }
        return out.tryAppendDot() ? (out, true) : (out, false)
    }
    var staging = InlineArray<C, UInt8>(repeating: 0)
    var w = C  // back-to-front write cursor into staging
    var skip = 0  // unabsorbed ".." count
    var i = e
    var ok = true
    while i > 0, ok {
        var segEnd = i
        while segEnd > 0, src[segEnd - 1] == pathSeparatorByte { segEnd -= 1 }
        var segStart = segEnd
        while segStart > 0, src[segStart - 1] != pathSeparatorByte { segStart -= 1 }
        let segLen = segEnd - segStart
        if segLen == 1, src[segStart] == pathDotByte {
            // "." drops.
        } else if segLen == 2, src[segStart] == pathDotByte, src[segStart + 1] == pathDotByte {
            skip += 1
        } else if segLen > 0 {
            if skip > 0 {
                skip -= 1
            } else {
                // Emit segment plus its joining separator, back-to-front.
                if w < segLen + 1 {
                    ok = false
                } else {
                    w -= segLen
                    var k = 0
                    while k < segLen {
                        staging[w + k] = src[segStart + k]
                        k += 1
                    }
                    w -= 1
                    staging[w] = pathSeparatorByte
                }
            }
        }
        i = segStart
        while i > 0, src[i - 1] == pathSeparatorByte { i -= 1 }
    }
    // Leftover "..": clamp at root, or emit in the identical segment shape
    // (the single leading slash is stripped at copy time for relative paths).
    while ok, skip > 0 {
        if absolute {
            skip -= 1  // clamped away
        } else {
            if w < 3 {
                ok = false
                break
            }
            w -= 2
            staging[w] = pathDotByte
            staging[w + 1] = pathDotByte
            w -= 1
            staging[w] = pathSeparatorByte
            skip -= 1
        }
    }
    if !ok { return (out, false) }
    // Region [w..<C] always opens with '/' when non-empty; strip one for
    // relative outputs, keep it for absolute ones.
    var r = w
    if r < C, !absolute {
        r += 1  // drop the joining slash of the first emitted segment
    }
    if r >= C {
        // Nothing emitted: relative → ".", absolute → "/" (root-only input
        // returned early, so absolute-empty here means total absorption).
        if absolute {
            return out.tryAppendByte(pathSeparatorByte) ? (out, true) : (out, false)
        }
        return out.tryAppendDot() ? (out, true) : (out, false)
    }
    while r < C {
        if !out.tryAppendByte(staging[r]) { return (out, false) }
        r += 1
    }
    if trailing {
        if !out.tryAppendByte(pathSeparatorByte) { return (out, false) }
    }
    return (out, true)
}

/// A Windows path prefix (`C:`, `\\server\share`, `\\?\`, `\\.\`). Parsed
/// shape only — no Windows parsing ships yet (`PathError.windowsUnimplemented`).
public enum PathPrefix: Sendable, Equatable {
    /// Drive-letter prefix (`C:`).
    case diskLetter(UInt8)
    /// UNC network share (`\\server\share`).
    case unc
    /// Verbatim prefix (`\\?\`), disables all normalization.
    case verbatim
    /// Device-namespace prefix (`\\.\`).
    case deviceNS
}

/// One anatomical unit of a path (Rust `Component` shape, POSIX subset).
///
/// Exhaustive matching over path anatomy — the `switch` is the API:
/// ```swift
/// path.forEachComponent { component in
///     switch component {
///     case .root: break
///     case .currentDir: break
///     case .parentDir: track = true
///     case .normal(let name): consume(name)
///     case .prefix: preconditionFailure("Windows-only stub")
///     }
/// }
/// ```
public enum PathComponent: ~Escapable, Copyable, Sendable, Equatable {
    /// The filesystem root (`/`). Exactly one, only first.
    case root
    /// A single-dot segment (`.`). Skipped by normalization.
    case currentDir
    /// A double-dot segment (`..`). Pops the preceding normal segment.
    case parentDir
    /// An ordinary segment, borrowed from the source path.
    case normal(StringSpan)
    /// A Windows prefix. Reserved case — parsing traps until Windows exists.
    case prefix(PathPrefix)
}
/// Every way lexical path surgery can fail. Small by design: syntactic paths
/// have few failure modes (I/O failures belong to `IO.Error`, capacity to
/// this enum's one resource case). Notably absent: an encoding case — paths
/// are UTF-8-only by construction (`StringSpan` inherits validity from
/// Swift's `String`), so invalid input cannot arrive through any public API.
public enum PathError: Error, Sendable, Equatable {
    /// `stripPrefix` base is not a component-prefix of the path.
    case prefixMismatch
    /// `relative(to:)` cannot relate the two paths: absolute/relative mix,
    /// or a base remainder containing `..` (endpoints unanchorable —
    /// see `relative(to:)`).
    case cannotRelate
    /// Operation needs a non-empty path (or a file name) and found none.
    case emptyPath
    /// A fixed-capacity buffer (`PathBuffer`, `InlineString`) ran out of room.
    /// Callers size up or fall back to `List<UInt8>`.
    case capacityExceeded
    /// Windows parsing surface hit on a POSIX build (or vice versa).
    /// Traps at the call site via `precondition`, mirroring the library's
    /// mode-coupled validation contract.
    case windowsUnimplemented
}
