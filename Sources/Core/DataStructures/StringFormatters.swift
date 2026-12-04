// Sources/Core/DataStructures/StringFormatters.swift

/// Freestanding low-level formatting routines with zero dynamic memory allocation.
/// All formatters are marked `@inlinable` for full compiler optimization and inlining.
///
/// Quoting contract: `formatQuotedString` is the *debug/display* spelling —
/// structural characters (`"`, `\`, newline, CR, tab, NUL) are escaped, all
/// other bytes (including C0 controls) pass through raw. Its output is NOT
/// valid JSON for control-containing inputs; JSON-safe escaping (with `\b`,
/// `\f`, `\u00XX`) lives in PureJson's encoder. Do not "fix" one to be the
/// other without updating `ByteCodecTests.quotedStringContract`.

@inlinable
public func formatUInt64(
    _ value: UInt64,
    radix: Int = 10,
    uppercase: Bool = false,
    _ emit: (UInt8) -> Void
) {
    precondition(radix >= 2 && radix <= 36, "Radix must be between 2 and 36")

    if value == 0 {
        emit(UInt8(ascii: "0"))
        return
    }

    var buf = InlineArray<65, UInt8>(repeating: 0)
    var idx = 0
    var remVal = value
    let r = UInt64(radix)
    let alphaBase: UInt8 = uppercase ? UInt8(ascii: "A") : UInt8(ascii: "a")

    while remVal > 0 {
        let digit = UInt8(remVal % r)
        remVal /= r
        if digit < 10 {
            buf[idx] = UInt8(ascii: "0") &+ digit
        } else {
            buf[idx] = alphaBase &+ (digit &- 10)
        }
        idx += 1
    }

    while idx > 0 {
        idx -= 1
        emit(buf[idx])
    }
}

@inlinable
public func formatInt64(
    _ value: Int64,
    radix: Int = 10,
    uppercase: Bool = false,
    _ emit: (UInt8) -> Void
) {
    if value < 0 {
        emit(UInt8(ascii: "-"))
        // Two's-complement safe negation: prevents overflow trap on Int64.min
        let magnitude = UInt64(bitPattern: 0 &- value)
        formatUInt64(magnitude, radix: radix, uppercase: uppercase, emit)
    } else {
        formatUInt64(UInt64(value), radix: radix, uppercase: uppercase, emit)
    }
}

@inlinable
public func formatHex(
    _ value: UInt64,
    prefix: Bool = false,
    uppercase: Bool = false,
    _ emit: (UInt8) -> Void
) {
    if prefix {
        emit(UInt8(ascii: "0"))
        emit(uppercase ? UInt8(ascii: "X") : UInt8(ascii: "x"))
    }
    formatUInt64(value, radix: 16, uppercase: uppercase, emit)
}

@inlinable
public func formatBool(_ value: Bool, _ emit: (UInt8) -> Void) {
    if value {
        emit(UInt8(ascii: "t"))
        emit(UInt8(ascii: "r"))
        emit(UInt8(ascii: "u"))
        emit(UInt8(ascii: "e"))
    } else {
        emit(UInt8(ascii: "f"))
        emit(UInt8(ascii: "a"))
        emit(UInt8(ascii: "l"))
        emit(UInt8(ascii: "s"))
        emit(UInt8(ascii: "e"))
    }
}

@inlinable
public func formatRune(_ scalar: Unicode.Scalar, _ emit: (UInt8) -> Void) {
    let val = scalar.value
    if val < 0x80 {
        emit(UInt8(val))
    } else if val < 0x800 {
        emit(UInt8(0xC0 | (val >> 6)))
        emit(UInt8(0x80 | (val & 0x3F)))
    } else if val < 0x10000 {
        emit(UInt8(0xE0 | (val >> 12)))
        emit(UInt8(0x80 | ((val >> 6) & 0x3F)))
        emit(UInt8(0x80 | (val & 0x3F)))
    } else {
        emit(UInt8(0xF0 | (val >> 18)))
        emit(UInt8(0x80 | ((val >> 12) & 0x3F)))
        emit(UInt8(0x80 | ((val >> 6) & 0x3F)))
        emit(UInt8(0x80 | (val & 0x3F)))
    }
}

@inlinable
public func formatQuotedString(_ span: StringSpan, _ emit: (UInt8) -> Void) {
    emit(UInt8(ascii: "\""))
    for i in 0..<span.count {
        let b = span[i]
        switch b {
        case UInt8(ascii: "\\"):
            emit(UInt8(ascii: "\\"))
            emit(UInt8(ascii: "\\"))
        case UInt8(ascii: "\""):
            emit(UInt8(ascii: "\\"))
            emit(UInt8(ascii: "\""))
        case UInt8(ascii: "\n"):
            emit(UInt8(ascii: "\\"))
            emit(UInt8(ascii: "n"))
        case UInt8(ascii: "\r"):
            emit(UInt8(ascii: "\\"))
            emit(UInt8(ascii: "r"))
        case UInt8(ascii: "\t"):
            emit(UInt8(ascii: "\\"))
            emit(UInt8(ascii: "t"))
        case 0:
            emit(UInt8(ascii: "\\"))
            emit(UInt8(ascii: "0"))
        default:
            emit(b)
        }
    }
    emit(UInt8(ascii: "\""))
}
