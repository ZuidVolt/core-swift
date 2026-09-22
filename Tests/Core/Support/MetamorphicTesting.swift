/// V1 metamorphic-testing harness + unified verification abstraction.
///
/// Formulation: a metamorphic relation (MR) is a necessary property over two
/// or more executions — a source leg and one or more follow-up legs built by a
/// pure input transform. Where MC/DC (DecisionCoverage.swift) proves every
/// atomic condition can flip a real decision, MT proves relational invariants
/// hold across executions without needing an oracle for any single output.
/// The two techniques share one verdict/reporting/traceability story below.
///
/// Three-role split (GeMTest, Speth & Pretschner, ICSE-Comp 2025):
/// transformation / system-under-test / relation stay separate declarations.
/// transform is Optional-returning: nil means "illegal follow-up" and is
/// FILTERED with accounting, never asserted (Pebble key-manager discipline).
/// Randomness lives in SOURCES, generated up front with SeededLCG; transforms
/// are pure functions of the source because @Sendable closures cannot capture
/// mutable RNG under Swift 6 (compile-verified during probing).
///
/// Hard rules learned from probing (violations found real bugs):
/// - Values cross leg boundaries, never resources: ~Copyable handles and
///   RAII lifetimes (FS.File closes at scope end) stay inside legs; legs
///   return copyable projections.
/// - Fresh VirtualIO backend per leg; descriptors.isEmpty post-checks.
/// - Volatile ids (fd numbers) compare via projection/subset, never raw
///   equality; every equivalence MR ships a conservation anchor.
/// - Filtered lanes name their covering anchor: filters blind the MR to the
///   mutant's trigger lane (coincidental correctness is real).
///
/// Paper trail:
/// - Chen et al. 1998 (HKUST-CS98-01): source/follow-up executions + MRs.
/// - Segura et al. 2016 (TSE survey) & Chen et al. 2018 (CSUR): MR quality
///   dominates; weak MRs are theater. Every relation below carries
///   assumption/validates strings for review.
/// - Speth & Pretschner 2025 (GeMTest): decorator three-role split, 1->M
///   general transformations, pytest-native artifacts. Mirrored here without
///   a DSL (Swift-embedded API per the GOTTEN lesson).
/// - Travers 2023 (Pebble metamorphic testing): base-case differential over
///   configs, weighted op decks, seed discipline, harness tests, nightly
///   long runs. The ConfigDifferential + SeededLCG below are that loop.
/// - Le et al. 2014 (EMI): equivalence-modulo-inputs as the top-yield MR
///   family for systems code; overload-agreement differentials are EMI-style.
/// - Chen et al. 2016 (METRIC): category-choice MR identification; the
///   evaluation suites enumerate input/output categories per MR.
/// - Segura et al. 2019 (MRPs for query systems): set-operator relations
///   (equivalence, subset, disjoint) reused in MTCheck.
/// - Geng et al. 2024 (adequacy for MT): per-MR mutant-kill evidence is the
///   adequacy bar; every suite below kills seeded mutants or records why not.
///
/// Non-replication ledger (deferred, not denied):
/// - Adaptive (output-dependent) transforms: needs a two-phase type.
/// - General N-ary combinators: fan-out covers the needed cases.
/// - Shared-fixture legs: legs receive values only, by construction.
/// - Statistical/timing oracles: Bool relations cannot express quantiles.
/// - Generated sources & shrinking: bind Gen<Source> (PropertyBased) for
///   weighted-deck lanes plus a delta-debugging shrink loop with per-domain
///   rules; blocked on failure persistence first, hence deferred as a unit.
/// - Concurrency/interleaving legs: VirtualIO was not thread-safe (probing
///   crashed the runner); hook-dispatched traffic is now serialized by a
///   state lock, with a regression test pinning it. Direct VirtualIO method
///   calls remain single-threaded-test-only. SUT follow-up status:
///   (a) FIXED: VirtualIO.open platform-aware flag decode (Darwin-O_TRUNC
///   (1024)==Linux-O_APPEND(1024) collision et al.); translation is
///   FS.Flags.posixFlags(for:) keyed off the backend platform.
///   (b) FIXED: VirtualIO hook traffic serialized (stateLock in C-hook
///   forwarders; reactor sleep outside the lock; spawn regions + locked
///   builtin helpers). Per-instance lastErrno stays best-effort under
///   concurrency (POSIX keeps it thread-local).
import Core
import Testing

/// The unified verdict: anything the harness can check reports through here.
/// Both CoverageVerdict (MC/DC) and MTCReport (MT) conform, so one recorder,
/// one rendering discipline, and one traceability story serve both systems.
protocol VerificationVerdict: Sendable, CustomTestStringConvertible {
    var isClean: Bool { get }
}

extension CoverageVerdict: VerificationVerdict {}

/// Single recording entry point for all verification verdicts. Records at
/// most once per check, failing items only (see CoverageVerdict/MTCReport
/// renderers for the compact format).
enum Verify {
    static func record<V: VerificationVerdict>(
        _ verdict: V,
        sourceLocation: SourceLocation = #_sourceLocation
    ) {
        if !verdict.isClean {
            Issue.record(Comment(rawValue: verdict.testDescription), sourceLocation: sourceLocation)
        }
    }
}

/// A behavior contract tied to covering evidence, shared by MC/DC and MT.
/// The registry lives with its check (MCDCTraceabilityTests): every ID needs
/// evidence, every suite claim needs a registered ID.
struct VerificationRequirement: Sendable {
    let id: String
    let behavior: String
    let evidenceCount: @Sendable () -> Int
}

/// Source-compatible alias: MT suites register the same contract shape.
/// (The MC/DC alias lives in DecisionCoverage.swift; both name one type.)
typealias MTRequirement = VerificationRequirement

/// Machine-readable provenance for one violated lane: the inputs, the
/// outputs, and a re-executable `rerun` closure capturing the legs. Lets a
/// nightly failure replay without re-running the sweep:
/// `report.replays.map { $0.rerun() }`.
struct AnyMTReplay: Sendable {
    let relation: String
    let lane: Int
    let sourceDetail: String
    let followDetail: String
    let sourceOutput: String
    let followOutput: String
    let rerun: @Sendable () -> MTCVerdict
}

/// One follow-up execution verdict (a Metamorphic Test Case outcome).
enum MTCVerdict: Sendable, Equatable {
    case passed
    case violated(sourceDetail: String, followDetail: String)
    case filtered(reason: String)
    case errored(String)
}

/// Aggregated sweep verdict: passed / violated / filtered / errored.
/// Renders compactly (failing items only); Verify records it at most once.
/// Conforms to VerificationVerdict so MT reports flow through the unified
/// recorder alongside MC/DC verdicts.
struct MTCReport: Sendable, VerificationVerdict {
    var passed: Int = 0
    var violated: [String] = []
    var filtered: [String] = []
    var errored: [String] = []

    /// Re-executable provenance, one entry per violated lane, in lane order.
    /// A nightly failure replays via `replays.map { $0.rerun() }` without
    /// re-running the sweep.
    var replays: [AnyMTReplay] = []

    var isClean: Bool { violated.isEmpty && errored.isEmpty }

    var testDescription: String {
        if isClean { return "MT clean (passed=\(passed) filtered=\(filtered.count))" }
        var lines = ["MT failures:"]
        for v in violated { lines.append("  violated \(v)") }
        for e in errored { lines.append("  errored \(e)") }
        for f in filtered { lines.append("  filtered \(f)") }
        lines.append("  replayable \(replays.count) lanes")
        return lines.joined(separator: "\n")
    }

    /// Single fold point for every sweep engine: every violated / errored /
    /// filtered entry carries its lane index, so nightly-scale failures are
    /// attributable without re-running the sweep.
    mutating func record(
        _ verdict: MTCVerdict, relation name: String, lane: Int, replay: AnyMTReplay? = nil
    ) {
        switch verdict {
        case .passed:
            passed += 1
        case .violated(let a, let b):
            violated.append("\(name)[lane \(lane)]: \(a) vs \(b)")
            if let replay { replays.append(replay) }
        case .filtered(let reason):
            filtered.append("[lane \(lane)] \(reason)")
        case .errored(let entry):
            errored.append("[lane \(lane)] \(entry)")
        }
    }

    /// Guards against vacuous relations: a sweep that passed nothing proved
    /// nothing (mirrors verifyNonVacuous in the MC/DC harness).
    func verifyNonVacuous(sourceLocation: SourceLocation = #_sourceLocation) {
        if passed == 0 {
            Issue.record(
                Comment(rawValue: "VACUOUS TEST: No passing lanes executed; relation is unexercised (passed=0)"),
                sourceLocation: sourceLocation)
        }
    }
}

/// A verifier note: always non-clean, carrying a single message through the
/// unified recorder. Keeps MTCReport's construction surface to the harness.
struct MTNote: VerificationVerdict {
    let message: String

    var isClean: Bool { false }

    var testDescription: String { "MT note: \(message)" }
}

/// Sweep engine shared by every relation shape: one fold, one verify.
/// Relations with a plain lane list (binary, error-parity) conform directly;
/// the config differential carries an explicit base case and folds through
/// MTCReport.record with its own sweep (see below).
protocol MTSweepable: Sendable {
    associatedtype SweepSource: Sendable

    /// Lane list sweep; every entry is lane-tagged via MTCReport.record.
    func sweep(_ sources: [SweepSource]) -> MTCReport
}

extension MTSweepable {
    /// Single-record sweep check: prefer over manual passed/filtered asserts.
    func verifySweep(
        _ sources: [SweepSource],
        expectFiltered: Int? = nil,
        sourceLocation: SourceLocation = #_sourceLocation
    ) {
        if sources.isEmpty {
            Issue.record(
                Comment(rawValue: "VACUOUS TEST: Swept empty sources list; 0 legs executed"),
                sourceLocation: sourceLocation)
            return
        }
        let report = sweep(sources)
        MTVerify.report(report, sourceLocation: sourceLocation)
        if let expectFiltered, report.filtered.count != expectFiltered {
            Issue.record(
                Comment(rawValue: "filtered \(report.filtered.count), expected \(expectFiltered)"),
                sourceLocation: sourceLocation)
        }
        report.verifyNonVacuous(sourceLocation: sourceLocation)
    }
}

/// GeMTest-shaped binary relation over production code: transform builds the
/// follow-up input (nil = illegal, filtered with accounting), runSource and
/// runFollow MUST call production code (same anti-mirror rule as MC/DC's
/// decide). The check sees BOTH inputs and both outputs, so input-dependent
/// families (monotonicity over input magnitude, conservation against input
/// size) are expressible; the MTCheck.equal() 4-argument overload covers pure
/// output-equality relations. Typical flow: sweep -> verifySweep ->
/// mutant kills -> requirement ID.
struct MetamorphicRelation<Source: Sendable, FollowUp: Sendable, Output: Sendable>:
    Sendable, MTSweepable
{
    typealias SweepSource = Source

    let name: String
    let assumption: String
    let validates: String
    let transform: @Sendable (Source) -> FollowUp?
    let runSource: @Sendable (Source) throws -> Output
    let runFollow: @Sendable (FollowUp) throws -> Output
    let check: @Sendable (Source, FollowUp, Output, Output) -> Bool

    init(
        name: String,
        assumption: String,
        validates: String,
        transform: @escaping @Sendable (Source) -> FollowUp?,
        runSource: @escaping @Sendable (Source) throws -> Output,
        runFollow: @escaping @Sendable (FollowUp) throws -> Output,
        check: @escaping @Sendable (Source, FollowUp, Output, Output) -> Bool
    ) {
        self.name = name
        self.assumption = assumption
        self.validates = validates
        self.transform = transform
        self.runSource = runSource
        self.runFollow = runFollow
        self.check = check
    }

    /// One source input end-to-end: filter, run both legs, compare.
    func execute(source: Source) -> MTCVerdict {
        executeTraced(source: source, lane: 0).0
    }

    /// Traced execution: on violation also builds the replay provenance.
    func executeTraced(source: Source, lane: Int) -> (MTCVerdict, AnyMTReplay?) {
        guard let follow = transform(source) else {
            return (.filtered(reason: "\(name): illegal follow-up for source"), nil)
        }
        let runFirst = runSource
        let runSecond = runFollow
        let makeFollow = transform
        let decide = check
        let relationName = name
        do {
            let a = try runFirst(source)
            let b = try runSecond(follow)
            if decide(source, follow, a, b) { return (.passed, nil) }
            let replay = AnyMTReplay(
                relation: relationName, lane: lane,
                sourceDetail: "\(source)", followDetail: "\(follow)",
                sourceOutput: "\(a)", followOutput: "\(b)",
                rerun: {
                    guard let retryFollow = makeFollow(source) else {
                        return .filtered(reason: "\(relationName): illegal follow-up for source")
                    }
                    do {
                        let x = try runFirst(source)
                        let y = try runSecond(retryFollow)
                        if decide(source, retryFollow, x, y) { return .passed }
                        return .violated(sourceDetail: "\(x)", followDetail: "\(y)")
                    } catch {
                        return .errored("\(relationName): \(error)")
                    }
                })
            return (.violated(sourceDetail: "\(a)", followDetail: "\(b)"), replay)
        } catch {
            return (.errored("\(relationName): \(error)"), nil)
        }
    }

    func sweep(_ sources: [Source]) -> MTCReport {
        var report = MTCReport()
        for (lane, source) in sources.enumerated() {
            let (verdict, replay) = executeTraced(source: source, lane: lane)
            report.record(verdict, relation: name, lane: lane, replay: replay)
        }
        return report
    }

    /// Two-stage transform (source -> mid -> final), executing source-leg vs
    /// final-leg through one composed relation. The composed check is explicit:
    /// the mid value is consumed by the transform pipeline and cannot be
    /// re-derived at check time, so callers restate the (usually
    /// input-independent) check here. Covers chained follow-ups without
    /// hand-threading (probing showed manual nesting loses all harness
    /// services at ~3x verbosity).
    func chained<Final: Sendable>(
        name: String? = nil,
        assumption: String,
        validates: String,
        via second: @escaping @Sendable (FollowUp) -> Final?,
        runFinal: @escaping @Sendable (Final) throws -> Output,
        check: @escaping @Sendable (Source, Final, Output, Output) -> Bool
    ) -> MetamorphicRelation<Source, Final, Output> {
        let first = transform
        let runFirst = runSource
        return MetamorphicRelation<Source, Final, Output>(
            name: name ?? "\(self.name)+chain",
            assumption: assumption,
            validates: validates,
            transform: { source in
                guard let mid = first(source) else { return nil }
                return second(mid)
            },
            runSource: runFirst,
            runFollow: runFinal,
            check: check)
    }
}

/// Error-parity relation: BOTH legs are expected to throw, and parity means
/// equal errors (compared as projected strings). Both succeeding is filtered
/// (nothing to compare); any mismatch is violated. This closes the
/// both-legs-throw gap: the binary relation can only report such lanes as
/// errored, never passing.
struct ErrorParityRelation<Source: Sendable, FollowUp: Sendable>: Sendable, MTSweepable {
    typealias SweepSource = Source

    let name: String
    let assumption: String
    let validates: String
    let transform: @Sendable (Source) -> FollowUp?
    let runSource: @Sendable (Source) throws -> Void
    let runFollow: @Sendable (FollowUp) throws -> Void
    let project: @Sendable (any Error) -> String

    init(
        name: String,
        assumption: String,
        validates: String,
        transform: @escaping @Sendable (Source) -> FollowUp?,
        runSource: @escaping @Sendable (Source) throws -> Void,
        runFollow: @escaping @Sendable (FollowUp) throws -> Void,
        project: @escaping @Sendable (any Error) -> String = { String(describing: $0) }
    ) {
        self.name = name
        self.assumption = assumption
        self.validates = validates
        self.transform = transform
        self.runSource = runSource
        self.runFollow = runFollow
        self.project = project
    }

    func execute(source: Source) -> MTCVerdict {
        executeTraced(source: source, lane: 0).0
    }

    /// Traced execution: on violation also builds the replay provenance.
    func executeTraced(source: Source, lane: Int) -> (MTCVerdict, AnyMTReplay?) {
        guard let follow = transform(source) else {
            return (.filtered(reason: "\(name): illegal follow-up for source"), nil)
        }
        let runFirst = runSource
        let runSecond = runFollow
        let render = project
        let relationName = name
        @Sendable func attempt(_ work: @escaping @Sendable () throws -> Void) -> String? {
            do {
                try work()
                return nil
            } catch {
                return render(error)
            }
        }
        let sourceError = attempt { try runFirst(source) }
        let followError = attempt { try runSecond(follow) }
        @Sendable func verdict(_ first: String?, _ second: String?) -> MTCVerdict {
            switch (first, second) {
            case (nil, nil):
                return .filtered(reason: "\(relationName): neither leg threw; no error parity to check")
            case (let a?, let b?) where a == b:
                return .passed
            case (let a?, let b?):
                return .violated(sourceDetail: a, followDetail: b)
            case (nil, let b?):
                return .violated(sourceDetail: "no-throw", followDetail: b)
            case (let a?, nil):
                return .violated(sourceDetail: a, followDetail: "no-throw")
            }
        }
        let result = verdict(sourceError, followError)
        guard case .violated(let a, let b) = result else { return (result, nil) }
        let makeFollow = transform
        let replay = AnyMTReplay(
            relation: relationName, lane: lane,
            sourceDetail: "\(source)", followDetail: "\(follow)",
            sourceOutput: a, followOutput: b,
            rerun: {
                guard let retryFollow = makeFollow(source) else {
                    return .filtered(reason: "\(relationName): illegal follow-up for source")
                }
                return verdict(attempt { try runFirst(source) }, attempt { try runSecond(retryFollow) })
            })
        return (result, replay)
    }

    func sweep(_ sources: [Source]) -> MTCReport {
        var report = MTCReport()
        for (lane, source) in sources.enumerated() {
            let (verdict, replay) = executeTraced(source: source, lane: lane)
            report.record(verdict, relation: name, lane: lane, replay: replay)
        }
        return report
    }
}

/// Pebble 1->M base-case differential: one source, many configs, every config
/// compared against the canonical base (O(M) comparisons that localize to
/// "deviation from default"). The ConfigDifferential equivalent of GeMTest's
/// general (whole-MTC) transformation.
struct ConfigDifferential<Source: Sendable, Config: Sendable, Output: Sendable>: Sendable {
    let name: String
    let configs: @Sendable () -> [Config]
    let run: @Sendable (Source, Config) throws -> Output
    let check: @Sendable (Output, Output) -> Bool

    init(
        name: String,
        configs: @escaping @Sendable () -> [Config],
        run: @escaping @Sendable (Source, Config) throws -> Output,
        check: @escaping @Sendable (Output, Output) -> Bool
    ) {
        self.name = name
        self.configs = configs
        self.run = run
        self.check = check
    }

    func execute(source: Source, base: Config) -> MTCReport {
        var report = MTCReport()
        let runLeg = run
        let decide = check
        let relationName = name
        do {
            let expected = try runLeg(source, base)
            for (lane, config) in configs().enumerated() {
                do {
                    let got = try runLeg(source, config)
                    if decide(expected, got) {
                        report.record(.passed, relation: name, lane: lane)
                    } else {
                        let replay = AnyMTReplay(
                            relation: relationName, lane: lane,
                            sourceDetail: "\(source)", followDetail: "config=\(config)",
                            sourceOutput: "\(expected)", followOutput: "\(got)",
                            rerun: {
                                do {
                                    let reExpected = try runLeg(source, base)
                                    let reGot = try runLeg(source, config)
                                    if decide(reExpected, reGot) { return .passed }
                                    return .violated(
                                        sourceDetail: "base=\(reExpected)",
                                        followDetail: "config=\(config) got=\(reGot)")
                                } catch {
                                    return .errored("\(relationName): \(error)")
                                }
                            })
                        report.record(
                            .violated(
                                sourceDetail: "base=\(expected)",
                                followDetail: "config=\(config) got=\(got)"),
                            relation: name, lane: lane, replay: replay)
                    }
                } catch {
                    report.record(.errored("\(name) config=\(config): \(error)"), relation: name, lane: lane)
                }
            }
        } catch {
            report.record(.errored("\(name) base failed: \(error)"), relation: name, lane: 0)
        }
        return report
    }

    /// Lane-list sweep over many sources against one shared base case, plus
    /// the standard verify (the differential's sweep needs the base, so it
    /// cannot share the MTSweepable lane-list shape).
    func sweep(_ sources: [Source], base: Config) -> MTCReport {
        var report = MTCReport()
        for (lane, source) in sources.enumerated() {
            let sub = execute(source: source, base: base)
            report.passed += sub.passed
            for entry in sub.violated { report.violated.append("[src \(lane)] \(entry)") }
            for entry in sub.errored { report.errored.append("[src \(lane)] \(entry)") }
            for entry in sub.filtered { report.filtered.append("[src \(lane)] \(entry)") }
        }
        return report
    }

    func verifySweep(
        _ sources: [Source],
        base: Config,
        sourceLocation: SourceLocation = #_sourceLocation
    ) {
        if sources.isEmpty {
            Issue.record(
                Comment(rawValue: "VACUOUS TEST: Swept empty sources list; 0 legs executed"),
                sourceLocation: sourceLocation)
            return
        }
        let report = sweep(sources, base: base)
        MTVerify.report(report, sourceLocation: sourceLocation)
        report.verifyNonVacuous(sourceLocation: sourceLocation)
    }
}

/// Pre-wrapped @Sendable comparators. Never pass bare `==` as a check: the
/// operator is a non-Sendable function value and warns (an error under this
/// repo's warnings-as-errors). Library members are the only blessed checks.
enum MTCheck {
    static func equal<Output: Equatable & Sendable>() -> @Sendable (Output, Output) -> Bool {
        { @Sendable (a: Output, b: Output) in a == b }
    }

    /// Input-ignoring equality for 4-argument checks: lets every call site
    /// write `check: MTCheck.equal()` regardless of check arity, so the
    /// relation needs only one init shape (return-type overload resolution
    /// picks this when the context expects four arguments).
    static func equal<Source: Sendable, FollowUp: Sendable, Output: Equatable & Sendable>() -> @Sendable (
        Source, FollowUp, Output, Output
    ) -> Bool {
        { @Sendable _, _, a, b in a == b }
    }

    /// State-aware comparison (probing: raw output sequences are
    /// order-sensitive; compare projected state, never raw histories).
    static func projected<Input: Sendable, Projection: Equatable & Sendable>(
        _ project: @escaping @Sendable (Input) -> Projection
    ) -> @Sendable (Input, Input) -> Bool {
        { @Sendable (a: Input, b: Input) in project(a) == project(b) }
    }
}

/// Shared file-IO leg body: chunked writes, rewind, exact readback on a fresh
/// backend, with a post-leg leak assertion. Collapses the write+rewind+read
/// stanza every file MR otherwise restates (~10 lines per leg). Flags
/// deliberately exclude .truncate: fresh backends imply fresh files, and
/// .truncate currently trips the filed isAppend quirk (kept only in the
/// quirk-characterization test, never in roundtrips).
/// `readBackExtra` over-reads past the written total: the readExact then
/// throws, which is exactly the over-read shape error-parity relations need.
enum MTFileIO {
    static func writeReadBack(
        platform: VirtualIO.SimulatedPlatform,
        path: String,
        writes: [[UInt8]],
        faultReadErrno: Int32? = nil,
        readBackExtra: Int = 0
    ) throws -> [UInt8] {
        let vio = VirtualIO(platform: platform)
        if let fault = faultReadErrno { vio.faultNextReadErrno = fault }
        let total = writes.reduce(0) { $0 + $1.count }
        return try FS.File.withBackend(vio.makeBackend()) {
            let back: [UInt8]
            do {
                let fd = try FS.File.open(path: path, flags: [.readWrite, .create])
                for piece in writes { try fd.writeAll(from: piece) }
                _ = try fd.rewind()
                var tmp = [UInt8](repeating: 0, count: total + readBackExtra)
                if total + readBackExtra > 0 { try fd.readExact(into: &tmp) }
                back = tmp
            }
            precondition(vio.descriptors.isEmpty, "MTFileIO leg leaked descriptors")
            return back
        }
    }
}

/// Single fresh-backend scaffold for legs with custom bodies: owns the
/// VirtualIO, runs the body inside withBackend, asserts no leaked
/// descriptors. File op-list legs should prefer MTFileIO.writeReadBack;
/// this covers everything else (sockets, histories, custom sequences).
enum MTBackend {
    static func scoped<R: Sendable>(
        platform: VirtualIO.SimulatedPlatform,
        _ body: (borrowing VirtualIO) throws -> R
    ) throws -> R {
        let vio = VirtualIO(platform: platform)
        let result = try FS.File.withBackend(vio.makeBackend()) {
            try body(vio)
        }
        precondition(vio.descriptors.isEmpty, "MTBackend leg leaked descriptors")
        return result
    }
}

/// One raw empty-pipe read on a fresh backend: the shared oracle behind the
/// empty-read MC/DC, MT, and regression lanes. Fresh VirtualIO per call;
/// descriptors asserted empty so leaks fail loudly in every suite that uses
/// it (including non-throwing MC/DC oracles, which cannot check this
/// themselves). `preload` stages one data byte; `writeClosed` closes the
/// writer before reading. The projected error name (not the raw errno
/// number) is returned so darwin/linux legs compare directly.
enum MTEmptyPipe {
    struct ReadOutcome: Sendable, Equatable {
        var count: Int
        var err: IO.Error?
    }

    @Sendable static func read(
        platform: VirtualIO.SimulatedPlatform,
        nonBlocking: Bool,
        writeClosed: Bool,
        preload: UInt8? = nil
    ) -> ReadOutcome {
        let vio = VirtualIO(platform: platform)
        let be = vio.makeBackend()
        var fds = [Int32](repeating: -1, count: 2)
        fds.withUnsafeMutableBufferPointer { ptr in _ = be.pipe(ptr.baseAddress, nonBlocking ? 2 : 0) }
        if let byte = preload {
            var staged = byte
            _ = withUnsafeBytes(of: &staged) { be.write(fds[1], $0.baseAddress!, 1) }
        }
        if writeClosed { _ = be.close(fds[1]) }
        var out: UInt8 = 0
        let n = withUnsafeMutableBytes(of: &out) { be.read(fds[0], $0.baseAddress!, 1) }
        let err: IO.Error? =
            n == -1
            ? IO.Error.fromErrno(be.getErrno(), platform: platform == .darwin ? .darwin : .linux) : nil
        _ = be.close(fds[0])
        if !writeClosed { _ = be.close(fds[1]) }
        precondition(vio.descriptors.isEmpty, "MTEmptyPipe leg leaked descriptors")
        return ReadOutcome(count: n, err: err)
    }
}

/// Deterministic seedable RNG. The harness threads this through source
/// generation; transforms stay pure (Swift 6 rejects captured mutable RNG in
/// @Sendable closures at compile time — verified during probing).
struct SeededLCG: RandomNumberGenerator, Sendable {
    var state: UInt64

    init(seed: UInt64) { self.state = seed }

    mutating func next() -> UInt64 {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return state
    }
}

/// A seeded fault over MT legs: optional replacement legs over the same
/// relation shape. `equivalent` marks observationally-indistinguishable
/// mutants with reason; reported, never silently skipped.
struct MTMutant<Source: Sendable, FollowUp: Sendable, Output: Sendable>: Sendable {
    let name: String
    let equivalent: String?
    let runSource: (@Sendable (Source) throws -> Output)?
    let runFollow: (@Sendable (FollowUp) throws -> Output)?

    init(
        _ name: String,
        equivalent: String? = nil,
        runSource: (@Sendable (Source) throws -> Output)? = nil,
        runFollow: (@Sendable (FollowUp) throws -> Output)? = nil
    ) {
        self.name = name
        self.equivalent = equivalent
        self.runSource = runSource
        self.runFollow = runFollow
    }
}

/// Per-mutant kill accounting for one relation: a mutant is killed when its
/// sweep stops being clean (a violation surfaces). Coinciding mutants
/// (clean on every lane) are SURVIVED here by design — suites then kill them
/// via absolute anchors and say so, exactly as the errno EDEADLK case demands.
struct MTKillReport: Sendable, CustomTestStringConvertible {
    let killed: [String]
    let survived: [String]
    let equivalent: [(name: String, reason: String)]

    var testDescription: String {
        var lines = ["mt-mutation \(killed.count)/\(killed.count + survived.count) killed"]
        for name in survived { lines.append("  SURVIVED \(name)") }
        for (name, reason) in equivalent { lines.append("  equivalent \(name): \(reason)") }
        return lines.joined(separator: "\n")
    }
}

func mtKillScore<Source: Sendable, FollowUp: Sendable, Output: Sendable>(
    relation: MetamorphicRelation<Source, FollowUp, Output>,
    mutants: [MTMutant<Source, FollowUp, Output>],
    sources: [Source]
) -> MTKillReport {
    var killed: [String] = []
    var survived: [String] = []
    var equivalent: [(name: String, reason: String)] = []
    for mutant in mutants {
        if let reason = mutant.equivalent {
            equivalent.append((mutant.name, reason))
            continue
        }
        let variant = MetamorphicRelation<Source, FollowUp, Output>(
            name: mutant.name,
            assumption: relation.assumption,
            validates: relation.validates,
            transform: relation.transform,
            runSource: mutant.runSource ?? relation.runSource,
            runFollow: mutant.runFollow ?? relation.runFollow,
            check: relation.check)
        if variant.sweep(sources).isClean {
            survived.append(mutant.name)
        } else {
            killed.append(mutant.name)
        }
    }
    return MTKillReport(killed: killed, survived: survived, equivalent: equivalent)
}

/// A seeded fault over error-parity legs.
struct MTErrorMutant<Source: Sendable, FollowUp: Sendable>: Sendable {
    let name: String
    let equivalent: String?
    let runSource: (@Sendable (Source) throws -> Void)?
    let runFollow: (@Sendable (FollowUp) throws -> Void)?

    init(
        _ name: String,
        equivalent: String? = nil,
        runSource: (@Sendable (Source) throws -> Void)? = nil,
        runFollow: (@Sendable (FollowUp) throws -> Void)? = nil
    ) {
        self.name = name
        self.equivalent = equivalent
        self.runSource = runSource
        self.runFollow = runFollow
    }
}

/// Kill accounting for error-parity relations: same coincide-or-kill
/// semantics as the binary runner.
func mtKillScore<Source: Sendable, FollowUp: Sendable>(
    relation: ErrorParityRelation<Source, FollowUp>,
    mutants: [MTErrorMutant<Source, FollowUp>],
    sources: [Source]
) -> MTKillReport {
    var killed: [String] = []
    var survived: [String] = []
    var equivalent: [(name: String, reason: String)] = []
    for mutant in mutants {
        if let reason = mutant.equivalent {
            equivalent.append((mutant.name, reason))
            continue
        }
        let variant = ErrorParityRelation<Source, FollowUp>(
            name: mutant.name,
            assumption: relation.assumption,
            validates: relation.validates,
            transform: relation.transform,
            runSource: mutant.runSource ?? relation.runSource,
            runFollow: mutant.runFollow ?? relation.runFollow,
            project: relation.project)
        if variant.sweep(sources).isClean {
            survived.append(mutant.name)
        } else {
            killed.append(mutant.name)
        }
    }
    return MTKillReport(killed: killed, survived: survived, equivalent: equivalent)
}

/// A seeded fault over a differential's shared leg.
struct MTConfigMutant<Source: Sendable, Config: Sendable, Output: Sendable>: Sendable {
    let name: String
    let equivalent: String?
    let run: (@Sendable (Source, Config) throws -> Output)?

    init(
        _ name: String,
        equivalent: String? = nil,
        run: (@Sendable (Source, Config) throws -> Output)? = nil
    ) {
        self.name = name
        self.equivalent = equivalent
        self.run = run
    }
}

/// Kill accounting for base-case differentials: the mutant replaces the
/// shared leg, and the sweep runs over the given sources against the base.
/// Uniform mutants (broken identically under every config, e.g. dropped
/// bytes everywhere) coincide by construction — suites then kill them via
/// absolute anchors, the same story as binary coincide-and-anchor.
func mtKillScore<Source: Sendable, Config: Sendable, Output: Sendable>(
    differential: ConfigDifferential<Source, Config, Output>,
    mutants: [MTConfigMutant<Source, Config, Output>],
    sources: [Source],
    base: Config
) -> MTKillReport {
    var killed: [String] = []
    var survived: [String] = []
    var equivalent: [(name: String, reason: String)] = []
    for mutant in mutants {
        if let reason = mutant.equivalent {
            equivalent.append((mutant.name, reason))
            continue
        }
        let variant = ConfigDifferential<Source, Config, Output>(
            name: mutant.name,
            configs: differential.configs,
            run: mutant.run ?? differential.run,
            check: differential.check)
        if variant.sweep(sources, base: base).isClean {
            survived.append(mutant.name)
        } else {
            killed.append(mutant.name)
        }
    }
    return MTKillReport(killed: killed, survived: survived, equivalent: equivalent)
}

/// Shared mutant operators: the recurring fault shapes, named once so suites
/// stop reinventing them. Domain-specific operators (forgot-platform,
/// merged-codes) stay in their suites; these cover the generic shapes.
enum MTMutantOperators {
    /// Follow leg stuck at a constant: kills any content-carrying relation
    /// whose follow-up varies, coincides otherwise.
    static func stuckFollow<Source: Sendable, FollowUp: Sendable, Output: Sendable>(
        _ name: String = "stuck-follow", value: Output
    ) -> MTMutant<Source, FollowUp, Output> {
        MTMutant(name, runFollow: { _ in value })
    }

    /// Follow leg throws an injected error: kills error-parity relations by
    /// breaking the error agreement.
    static func wrongError<Source: Sendable, FollowUp: Sendable>(
        _ name: String = "wrong-error", message: String = "injected-fault"
    ) -> MTErrorMutant<Source, FollowUp> {
        MTErrorMutant(name, runFollow: { _ in throw MTInjectedError(message: message) })
    }
}

/// Injectable typed error for wrong-error mutants.
struct MTInjectedError: Error, Sendable, CustomStringConvertible {
    let message: String

    var description: String { "MTInjectedError(\(message))" }
}

/// MT-side recorder: delegates to the unified Verify entry point so MT and
/// MC/DC verdicts share one recording discipline.
enum MTVerify {
    static func report(
        _ report: MTCReport,
        sourceLocation: SourceLocation = #_sourceLocation
    ) {
        Verify.record(report, sourceLocation: sourceLocation)
    }
}
