/// V1 MC/DC decision-coverage harness.
///
/// Formulation (probe-validated): decisions are predicates over shared domain
/// state; conditions sharing one domain variable form a group. This is
/// Unique-Cause+Masking MCDC (Chilenski/FAA: masking allowed only within
/// coupled sets, unique cause everywhere else): a pair varies its condition,
/// flips the outcome, and fixes all other groups, with free movement inside
/// its own group. Singleton groups recover classical unique-cause exactly.
/// Within-group moves pass an attribution gate: no feasible proper-subset
/// move may explain the flip without the condition. That gate is the
/// FAA graph-coloring influence-set test (single condition with an
/// all-true path to the root) computed over feasible domain moves instead
/// of expression-tree edges, which is also why single-toggle Boolean
/// derivatives are not used here: where one variable projects several bits,
/// no single-bit toggle is feasible, so the derivative is uncomputable and
/// the subset formulation is the correct generalization.
/// Feasibility is membership in the caller-supplied lanes: infeasible
/// combinations are unrepresentable, never enumerated.
/// Pair selection prefers fewest total moving bits (BDD shortest-path
/// analog: less to worry about per pair).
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
/// - Whalen et al. 2013 (Observable MC/DC, ICSE): structural obligations
///   additionally require a non-masking path from the decision to a
///   monitored variable (up to 88% more faults found; robust to
///   restructuring). Formally observability is mutation-style (force the
///   expression to v, watch the output); V1 implements the output-correlation
///   form (the decision's real flip must flip the monitored output), which
///   cannot be gamed without changing code. True injection-style
///   observability needs instrumentation seams and is follow-up work.
///   Companion result (Rajan et al. 2008/2014, Gay et al.): MC/DC measured
///   over simplified (non-inlined) implementations transfers poorly to the
///   real code (13-68% coverage) and misses up to 98% of faults, while
///   measuring over the complex implementation transfers fully. V1 therefore
///   always generates AND executes over production code; tree mirrors are
///   generation hints only, and every generated row is re-executed against
///   the real decision (correspondence assertions).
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
import Core
import Testing

/// How to use this harness (read this first):
/// 1. Model the decision inputs as a Sendable value type (one value per lane).
/// 2. Declare one MCDCCondition per atomic predicate with its domain-variable
///    group; conditions sharing a variable share a group label.
/// 3. Build a PredicateDecision over explicitly enumerated feasible lanes and
///    a decide closure that calls production code (never a reimplementation).
/// 4. Generate with maskingPairs (group rule by default, .custom for your own
///    algorithm — output is always re-audited), execute through real code,
///    and verify with verifyCoverage plus an ObservableDecision.
/// 5. Record shielding with shieldingWitnesses; unkeepable sides are data.
/// 6. Seed operator mutants and assert killScore == 1.0 (flip-sensitivity;
///    polarity needs absolute anchors — see verifyNonVacuous).
/// 7. Register behavior contracts as MCDCRequirement entries; the
///    traceability test checks both directions.
/// A truth assignment over n ordered conditions, printed compactly ("TFT").
/// Vectors are total: every position holds a value. Partial assignments
/// ("don't care" lanes) are out of scope — enumerate them instead.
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

/// Two feasible vectors witnessing one condition's independence: the outcome
/// differs between them. Whether the pair is *valid* is decided by audit(),
/// never by construction — construct freely, verify always.
struct IndependencePair: Sendable, CustomStringConvertible, CustomTestStringConvertible {
    let conditionIndex: Int
    let first: ConditionVector
    let second: ConditionVector

    var description: String {
        "c\(conditionIndex): \(first) vs \(second)"
    }

    var testDescription: String { description }
}

/// A keep-side witness (Vilkomir & Bowen keep0/keep1): the condition varies
/// while the decision holds `heldOutcome`. `othersFixed` records whether the
/// toggle was clean; witnesses are collected, never asserted into existence.
/// Absent sides are normal (Lemma 3) — record, don't assert.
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

/// Minimality accounting (Kvalsvik/GCC-14: unique-cause needs n+1 vectors,
/// masking needs ceil(2*sqrt(n))). Compare against actual vector counts;
/// group-level sharing may legitimately beat n+1 — that means the criterion
/// is weaker than classical unique-cause, so say so when it happens.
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

/// Classical unique-cause check used to audit generated rows (Robin output).
/// Not used for coupled decisions — single-toggle neighbors are infeasible
/// there by construction, so this predicate would reject valid pairs. The
/// group-aware audit() is the check for those.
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

/// A boolean expression over indexed conditions: declaration syntax for
/// generation hints (SBE gate, Robin construction). Never an oracle — the
/// tree mirrors source logic for GENERATION only; every generated row is
/// re-executed against production code (correspondence assertions).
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

    /// SBE gate (Chilenski & Miller: 99.7% of avionics decisions): each variable
    /// appears exactly once. Robin's Rule applies ONLY below this gate;
    /// coupled (non-SBE) expressions take the masking-search path. A syntactic
    /// pass is necessary but not sufficient — semantically coupled predicates
    /// (one variable, several bits) pass isSBE and still need groups.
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

/// Partial Robin's Rule construction (Lee & Nam 2025/26): base patterns plus
/// B-form-plus-uniform-S-chain composition, O(n^2), no truth tables.
/// Returns nil outside the replicated shapes (B○B, exceptions, mixed links)
/// so callers fall back to masking search. Rows come back in CONDITION-INDEX
/// order — never assume construction order; map row[i] to condition i.
/// Every emitted row still requires audit + re-execution; construction is a
/// hint, not a proof.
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

    /// Rows come back in CONDITION-INDEX order (column i == condition i):
    /// construction order is unpermuted here so callers never reconstruct
    /// column maps. Returns nil outside the replicated shapes.
    static func generate(_ expr: BoolExpr) -> [[Bool]]? {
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
        let operandCount = order.count
        var colOf: [Int: Int] = [:]
        for (c, o) in order.enumerated() { colOf[o] = c }
        return rows.map { row in
            (0..<operandCount).map { row[colOf[$0]!] }
        }
    }
}

/// A pair that passed audit: constructible only through MCDCAudit (same
/// file), so generation output cannot reach execution unaudited. Tests
/// execute verified.pair through production code for the correspondence
/// check that keeps mirrors honest.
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

/// Exit path for custom generation algorithms (BDD, SAT/SMT, hand-rolled):
/// propose any pairs; the harness re-audits every one before use, so custom
/// finders get freedom with guardrails. The finder receives feasible lanes
/// and group structure and returns candidate pairs.
enum PairSearch<State: Sendable>: Sendable {
    case groupRule
    case custom(@Sendable ([(state: State, vector: ConditionVector)], [[Int]]) -> [IndependencePair])

    static func defaultStrategy() -> PairSearch<State> {
        .groupRule
    }
}

/// One atomic predicate over shared domain state: the single declaration
/// point for name, coupling group, and projection. Omit `group` for an
/// independent condition (defaults to its own name = singleton group).
/// Group by independently-settable DOMAIN VARIABLES, not by role: predicates
/// over jointly-set values (one hook call, one platform enum, one flags
/// word) share one label even when they test different aspects.
/// Co-declare conditions that read the same variable under one label;
/// forgetting to group coupled predicates silently weakens coverage to
/// per-bit obligations, which uncoveredConditions() will then report.
struct MCDCCondition<State: Sendable>: Sendable {
    let name: String
    let group: String
    let evaluate: @Sendable (State) -> Bool

    init(_ name: String, group: String? = nil, evaluate: @escaping @Sendable (State) -> Bool) {
        runtimePrecondition(!name.isEmpty, "MCDC conditions must be named")
        self.name = name
        self.group = group ?? name
        self.evaluate = evaluate
    }
}

/// A testable decision: conditions + production-code oracle + feasible lanes.
/// Typical test flow: maskingPairs (or coverage()) → execute through real
/// code → verifyCoverage → verifyShielding. `decide` must call production
/// code; `feasibleStates` must be exactly the reachable lanes (infeasible
/// combos are unrepresentable here, which is the whole soundness story).
struct PredicateDecision<State: Sendable>: Sendable {
    let conditions: [MCDCCondition<State>]
    let decide: @Sendable (State) -> Bool
    let feasibleStates: [State]

    init(
        conditions: [MCDCCondition<State>],
        decide: @escaping @Sendable (State) -> Bool,
        feasibleStates: [State]
    ) {
        runtimePrecondition(!conditions.isEmpty, "MCDC decisions need at least one condition")
        runtimePrecondition(
            Set(conditions.map { $0.name }).count == conditions.count,
            "MCDC condition names must be unique")
        self.conditions = conditions
        self.decide = decide
        self.feasibleStates = feasibleStates
    }

    var conditionNames: [String] { conditions.map { $0.name } }

    var groups: [[Int]] {
        var seen: [String] = []
        for condition in conditions where !seen.contains(condition.group) {
            seen.append(condition.group)
        }
        return seen.map { label in
            conditions.indices.filter { conditions[$0].group == label }
        }
    }

    func project(_ state: State) -> [Bool] {
        conditions.map { $0.evaluate(state) }
    }

    func statePairs() -> [(ConditionVector, State)] {
        feasibleStates.map { (ConditionVector(project($0)), $0) }
    }

    var conditionCount: Int { conditions.count }

    func vectors() -> [(state: State, vector: ConditionVector)] {
        feasibleStates.map { ($0, ConditionVector(project($0))) }
    }

    func groupOf(_ condition: Int) -> [Int] {
        groups.first(where: { $0.contains(condition) }) ?? [condition]
    }

    func outcome(of vector: ConditionVector, in vecs: [(state: State, vector: ConditionVector)]) -> Bool? {
        vecs.first(where: { $0.vector == vector }).map { decide($0.state) }
    }

    func explainsFlip(
        base: ConditionVector,
        target: ConditionVector,
        moving: [Int],
        outcomeOf: (ConditionVector) -> Bool?
    ) -> Bool {
        guard let baseOut = outcomeOf(base), !moving.isEmpty else { return false }
        runtimePrecondition(moving.count < 20, "MCDC attribution is bounded to small coupled groups")
        var mask = 1
        while mask < (1 << moving.count) {
            var trial = base
            for (t, j) in moving.enumerated() where (mask >> t) & 1 == 1 {
                trial = trial.with(j, target[j])
            }
            if let out = outcomeOf(trial), out != baseOut { return true }
            mask += 1
        }
        return false
    }

    /// Full audit for one pair: mappable, flipping, varying, other groups
    /// fixed, and no feasible proper-subset move explains the flip without
    /// the condition (influence-set test). Used on every emitted pair
    /// including custom-strategy output.
    func audit(_ pair: IndependencePair, vecs: [(state: State, vector: ConditionVector)]) -> Bool {
        guard pair.conditionIndex < conditionCount else { return false }
        func outcomeOf(_ vector: ConditionVector) -> Bool? {
            outcome(of: vector, in: vecs)
        }
        guard let firstOut = outcomeOf(pair.first), let secondOut = outcomeOf(pair.second) else {
            return false
        }
        guard firstOut != secondOut else { return false }
        guard pair.first[pair.conditionIndex] != pair.second[pair.conditionIndex] else { return false }
        let own = groupOf(pair.conditionIndex)
        for j in 0..<conditionCount where !own.contains(j) {
            guard pair.first[j] == pair.second[j] else { return false }
        }
        var moving: [Int] = []
        for j in own where j != pair.conditionIndex && pair.first[j] != pair.second[j] {
            moving.append(j)
        }
        return !explainsFlip(base: pair.first, target: pair.second, moving: moving, outcomeOf: outcomeOf)
    }

    /// Group-rule search with fewest-moves ranking (BDD shortest-path
    /// analog): every condition gets its simplest explaining pair. Custom
    /// strategies bypass ranking but never the audit below.
    func maskingPairs(strategy: PairSearch<State> = .defaultStrategy()) -> [IndependencePair] {
        let evaluated = vectors().map { (state: $0.state, vector: $0.vector, outcome: decide($0.state)) }
        func outcomeOf(_ vector: ConditionVector) -> Bool? {
            evaluated.first(where: { $0.vector == vector }).map { $0.outcome }
        }
        let candidates: [IndependencePair]
        switch strategy {
        case .groupRule:
            var out: [IndependencePair] = []
            for i in 0..<conditionCount {
                let own = groupOf(i)
                var best: (pair: IndependencePair, moves: Int)? = nil
                for a in evaluated {
                    for b in evaluated {
                        guard a.vector[i] != b.vector[i] else { continue }
                        guard a.outcome != b.outcome else { continue }
                        var fixed = true
                        var moves = 0
                        for j in 0..<conditionCount where a.vector[j] != b.vector[j] {
                            moves += 1
                            if !own.contains(j) { fixed = false }
                        }
                        guard fixed else { continue }
                        var moving: [Int] = []
                        for j in own where j != i && a.vector[j] != b.vector[j] {
                            moving.append(j)
                        }
                        if explainsFlip(base: a.vector, target: b.vector, moving: moving, outcomeOf: outcomeOf) {
                            continue
                        }
                        let candidate = IndependencePair(conditionIndex: i, first: a.vector, second: b.vector)
                        if best == nil || moves < best!.moves {
                            best = (candidate, moves)
                        }
                    }
                }
                if let found = best {
                    out.append(found.pair)
                }
            }
            candidates = out
        case .custom(let finder):
            candidates = finder(evaluated.map { (state: $0.state, vector: $0.vector) }, groups)
        }
        return candidates.filter { audit($0, vecs: evaluated.map { (state: $0.state, vector: $0.vector) }) }
    }

    /// One search pass yielding pairs, uncovered indices, and the minimality
    /// report together — prefer this over maskingPairs + uncoveredConditions
    /// separately to avoid running generation twice.
    struct Coverage: Sendable {
        let pairs: [IndependencePair]
        let uncovered: [Int]
        let report: GenerationReport
    }

    func coverage(strategy: PairSearch<State> = .defaultStrategy()) -> Coverage {
        let pairs = maskingPairs(strategy: strategy)
        let covered = Set(pairs.map { $0.conditionIndex })
        let uncovered = conditionNames.indices.filter { !covered.contains($0) }
        let vectors = Set(pairs.flatMap { [$0.first, $0.second] })
        return Coverage(
            pairs: pairs, uncovered: uncovered,
            report: GenerationReport(conditionCount: conditionCount, vectorCount: vectors.count))
    }

    func uncoveredConditions() -> [Int] {
        coverage().uncovered
    }

    func killScore(
        mutants: [MCDCMutant<State>],
        pairs: [IndependencePair],
        states: [(ConditionVector, State)]
    ) -> MutationScore {
        var byVector: [ConditionVector: State] = [:]
        for (vector, state) in states {
            if byVector[vector] == nil {
                byVector[vector] = state
            }
        }
        var kills: [MutantKill] = []
        var equivalent: [(name: String, reason: String)] = []
        for mutant in mutants {
            if let reason = mutant.equivalent {
                equivalent.append((mutant.name, reason))
                continue
            }
            var killing: IndependencePair? = nil
            for pair in pairs {
                guard
                    let sa = byVector[pair.first],
                    let sb = byVector[pair.second],
                    decide(sa) != decide(sb),
                    mutant.decide(sa) == mutant.decide(sb)
                else { continue }
                killing = pair
                break
            }
            kills.append(MutantKill(name: mutant.name, killed: killing != nil, by: killing))
        }
        return MutationScore(kills: kills, equivalent: equivalent)
    }

    func verifyNonVacuous(sourceLocation: SourceLocation = #_sourceLocation) {
        let outcomes = Set(feasibleStates.map(decide))
        if outcomes.count < 2 {
            MCDCVerify.coverage(
                CoverageVerdict(notes: ["decision never varies over lanes; all coverage vacuous"]),
                sourceLocation: sourceLocation)
            return
        }
        if maskingPairs().isEmpty {
            MCDCVerify.coverage(
                CoverageVerdict(notes: ["decision produces zero masking pairs; all conditions uncoupled/vacuous"]),
                sourceLocation: sourceLocation)
        }
    }

    func shieldingWitnesses() -> (keepFalse: [ShieldingWitness], keepTrue: [ShieldingWitness]) {
        let evaluated = vectors().map { (state: $0.state, vector: $0.vector, outcome: decide($0.state)) }
        var keepFalse: [ShieldingWitness] = []
        var keepTrue: [ShieldingWitness] = []
        var seen = Set<String>()
        for i in 0..<conditionCount {
            for a in evaluated {
                guard
                    let bb = evaluated.first(where: { $0.vector == a.vector.toggled(at: i) }),
                    a.outcome == bb.outcome
                else { continue }
                let key = "\(i):\([a.vector.description, bb.vector.description].sorted())"
                guard seen.insert(key).inserted else { continue }
                var fixed = true
                for j in 0..<conditionCount where j != i {
                    if a.vector[j] != bb.vector[j] { fixed = false }
                }
                let witness = ShieldingWitness(
                    conditionIndex: i, first: a.vector, second: bb.vector,
                    heldOutcome: a.outcome, othersFixed: fixed)
                if a.outcome { keepTrue.append(witness) } else { keepFalse.append(witness) }
            }
        }
        return (keepFalse, keepTrue)
    }

    /// Declarative shielding verdict: state which hold-sides you expect and
    /// get one compact failure otherwise. Prefer over manual keepFalse /
    /// keepTrue inspection unless you assert per-witness content.
    func verifyShielding(
        expectHoldingFalse: Bool,
        expectHoldingTrue: Bool,
        sourceLocation: SourceLocation = #_sourceLocation
    ) {
        let (keepFalse, keepTrue) = shieldingWitnesses()
        var lines: [String] = []
        if expectHoldingFalse, keepFalse.isEmpty {
            lines.append("expected a false-holding witness, none feasible")
        }
        if !expectHoldingFalse, !keepFalse.isEmpty {
            lines.append("unexpected false-holding witnesses: \(keepFalse.map { $0.testDescription })")
        }
        if expectHoldingTrue, keepTrue.isEmpty {
            lines.append("expected a true-holding witness, none feasible")
        }
        if !expectHoldingTrue, !keepTrue.isEmpty {
            lines.append("unexpected true-holding witnesses: \(keepTrue.map { $0.testDescription })")
        }
        if !lines.isEmpty {
            MCDCVerify.coverage(CoverageVerdict(notes: lines), sourceLocation: sourceLocation)
        }
    }

    /// Single-record coverage check: flips, propagation (when observed),
    /// ambiguity, and expected-vs-actual uncovered in one verdict. Prefer
    /// over verifyPairs + uncovered asserts separately.
    func verifyCoverage(
        pairs: [IndependencePair],
        states: [(ConditionVector, State)],
        expectUncovered: [Int] = [],
        sourceLocation: SourceLocation = #_sourceLocation
    ) {
        verifyCoverageImpl(
            pairs: pairs, states: states, observe: nil,
            expectUncovered: expectUncovered, sourceLocation: sourceLocation)
    }

    func verifyCoverage<Output: Equatable & Sendable>(
        pairs: [IndependencePair],
        states: [(ConditionVector, State)],
        observable: ObservableDecision<State, Output>,
        expectUncovered: [Int] = [],
        sourceLocation: SourceLocation = #_sourceLocation
    ) {
        verifyCoverageImpl(
            pairs: pairs, states: states,
            observe: { String(describing: observable.observe($0)) },
            expectUncovered: expectUncovered, sourceLocation: sourceLocation)
    }

    private func verifyCoverageImpl(
        pairs: [IndependencePair],
        states: [(ConditionVector, State)],
        observe: ((State) -> String)?,
        expectUncovered: [Int],
        sourceLocation: SourceLocation
    ) {
        var outcomes: [ConditionVector: Bool] = [:]
        var statesByVector: [ConditionVector: State] = [:]
        var ambiguous: [ConditionVector] = []
        for (vector, state) in states {
            let out = decide(state)
            if let previous = outcomes[vector] {
                if previous != out && !ambiguous.contains(vector) {
                    ambiguous.append(vector)
                }
            } else {
                outcomes[vector] = out
                statesByVector[vector] = state
            }
        }
        var unpropagated: [UnpropagatedPair] = []
        for pair in pairs {
            guard
                let firstOut = outcomes[pair.first],
                let secondOut = outcomes[pair.second]
            else {
                unpropagated.append(
                    UnpropagatedPair(pair: pair, firstDetail: "unmappable", secondDetail: "unmappable"))
                continue
            }
            if firstOut == secondOut {
                unpropagated.append(
                    UnpropagatedPair(
                        pair: pair, firstDetail: "\(firstOut)", secondDetail: "\(secondOut)"))
                continue
            }
            if let observe,
                let sa = statesByVector[pair.first],
                let sb = statesByVector[pair.second]
            {
                let oa = observe(sa)
                let ob = observe(sb)
                if oa == ob {
                    unpropagated.append(
                        UnpropagatedPair(pair: pair, firstDetail: oa, secondDetail: ob))
                }
            }
        }
        let actualUncovered = uncoveredConditions()
        var uncovered: [UncoveredCondition] = []
        for i in actualUncovered where !expectUncovered.contains(i) {
            uncovered.append(
                UncoveredCondition(
                    index: i, name: conditionNames[i],
                    reason: "no feasible pair varies c\(i) with outcome flip (others fixed)"))
        }
        for i in expectUncovered where !actualUncovered.contains(i) {
            uncovered.append(
                UncoveredCondition(
                    index: i, name: conditionNames[i],
                    reason: "expected uncovered but a feasible pair exists"))
        }
        MCDCVerify.coverage(
            CoverageVerdict(uncovered: uncovered, unpropagated: unpropagated, ambiguous: ambiguous),
            sourceLocation: sourceLocation)
    }

    func verifyPairs(
        _ pairs: [IndependencePair],
        states: [(ConditionVector, State)],
        sourceLocation: SourceLocation = #_sourceLocation
    ) {
        var byVector: [ConditionVector: State] = [:]
        var ambiguous: [ConditionVector] = []
        for (vector, state) in states {
            if let previous = byVector[vector] {
                if decide(previous) != decide(state) && !ambiguous.contains(vector) {
                    ambiguous.append(vector)
                }
            } else {
                byVector[vector] = state
            }
        }
        var unpropagated: [UnpropagatedPair] = []
        for pair in pairs {
            guard let sa = byVector[pair.first], let sb = byVector[pair.second] else {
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
            CoverageVerdict(uncovered: [], unpropagated: unpropagated, ambiguous: ambiguous),
            sourceLocation: sourceLocation)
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

/// Observability wrapper (Whalen OMC/DC, output-correlation form): the
/// decision's real flip must flip the monitored output. Choose the oracle
/// one genuine step downstream of the decision (descriptor state, outcome
/// class) — never the intermediate Bool, whose flip proves nothing about
/// propagation. True injection-style observability needs seams; follow-up.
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

    func verifyPropagation(
        _ pairs: [IndependencePair],
        states: [(ConditionVector, State)],
        sourceLocation: SourceLocation = #_sourceLocation
    ) {
        var byVector: [ConditionVector: State] = [:]
        var ambiguous: [ConditionVector] = []
        for (vector, state) in states {
            if let previous = byVector[vector] {
                if observe(previous) != observe(state) && !ambiguous.contains(vector) {
                    ambiguous.append(vector)
                }
            } else {
                byVector[vector] = state
            }
        }
        var unpropagated: [UnpropagatedPair] = []
        for pair in pairs {
            guard let sa = byVector[pair.first], let sb = byVector[pair.second] else {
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
            CoverageVerdict(uncovered: [], unpropagated: unpropagated, ambiguous: ambiguous),
            sourceLocation: sourceLocation)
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

/// The aggregated verdict: uncovered, unpropagated, ambiguous, notes.
/// Renders compactly (failing items only) via testDescription; MCDCVerify
/// records it at most once per check. Construct directly in unit tests to
/// test the renderer itself.
struct CoverageVerdict: Sendable, CustomTestStringConvertible {
    var uncovered: [UncoveredCondition]
    var unpropagated: [UnpropagatedPair]
    var ambiguous: [ConditionVector]
    var notes: [String]

    init(
        uncovered: [UncoveredCondition] = [],
        unpropagated: [UnpropagatedPair] = [],
        ambiguous: [ConditionVector] = [],
        notes: [String] = []
    ) {
        self.uncovered = uncovered
        self.unpropagated = unpropagated
        self.ambiguous = ambiguous
        self.notes = notes
    }

    var isClean: Bool { uncovered.isEmpty && unpropagated.isEmpty && ambiguous.isEmpty && notes.isEmpty }

    var testDescription: String {
        if isClean { return "MCDC clean" }
        var lines = ["MCDC failures:"]
        for u in uncovered { lines.append("  uncovered \(u.testDescription)") }
        for p in unpropagated { lines.append("  unpropagated \(p.testDescription)") }
        for a in ambiguous { lines.append("  ambiguous \(a): same features, different outcomes") }
        for n in notes { lines.append("  note \(n)") }
        return lines.joined(separator: "\n")
    }
}

/// Lane construction: the full Boolean cube over n positions. Map rows to
/// domain states; unreachable combos are dropped by the caller (feasibility
/// stays explicit at the call site, never inside the harness).
enum MCDCStates {
    static func cube(_ n: Int) -> [[Bool]] {
        precondition(n >= 1 && n < 20, "MCDC cubes are bounded to small decisions")
        return (0..<(1 << n)).map { mask in
            (0..<n).map { ((mask >> $0) & 1) == 1 }
        }
    }
}

/// A seeded fault: a plausible wrong predicate over the same state (dropped
/// conjunct, confused field, wrong code). Killed when a test pair flips
/// under the real decision but not under the mutant. `equivalent` marks
/// observationally-indistinguishable-on-lanes mutants with reason; they are
/// reported, never silently skipped, and excluded from the denominator.
struct MCDCMutant<State: Sendable>: Sendable {
    let name: String
    let decide: @Sendable (State) -> Bool
    let equivalent: String?

    init(_ name: String, equivalent: String? = nil, decide: @escaping @Sendable (State) -> Bool) {
        self.name = name
        self.decide = decide
        self.equivalent = equivalent
    }
}

/// Per-mutant outcome: which pair killed it, if any.
struct MutantKill: Sendable, CustomTestStringConvertible {
    let name: String
    let killed: Bool
    let by: IndependencePair?

    var testDescription: String {
        if let by {
            return "\(name): killed by \(by)"
        }
        return "\(name): SURVIVED"
    }
}

/// Mutation score over non-equivalent mutants. Scope: flip-sensitivity to
/// dropped/confused conditions (Kapoor operator classes), NOT polarity —
/// whole-decision negation flips identically and needs absolute anchors
/// (see verifyNonVacuous plus per-suite canonical asserts).
struct MutationScore: Sendable, CustomTestStringConvertible {
    let kills: [MutantKill]
    let equivalent: [(name: String, reason: String)]

    var killedCount: Int { kills.filter { $0.killed }.count }

    var score: Double {
        guard !kills.isEmpty else { return 1.0 }
        return Double(killedCount) / Double(kills.count)
    }

    var testDescription: String {
        var lines = ["mutation \(killedCount)/\(kills.count) killed"]
        for kill in kills where !kill.killed {
            lines.append("  SURVIVED \(kill.name)")
        }
        for (name, reason) in equivalent {
            lines.append("  equivalent \(name): \(reason)")
        }
        return lines.joined(separator: "\n")
    }
}

/// A behavior contract tied to covering evidence. Unified as
/// VerificationRequirement (MetamorphicTesting.swift) so MC/DC and MT share
/// one registry shape; this alias keeps existing suite names compiling.
typealias MCDCRequirement = VerificationRequirement

enum MCDCVerify {
    static func coverage(
        _ verdict: CoverageVerdict,
        sourceLocation: SourceLocation = #_sourceLocation
    ) {
        Verify.record(verdict, sourceLocation: sourceLocation)
    }
}
