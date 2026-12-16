#if Process
    // Sources/Core/OS/Process/Capture.swift — thin spawn-and-capture over runSync.
    //
    // `Subprocess.capture` + `CollectedOutput`: the shared shape promoted from
    // Dugite's CoreExtension (identical contract except signal mapping, which
    // follows the shell convention — 128 + signal — per the stdlib plan).
    //
    // Verbs live on the `Subprocess` namespace (like `runSync`); the result noun
    // stays top-level (like `SyncExecutionResult` / `TerminationStatus`).

    /// Collected child result: exit code plus captured byte outputs.
    ///
    /// `exitCode` is nil only when the child never ran (empty command).
    /// Termination by signal maps to 128 + signal number (shell convention),
    /// matching `runProgramInheritingIO`-style reporting and yt-local's
    /// `runCapture` — NOT Dugite's raw-signal `CollectedOutput`, which this
    /// supersedes (no Dugite test pins the raw mapping; verified by grep).
    public struct CollectedOutput: Sendable {
        public let exitCode: Int32?
        public let stdout: [UInt8]
        public let stderr: [UInt8]

        public init(exitCode: Int32?, stdout: [UInt8], stderr: [UInt8]) {
            self.exitCode = exitCode
            self.stdout = stdout
            self.stderr = stderr
        }

        public var utf8Out: String { String(decoding: stdout, as: UTF8.self) }
        public var utf8Err: String { String(decoding: stderr, as: UTF8.self) }
        public var succeeded: Bool { exitCode == 0 }
    }

    #if !Embedded
        extension Subprocess {
            #if Terminal
                /// Display length cap for echoed commands. Long pipelines stay readable
                /// in logs; the cap counts CELLS so CJK arguments don't overflow it.
                public static func summarizeCommand(_ cmd: [String], maxLength: Int = 240) -> String {
                    let joined = cmd.joined(separator: " ")
                    guard maxLength > 0, Terminal.cellWidth(joined) > maxLength else {
                        return maxLength <= 0 ? "" : joined
                    }
                    // Reserve one cell for the ellipsis; truncateToWidth never splits a
                    // scalar, so the result is always valid text.
                    return Terminal.truncateToWidth(joined, width: maxLength - 1) + "…"
                }
            #endif

            /// Build a `Configuration` for `exe` (bare name resolves via PATH, or an
            /// explicit path) with arguments. Single spawn choke point.
            public static func processConfiguration(
                _ cmd: [String], workdir: String? = nil, env: [String: String]? = nil
            ) -> Configuration? {
                guard let first = cmd.first else { return nil }
                let exe: Executable = first.contains("/") ? .path(first) : .name(first)
                return Configuration(
                    executable: exe,
                    arguments: Arguments(Array(cmd.dropFirst())),
                    environment: env.map { Environment.inherit($0) } ?? .inherit,
                    workingDirectory: workdir
                )
            }

            /// Run to completion, capturing piped stdout/stderr. Truncates each stream
            /// at `maxOutputBytes` (Core default 128 KiB, same as `runSync`).
            public static func capture(
                _ cmd: [String],
                workdir: String? = nil,
                env: [String: String]? = nil,
                maxOutputBytes: Int = 128 * 1_024
            ) throws(IO.Error) -> CollectedOutput {
                guard let config = processConfiguration(cmd, workdir: workdir, env: env) else {
                    return CollectedOutput(exitCode: nil, stdout: [], stderr: [])
                }
                let result = try runSync(config, maxOutputBytes: maxOutputBytes)
                let code: Int32
                switch result.terminationStatus {
                case .exited(let c):
                    code = c
                case .signaled(let s):
                    code = 128 + s
                }
                return CollectedOutput(exitCode: code, stdout: result.standardOutput, stderr: result.standardError)
            }
        }
    #endif

#endif
