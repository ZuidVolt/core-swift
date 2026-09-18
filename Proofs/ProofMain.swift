#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#endif

func verify(_ condition: Bool, _ message: String) {
    if !condition {
        ProofRun.shared.fail(message)
    }
}

typealias ProofCase = (name: String, body: @Sendable () -> Void)

protocol ProofSuite {
    static var suiteName: String { get }
    static var cases: [ProofCase] { get }
}

@main
struct ProofsMain {
    static func main() {
        let suites: [any ProofSuite.Type] = [
            PoolVerification.self,
            InlineStringVerification.self,
            HashVerification.self,
            EndianVerification.self,
            AlignmentVerification.self,
            AlignmentSATVerification.self,
            GenerationalVerification.self,
            GrowthVerification.self,
        ]
        let run = ProofRun.shared
        for suite in suites {
            for proof in suite.cases {
                run.beginProof(suite.suiteName, proof.name)
                proof.body()
                run.endProof()
            }
        }
        run.end()
    }
}

final class ProofRun: @unchecked Sendable {
    static let shared = ProofRun()

    private var failures = 0
    private var currentName = ""
    private var currentFailed = false

    private init() {}

    func beginProof(_ suite: String, _ name: String) {
        currentName = "\(suite) › \(name)"
        currentFailed = false
    }

    func fail(_ message: String) {
        failures += 1
        currentFailed = true
        print("  FAIL: \(message)")
    }

    func endProof() {
        print("\(currentFailed ? "✗" : "✓") \(currentName)")
    }

    func end() {
        if failures > 0 {
            print("\n\(failures) verification\(failures == 1 ? "" : "s") failed")
            exit(1)
        }
        print("\nAll proofs passed")
    }
}
