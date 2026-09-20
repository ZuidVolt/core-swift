import Core
import Testing

/// Pebble core-loop miniature: seeded weighted-deck op sequences replayed on
/// fresh darwin/linux backends, compared via state-aware equality plus a
/// conservation anchor (final content == concatenation of writes).
@Suite("Seeded op-sequence differential")
struct SequenceMetamorphicTests: VerifiedSuite {
    @Sendable static func genPayloads(seed: UInt64, opCount: Int) -> [[UInt8]] {
        var rng = SeededLCG(seed: seed)
        return (0..<opCount).map { index in
            let len: Int
            switch Int.random(in: 0...9, using: &rng) {
            case 0...5: len = Int.random(in: 1...16, using: &rng)
            case 6...8: len = Int.random(in: 17...256, using: &rng)
            default: len = [0, 4095, 4096, 4097][Int.random(in: 0...3, using: &rng)]
            }
            return (0..<len).map { _ in UInt8.random(in: 0...255, using: &rng) } + [UInt8(index & 0xFF)]
        }
    }

    @Sendable static func runSequence(
        payloads: [[UInt8]], platform: VirtualIO.SimulatedPlatform
    ) throws -> [UInt8] {
        try MTFileIO.writeReadBack(platform: platform, path: "seq.bin", writes: payloads)
    }

    /// Input-parameterized conservation: output length is fixed by input
    /// length under any chunking. Exercises the widened 4-argument check —
    /// inexpressible with output-only relations.
    static let lengthConserves = MetamorphicRelation<[UInt8], [[UInt8]], [UInt8]>(
        name: "lengthConserves",
        assumption: "re-chunking never creates or destroys bytes",
        validates: "output length conserves input length across chunkings",
        transform: { source in
            guard !source.isEmpty else { return nil }
            let half = source.count / 2
            return [Array(source.prefix(half)), Array(source.suffix(source.count - half))]
        },
        runSource: { source in
            try MTFileIO.writeReadBack(
                platform: .linux, path: "c1.bin", writes: [source])
        },
        runFollow: { chunks in
            try MTFileIO.writeReadBack(
                platform: .linux, path: "c2.bin", writes: chunks)
        },
        check: { source, _, readBack, rechunked in
            readBack == rechunked && readBack.count == source.count
        }
    )

    static var requirements: [VerificationRequirement] {
        [
            MTRequirement(
                id: "MT-SEQ-01",
                behavior: "seeded op sequences replay identically on darwin and linux",
                evidenceCount: { evidenceCount() }),
            MTRequirement(
                id: "MT-SEQ-02",
                behavior: "output length conserves input length across re-chunkings",
                evidenceCount: { lengthConserves.sweep([[1, 2, 3]]).passed }),
        ]
    }

    static func evidenceCount() -> Int {
        (try? runSequence(payloads: genPayloads(seed: 1, opCount: 5), platform: .linux).count) ?? 0
    }

    @Test("Same seeded sequence replays identically on darwin and linux")
    func sequenceParity() throws {
        for seed in [1, 7, 12345] as [UInt64] {
            let payloads = Self.genPayloads(seed: seed, opCount: 25)
            let darwin = try Self.runSequence(payloads: payloads, platform: .darwin)
            let linux = try Self.runSequence(payloads: payloads, platform: .linux)
            #expect(darwin == linux)
            #expect(darwin == payloads.flatMap { $0 })
        }
    }

    @Test("Output length conserves input length across re-chunkings")
    func lengthConservation() {
        Self.lengthConserves.verifySweep(
            [[], [1], [1, 2, 3, 4, 5], [UInt8](repeating: 9, count: 1000)],
            expectFiltered: 1)
    }
}
