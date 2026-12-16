#if Process
    // Sources/Core/OS/Process/Configuration.swift

    #if !Embedded

        import CoreCxx

        #if canImport(Darwin)
            public import Darwin
        #elseif canImport(Glibc)
            public import Glibc
        #elseif canImport(Musl)
            public import Musl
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

        extension TerminationStatus {
            /// Decodes a raw `waitpid` status word (WIFEXITED / WIFSIGNALED).
            /// Single shared decoder for `ChildProcess.wait()` and
            /// `Execution.teardown()` so the two reaping sites cannot drift.
            @inlinable
            internal init(rawWaitStatus: Int32) {
                if (rawWaitStatus & 0x7F) == 0 {
                    self = .exited((rawWaitStatus >> 8) & 0xFF)
                } else {
                    self = .signaled(rawWaitStatus & 0x7F)
                }
            }
        }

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
            public static var interrupt: Self { .init(rawValue: SIGINT) }
            /// Quit signal (SIGQUIT).
            public static var quit: Self { .init(rawValue: SIGQUIT) }
            /// Kill signal (SIGKILL), uncatchable termination.
            public static var kill: Self { .init(rawValue: SIGKILL) }
            /// User defined signal 1 (SIGUSR1).
            public static var userDefinedOne: Self { .init(rawValue: SIGUSR1) }
            public static var userDefined1: Self { .userDefinedOne }
            /// User defined signal 2 (SIGUSR2).
            public static var userDefinedTwo: Self { .init(rawValue: SIGUSR2) }
            public static var userDefined2: Self { .userDefinedTwo }
            /// Terminate signal (SIGTERM), graceful termination request.
            public static var terminate: Self { .init(rawValue: SIGTERM) }
            /// Stop signal (SIGSTOP), pauses process.
            public static var suspend: Self { .init(rawValue: SIGSTOP) }
            public static var stop: Self { .suspend }
            /// Continue signal (SIGCONT), resumes a paused process.
            public static var resume: Self { .init(rawValue: SIGCONT) }
            public static var continueProcess: Self { .resume }
            /// Terminal hangup (SIGHUP).
            public static var terminalClosed: Self { .init(rawValue: SIGHUP) }
            /// Alarm clock signal (SIGALRM).
            public static var alarm: Self { .init(rawValue: SIGALRM) }
            /// Window resize signal (SIGWINCH).
            public static var windowSizeChange: Self { .init(rawValue: SIGWINCH) }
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
            public static func name(_ executableName: StringSpan) -> Self {
                .init(_config: .executable(executableName.toString()))
            }

            /// Locates the executable by name via system `PATH`.
            @_disfavoredOverload
            public static func name(_ executableName: String) -> Self {
                .init(_config: .executable(executableName))
            }

            /// Locates the executable by PathSpan.
            public static func path(_ pathSpan: PathSpan) -> Self {
                .init(_config: .path(pathSpan.toString()))
            }

            /// Locates the executable by full or relative file path.
            @_disfavoredOverload
            public static func path(_ filePath: String) -> Self {
                .init(_config: .path(filePath))
            }

            /// Convenience alias for `.path(pathSpan)`.
            public static func at(_ pathSpan: PathSpan) -> Self {
                .path(pathSpan)
            }

            /// Convenience alias for `.path(filePath)`.
            @_disfavoredOverload
            public static func at(_ filePath: String) -> Self {
                .path(filePath)
            }

            /// Resolves the full executable path using the environment provided.
            public func resolveExecutablePath(in environment: Environment) throws(SubprocessError) -> String {
                if case .path(let path) = storage { return path }
                return try resolveExecutablePath(withPathValue: environment.pathValue())
            }

            /// System default search directories used when `PATH` is unset.
            @diagnose(
                ReturnTypeImplicitCopy, as: ignored, reason: "Cold configuration snapshot; owned copy is the point")
            public static var defaultSearchPaths: [String] {
                ["/usr/bin", "/bin", "/usr/sbin", "/sbin", "/usr/local/bin", "/opt/homebrew/bin"]
            }

            /// Splits a `PATH` value into candidate directories, preserving order,
            /// dropping duplicates and empty entries, and skipping non-absolute
            /// (relative) entries — which can never be valid search roots.
            /// A nil or empty value falls back to `defaultSearchPaths`.
            @diagnose(
                ReturnTypeImplicitCopy, as: ignored, reason: "Cold configuration snapshot; owned copy is the point")
            public static func possibleExecutablePaths(in pathValue: String?) -> [String] {
                guard let pathValue, !pathValue.isEmpty else {
                    return defaultSearchPaths
                }
                var dirs: [String] = []
                var seen = Set<String>()
                for entry in pathValue.split(separator: ":", omittingEmptySubsequences: true).map(String.init) {
                    guard entry.hasPrefix("/"), seen.insert(entry).inserted else { continue }
                    dirs.append(entry)
                }
                return dirs
            }

            /// Resolves the executable path against the given environment `PATH`.
            public func resolveExecutablePath(
                in environment: Environment,
                preparation: ProcessPreparation
            ) throws(SubprocessError) -> String {
                if case .path(let path) = storage { return path }
                let effectiveEnvironment = try preparation.environment(environment)
                return try resolveExecutablePath(
                    withPathValue: effectiveEnvironment.pathValue(fallbackPathValue: preparation.fallbackPathValue),
                    executableProbe: preparation.executableProbe
                )
            }

            public func resolveExecutablePath(
                withPathValue pathValue: String?,
                executableProbe: (@Sendable (String) -> Bool)? = nil
            ) throws(SubprocessError) -> String {
                switch storage {
                case .executable(let executableName):
                    if executableName.contains("/") {
                        throw SubprocessError(
                            code: .spawnFailed,
                            underlyingError: nil,
                            reason: "Executable name '\(executableName)' must not contain path separators"
                        )
                    }
                    var pathBuf = PathBuffer<1_024>()

                    func checkCandidate(dirBytes: UnsafeBufferPointer<UInt8>) -> String? {
                        pathBuf.removeAll()
                        guard pathBuf.tryAppendSpan(StringSpan(Span(_unsafeElements: dirBytes))) else { return nil }
                        if pathBuf.byteCount > 0,
                            pathBuf.toPathSpan().asStringSpan()[pathBuf.byteCount - 1] != UInt8(ascii: "/") {
                            _ = pathBuf.tryAppendByte(UInt8(ascii: "/"))
                        }
                        var exec = executableName
                        let ok = exec.withUTF8 { execBytes in
                            pathBuf.tryAppendSpan(StringSpan(Span(_unsafeElements: execBytes)))
                        }
                        guard ok else { return nil }

                        let exists: Bool
                        if let executableProbe {
                            exists = executableProbe(pathBuf.toString())
                        } else {
                            exists = pathBuf.withCString { HostProcessEnvironment.isExecutable($0) }
                        }
                        if exists {
                            return pathBuf.toString()
                        }
                        return nil
                    }

                    for dir in Self.possibleExecutablePaths(in: pathValue) {
                        var matched: String?
                        var dirString = dir
                        dirString.withUTF8 { utf8 in
                            matched = checkCandidate(
                                dirBytes: UnsafeBufferPointer(start: utf8.baseAddress, count: utf8.count))
                        }
                        if let matched { return matched }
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

            public enum Element: Sendable, Hashable {
                case string(String)
                case rawBytes([UInt8])

                public var count: Int {
                    switch self {
                    case .string(let s): return s.utf8.count
                    case .rawBytes(let b): return b.count
                    }
                }

                public func withUnsafeBytes<R, E: Error>(_ body: (UnsafeRawBufferPointer) throws(E) -> R) rethrows -> R {
                    switch self {
                    case .string(let s):
                        if let result = try s.utf8.withContiguousStorageIfAvailable({ raw in
                            try body(UnsafeRawBufferPointer(raw))
                        }) {
                            return result
                        }
                        return try Array(s.utf8).withUnsafeBytes(body)
                    case .rawBytes(let b):
                        return try b.withUnsafeBytes(body)
                    }
                }
            }

            public var elements: [Element]
            public var executablePathOverride: Element?

            public init(arrayLiteral elements: String...) {
                self.elements = elements.map { .string($0) }
                self.executablePathOverride = nil
            }

            public init(_ array: [String]) {
                self.elements = array.map { .string($0) }
                self.executablePathOverride = nil
            }

            public init(executablePathOverride: String?, remainingValues: [String]) {
                self.elements = remainingValues.map { .string($0) }
                self.executablePathOverride = executablePathOverride.map { .string($0) }
            }

            public init(_ array: [[UInt8]]) {
                self.elements = array.map { .rawBytes($0) }
                self.executablePathOverride = nil
            }

            public init(executablePathOverride: [UInt8]?, remainingValues: [[UInt8]]) {
                self.elements = remainingValues.map { .rawBytes($0) }
                self.executablePathOverride = executablePathOverride.map { .rawBytes($0) }
            }

            public init(reservingCapacity capacity: Int) {
                self.elements = []
                self.elements.reserveCapacity(capacity)
                self.executablePathOverride = nil
            }

            public init(copying span: borrowing Span<UInt8>) {
                self.init(reservingCapacity: 1)
                append(span)
            }

            public init(copying span: borrowing ByteSpan) {
                self.init(reservingCapacity: 1)
                append(span)
            }

            public init(copying span: borrowing StringSpan) {
                self.init(reservingCapacity: 1)
                append(span)
            }

            public mutating func reserveCapacity(_ minimumCapacity: Int) {
                elements.reserveCapacity(minimumCapacity)
            }

            public mutating func append(_ span: borrowing Span<UInt8>) {
                span.withUnsafeBufferPointer { buf in
                    var bytes = [UInt8]()
                    bytes.reserveCapacity(buf.count)
                    bytes.append(contentsOf: buf)
                    elements.append(.rawBytes(bytes))
                }
            }

            public mutating func append(_ span: borrowing ByteSpan) {
                append(span.asSpan())
            }

            public mutating func append(_ span: borrowing StringSpan) {
                append(span.asSpan())
            }

            public mutating func setExecutablePathOverride(_ span: borrowing Span<UInt8>) {
                span.withUnsafeBufferPointer { buf in
                    var bytes = [UInt8]()
                    bytes.reserveCapacity(buf.count)
                    bytes.append(contentsOf: buf)
                    executablePathOverride = .rawBytes(bytes)
                }
            }

            public mutating func setExecutablePathOverride(_ span: borrowing ByteSpan) {
                setExecutablePathOverride(span.asSpan())
            }

            public mutating func setExecutablePathOverride(_ span: borrowing StringSpan) {
                setExecutablePathOverride(span.asSpan())
            }

            @diagnose(
                ReturnTypeImplicitCopy, as: ignored, reason: "Cold configuration snapshot; owned copy is the point")
            public var storage: [String] {
                elements.map {
                    switch $0 {
                    case .string(let s): return s
                    case .rawBytes(let b): return String(decoding: b, as: UTF8.self)
                    }
                }
            }

            public var count: Int { elements.count }
            public var isEmpty: Bool { elements.isEmpty }
        }

        extension Arguments: CustomStringConvertible {
            public var description: String {
                storage.description
            }
        }

        // MARK: - Environment

        /// A set of environment variables to use when running the subprocess.
        public struct Environment: Sendable, Hashable {
            public struct Key: Hashable, Sendable, ExpressibleByStringLiteral, CustomStringConvertible, Comparable,
                Codable,
                LosslessStringConvertible {
                public let rawValue: String

                public init(_ rawValue: String) {
                    self.rawValue = rawValue
                }

                public init(stringLiteral value: String) {
                    self.rawValue = value
                }

                public init?(rawValue: String) {
                    self.rawValue = rawValue
                }

                public var description: String { rawValue }

                public static func < (lhs: Self, rhs: Self) -> Bool {
                    lhs.rawValue < rhs.rawValue
                }

                public static let path: Self = "PATH"
            }

            public enum Config: Sendable, Hashable {
                case inherit([Key: String?])
                case custom([Key: String])
                case rawBytes([[UInt8]])
            }

            public let config: Config

            private init(config: Config) {
                self.config = config
            }

            /// Validates keys and values against POSIX rules, mirroring
            /// swift-subprocess with identical reason strings: keys must not contain
            /// `=` or NUL and must not begin with a digit; values must not contain
            /// NUL; raw entries must contain `=` (a single trailing NUL terminator
            /// is allowed and stripped before checking).
            func validate() throws(SubprocessError) {
                func validateKey(_ key: Key) throws(SubprocessError) {
                    let keyBytes = key.rawValue.utf8
                    if keyBytes.contains(where: { $0 == UInt8(ascii: "=") || $0 == 0 }) {
                        throw SubprocessError(
                            code: .spawnFailed, underlyingError: nil,
                            reason: "Environment key '\(key)' must not contain '=' or null bytes.")
                    }
                    if let first = keyBytes.first, (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(first) {
                        throw SubprocessError(
                            code: .spawnFailed, underlyingError: nil,
                            reason: "Environment key '\(key)' must not begin with a digit.")
                    }
                }

                func validateValue(_ value: String) throws(SubprocessError) {
                    if value.utf8.contains(0) {
                        throw SubprocessError(
                            code: .spawnFailed, underlyingError: nil,
                            reason: "Environment value '\(value)' must not contain null bytes.")
                    }
                }

                switch config {
                case .inherit(let overrides):
                    for (key, value) in overrides {
                        try validateKey(key)
                        if let value {
                            try validateValue(value)
                        }
                    }
                case .custom(let dict):
                    for (key, value) in dict {
                        try validateKey(key)
                        try validateValue(value)
                    }
                case .rawBytes(let entries):
                    for entry in entries {
                        try entry.withUnsafeBufferPointer { buf throws(SubprocessError) in
                            try Self.validateRawEntry(buf)
                        }
                    }
                }
            }

            /// Validates one raw `KEY=VALUE` byte view (shared with vector spawn,
            /// whose entries are blob ranges — no copy needed).
            static func validateRawEntry(_ entry: UnsafeBufferPointer<UInt8>) throws(SubprocessError) {
                let nul = UInt8(ascii: "\0")
                let equals = UInt8(ascii: "=")
                let digit0 = UInt8(ascii: "0")
                let digit9 = UInt8(ascii: "9")
                var bytes = entry[...]
                if bytes.last == nul {
                    bytes = bytes.dropLast()
                }
                if bytes.contains(nul) {
                    throw SubprocessError(
                        code: .spawnFailed, underlyingError: nil,
                        reason:
                            "Environment entry '\(String(decoding: bytes, as: UTF8.self))' must not contain null bytes."
                    )
                }
                guard let equalsIndex = bytes.firstIndex(of: equals) else {
                    throw SubprocessError(
                        code: .spawnFailed, underlyingError: nil,
                        reason: "Environment entry '\(String(decoding: bytes, as: UTF8.self))' must contain '='.")
                }
                let keyBytes = bytes[bytes.startIndex..<equalsIndex]
                if let first = keyBytes.first, (digit0...digit9).contains(first) {
                    throw SubprocessError(
                        code: .spawnFailed, underlyingError: nil,
                        reason:
                            "Environment key '\(String(decoding: keyBytes, as: UTF8.self))' must not begin with a digit."
                    )
                }
            }

            /// Inherits the environment from the current process.
            public static var inherit: Self {
                .init(config: .inherit([:]))
            }

            /// Inherits the environment from the current process with overrides.
            ///
            /// A `nil` value removes the variable for the child. This is the
            /// favored overload (it mirrors upstream swift-subprocess, which offers
            /// only this shape): a bare dictionary literal such as `["A": "b"]`
            /// is ambiguous with the `String`-keyed convenience below, so annotate
            /// the literal (`as [Key: String?]`) or the binding at the call site.
            public static func inherit(_ overrides: [Key: String?]) -> Self {
                .init(config: .inherit(overrides))
            }

            /// Inherits the environment from the current process with String overrides.
            ///
            /// Convenience over the favored `[Key: String?]` overload (removal is
            /// inexpressible here — use the favored spelling with `nil` values to
            /// unset). Annotate ambiguous literals explicitly; both spellings pack
            /// identically (locked by `EnvOverloadAgreementTests`).
            @_disfavoredOverload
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
            @_disfavoredOverload
            public static func custom(_ values: [String: String]) -> Self {
                var dict: [Key: String] = [:]
                for (k, v) in values {
                    dict[Key(k)] = v
                }
                return .init(config: .custom(dict))
            }

            /// Creates an environment with custom variables as raw bytes.
            public static func custom(_ rawValues: [[UInt8]]) -> Self {
                .init(config: .rawBytes(rawValues))
            }

            /// Returns an updated environment with the given overrides applied.
            @diagnose(
                ReturnTypeImplicitCopy, as: ignored,
                reason: "Small local key-prefix table; clarity over micro-optimizing a cold merge path")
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
                case .rawBytes(var rawBytesArray):
                    let overriddenKeys = newValue.keys.map { Array("\($0.rawValue)=".utf8) }
                    rawBytesArray.removeAll { entry in
                        overriddenKeys.contains { prefix in
                            entry.starts(with: prefix)
                        }
                    }
                    for (key, value) in newValue {
                        if let value {
                            rawBytesArray.append(Array("\(key.rawValue)=\(value)".utf8))
                        }
                    }
                    return .init(config: .rawBytes(rawBytesArray))
                }
            }

            public func pathValue(fallbackPathValue: String?) -> String? {
                switch config {
                case .inherit(let overrides):
                    return overrides[.path].flatMap(\.self) ?? fallbackPathValue
                case .custom(let values):
                    return values[.path] ?? fallbackPathValue
                case .rawBytes(let entries):
                    for entry in entries where entry.starts(with: [80, 65, 84, 72, 61]) {
                        var value = entry.dropFirst(5)
                        if value.last == 0 { value = value.dropLast() }
                        return String(decoding: value, as: UTF8.self)
                    }
                    return fallbackPathValue
                }
            }

            /// Resolves the PATH value for executable searches.
            public func pathValue() -> String? {
                pathValue(fallbackPathValue: nil) ?? HostProcessEnvironment.pathValue()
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
                @diagnose(
                    UntypedThrows, as: ignored,
                    reason: "Stored heterogeneous spawn hook; cannot genericize the owning config")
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
            /// Optional allocator override for spawn packing and output staging.
            /// When set, config-taking `run`/`runSync`/`spawn` use it instead of
            /// their explicit `allocator` parameter. The handle must outlive the
            /// configuration and every run made from it (same contract as
            /// `Arena.withAllocator`); `nil` (default) keeps current behavior.
            public var allocator: Allocator?
            public var preparation: ProcessPreparation?

            public init(
                executable: Executable,
                arguments: Arguments = [],
                environment: Environment = .inherit,
                workingDirectory: String? = nil,
                platformOptions: PlatformOptions = PlatformOptions(),
                allocator: Allocator? = nil,
                preparation: ProcessPreparation? = nil
            ) {
                self.executable = executable
                self.arguments = arguments
                self.environment = environment
                self.workingDirectory = workingDirectory
                self.platformOptions = platformOptions
                self.allocator = allocator
                self.preparation = preparation
            }

            /// Creates a configuration with a span-typed working directory.
            ///
            /// `PathSpan` is non-escapable and cannot be stored, so it is resolved to
            /// an owned `String` immediately (mirroring `Executable.at(PathSpan)`).
            /// Hosted-only like all `String`-forming span escapes.
            public init(
                executable: Executable,
                arguments: Arguments = [],
                environment: Environment = .inherit,
                workingDirectory: borrowing PathSpan,
                platformOptions: PlatformOptions = PlatformOptions(),
                allocator: Allocator? = nil,
                preparation: ProcessPreparation? = nil
            ) {
                self.init(
                    executable: executable,
                    arguments: arguments,
                    environment: environment,
                    workingDirectory: workingDirectory.toString(),
                    platformOptions: platformOptions,
                    allocator: allocator,
                    preparation: preparation
                )
            }

            /// Creates a configuration with an owned inline-buffer working directory.
            ///
            /// Unlike `PathSpan`, `PathBuffer` is `Copyable` and crosses suspension
            /// points, so this is the span-flavored spelling for async code. Stored
            /// as an owned `String`; hosted-only like all `String`-forming escapes.
            public init<let N: Int>(
                executable: Executable,
                arguments: Arguments = [],
                environment: Environment = .inherit,
                workingDirectory: PathBuffer<N>,
                platformOptions: PlatformOptions = PlatformOptions(),
                allocator: Allocator? = nil,
                preparation: ProcessPreparation? = nil
            ) {
                self.init(
                    executable: executable,
                    arguments: arguments,
                    environment: environment,
                    workingDirectory: workingDirectory.toString(),
                    platformOptions: platformOptions,
                    allocator: allocator,
                    preparation: preparation
                )
            }

            /// Resolves the staging allocator for config-taking `run`/`runSync`/`spawn`:
            /// an explicit `Configuration.allocator` wins over the parameter (which cannot
            /// distinguish "passed" from "defaulted" — `Allocator` is not `Equatable` and
            /// `.default` is mutable).
            @inlinable
            public func effectiveAllocator(_ explicit: Allocator) -> Allocator {
                allocator ?? explicit
            }
        }
    #endif

#endif
