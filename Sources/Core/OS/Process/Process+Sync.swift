// Sources/Core/OS/Process/Process+Sync.swift

import CoreCxx

extension Subprocess {
    /// Runs a process synchronously to completion, capturing standard output and standard error.
    ///
    /// This function is freestanding and fully Embedded Swift compliant, requiring no Swift
    /// Concurrency runtime, task groups, or background dispatch threads.
    ///
    /// - Parameters:
    ///   - configuration: The execution configuration (executable, arguments, environment, cwd).
    ///   - stdin: The redirection for standard input (defaults to `.null`).
    ///   - stdout: The redirection for standard output (defaults to `.pipe`).
    ///   - stderr: The redirection for standard error (defaults to `.pipe`).
    ///   - maxOutputBytes: Maximum output bytes to capture before truncating (defaults to 128 KB).
    /// - Returns: A `SyncExecutionResult` containing the exit status and captured outputs.
    public static func runSync(
        _ configuration: Configuration,
        stdin: consuming Redirection = .null,
        stdout: consuming Redirection = .pipe,
        stderr: consuming Redirection = .pipe,
        maxOutputBytes: Int = 128 * 1_024,
        allocator: Allocator = .default,
        backend: IO.Backend = FS.File.backend
    ) throws(IO.Error) -> SyncExecutionResult {
        var child = try Self.spawn(
            configuration,
            stdin: stdin,
            stdout: stdout,
            stderr: stderr,
            allocator: allocator,
            backend: backend
        )

        var outBytes: [UInt8] = []
        var errBytes: [UInt8] = []

        // Read stdout if pipe was requested
        if let out = child.takeStdout() {
            let outFd = out.release()
            defer { _ = backend.close(outFd) }
            var chunk = [UInt8](repeating: 0, count: 4_096)
            while outBytes.count < maxOutputBytes {
                let toRead = min(chunk.count, maxOutputBytes - outBytes.count)
                let n = chunk.withUnsafeMutableBytes { raw in
                    backend.read(outFd, raw.baseAddress, toRead)
                }
                if n <= 0 {
                    if n < 0 {
                        let err = IO.Error.fromErrno(backend.getErrno())
                        if err == .interrupted { continue }
                        throw err
                    }
                    break
                }
                outBytes.append(contentsOf: chunk[0..<n])
            }
        }

        // Read stderr if pipe was requested
        if let err = child.takeStderr() {
            let errFd = err.release()
            defer { _ = backend.close(errFd) }
            var chunk = [UInt8](repeating: 0, count: 4_096)
            while errBytes.count < maxOutputBytes {
                let toRead = min(chunk.count, maxOutputBytes - errBytes.count)
                let n = chunk.withUnsafeMutableBytes { raw in
                    backend.read(errFd, raw.baseAddress, toRead)
                }
                if n <= 0 {
                    if n < 0 {
                        let err = IO.Error.fromErrno(backend.getErrno())
                        if err == .interrupted { continue }
                        throw err
                    }
                    break
                }
                errBytes.append(contentsOf: chunk[0..<n])
            }
        }

        let status = try child.wait()
        return SyncExecutionResult(
            processIdentifier: child.pid,
            terminationStatus: status,
            standardOutput: outBytes,
            standardError: errBytes
        )
    }

    /// Runs a process synchronously with explicit parameters.
    public static func runSync(
        executable: Executable,
        arguments: Arguments = [],
        environment: Environment = .inherit,
        workingDirectory: String? = nil,
        platformOptions: PlatformOptions = PlatformOptions(),
        stdin: consuming Redirection = .null,
        stdout: consuming Redirection = .pipe,
        stderr: consuming Redirection = .pipe,
        maxOutputBytes: Int = 128 * 1_024,
        allocator: Allocator = .default,
        backend: IO.Backend = FS.File.backend
    ) throws(IO.Error) -> SyncExecutionResult {
        let config = Configuration(
            executable: executable,
            arguments: arguments,
            environment: environment,
            workingDirectory: workingDirectory,
            platformOptions: platformOptions
        )
        return try runSync(
            config,
            stdin: stdin,
            stdout: stdout,
            stderr: stderr,
            maxOutputBytes: maxOutputBytes,
            allocator: allocator,
            backend: backend
        )
    }

    /// Runs a command by executable name and arguments synchronously.
    public static func runSync(
        _ executable: String,
        arguments: [String] = [],
        environment: Environment = .inherit,
        workingDirectory: String? = nil,
        platformOptions: PlatformOptions = PlatformOptions(),
        stdin: consuming Redirection = .null,
        stdout: consuming Redirection = .pipe,
        stderr: consuming Redirection = .pipe,
        maxOutputBytes: Int = 128 * 1_024,
        allocator: Allocator = .default,
        backend: IO.Backend = FS.File.backend
    ) throws(IO.Error) -> SyncExecutionResult {
        let config = Configuration(
            executable: .name(executable),
            arguments: Arguments(arguments),
            environment: environment,
            workingDirectory: workingDirectory,
            platformOptions: platformOptions
        )
        return try runSync(
            config,
            stdin: stdin,
            stdout: stdout,
            stderr: stderr,
            maxOutputBytes: maxOutputBytes,
            allocator: allocator,
            backend: backend
        )
    }
}
