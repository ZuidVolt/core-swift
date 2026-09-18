import Testing

/// V1 MC/DC decision-coverage harness.
///
/// Formulation (probe-validated): decisions are predicates over shared domain
/// state; conditions sharing one domain variable form a group; coverage is
/// per condition with unique-cause applied across groups (vary the condition,
/// flip the outcome, fix all other groups; free movement inside your own
/// group). Singleton groups recover classical unique-cause exactly.
/// Feasibility is membership in the caller-supplied lanes: infeasible
/// combinations are unrepresentable, never enumerated.
///
/// Paper trail:
/// - Chilenski & Miller 1994: 99.7% of avionics decisions are Singular
///   Boolean Expressions (SBEs), 70 of 20,256 non-SBE. Gates the SBE-only
///   Robin path below; everything else takes the masking path.
/// - Hayhurst et al. 2001 (NASA/TM-2001-210876): unique-cause (only the
///   condition of interest varies) vs masking (others may vary if their
///   effects cannot reach the outcome). V1 implements unique-cause across
///   groups; masking within the shared-domain-variable sense.
/// - Lee & Nam 2025/26, "Robin's Rule" (arXiv:2507.14687): deterministic
///   direct construction of minimal n+1 unique-cause suites for SBEs in
///   O(n^2), no truth-table enumeration. Replicated: Phase-1 De Morgan
///   pushdown + operand-count sort, Phase-2 (n+1)x n table shape, base
///   patterns AND {(T,T),(T,F),(F,T)} / OR {(F,F),(F,T),(T,F)}, and the
///   B-form-plus-uniform-S-chain fill rule (hold column, invert on the
///   appended sensitized row). Validated against VectorCAST in the paper
///   over 25 TCAS-II-derived SBEs.
/// - Vilkomir & Bowen 2002/2006/2008: Reinforced Condition/Decision Coverage
///   (RC/DC). Adds keep0/keep1 (vary the condition, hold outcome 0/1) to
///   MC/DC's change obligations. Replicated: keep-side shielding witnesses.
///   Lemma 3 honored: some sides are unkeepable (A OR B never holds 0 while
///   varying) and are RECORDED, never asserted.
/// - Kapoor & Bowen 2004: fault-kind analysis (six Boolean fault classes)
///   behind MCDC vs RCDC effectiveness claims.
/// - Kvalsvik 2025, masking MC/DC in GCC 14 (arXiv:2501.02133): masking is
///   the industry-default meaning of "MC/DC"; BDD-on-CFG analysis with
///   bitset instrumentation; masking minimum of ceil(2*sqrt(n)) tests per
///   Chilenski. The default strategy below is named accordingly.
/// - Whalen et al. (Observable MC/DC) + Rajan et al. 2014 (coverage
///   "cheating" via restructuring): pairs must flip an OBSERVABLE output,
///   never a bare intermediate Bool. Enforced by ObservableDecision.
/// - EQ-Robin 2025: feasibility constraints over candidate suites with cost
///   ranking. Our lanes + Z3-feasibility direction (MT phase) is the same
///   idea; V1 lanes are hand-enumerated.
///
/// Non-replication ledger:
/// - Robin RT rule table (paper 3.3.3, predefined operator-hierarchy rules):
///   only uniform-link S-chains are constructed; anything else returns nil
///   and the caller falls back to masking search.
/// - Robin exception handling (paper 3.4.3, Result-block composition):
///   not replicated; same nil-plus-fallback.
/// - keep0fix/keep1fix (fixed-others shielding): othersFixed is RECORDED on
///   every witness but never required.
/// - MUMCUT fault-specific obligations, BDD/SAT generation baselines:
///   not implemented; the PairSearch hook is their future entry point.
struct ConditionVector: Hashable, Sendable, CustomStringConvertible, CustomTestStringConvertible {
    let values: [Bool]

    init(_ values: [Bool]) {
        self.values = values
    }

    subscript(index: Int) -> Bool {
        values[index]
    }

    var count: Int { values.count }

    func toggled(at index: Int) -> ConditionVector {
        var copy = values
        copy[index].toggle()
        return ConditionVector(copy)
    }

    func with(_ index: Int, _ value: Bool) -> ConditionVector {
        var copy = values
        copy[index] = value
        return ConditionVector(copy)
    }

    var description: String {
        values.map { $0 ? "T" : "F" }.joined()
    }

    var testDescription: String { description }
}

struct IndependencePair: Sendable, CustomStringConvertible, CustomTestStringConvertible {
    let conditionIndex: Int
    let first: ConditionVector
    let second: ConditionVector

    var description: String {
        "c\(conditionIndex): \(first) vs \(second)"
    }

    var testDescription: String { description }
}

struct ShieldingWitness: Sendable, CustomStringConvertible, CustomTestStringConvertible {
    let conditionIndex: Int
    let first: ConditionVector
    let second: ConditionVector
    let heldOutcome: Bool
    let othersFixed: Bool

    var description: String {
        "c\(conditionIndex) holds \(heldOutcome) (othersFixed=\(othersFixed)): \(first) vs \(second)"
    }

    var testDescription: String { description }
}

struct GenerationReport: Sendable, CustomStringConvertible, CustomTestStringConvertible {
    let conditionCount: Int
    let vectorCount: Int
    let uniqueCauseMinimum: Int
    let maskingMinimum: Int

    init(conditionCount n: Int, vectorCount: Int) {
        self.conditionCount = n
        self.vectorCount = vectorCount
        self.uniqueCauseMinimum = n + 1
        self.maskingMinimum = Int((2.0 * Double(n).squareRoot()).rounded(.up))
    }

    var meetsUniqueCauseMinimum: Bool { vectorCount <= uniqueCauseMinimum }
    var meetsMaskingMinimum: Bool { vectorCount <= 2 * conditionCount }

    var description: String {
        "n=\(conditionCount) vectors=\(vectorCount) (UC-min=\(uniqueCauseMinimum) mask-min=\(maskingMinimum))"
    }

    var testDescription: String { description }
}

func isUniqueCausePair(
    _ evaluate: (ConditionVector) -> Bool,
    _ pair: IndependencePair
) -> Bool {
    let a = pair.first
    let b = pair.second
    guard a.count == b.count, pair.conditionIndex < a.count else { return false }
    guard a[pair.conditionIndex] != b[pair.conditionIndex] else { return false }
    for j in 0..<a.count where j != pair.conditionIndex {
        guard a[j] == b[j] else { return false }
    }
    return evaluate(a) != evaluate(b)
}

indirect enum BoolExpr: Sendable {
    case condition(Int, negated: Bool = false)
    case and([BoolExpr])
    case or([BoolExpr])

    func operands() -> Set<Int> {
        switch self {
        case .condition(let i, _): return [i]
        case .and(let xs), .or(let xs): return xs.reduce(into: Set()) { $0.formUnion($1.operands()) }
        }
    }

    var conditionCount: Int { operands().count }

    var isSBE: Bool {
        var seen = Set<Int>()
        var ok = true
        func walk(_ e: BoolExpr) {
            switch e {
            case .condition(let i, _):
                if !seen.insert(i).inserted { ok = false }
            case .and(let xs), .or(let xs): xs.forEach(walk)
            }
        }
        walk(self)
        return ok
    }

    func normalized() -> BoolExpr {
        switch self {
        case .condition: return self
        case .and(let xs):
            let flat = xs.flatMap { (x: BoolExpr) -> [BoolExpr] in
                if case .and(let ys) = x.normalized() { return ys } else { return [x.normalized()] }
            }
            return .and(flat.sorted { $0.operands().count > $1.operands().count })
        case .or(let xs):
            let flat = xs.flatMap { (x: BoolExpr) -> [BoolExpr] in
                if case .or(let ys) = x.normalized() { return ys } else { return [x.normalized()] }
            }
            return .or(flat.sorted { $0.operands().count > $1.operands().count })
        }
    }

    func evaluate(_ vector: ConditionVector) -> Bool {
        switch self {
        case .condition(let i, let negated):
            return vector[i] != negated
        case .and(let xs): return xs.allSatisfy { $0.evaluate(vector) }
        case .or(let xs): return xs.contains { $0.evaluate(vector) }
        }
    }
}

enum RobinBlock: Sendable {
    case b(opIsAnd: Bool, first: Int, second: Int)
    case s(Int)
}

enum RobinConstruction {
    static func basePatterns(opIsAnd: Bool) -> [[Bool]] {
        opIsAnd ? [[true, true], [true, false], [false, true]] : [[false, false], [false, true], [true, false]]
    }

    static func decompose(_ expr: BoolExpr) -> (blocks: [RobinBlock], ops: [Bool])? {
        let norm = expr.normalized()
        guard norm.isSBE else { return nil }
        switch norm {
        case .condition(let i, _):
            return ([.s(i)], [])
        case .and(let xs), .or(let xs):
            var blocks: [RobinBlock] = []
            for x in xs {
                switch x {
                case .condition(let i, _):
                    blocks.append(.s(i))
                case .and(let ys) where ys.count == 2:
                    guard case .condition(let a, _) = ys[0], case .condition(let b, _) = ys[1] else {
                        return nil
                    }
                    blocks.append(.b(opIsAnd: true, first: a, second: b))
                case .or(let ys) where ys.count == 2:
                    guard case .condition(let a, _) = ys[0], case .condition(let b, _) = ys[1] else {
                        return nil
                    }
                    blocks.append(.b(opIsAnd: false, first: a, second: b))
                default:
                    return nil
                }
            }
            let topIsAnd: Bool
            if case .and = norm { topIsAnd = true } else { topIsAnd = false }
            return (blocks, Array(repeating: topIsAnd, count: max(0, blocks.count - 1)))
        }
    }

    static func compose(
        blocks: [RobinBlock],
        ops: [Bool],
        order: [Int]
    ) -> [[Bool]]? {
        guard blocks.count == ops.count + 1, !blocks.isEmpty else { return nil }

        func evalBlock(_ block: RobinBlock, _ row: [Bool], _ colOf: [Int: Int]) -> Bool {
            switch block {
            case .s(let o): return row[colOf[o]!]
            case .b(let opIsAnd, let a, let b):
                return opIsAnd
                    ? (row[colOf[a]!] && row[colOf[b]!])
                    : (row[colOf[a]!] || row[colOf[b]!])
            }
        }

        var colOf: [Int: Int] = [:]
        for (c, o) in order.enumerated() { colOf[o] = c }
        let width = order.count
        func blank() -> [Bool] { Array(repeating: false, count: width) }

        if blocks.allSatisfy({ if case .s = $0 { true } else { false } }) {
            guard let top = ops.first, ops.allSatisfy({ $0 == top }) else { return nil }
            var table: [[Bool]] = []
            var holdRow = blank()
            for c in 0..<width { holdRow[c] = top }
            table.append(holdRow)
            for c in 0..<width {
                var row = holdRow
                row[c] = !top
                table.append(row)
            }
            return table
        }

        guard case .b(let bOp, let ba, let bb) = blocks[0] else { return nil }
        let links = Array(ops)
        guard links.allSatisfy({ $0 == links[0] }) else { return nil }
        let linkIsAnd = links[0]
        let hold = linkIsAnd

        var table = basePatterns(opIsAnd: bOp).map { pair -> [Bool] in
            var row = blank()
            row[colOf[ba]!] = pair[0]
            row[colOf[bb]!] = pair[1]
            return row
        }
        guard let sensRow = table.first(where: { evalBlock(blocks[0], $0, colOf) == linkIsAnd }) else {
            return nil
        }
        for bi in 1..<blocks.count {
            guard case .s(let o) = blocks[bi] else { return nil }
            for r in table.indices { table[r][colOf[o]!] = hold }
            var extra = sensRow
            for prev in 1..<bi {
                guard case .s(let po) = blocks[prev] else { return nil }
                extra[colOf[po]!] = hold
            }
            extra[colOf[o]!] = !hold
            guard !table.contains(extra) else { return nil }
            table.append(extra)
        }
        guard table.count == width + 1 else { return nil }
        return table
    }

    static func generate(_ expr: BoolExpr) -> (rows: [[Bool]], order: [Int])? {
        guard let (blocks, ops) = decompose(expr) else { return nil }
        var order: [Int] = []
        for b in blocks {
            switch b {
            case .b(_, let a, let c):
                if !order.contains(a) { order.append(a) }
                if !order.contains(c) { order.append(c) }
            case .s(let o):
                if !order.contains(o) { order.append(o) }
            }
        }
        guard let rows = compose(blocks: blocks, ops: ops, order: order) else { return nil }
        return (rows, order)
    }
}

struct VerifiedPair: Sendable, CustomTestStringConvertible {
    let pair: IndependencePair

    var testDescription: String { "verified \(pair)" }
}

enum MCDCAudit {
    static func verify(
        _ pair: IndependencePair,
        against evaluate: (ConditionVector) -> Bool
    ) -> VerifiedPair? {
        guard isUniqueCausePair(evaluate, pair) else { return nil }
        return VerifiedPair(pair: pair)
    }

    static func verifyAll(
        _ pairs: [IndependencePair],
        against evaluate: (ConditionVector) -> Bool
    ) -> (verified: [VerifiedPair], rejected: [IndependencePair]) {
        var verified: [VerifiedPair] = []
        var rejected: [IndependencePair] = []
        for pair in pairs {
            if let v = verify(pair, against: evaluate) {
                verified.append(v)
            } else {
                rejected.append(pair)
            }
        }
        return (verified, rejected)
    }
}

enum PairSearch<State: Sendable>: Sendable {
    case groupRule
    case custom(@Sendable ([(state: State, vector: ConditionVector)], [[Int]]) -> [IndependencePair])

    static func defaultStrategy() -> PairSearch<State> {
        .groupRule
    }
}

struct PredicateDecision<State: Sendable>: Sendable {
    let conditionNames: [String]
    let groups: [[Int]]
    let project: @Sendable (State) -> [Bool]
    let decide: @Sendable (State) -> Bool
    let feasibleStates: [State]

    init(
        conditionNames: [String],
        groups: [[Int]]? = nil,
        project: @escaping @Sendable (State) -> [Bool],
        decide: @escaping @Sendable (State) -> Bool,
        feasibleStates: [State]
    ) {
        let resolved = groups ?? conditionNames.indices.map { [$0] }
        precondition(
            resolved.flatMap { $0 }.sorted() == Array(conditionNames.indices),
            "MCDC groups must partition every condition index exactly once")
        self.conditionNames = conditionNames
        self.groups = resolved
        self.project = project
        self.decide = decide
        self.feasibleStates = feasibleStates
    }

    var conditionCount: Int { conditionNames.count }

    func vectors() -> [(state: State, vector: ConditionVector)] {
        feasibleStates.map { ($0, ConditionVector(project($0))) }
    }

    func groupOf(_ condition: Int) -> [Int] {
        groups.first(where: { $0.contains(condition) }) ?? [condition]
    }

    func audit(_ pair: IndependencePair) -> Bool {
        guard pair.conditionIndex < conditionCount else { return false }
        let own = groupOf(pair.conditionIndex)
        for j in 0..<conditionCount where !own.contains(j) {
            guard pair.first[j] == pair.second[j] else { return false }
        }
        return pair.first[pair.conditionIndex] != pair.second[pair.conditionIndex]
    }

    func maskingPairs(strategy: PairSearch<State> = .defaultStrategy()) -> [IndependencePair] {
        let vecs = vectors()
        let candidates: [IndependencePair]
        switch strategy {
        case .groupRule:
            var out: [IndependencePair] = []
            for i in 0..<conditionCount {
                let own = groupOf(i)
                for a in vecs {
                    var matched = false
                    for b in vecs {
                        guard a.vector[i] != b.vector[i] else { continue }
                        guard decide(a.state) != decide(b.state) else { continue }
                        var fixed = true
                        for j in 0..<conditionCount where !own.contains(j) {
                            if a.vector[j] != b.vector[j] { fixed = false }
                        }
                        guard fixed else { continue }
                        out.append(IndependencePair(conditionIndex: i, first: a.vector, second: b.vector))
                        matched = true
                        break
                    }
                    if matched { break }
                }
            }
            candidates = out
        case .custom(let finder):
            candidates = finder(vecs, groups)
        }
        return candidates.filter { audit($0) }
    }

    func uncoveredConditions() -> [Int] {
        let covered = Set(maskingPairs().map { $0.conditionIndex })
        return conditionNames.indices.filter { !covered.contains($0) }
    }

    func shieldingWitnesses() -> (keepFalse: [ShieldingWitness], keepTrue: [ShieldingWitness]) {
        let vecs = vectors()
        var keepFalse: [ShieldingWitness] = []
        var keepTrue: [ShieldingWitness] = []
        for i in 0..<conditionCount {
            for a in vecs {
                guard
                    let bb = vecs.first(where: { $0.vector == a.vector.toggled(at: i) }),
                    decide(a.state) == decide(bb.state)
                else { continue }
                var fixed = true
                for j in 0..<conditionCount where j != i {
                    if a.vector[j] != bb.vector[j] { fixed = false }
                }
                let witness = ShieldingWitness(
                    conditionIndex: i, first: a.vector, second: bb.vector,
                    heldOutcome: decide(a.state), othersFixed: fixed)
                if decide(a.state) { keepTrue.append(witness) } else { keepFalse.append(witness) }
                break
            }
        }
        return (keepFalse, keepTrue)
    }

    func verifyPairs(
        _ pairs: [IndependencePair],
        states: [ConditionVector: State],
        sourceLocation: SourceLocation = #_sourceLocation
    ) {
        var unpropagated: [UnpropagatedPair] = []
        for pair in pairs {
            guard let sa = states[pair.first], let sb = states[pair.second] else {
                unpropagated.append(
                    UnpropagatedPair(pair: pair, firstDetail: "unmappable", secondDetail: "unmappable"))
                continue
            }
            if decide(sa) == decide(sb) {
                unpropagated.append(
                    UnpropagatedPair(
                        pair: pair, firstDetail: "\(decide(sa))", secondDetail: "\(decide(sb))"))
            }
        }
        MCDCVerify.coverage(
            CoverageVerdict(uncovered: [], unpropagated: unpropagated), sourceLocation: sourceLocation)
    }

    func verifyNoUncovered(sourceLocation: SourceLocation = #_sourceLocation) {
        let items = uncoveredConditions().map { i in
            UncoveredCondition(
                index: i, name: conditionNames[i],
                reason: "no feasible pair varies c\(i) with outcome flip (others fixed)")
        }
        MCDCVerify.coverage(
            CoverageVerdict(uncovered: items, unpropagated: []), sourceLocation: sourceLocation)
    }
}

struct ObservableDecision<State: Sendable, Output: Equatable & Sendable>: Sendable {
    let decide: @Sendable (State) -> Bool
    let observe: @Sendable (State) -> Output

    init(
        decide: @escaping @Sendable (State) -> Bool,
        observe: @escaping @Sendable (State) -> Output
    ) {
        self.decide = decide
        self.observe = observe
    }

    func swallowedPairs(_ pairs: [IndependencePair], states: [ConditionVector: State]) -> [IndependencePair] {
        pairs.filter { pair in
            guard let sa = states[pair.first], let sb = states[pair.second] else { return false }
            return decide(sa) != decide(sb) && observe(sa) == observe(sb)
        }
    }

    func verifyPropagation(
        _ pairs: [IndependencePair],
        states: [ConditionVector: State],
        sourceLocation: SourceLocation = #_sourceLocation
    ) {
        var unpropagated: [UnpropagatedPair] = []
        for pair in pairs {
            guard let sa = states[pair.first], let sb = states[pair.second] else {
                unpropagated.append(
                    UnpropagatedPair(pair: pair, firstDetail: "unmappable", secondDetail: "unmappable"))
                continue
            }
            let oa = observe(sa)
            let ob = observe(sb)
            if decide(sa) != decide(sb), oa == ob {
                unpropagated.append(
                    UnpropagatedPair(
                        pair: pair, firstDetail: String(describing: oa), secondDetail: String(describing: ob)))
            }
        }
        MCDCVerify.coverage(
            CoverageVerdict(uncovered: [], unpropagated: unpropagated), sourceLocation: sourceLocation)
    }
}

struct UncoveredCondition: Sendable, CustomTestStringConvertible {
    let index: Int
    let name: String
    let reason: String

    var testDescription: String {
        "c\(index) (\(name)): \(reason)"
    }
}

struct UnpropagatedPair: Sendable, CustomTestStringConvertible {
    let pair: IndependencePair
    let firstDetail: String
    let secondDetail: String

    var testDescription: String {
        "\(pair) first=[\(firstDetail)] second=[\(secondDetail)]"
    }
}

struct CoverageVerdict: Sendable, CustomTestStringConvertible {
    var uncovered: [UncoveredCondition]
    var unpropagated: [UnpropagatedPair]

    var isClean: Bool { uncovered.isEmpty && unpropagated.isEmpty }

    var testDescription: String {
        if isClean { return "MCDC clean" }
        var lines = ["MCDC failures:"]
        for u in uncovered { lines.append("  uncovered \(u.testDescription)") }
        for p in unpropagated { lines.append("  unpropagated \(p.testDescription)") }
        return lines.joined(separator: "\n")
    }
}

enum MCDCVerify {
    static func coverage(
        _ verdict: CoverageVerdict,
        sourceLocation: SourceLocation = #_sourceLocation
    ) {
        if !verdict.isClean {
            Issue.record(Comment(rawValue: verdict.testDescription), sourceLocation: sourceLocation)
        }
    }
}
