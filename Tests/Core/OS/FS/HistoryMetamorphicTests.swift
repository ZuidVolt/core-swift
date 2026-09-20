import Core
import Testing

/// Stateful history relations over FS files (production oracle).
/// Histories are generated against a tiny size/cursor model (legality only —
/// content is never modeled, only compared differentially), then replayed on
/// fresh darwin/linux backends with full per-op traces compared byte-exact.
/// MR-MH-01: platform parity over random histories + chunk transparency.
/// MR-MH-02: mutant kills, conservation anchors, append negative control.
@Suite("FS history metamorphic relations")
struct HistoryMetamorphicTests: VerifiedSuite {
    enum HistOp: Sendable, Hashable {
        case write([UInt8])
        case read(Int)
        case seek(Int64, FS.SeekOrigin)
        case truncate(Int64)
        case pread(Int, Int64)
        case pwrite([UInt8], Int64)
        case reopen
    }

    enum HistResult: Sendable, Equatable {
        case wrote(Int)
        case read([UInt8])
        case sought(Int64)
        case truncated
        case reopened
        case threw(IO.Error)
    }

    struct HistOutcome: Sendable, Equatable {
        var trace: [HistResult]
        var size: Int64
        var content: [UInt8]
    }

    enum HistConfig: Sendable, Hashable {
        case darwin
        case linux
        case linuxChunked
    }

    /// Legality-and-size model: tracks cursor/size so generation stays
    /// executable; returns the expected final size for the anchor.
    struct HistModel: Sendable {
        var size: Int64 = 0
        var cursor: Int64 = 0

        mutating func write(_ n: Int) {
            cursor += Int64(n)
            size = max(size, cursor)
        }

        mutating func read(_ n: Int) {
            cursor += min(Int64(n), max(0, size - cursor))
        }

        mutating func seek(_ offset: Int64, _ whence: FS.SeekOrigin) {
            let target: Int64
            switch whence {
            case .start: target = offset
            case .current: target = cursor + offset
            case .end: target = size + offset
            }
            if target >= 0 { cursor = target }
        }

        mutating func truncate(_ len: Int64) {
            size = len
        }

        mutating func pwrite(_ bytes: [UInt8], _ offset: Int64) {
            guard offset >= 0 else { return }
            size = max(size, offset + Int64(bytes.count))
        }
    }

    @Sendable static func genHistory(rng: inout SeededLCG, opCount: Int) -> ([HistOp], Int64) {
        var model = HistModel()
        var ops: [HistOp] = []
        for _ in 0..<opCount {
            let roll = Int.random(in: 0...99, using: &rng)
            switch roll {
            case 0..<38:
                let n = Int.random(in: 1...64, using: &rng)
                let bytes = (0..<n).map { _ in UInt8.random(in: 0...255, using: &rng) }
                ops.append(.write(bytes))
                model.write(n)
            case 38..<56:
                let n = Int.random(in: 0...64, using: &rng)
                ops.append(.read(n))
                model.read(n)
            case 56..<70:
                let style = Int.random(in: 0...3, using: &rng)
                let size = model.size
                let cursor = model.cursor
                switch style {
                case 0:
                    let at = Int64.random(in: 0...(size + 8), using: &rng)
                    ops.append(.seek(at, .start))
                    model.seek(at, .start)
                case 1:
                    let at = Int64.random(in: -(cursor + 2)...(cursor + 8), using: &rng)
                    ops.append(.seek(at, .current))
                    model.seek(at, .current)
                case 2:
                    let at = Int64.random(in: -(size + 2)...8, using: &rng)
                    ops.append(.seek(at, .end))
                    model.seek(at, .end)
                default:
                    // Deliberate EINVAL lane: negative from start throws on both.
                    let at = -Int64.random(in: 1...4, using: &rng)
                    ops.append(.seek(at, .start))
                    model.seek(at, .start)
                }
            case 70..<78:
                let len = Int64.random(in: 0...min(16_384, model.size * 2 + 32), using: &rng)
                ops.append(.truncate(len))
                model.truncate(len)
            case 78..<86:
                let n = Int.random(in: 0...32, using: &rng)
                let at = Int64.random(in: 0...(model.size + 8), using: &rng)
                ops.append(.pread(n, at))
            case 86..<96:
                let n = Int.random(in: 1...32, using: &rng)
                let bytes = (0..<n).map { _ in UInt8.random(in: 0...255, using: &rng) }
                let at = Int64.random(in: 0...(model.size + 8), using: &rng)
                ops.append(.pwrite(bytes, at))
                model.pwrite(bytes, at)
            default:
                ops.append(.reopen)
                model.cursor = 0
            }
        }
        return (ops, model.size)
    }

    @Sendable static func runHistory(_ ops: [HistOp], config: HistConfig) throws -> HistOutcome {
        let platform: VirtualIO.SimulatedPlatform = config == .darwin ? .darwin : .linux
        let vio = VirtualIO(platform: platform)
        if config == .linuxChunked { vio.maxChunkSize = 1 }
        var trace: [HistResult] = []
        let outcome: HistOutcome = try FS.File.withBackend(vio.makeBackend()) {
            var fd = try FS.File.open(path: "h.bin", flags: [.readWrite, .create])
            // Centralizes the throwing-legs pattern (and its IO.Error cast):
            // every arm computes its HistResult, step records or catches.
            func step(_ body: () throws -> HistResult) -> HistResult {
                do { return try body() } catch { return .threw(error as! IO.Error) }
            }
            for op in ops {
                switch op {
                case .write(let bytes):
                    trace.append(step {
                        try fd.writeAll(from: bytes)
                        return .wrote(bytes.count)
                    })
                case .read(let n):
                    trace.append(step {
                        // Loop like readExact but EOF-tolerant: single read()
                        // calls may legally short-read under chunking, which
                        // would otherwise perturb all downstream
                        // cursor-relative ops. Correct callers loop.
                        var acc: [UInt8] = []
                        acc.reserveCapacity(n)
                        while acc.count < n {
                            var buf = [UInt8](repeating: 0, count: n - acc.count)
                            let got = try fd.read(into: &buf)
                            if got == 0 { break }
                            acc.append(contentsOf: buf.prefix(got))
                        }
                        return .read(acc)
                    })
                case .seek(let offset, let whence):
                    trace.append(step {
                        .sought(try fd.seek(offset: offset, whence: whence))
                    })
                case .truncate(let len):
                    trace.append(step {
                        try fd.truncate(to: len)
                        return .truncated
                    })
                case .pread(let n, let at):
                    trace.append(step {
                        var buf = [UInt8](repeating: 0, count: n)
                        let got = try fd.pread(into: &buf, offset: at)
                        return .read(Array(buf.prefix(got)))
                    })
                case .pwrite(let bytes, let at):
                    trace.append(step {
                        // Loop like writeAll: pwrite may legally short-write
                        // under chunking, and correct callers retry.
                        var done = 0
                        while done < bytes.count {
                            let n = try fd.pwrite(
                                from: Array(bytes[done...]), offset: at + Int64(done))
                            if n == 0 { throw IO.Error.ioFailure }
                            done += n
                        }
                        return .wrote(bytes.count)
                    })
                case .reopen:
                    fd = try FS.File.open(path: "h.bin", flags: [.readWrite, .create])
                    trace.append(.reopened)
                }
            }
            let size = try fd.seekToEnd()
            _ = try fd.rewind()
            var content = [UInt8](repeating: 0, count: Int(size))
            if size > 0 { try fd.readExact(into: &content) }
            return HistOutcome(trace: trace, size: size, content: content)
        }
        precondition(vio.descriptors.isEmpty, "history leg leaked descriptors")
        return outcome
    }

    static let platformDiff = ConfigDifferential<[HistOp], HistConfig, HistOutcome>(
        name: "historyParity",
        configs: { [.darwin] },
        run: { ops, config in try runHistory(ops, config: config) },
        check: MTCheck.equal()
    )

    struct ContentDigest: Sendable, Equatable {
        var size: Int64
        var content: [UInt8]
    }

    static let chunkDiff = ConfigDifferential<[HistOp], HistConfig, HistOutcome>(
        name: "historyChunked",
        configs: { [.linuxChunked] },
        run: { ops, config in try runHistory(ops, config: config) },
        check: MTCheck.projected { (outcome: HistOutcome) in
            ContentDigest(size: outcome.size, content: outcome.content)
        }
    )

    static var requirements: [VerificationRequirement] {
        [
            MTRequirement(
                id: "MT-FS-HIST-01",
                behavior: "random op histories replay identically across platforms and chunkings",
                evidenceCount: { historyEvidenceCount() }),
            MTRequirement(
                id: "MT-FS-HIST-02",
                behavior: "platform-specific seek regressions are killed; append diverges",
                evidenceCount: { mutantEvidenceCount() }),
        ]
    }

    static func historyEvidenceCount() -> Int {
        var rng = SeededLCG(seed: 1)
        let (ops, _) = genHistory(rng: &rng, opCount: 8)
        return platformDiff.execute(source: ops, base: .linux).passed
    }

    static func mutantEvidenceCount() -> Int {
        mtKillScore(
            differential: platformDiff,
            mutants: [seekRegressionMutant],
            sources: seekRegressionHistories(seed: 7, count: 1),
            base: .linux
        ).killed.count
    }

    /// Platform-specific cursor regression, shared by the kill test and the
    /// traceability evidence. A uniform seek-dropper would coincide by
    /// construction (same lesson as errno EDEADLK); the differential mutant
    /// must differ per config to be visible.
    static let seekRegressionMutant: MTConfigMutant<[HistOp], HistConfig, HistOutcome> = MTConfigMutant(
        "darwin-ignores-seek",
        run: { history, config in
            if config == .darwin {
                return try runHistory(
                    history.filter {
                        if case .seek = $0 { return false }
                        return true
                    }, config: config)
            }
            return try runHistory(history, config: config)
        }
    )

    static func seekRegressionHistories(seed: UInt64, count: Int) -> [[HistOp]] {
        (0..<count).map { _ in
            var rng = SeededLCG(seed: seed)
            let (ops, _) = genHistory(rng: &rng, opCount: 48)
            return ops
        }
    }

    @Test("Random histories replay byte-identically on darwin and linux")
    func historyParity() throws {
        for seed in [11, 22, 33, 44, 55, 66, 77, 88] as [UInt64] {
            var rng = SeededLCG(seed: seed)
            let (ops, expectedSize) = Self.genHistory(rng: &rng, opCount: 48)
            let report = Self.platformDiff.execute(source: ops, base: .linux)
            MTVerify.report(report)
            let detail: String = "seed \(seed): \(report.testDescription)"
            #expect(report.isClean, "\(detail)")
            // Conservation anchor: modeled size holds on both platforms.
            let darwin = try Self.runHistory(ops, config: .darwin)
            let linux = try Self.runHistory(ops, config: .linux)
            #expect(darwin.size == expectedSize, "seed \(seed)")
            #expect(linux.size == expectedSize, "seed \(seed)")
        }
    }

    @Test("Single-byte chunking preserves content and size")
    func chunkTransparency() {
        for seed in [101, 202] as [UInt64] {
            var rng = SeededLCG(seed: seed)
            let (ops, _) = Self.genHistory(rng: &rng, opCount: 48)
            let report = Self.chunkDiff.execute(source: ops, base: .linux)
            MTVerify.report(report)
            let detail: String = "seed \(seed): \(report.testDescription)"
            #expect(report.isClean, "\(detail)")
        }
    }

    @Test("Platform-specific seek regression is killed on every seed")
    func seekMutantKilled() {
        // Shared mutant + histories (see seekRegressionMutant above).
        let report = mtKillScore(
            differential: Self.platformDiff,
            mutants: [Self.seekRegressionMutant],
            sources: Self.seekRegressionHistories(seed: 7, count: 1)
                + Self.seekRegressionHistories(seed: 8, count: 1)
                + Self.seekRegressionHistories(seed: 9, count: 1),
            base: .linux)
        #expect(report.killed == ["darwin-ignores-seek"], "\(report.testDescription)")
    }

    @Test("Append mode must diverge (sensitivity negative control)")
    func appendDiverges() throws {
        // Fixed history: overwrite at offset 1 lands under O_RDWR but
        // appends under O_APPEND. If the oracle ever reports these equal,
        // it is blind, not the code correct.
        let history: [HistOp] = [
            .write([1, 2, 3, 4]), .seek(1, .start), .write([9, 9]),
        ]
        func runAppendMode() throws -> [UInt8] {
            let vio = VirtualIO(platform: .linux)
            return try FS.File.withBackend(vio.makeBackend()) {
                let fd = try FS.File.open(path: "n.bin", flags: [.readWrite, .create, .append])
                try fd.writeAll(from: [1, 2, 3, 4] as [UInt8])
                _ = try fd.seek(offset: 1, whence: .start)
                try fd.writeAll(from: [9, 9] as [UInt8])
                _ = try fd.rewind()
                var back = [UInt8](repeating: 0, count: 6)
                try fd.readExact(into: &back)
                return back
            }
        }
        let plain = try Self.runHistory(history, config: .linux)
        #expect(plain.content == [1, 9, 9, 4])
        #expect(try runAppendMode() == [1, 2, 3, 4, 9, 9])
        #expect(plain.content != [1, 2, 3, 4, 9, 9])
    }
}
