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

    func bool(_ name: String) -> Z3Bool {
        return makeConstant(name: name, sort: Bool.self)
    }

    func i64max() -> Z3BitVectorU64 {
        return bv64((1 << 63) - 1)
    }

    func u64half() -> Z3BitVectorU64 {
        return bv64(1 << 63)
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

extension Z3Bool {
    func implies(_ conclusion: Z3Bool) -> Z3Bool {
        return context.makeImplies(self, conclusion)
    }

    func iff(_ other: Z3Bool) -> Z3Bool {
        return context.makeIff(self, other)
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

    func minIs(_ result: Z3BitVectorU64, _ first: Z3BitVectorU64, _ second: Z3BitVectorU64) {
        have((result == first || result == second) && result <= first && result <= second)
    }

    func minIs(_ result: Z3BitVectorU32, _ first: Z3BitVectorU32, _ second: Z3BitVectorU32) {
        have((result == first || result == second) && result <= first && result <= second)
    }

    func maxIs(_ result: Z3BitVectorU64, _ first: Z3BitVectorU64, _ second: Z3BitVectorU64) {
        have((result == first || result == second) && result >= first && result >= second)
    }

    func maxIs(_ result: Z3BitVectorU32, _ first: Z3BitVectorU32, _ second: Z3BitVectorU32) {
        have((result == first || result == second) && result >= first && result >= second)
    }
}

func proofContext() -> (Z3Context, Z3Solver) {
    let context = Z3Context(configuration: Z3Config())
    return (context, context.makeSolver())
}

func subproof(_ body: (Z3Context, Z3Solver) -> Void) {
    let (context, solver) = proofContext()
    body(context, solver)
}

func proveFlagTable(
    _ context: Z3Context,
    _ solver: Z3Solver,
    _ bits: [UInt32],
    _ message: String
) {
    let zero = context.bv32(0)
    let one = context.bv32(1)
    let terms = bits.map { context.bv32($0) }
    for i in terms.indices {
        solver.byContra(
            (terms[i] & (terms[i] - one)) == zero,
            "\(message) (bit \(bits[i]) is not a single bit)")
        for j in terms.indices where j > i {
            solver.refute(
                terms[i] & terms[j] != zero,
                "\(message) (bits \(bits[i]) and \(bits[j]) overlap)")
        }
    }
}

func errnoIsWouldBlock(code: Z3BitVectorU32, platform: Z3BitVectorU32) -> Z3Bool {
    let context = code.context
    return (code == context.bv32(35) && platform == context.bv32(0))
        || (code == context.bv32(11) && platform == context.bv32(1))
}

func errnoIsConnectionReset(code: Z3BitVectorU32, platform: Z3BitVectorU32) -> Z3Bool {
    let context = code.context
    return (code == context.bv32(54) && platform == context.bv32(0))
        || (code == context.bv32(104) && platform == context.bv32(1))
}

func proveAccumulationFirewall(
    _ solver: Z3Solver,
    total: Z3BitVectorU64,
    step: Z3BitVectorU64,
    result: Z3BitVectorU64,
    thrown: Z3Bool,
    _ message: String
) {
    let context = total.context
    let two63 = context.u64half()
    let intMax = context.i64max()
    let exact = total + step
    solver.have(thrown.iff(exact >= two63))
    solver.have((thrown && result == total) || (!thrown && result == exact))
    solver.byContra(result <= intMax, "\(message) (total escapes Int64)")
    solver.byContra((result > total) || thrown, "\(message) (step neither advances nor throws)")
}

struct BufferWindow {
    let cursor: Z3BitVectorU64
    let limit: Z3BitVectorU64
    let size: Z3BitVectorU64
    let bound: Z3BitVectorU64

    static func fresh(
        _ context: Z3Context,
        cursor cursorName: String = "cursor",
        limit limitName: String = "limit",
        size sizeName: String = "size",
        bound boundValue: UInt64 = 1 << 40
    ) -> BufferWindow {
        BufferWindow(
            cursor: context.bv64(cursorName),
            limit: context.bv64(limitName),
            size: context.bv64(sizeName),
            bound: context.bv64(boundValue))
    }

    func available() -> Z3BitVectorU64 {
        limit - cursor
    }

    func haveInvariant(on solver: Z3Solver) {
        solver.have(cursor <= limit && limit <= size && size <= bound)
    }
}
