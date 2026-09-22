import Core
import Testing

/// EMI-style overload agreement for the two `Environment.inherit` spellings.
///
/// Upstream swift-subprocess offers only `inherit([Key: String?])`
/// (`.build/checkouts/swift-subprocess/Sources/Subprocess/Configuration.swift`);
/// Core adds the `[String: String]` convenience under `@_disfavoredOverload`.
/// This relation proves the convenience spelling is observationally identical
/// to the canonical one end-to-end: same dict through both spellings yields
/// the same spawned environment. Both legs own fresh backends and project to
/// copyable line sets; no resources cross legs.
@Suite("Environment inherit-overload agreement")
struct EnvOverloadAgreementTests: VerifiedSuite {
    static let lanes: [[String: String]] = [
        [:],
        ["PORTED_VAR": "PORTED_VALUE"],
        ["A": "1", "B": "2", "PATH": "/x:/y"],
        ["EMPTY_VAL": ""],
        ["UNICODE_K": "héllo wörld"],
    ]

    @Sendable static func spawnEnv(
        _ dict: [String: String], viaKeys: Bool, platform: VirtualIO.SimulatedPlatform
    ) throws -> Set<String> {
        let vio = VirtualIO(platform: platform)
        let env: Environment =
            viaKeys
            ? .inherit(Dictionary(uniqueKeysWithValues: dict.map { (Environment.Key($0.key), Optional($0.value)) }))
            : .inherit(dict)
        let result = try Subprocess.runSync(
            executable: .at("/usr/bin/env"),
            environment: env,
            backend: vio.makeBackend()
        )
        precondition(result.status == .exited(0))
        precondition(vio.descriptors.isEmpty, "env leg leaked descriptors")
        return Set(result.utf8Output.split(separator: "\n").map(String.init))
    }

    static let inheritAgreement = MetamorphicRelation<[String: String], [String: String], Set<String>>(
        name: "inheritAgreement",
        assumption: "both inherit spellings name the same override entries",
        validates: "overload spelling never changes the spawned environment",
        transform: { $0.isEmpty ? nil : $0 },
        runSource: { try spawnEnv($0, viaKeys: true, platform: .linux) },
        runFollow: { try spawnEnv($0, viaKeys: false, platform: .linux) },
        check: MTCheck.equal()
    )

    static var requirements: [VerificationRequirement] {
        [
            MTRequirement(
                id: "MT-ENV-OVERLOAD-01",
                behavior: "String-dict inherit agrees with Key-dict inherit on spawned environments",
                evidenceCount: { inheritAgreement.sweep(lanes).passed })
        ]
    }

    @Test("Both spellings spawn identical environments; empty lane filters")
    func agreement() throws {
        Self.inheritAgreement.verifySweep(Self.lanes, expectFiltered: 1)
        // Absolute anchors: public projections agree across spellings.
        #expect(
            Environment.inherit(["K": "V"]).pathValue(fallbackPathValue: nil)
                == Environment.inherit([Environment.Key("K"): Optional("V")]).pathValue(
                    fallbackPathValue: nil))
    }

    @Test("Platform agreement holds on darwin as well")
    func darwinParity() throws {
        for lane in Self.lanes where !lane.isEmpty {
            #expect(
                try Self.spawnEnv(lane, viaKeys: true, platform: .darwin)
                    == Self.spawnEnv(lane, viaKeys: false, platform: .darwin))
        }
    }
}
