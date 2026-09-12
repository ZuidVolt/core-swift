import CZ3
import SwiftZ3

extension Z3Context {
    /// Convenience helper to create a 64-bit unsigned bitvector constant by name.
    func makeBitVector64Const(name: String) -> Z3BitVectorU64 {
        return makeConstant(name: name, sort: BitVectorSortUnsigned64.self)
    }

    /// Convenience helper to create a 64-bit unsigned bitvector numeral value.
    func makeBitVector64Val(_ value: UInt64) -> Z3BitVectorU64 {
        return makeUnsignedInteger64Bv(value)
    }

    /// Convenience helper to create a 32-bit unsigned bitvector constant by name.
    /// Used for generational indices/counters (`SlotKey`), which are `UInt32`.
    func makeBitVector32Const(name: String) -> Z3BitVectorU32 {
        return makeConstant(name: name, sort: BitVectorSortUnsigned32.self)
    }

    /// Convenience helper to create a 32-bit unsigned bitvector numeral value.
    func makeBitVector32Val(_ value: UInt32) -> Z3BitVectorU32 {
        return makeNumeral(number: String(value), sort: BitVectorSortUnsigned32.self)
    }
}

extension Z3BitVector {
    /// Bitwise NOT operator (`~`).
    static prefix func ~ (rhs: Z3BitVector) -> Z3BitVector {
        return !rhs
    }

    /// Bitwise shift-left operator (`<<`).
    static func << (lhs: Z3BitVector, rhs: Z3BitVector) -> Z3BitVector {
        return lhs.context.makeBvShl(lhs, rhs)
    }

    /// Bitwise logical shift-right operator (`>>`).
    static func >> (lhs: Z3BitVector, rhs: Z3BitVector) -> Z3BitVector {
        return lhs.context.makeBvLShr(lhs, rhs)
    }

    /// Unsigned greater-than-or-equal comparison (`>=`).
    func uge(_ other: Z3BitVector) -> Z3Bool {
        return context.makeBvUge(self, other)
    }

    /// Unsigned less-than-or-equal comparison (`<=`).
    func ule(_ other: Z3BitVector) -> Z3Bool {
        return context.makeBvUle(self, other)
    }

    /// Unsigned strictly-less-than comparison (`<`).
    func ult(_ other: Z3BitVector) -> Z3Bool {
        return context.makeBvUlt(self, other)
    }

    /// Unsigned strictly-greater-than comparison (`>`).
    func ugt(_ other: Z3BitVector) -> Z3Bool {
        return context.makeBvUgt(self, other)
    }

    /// Unsigned remainder (`%`).
    func urem(_ other: Z3BitVector) -> Z3BitVector {
        return context.makeBvURem(self, other)
    }

    /// Unsigned remainder operator (`%`).
    static func % (lhs: Z3BitVector, rhs: Z3BitVector) -> Z3BitVector {
        return lhs.context.makeBvURem(lhs, rhs)
    }
}

extension Z3Solver {
    /// Backtrack one level on the solver assertion stack.
    func pop() {
        self.pop(1)
    }
}
