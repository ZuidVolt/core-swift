#if Process
    // Sources/Core/OS/Process/Result.swift

    #if !Embedded

        import CoreCxx

        // MARK: - SyncExecutionResult (Shared & Embedded)

        /// The result of running a subprocess synchronously.
        public struct SyncExecutionResult: Sendable, Hashable {
            /// The process ID of the reaped child process.
            public let processIdentifier: Int32
            /// The exit status of the child process.
            public let terminationStatus: TerminationStatus
            /// Captured standard output bytes.
            public let standardOutput: [UInt8]
            /// Captured standard error bytes.
            public let standardError: [UInt8]

            public init(
                processIdentifier: Int32,
                terminationStatus: TerminationStatus,
                standardOutput: [UInt8] = [],
                standardError: [UInt8] = []
            ) {
                self.processIdentifier = processIdentifier
                self.terminationStatus = terminationStatus
                self.standardOutput = standardOutput
                self.standardError = standardError
            }

            /// Standard output decoded as a UTF-8 string.
            public var utf8Output: String {
                String(decoding: standardOutput, as: UTF8.self)
            }

            /// Standard error decoded as a UTF-8 string.
            public var utf8Error: String {
                String(decoding: standardError, as: UTF8.self)
            }

            /// Convenience alias for `terminationStatus`.
            public var status: TerminationStatus {
                terminationStatus
            }
        }

        /// The result of running a subprocess synchronously with line streaming.
        ///
        /// Unlike `SyncExecutionResult`, output is delivered incrementally to
        /// the `onOutputLine`/`onErrorLine` callbacks during the run instead of
        /// being staged — only the reaped identity is returned.
        public struct SyncStreamedResult: Sendable, Hashable {
            /// The process ID of the reaped child process.
            public let processIdentifier: Int32
            /// The exit status of the child process.
            public let terminationStatus: TerminationStatus

            public init(
                processIdentifier: Int32,
                terminationStatus: TerminationStatus
            ) {
                self.processIdentifier = processIdentifier
                self.terminationStatus = terminationStatus
            }

            /// Convenience alias for `terminationStatus`.
            public var status: TerminationStatus {
                terminationStatus
            }
        }

        // MARK: - ExecutionResult (#if !Embedded)

        #if !Embedded

            /// The result of running a subprocess asynchronously.
            ///
            /// Direct analog to `swift-subprocess`'s `ExecutionResult`.
            public struct ExecutionResult<
                ClosureResult: Sendable & ~Copyable,
                Output: OutputProtocol,
                Error: OutputProtocol
            >: Sendable, ~Copyable {
                /// The process identifier of the subprocess.
                public let processIdentifier: Int32
                /// The termination status of the subprocess.
                public let terminationStatus: TerminationStatus

                /// The collected standard output of the subprocess.
                public let standardOutput: Output.OutputType
                /// The collected standard error of the subprocess.
                public let standardError: Error.OutputType

                /// The value returned by the body closure passed to `run`.
                public let closureResult: ClosureResult

                /// Convenience alias for `terminationStatus`.
                public var status: TerminationStatus {
                    terminationStatus
                }

                public init(
                    processIdentifier: Int32,
                    terminationStatus: TerminationStatus,
                    closureResult: consuming ClosureResult,
                    standardOutput: Output.OutputType,
                    standardError: Error.OutputType
                ) {
                    self.processIdentifier = processIdentifier
                    self.terminationStatus = terminationStatus
                    self.closureResult = closureResult
                    self.standardOutput = standardOutput
                    self.standardError = standardError
                }
            }

            extension ExecutionResult where ClosureResult: Copyable {
                /// The value returned by the body closure.
                public var value: ClosureResult {
                    closureResult
                }
            }

            extension ExecutionResult where ClosureResult: ~Copyable {
                /// Consumes this result and returns the value produced by the body closure.
                public consuming func takeClosureResult() -> ClosureResult {
                    self.closureResult
                }
            }

            extension ExecutionResult: Copyable where ClosureResult: Copyable {}

            extension ExecutionResult: Equatable
            where ClosureResult: Equatable, Output.OutputType: Equatable, Error.OutputType: Equatable {}

            extension ExecutionResult: Hashable
            where ClosureResult: Hashable, Output.OutputType: Hashable, Error.OutputType: Hashable {}

            extension ExecutionResult: CustomStringConvertible
            where Output.OutputType: CustomStringConvertible, Error.OutputType: CustomStringConvertible {
                public var description: String {
                    """
                    ExecutionResult(
                        processIdentifier: \(processIdentifier),
                        terminationStatus: \(terminationStatus),
                        standardOutput: \(standardOutput),
                        standardError: \(standardError)
                    )
                    """
                }
            }

        #endif
    #endif

#endif
