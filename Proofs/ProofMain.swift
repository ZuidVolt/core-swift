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

func eprint(_ text: String) {
    text.withCString { _ = fputs($0, stderr) }
}

enum AnsiCode {
    static let reset = "\u{1B}[0m"
    static let bold = "\u{1B}[1m"
    static let dim = "\u{1B}[2m"
    static let red = "\u{1B}[31m"
    static let green = "\u{1B}[32m"
    static let yellow = "\u{1B}[33m"
    static let cyan = "\u{1B}[36m"
}

struct Logger: Sendable {
    let useColor: Bool
    let verbose: Bool

    func paint(_ text: String, _ code: String) -> String {
        guard useColor else { return text }
        return code + text + AnsiCode.reset
    }

    func pass(_ text: String) -> String { paint(text, AnsiCode.green) }
    func fail(_ text: String) -> String { paint(text, AnsiCode.red) }
    func warn(_ text: String) -> String { paint(text, AnsiCode.yellow) }
    func accent(_ text: String) -> String { paint(text, AnsiCode.cyan) }
    func faint(_ text: String) -> String { paint(text, AnsiCode.dim) }
    func strong(_ text: String) -> String { paint(text, AnsiCode.bold) }
}

enum CLIError: Error, CustomStringConvertible {
    case unknownOption(String)
    case missingValue(String)

    var description: String {
        switch self {
        case .unknownOption(let option): return "unknown option '\(option)'"
        case .missingValue(let option): return "option '\(option)' requires a value"
        }
    }
}

struct CLIOptions: Sendable {
    var compact = false
    var verbose = false
    var failFast = false
    var noFail = false
    var noColor = false
    var list = false
    var filters: [String] = []

    static let usage = """
        USAGE: Proofs [options]

          Runs the Core formal verification proofs and reports results.

        OPTIONS:
          --compact      One character per proof (. pass, F fail); failures listed at the end
          --verbose      Per-proof timings plus a slowest-proof summary
          --fail-fast    Stop after the first failing proof
          --no-fail      Exit 0 even when proofs fail (advisory mode)
          --no-color     Disable ANSI colors (also honored: NO_COLOR env, non-TTY output)
          --filter TEXT  Only run proofs whose "suite › name" contains TEXT (case-insensitive,
                         repeatable; a proof runs if any filter matches)
          --list         List selected proofs without running them
          --help, -h     Show this help

        EXIT CODES: 0 all proofs passed (or --no-fail), 1 a proof failed, 2 bad usage
        """

    static func parse(_ args: [String]) throws -> CLIOptions {
        var options = CLIOptions()
        var index = args.startIndex
        while index < args.endIndex {
            let arg = args[index]
            switch arg {
            case "--": break
            case "--compact": options.compact = true
            case "--verbose": options.verbose = true
            case "--fail-fast": options.failFast = true
            case "--no-fail": options.noFail = true
            case "--no-color": options.noColor = true
            case "--list": options.list = true
            case "--help", "-h":
                print(usage)
                exit(0)
            case "--filter":
                let next = args.index(after: index)
                guard next < args.endIndex else { throw CLIError.missingValue(arg) }
                options.filters.append(args[next])
                index = next
            default:
                if arg.hasPrefix("--filter=") {
                    options.filters.append(String(arg.dropFirst("--filter=".count)))
                } else {
                    throw CLIError.unknownOption(arg)
                }
            }
            index = args.index(after: index)
        }
        return options
    }
}

func matchesFilter(_ suite: String, _ name: String, _ filters: [String]) -> Bool {
    if filters.allSatisfy({ $0.isEmpty }) { return true }
    let target = "\(suite) › \(name)".lowercased()
    return filters.contains { !$0.isEmpty && target.contains($0.lowercased()) }
}

typealias ProofCase = (name: String, body: @Sendable () -> Void)

protocol ProofSuite {
    static var suiteName: String { get }
    static var cases: [ProofCase] { get }
}

@main
struct ProofsMain {
    static func main() {
        let options: CLIOptions
        do {
            options = try CLIOptions.parse(Array(CommandLine.arguments.dropFirst()))
        } catch {
            eprint("Proofs: \(error)\n\n\(CLIOptions.usage)\n")
            exit(2)
        }
        let useColor: Bool = {
            if options.noColor { return false }
            if getenv("NO_COLOR") != nil { return false }
            return isatty(STDOUT_FILENO) != 0
        }()
        let logger = Logger(useColor: useColor, verbose: options.verbose)
        let suites: [any ProofSuite.Type] = [
            PoolVerification.self,
            InlineStringVerification.self,
            HashVerification.self,
            EndianVerification.self,
            AlignmentVerification.self,
            AlignmentSATVerification.self,
            GenerationalVerification.self,
            GrowthVerification.self,
            LineSequenceVerification.self,
            BufferedReaderVerification.self,
            ReactorMaskVerification.self,
            IOVerification.self,
            ErrnoVerification.self,
            VirtualIOVerification.self,
            BackendVerification.self,
            SPSCVerification.self,
        ]
        let selected: [(suite: String, proof: ProofCase)] = suites.flatMap { suite in
            suite.cases.filter { matchesFilter(suite.suiteName, $0.name, options.filters) }.map {
                (suite.suiteName, $0)
            }
        }
        if options.list {
            for item in selected {
                print("\(logger.accent(item.suite)) › \(item.proof.name)")
            }
            return
        }
        guard !selected.isEmpty else {
            print(logger.warn("No proofs match filter '\(options.filters.joined(separator: " "))'"))
            return
        }
        let run = ProofRun.shared
        run.configure(logger: logger, compact: options.compact)
        if !options.compact {
            print(logger.strong("Running \(selected.count) proofs"))
        }
        outer: for item in selected {
            run.beginProof(item.suite, item.proof.name)
            item.proof.body()
            if run.endProof(), options.failFast {
                break outer
            }
        }
        exit(run.finish(noFail: options.noFail))
    }
}

final class ProofRun: @unchecked Sendable {
    struct Outcome: Sendable {
        let name: String
        let failed: Bool
        let messages: [String]
        let milliseconds: Int
    }

    static let shared = ProofRun()

    private var logger = Logger(useColor: true, verbose: false)
    private var compact = false
    private var outcomes: [Outcome] = []
    private var pendingMessages: [String] = []
    private var currentName = ""
    private var currentFailed = false
    private var proofStart = ContinuousClock().now
    private var totalStart = ContinuousClock().now

    private init() {}

    static func milliseconds(from start: ContinuousClock.Instant, to end: ContinuousClock.Instant) -> Int {
        let components = start.duration(to: end).components
        return Int(components.seconds) * 1000 + Int(components.attoseconds / 1_000_000_000_000_000)
    }

    func configure(logger: Logger, compact: Bool) {
        self.logger = logger
        self.compact = compact
        totalStart = ContinuousClock().now
    }

    func beginProof(_ suite: String, _ name: String) {
        currentName = "\(suite) › \(name)"
        currentFailed = false
        pendingMessages = []
        proofStart = ContinuousClock().now
    }

    func fail(_ message: String, detail: String? = nil) {
        currentFailed = true
        var entry = message
        if let detail {
            entry += "\n" + detail.split(separator: "\n").map { "    \($0)" }.joined(separator: "\n")
        }
        pendingMessages.append(entry)
        if !compact {
            print("  " + logger.fail("FAIL: " + entry))
        }
    }

    @discardableResult
    func endProof() -> Bool {
        let elapsed = ProofRun.milliseconds(from: proofStart, to: ContinuousClock().now)
        outcomes.append(
            Outcome(name: currentName, failed: currentFailed, messages: pendingMessages, milliseconds: elapsed))
        if compact {
            print(currentFailed ? logger.fail("F") : logger.pass("."), terminator: "")
        } else {
            let mark = currentFailed ? logger.fail("✗") : logger.pass("✓")
            print("\(mark) \(currentName) \(logger.faint("(\(elapsed)ms)"))")
        }
        return currentFailed
    }

    func finish(noFail: Bool) -> Int32 {
        let totalMs = ProofRun.milliseconds(from: totalStart, to: ContinuousClock().now)
        if compact {
            print("")
            for outcome in outcomes where outcome.failed {
                print("\(logger.fail("✗")) \(outcome.name)")
                for message in outcome.messages {
                    print("  " + logger.fail("FAIL: \(message)"))
                }
            }
        }
        if logger.verbose {
            print(logger.faint("slowest proofs:"))
            for outcome in outcomes.sorted(by: { $0.milliseconds > $1.milliseconds }).prefix(3) {
                print(logger.faint("  \(outcome.milliseconds)ms \(outcome.name)"))
            }
        }
        let failed = outcomes.filter { $0.failed }.count
        if failed == 0 {
            print(logger.pass("All \(outcomes.count) proofs passed (\(totalMs)ms)"))
        } else {
            print(logger.fail("\(failed) of \(outcomes.count) proofs failed (\(totalMs)ms)"))
        }
        if failed > 0, !noFail {
            return 1
        }
        return 0
    }
}
