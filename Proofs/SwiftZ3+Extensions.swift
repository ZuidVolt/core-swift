import SwiftZ3

extension Z3Context {
    func bv64(_ name: String) -> Z3BitVectorU64 {
        return makeConstant(name: name, sort: BitVectorSortUnsigned64.self)
    }

    func bv64(_ value: UInt64) -> Z3BitVectorU64 {
        return makeUnsignedInteger64Bv(value)
    }

    func bv32(_ name: String) -> Z3BitVectorU32 {
        return makeConstant(name: name, sort: BitVectorSortUnsigned32.self)
    }

    func bv32(_ value: UInt32) -> Z3BitVectorU32 {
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

    static func >= (lhs: Z3BitVector, rhs: Z3BitVector) -> Z3Bool {
        return lhs.context.makeBvUge(lhs, rhs)
    }

    static func <= (lhs: Z3BitVector, rhs: Z3BitVector) -> Z3Bool {
        return lhs.context.makeBvUle(lhs, rhs)
    }

    static func > (lhs: Z3BitVector, rhs: Z3BitVector) -> Z3Bool {
        return lhs.context.makeBvUgt(lhs, rhs)
    }

    static func < (lhs: Z3BitVector, rhs: Z3BitVector) -> Z3Bool {
        return lhs.context.makeBvUlt(lhs, rhs)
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

    func have(_ fact: Z3Bool) {
        assert(fact)
    }

    func byContra(_ goal: Z3Bool, _ message: String) {
        push()
        assert(!goal)
        if check() == .unsatisfiable {
            pop()
            return
        }
        counterexample(message)
        pop()
    }

    func refute(_ assumption: Z3Bool, _ message: String) {
        push()
        assert(assumption)
        if check() == .unsatisfiable {
            pop()
            return
        }
        counterexample(message)
        pop()
    }

    private func counterexample(_ message: String) {
        if let model = getModel() {
            ProofRun.shared.fail(message, detail: model.toString())
        } else {
            ProofRun.shared.fail(message)
        }
    }

    func proveSat(_ message: String, _ modelMessage: String) {
        verify(check() == .satisfiable, message)
        verify(getModel() != nil, modelMessage)
    }
}

func proofContext() -> (Z3Context, Z3Solver) {
    let context = Z3Context(configuration: Z3Config())
    return (context, context.makeSolver())
}
