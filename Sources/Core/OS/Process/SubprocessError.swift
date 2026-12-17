#if Process
    #if !Embedded

        // Sources/Core/OS/Process/Error.swift

        /// An error thrown by a subprocess operation.
        ///
        /// Direct analog to `swift-subprocess`'s `SubprocessError`.
        public struct SubprocessError: Swift.Error, Sendable, Hashable {
            /// The error code for this error.
            public let code: Self.Code
            /// The underlying IO or system error that caused this failure, if available.
            public let underlyingError: IO.Error?
            /// Additional context or reason for this failure.
            public let reason: String?
            /// The configured output limit, when `code == .outputLimitExceeded`.
            /// Upstream carries this in its error context; without it the limit
            /// is only visible inside the human-readable reason string.
            public let limit: Int?

            public init(code: Self.Code, underlyingError: IO.Error? = nil, reason: String? = nil, limit: Int? = nil) {
                self.code = code
                self.underlyingError = underlyingError
                self.reason = reason
                self.limit = limit
            }
        }

        public typealias ProcessError = SubprocessError

        extension SubprocessError {
            /// An error code identifying the nature of the process failure.
            public struct Code: Hashable, Sendable {
                public enum Storage: Int, Hashable, Sendable {
                    // Spawn
                    case spawnFailed
                    case executableNotFound
                    case failedToChangeWorkingDirectory
                    case failedToMonitorProcess

                    // IO
                    case failedToReadFromSubprocess
                    case failedToWriteToSubprocess
                    case outputLimitExceeded
                    case asyncIOFailed

                    // Process Control
                    case processControlFailed
                }

                public let storage: Storage

                public init(_ storage: Storage) {
                    self.storage = storage
                }
            }
        }

        extension SubprocessError.Code {
            /// The process failed to launch.
            public static var spawnFailed: Self { .init(.spawnFailed) }
            /// The executable couldn't be found or run.
            public static var executableNotFound: Self { .init(.executableNotFound) }
            /// The working directory couldn't be set because it's invalid or inaccessible.
            public static var failedToChangeWorkingDirectory: Self { .init(.failedToChangeWorkingDirectory) }
            /// Subprocess couldn't monitor the process's exit status.
            public static var failedToMonitorProcess: Self { .init(.failedToMonitorProcess) }

            /// Subprocess couldn't read the process's output.
            public static var failedToReadFromSubprocess: Self { .init(.failedToReadFromSubprocess) }
            /// Subprocess couldn't write to the process's standard input.
            public static var failedToWriteToSubprocess: Self { .init(.failedToWriteToSubprocess) }
            /// The process produced more output than the configured limit allows.
            public static var outputLimitExceeded: Self { .init(.outputLimitExceeded) }
            /// A platform-specific asynchronous I/O operation failed.
            public static var asyncIOFailed: Self { .init(.asyncIOFailed) }

            /// Subprocess couldn't control the process, for example by sending a signal or terminating it.
            public static var processControlFailed: Self { .init(.processControlFailed) }
        }

        extension SubprocessError: CustomStringConvertible {
            public var description: String {
                var msg: String
                switch code.storage {
                case .spawnFailed:
                    msg = "Failed to launch child process"
                case .executableNotFound:
                    msg = "Executable not found"
                case .failedToChangeWorkingDirectory:
                    msg = "Failed to change working directory"
                case .failedToMonitorProcess:
                    msg = "Failed to monitor process exit status"
                case .failedToReadFromSubprocess:
                    msg = "Failed to read from child process"
                case .failedToWriteToSubprocess:
                    msg = "Failed to write to child process"
                case .outputLimitExceeded:
                    msg = "Output limit exceeded"
                case .asyncIOFailed:
                    msg = "Asynchronous IO failed"
                case .processControlFailed:
                    msg = "Process control operation failed"
                }
                if let reason {
                    msg += ": \(reason)"
                }
                if let underlyingError {
                    msg += " (underlying error: \(underlyingError))"
                }
                return msg
            }
        }

    #endif

#endif
