// Sources/Core/OS/Process/Configuration.swift

import CoreCxx

#if canImport(Darwin)
    public import Darwin
#elseif canImport(Glibc)
    public import Glibc
#endif

// MARK: - TerminationStatus

/// The exit status of a subprocess.
///
/// Direct analog to `swift-subprocess`'s `TerminationStatus`.
public enum TerminationStatus: Sendable, Hashable {
    public typealias Code = Int32

    /// The subprocess exited normally with the given exit code.
    case exited(Code)
    /// The subprocess terminated due to the given signal.
    case signaled(Code)

    /// A Boolean value that indicates whether the termination was successful (exit code 0).
    @inlinable
    public var isSuccess: Bool {
        switch self {
        case .exited(let code): return code == 0
        case .signaled: return false
        }
    }

    /// The exit code if the process exited normally, or `nil` if signaled.
    @inlinable
    public var exitCode: Code? {
        switch self {
        case .exited(let code): return code
        case .signaled: return nil
        }
    }

    /// The signal code if the process was killed by a signal, or `nil` if exited normally.
    @inlinable
    public var signalCode: Code? {
        switch self {
        case .exited: return nil
        case .signaled(let sig): return sig
        }
    }
}

public typealias ExitStatus = TerminationStatus

extension TerminationStatus: CustomStringConvertible {
    public var description: String {
        switch self {
        case .exited(let code): return "exited(\(code))"
        case .signaled(let sig): return "signaled(\(sig))"
        }
    }
}

// MARK: - Signal

/// Standard POSIX signals sent to a process.
public struct Signal: Hashable, Sendable {
    public let rawValue: Int32

    @inlinable
    public init(rawValue: Int32) {
        self.rawValue = rawValue
    }

    /// Interrupt signal (SIGINT).
    public static var interrupt: Self { .init(rawValue: 2) }
    /// Quit signal (SIGQUIT).
    public static var quit: Self { .init(rawValue: 3) }
    /// Kill signal (SIGKILL), uncatchable termination.
    public static var kill: Self { .init(rawValue: 9) }
    /// User defined signal 1 (SIGUSR1).
    public static var userDefinedOne: Self { .init(rawValue: 10) }
    public static var userDefined1: Self { .userDefinedOne }
    /// User defined signal 2 (SIGUSR2).
    public static var userDefinedTwo: Self { .init(rawValue: 12) }
    public static var userDefined2: Self { .userDefinedTwo }
    /// Terminate signal (SIGTERM), graceful termination request.
    public static var terminate: Self { .init(rawValue: 15) }
    /// Stop signal (SIGSTOP), pauses process.
    public static var suspend: Self { .init(rawValue: 17) }
    public static var stop: Self { .suspend }
    /// Continue signal (SIGCONT), resumes a paused process.
    public static var resume: Self { .init(rawValue: 19) }
    public static var continueProcess: Self { .resume }
    /// Terminal hangup (SIGHUP).
    public static var terminalClosed: Self { .init(rawValue: 1) }
    /// Alarm clock signal (SIGALRM).
    public static var alarm: Self { .init(rawValue: 14) }
    /// Window resize signal (SIGWINCH).
    public static var windowSizeChange: Self { .init(rawValue: 28) }
}

// MARK: - Executable

/// A description of how to locate the executable to run.
public struct Executable: Sendable, Hashable {
    public enum Storage: Sendable, Hashable {
        case executable(String)
        case path(String)
    }

    public let storage: Storage

    private init(_config: Storage) {
        self.storage = _config
    }

    /// Locates the executable by name via system `PATH`.
    public static func name(_ executableName: String) -> Self {
        .init(_config: .executable(executableName))
    }

    /// Locates the executable by full or relative file path.
    public static func path(_ filePath: String) -> Self {
        .init(_config: .path(filePath))
    }

    /// Convenience alias for `.path(filePath)`.
    public static func at(_ filePath: String) -> Self {
        .path(filePath)
    }

    /// Resolves the executable path against the given environment `PATH`.
    public func resolveExecutablePath(withPathValue pathValue: String?) throws(SubprocessError) -> String {
        switch storage {
        case .executable(let executableName):
            if executableName.contains("/") {
                return executableName
            }
            let searchDirs: [String]
            if let pathValue, !pathValue.isEmpty {
                searchDirs = pathValue.split(separator: ":").map(String.init).filter { $0.hasPrefix("/") }
            } else {
                searchDirs = ["/usr/bin", "/bin", "/usr/sbin", "/sbin", "/usr/local/bin", "/opt/homebrew/bin"]
            }

            for dir in searchDirs {
                let candidate = "\(dir)/\(executableName)"
                if candidate.withCString({ access($0, X_OK) == 0 }) {
                    return candidate
                }
            }
            throw SubprocessError(
                code: .executableNotFound,
                underlyingError: nil,
                reason: "Executable '\(executableName)' not found in search paths"
            )
        case .path(let executablePath):
            return executablePath
        }
    }
}

extension Executable: CustomStringConvertible {
    public var description: String {
        switch storage {
        case .executable(let name): return name
        case .path(let p): return p
        }
    }
}

// MARK: - Arguments

/// A collection of arguments to pass to the subprocess.
public struct Arguments: Sendable, ExpressibleByArrayLiteral, Hashable {
    public typealias ArrayLiteralElement = String

    public var storage: [String]
    public var executablePathOverride: String?

    public init(arrayLiteral elements: String...) {
        self.storage = elements
        self.executablePathOverride = nil
    }

    public init(_ array: [String]) {
        self.storage = array
        self.executablePathOverride = nil
    }

    public init(executablePathOverride: String?, remainingValues: [String]) {
        self.storage = remainingValues
        self.executablePathOverride = executablePathOverride
    }

    public var count: Int { storage.count }
    public var isEmpty: Bool { storage.isEmpty }
}

extension Arguments: CustomStringConvertible {
    public var description: String {
        storage.description
    }
}

// MARK: - Environment

/// A set of environment variables to use when running the subprocess.
public struct Environment: Sendable, Hashable {
    public struct Key: Hashable, Sendable, ExpressibleByStringLiteral, CustomStringConvertible {
        public let rawValue: String

        public init(_ rawValue: String) {
            self.rawValue = rawValue
        }

        public init(stringLiteral value: String) {
            self.rawValue = value
        }

        public var description: String { rawValue }

        public static let path: Self = "PATH"
    }

    public enum Config: Sendable, Hashable {
        case inherit([Key: String?])
        case custom([Key: String])
    }

    public let config: Config

    private init(config: Config) {
        self.config = config
    }

    /// Inherits the environment from the current process.
    public static var inherit: Self {
        .init(config: .inherit([:]))
    }

    /// Inherits the environment from the current process with overrides.
    public static func inherit(_ overrides: [Key: String?]) -> Self {
        .init(config: .inherit(overrides))
    }

    /// Inherits the environment from the current process with String overrides.
    public static func inherit(_ overrides: [String: String]) -> Self {
        var dict: [Key: String?] = [:]
        for (k, v) in overrides {
            dict[Key(k)] = v
        }
        return .init(config: .inherit(dict))
    }

    /// An empty environment.
    public static var empty: Self {
        .init(config: .custom([:]))
    }

    /// Creates an environment with custom key-value pairs.
    public static func custom(_ values: [Key: String]) -> Self {
        .init(config: .custom(values))
    }

    /// Creates an environment with custom String key-value pairs.
    public static func custom(_ values: [String: String]) -> Self {
        var dict: [Key: String] = [:]
        for (k, v) in values {
            dict[Key(k)] = v
        }
        return .init(config: .custom(dict))
    }

    /// Returns an updated environment with the given overrides applied.
    public func updating(_ newValue: [Key: String?]) -> Self {
        switch config {
        case .inherit(var overrides):
            for (k, v) in newValue { overrides[k] = v }
            return .init(config: .inherit(overrides))
        case .custom(var env):
            for (k, v) in newValue {
                if let v { env[k] = v } else { env.removeValue(forKey: k) }
            }
            return .init(config: .custom(env))
        }
    }

    /// Resolves the PATH value for executable searches.
    public func pathValue() -> String? {
        switch config {
        case .inherit(let overrides):
            if let overridden = overrides[.path] {
                return overridden
            }
            guard let cPath = getenv("PATH") else { return nil }
            return String(cString: cPath)
        case .custom(let customEnv):
            return customEnv[.path]
        }
    }
}

// MARK: - QualityOfService

/// Constants that indicate the nature and importance of work to the system.
public enum QualityOfService: Int, Sendable, Hashable {
    case userInteractive = 0x21
    case userInitiated = 0x19
    case `default` = -1
    case utility = 0x11
    case background = 0x09
}

// MARK: - TeardownStep

/// A step in a graceful shutdown sequence.
public struct TeardownStep: Sendable, Hashable {
    internal enum Storage: Sendable, Hashable {
        case sendSignal(Signal, toProcessGroup: Bool, allowedDuration: Swift.Duration)
        case gracefulShutDown(toProcessGroup: Bool, allowedDuration: Swift.Duration)
        case kill
    }
    internal var storage: Storage

    /// Sends a signal to the process and waits for the specified duration before proceeding to the next step.
    public static func send(
        signal: Signal,
        toProcessGroup: Bool = false,
        allowedDurationToNextStep: Swift.Duration
    ) -> Self {
        return Self(
            storage: .sendSignal(
                signal,
                toProcessGroup: toProcessGroup,
                allowedDuration: allowedDurationToNextStep
            )
        )
    }

    /// Sends a signal to the process and waits for the specified Core.Duration before proceeding to the next step.
    public static func send(
        signal: Signal,
        toProcessGroup: Bool = false,
        allowedDurationToNextStep: Core.Duration
    ) -> Self {
        send(
            signal: signal,
            toProcessGroup: toProcessGroup,
            allowedDurationToNextStep: Swift.Duration.nanoseconds(allowedDurationToNextStep.nanoseconds)
        )
    }

    /// Attempts a graceful shutdown, waiting for the specified duration before proceeding to the next step.
    public static func gracefulShutDown(
        toProcessGroup: Bool = false,
        allowedDurationToNextStep: Swift.Duration
    ) -> Self {
        return Self(
            storage: .gracefulShutDown(
                toProcessGroup: toProcessGroup,
                allowedDuration: allowedDurationToNextStep
            )
        )
    }

    /// Attempts a graceful shutdown, waiting for the specified Core.Duration before proceeding to the next step.
    public static func gracefulShutDown(
        toProcessGroup: Bool = false,
        allowedDurationToNextStep: Core.Duration
    ) -> Self {
        gracefulShutDown(
            toProcessGroup: toProcessGroup,
            allowedDurationToNextStep: Swift.Duration.nanoseconds(allowedDurationToNextStep.nanoseconds)
        )
    }

    /// Terminates the process immediately with SIGKILL.
    public static var kill: Self {
        return Self(storage: .kill)
    }
}

// MARK: - PlatformOptions

/// Platform-specific options for launching subprocesses.
public struct PlatformOptions: Sendable {
    public var qualityOfService: QualityOfService = .default
    public var userID: uid_t?
    public var groupID: gid_t?
    public var supplementaryGroups: [gid_t]?
    public var processGroupID: pid_t?
    public var createSession: Bool = false
    public var teardownSequence: [TeardownStep] = []
    #if canImport(Darwin)
        public var preSpawnProcessConfigurator:
            (
                @Sendable (
                    inout posix_spawnattr_t?,
                    inout posix_spawn_file_actions_t?
                ) throws -> Void
            )?
    #endif

    public init(
        qualityOfService: QualityOfService = .default,
        userID: uid_t? = nil,
        groupID: gid_t? = nil,
        supplementaryGroups: [gid_t]? = nil,
        processGroupID: pid_t? = nil,
        createSession: Bool = false,
        teardownSequence: [TeardownStep] = []
    ) {
        self.qualityOfService = qualityOfService
        self.userID = userID
        self.groupID = groupID
        self.supplementaryGroups = supplementaryGroups
        self.processGroupID = processGroupID
        self.createSession = createSession
        self.teardownSequence = teardownSequence
        #if canImport(Darwin)
            self.preSpawnProcessConfigurator = nil
        #endif
    }
}

// MARK: - Configuration

/// A collection of configuration parameters used to spawn a child process.
///
/// Unlike stream redirections, `Configuration` does not own open file handles,
/// so it is lightweight, `Copyable`, `Sendable`, and reusable.
public struct Configuration: Sendable {
    public var executable: Executable
    public var arguments: Arguments
    public var environment: Environment
    public var workingDirectory: String?
    public var platformOptions: PlatformOptions

    public init(
        executable: Executable,
        arguments: Arguments = [],
        environment: Environment = .inherit,
        workingDirectory: String? = nil,
        platformOptions: PlatformOptions = PlatformOptions()
    ) {
        self.executable = executable
        self.arguments = arguments
        self.environment = environment
        self.workingDirectory = workingDirectory
        self.platformOptions = platformOptions
    }
}
