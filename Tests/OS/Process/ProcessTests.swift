// Tests/OS/Process/ProcessTests.swift
//
// Comprehensive unit tests for Process and ChildProcess:
// - Embedded / Synchronous Process.runSync
// - ChildProcess move-only lifetime and borrowed stream handles
// - Environment, argument, working directory, and exit code propagation
// - VirtualIO in-memory subprocess simulation with zero host syscalls

import Core
import Foundation
import Testing

#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#endif

@Suite("Process Synchronous & ChildProcess Unit Tests")
struct ProcessTests {

    // MARK: - Basic Execution Tests

    @Test("Process.runSync executes /bin/echo and captures stdout")
    func testRunSyncEcho() throws {
        let result = try Subprocess.runSync(
            executable: .at("/bin/echo"),
            arguments: ["hello", "world"]
        )

        #expect(result.status == .exited(0))
        #expect(result.status.isSuccess)
        let outputString = String(decoding: result.standardOutput, as: UTF8.self)
        #expect(outputString.trimmingCharacters(in: .whitespacesAndNewlines) == "hello world")
        #expect(result.standardError.isEmpty)
    }

    @Test("Process.runSync executes /bin/sh and verifies exit codes")
    func testRunSyncExitCodes() throws {
        // Exit code 0
        let success = try Subprocess.runSync(
            executable: .at("/bin/sh"),
            arguments: ["-c", "exit 0"]
        )
        #expect(success.status == .exited(0))
        #expect(success.status.isSuccess)

        // Exit code 42
        let failure = try Subprocess.runSync(
            executable: .at("/bin/sh"),
            arguments: ["-c", "exit 42"]
        )
        #expect(failure.status == .exited(42))
        #expect(!failure.status.isSuccess)
        #expect(failure.status.exitCode == 42)
    }

    @Test("Process.runSync captures standard error separately")
    func testRunSyncStderr() throws {
        let result = try Subprocess.runSync(
            executable: .at("/bin/sh"),
            arguments: ["-c", "echo error_out >&2; echo normal_out"]
        )

        #expect(result.status == .exited(0))
        let stdout = String(decoding: result.standardOutput, as: UTF8.self)
        let stderr = String(decoding: result.standardError, as: UTF8.self)
        #expect(stdout.contains("normal_out"))
        #expect(stderr.contains("error_out"))
    }

    @Test("Process.runSync propagates custom environment variables")
    func testRunSyncEnvironment() throws {
        let result = try Subprocess.runSync(
            executable: .at("/bin/sh"),
            arguments: ["-c", "echo $CUSTOM_CORE_VAR"],
            environment: .inherit(["CUSTOM_CORE_VAR": "HELLO_PROCESS"])
        )

        #expect(result.status == .exited(0))
        let output = String(decoding: result.standardOutput, as: UTF8.self)
        #expect(output.trimmingCharacters(in: .whitespacesAndNewlines) == "HELLO_PROCESS")
    }

    @Test("Process.runSync throws notFound for nonexistent executable")
    func testRunSyncNotFound() {
        #expect(throws: IO.Error.self) {
            try Subprocess.runSync(
                executable: .at("/usr/bin/nonexistent_core_executable_404"),
                arguments: []
            )
        }
    }

    // MARK: - ChildProcess Lifetime & Borrowing Tests

    @Test("ChildProcess move-only handle borrows stdout and reaps explicitly")
    func testChildProcessBorrowing() throws {
        var child = try Subprocess.spawn(
            Configuration(
                executable: .at("/bin/echo"),
                arguments: ["borrow_test"]
            ),
            stdout: .pipe
        )

        #expect(child.pid > 0)
        let reapedBefore = child.hasBeenReaped
        #expect(!reapedBefore)

        // Borrow stdout with non-escapable lifetime
        if let stdout = child.borrowedStdout() {
            var buf = [UInt8](repeating: 0, count: 64)
            let readBytes = try buf.withMutableByteSpan { span in
                try stdout.read(into: &span)
            }
            #expect(readBytes > 0)
            let text = String(decoding: buf[0..<readBytes], as: UTF8.self)
            #expect(text.contains("borrow_test"))
        }

        // Wait explicitly
        let status = try child.wait()
        #expect(status.isSuccess)
        let reapedAfter = child.hasBeenReaped
        #expect(reapedAfter)
    }

    @Test("ChildProcess sends signal to process")
    func testChildProcessSignal() throws {
        var child = try Subprocess.spawn(
            Configuration(
                executable: .at("/bin/sleep"),
                arguments: ["10"]
            )
        )

        #expect(child.pid > 0)
        try child.send(signal: .kill)
        let status = try child.wait()
        let reaped = child.hasBeenReaped
        #expect(reaped)
        #expect(!status.isSuccess)
    }

    // MARK: - VirtualIO Subprocess Simulation Tests

    @Test("Process.runSync inside VirtualIO without kernel syscalls")
    func testVirtualIORunSyncEcho() throws {
        let vIO = VirtualIO()
        let backend = vIO.makeBackend()

        let result = try Subprocess.runSync(
            executable: .at("/bin/echo"),
            arguments: ["virtual", "world"],
            backend: backend
        )

        #expect(result.status == .exited(0))
        #expect(result.status.isSuccess)
        let output = String(decoding: result.standardOutput, as: UTF8.self)
        #expect(output.trimmingCharacters(in: .whitespacesAndNewlines) == "virtual world")
    }

    @Test("VirtualIO custom process handler execution")
    func testVirtualIOCustomHandler() throws {
        let vIO = VirtualIO()
        vIO.registerProcessHandler(path: "/bin/my_tool") { io, args, env, stdinFd, stdoutFd, stderrFd in
            if stdoutFd >= 0 {
                let msg = Array("custom_tool_output\n".utf8)
                msg.withUnsafeBytes { raw in
                    _ = io.write(fd: stdoutFd, buf: raw.baseAddress!, count: raw.count)
                }
            }
            return 7
        }
        let backend = vIO.makeBackend()

        let result = try Subprocess.runSync(
            executable: .at("/bin/my_tool"),
            arguments: ["arg1", "arg2"],
            backend: backend
        )

        #expect(result.status == .exited(7))
        #expect(!result.status.isSuccess)
        #expect(result.status.exitCode == 7)
        let output = String(decoding: result.standardOutput, as: UTF8.self)
        #expect(output.trimmingCharacters(in: .whitespacesAndNewlines) == "custom_tool_output")
    }

    // MARK: - Configuration & Parity Tests

    @Test("Environment.Key supports comparison, encoding, and decoding")
    func testEnvironmentKeyParity() throws {
        let keyA: Environment.Key = "ALPHA"
        let keyB: Environment.Key = "BETA"
        #expect(keyA < keyB)
        #expect(keyA == Environment.Key("ALPHA"))
        #expect(keyA.description == "ALPHA")

        let lossless = Environment.Key(keyA.description)
        #expect(lossless == keyA)

        let encoder = JSONEncoder()
        let data = try encoder.encode(keyA)
        let decoder = JSONDecoder()
        let decoded = try decoder.decode(Environment.Key.self, from: data)
        #expect(decoded == keyA)
    }

    @Test("Arguments handles raw byte arrays and executable overrides")
    func testArgumentsRawBytesAndOverrides() throws {
        let rawArgs: [[UInt8]] = [
            Array("arg1".utf8),
            Array("arg2".utf8),
        ]
        let args = Arguments(rawArgs)
        #expect(args.count == 2)
        #expect(args.storage == ["arg1", "arg2"])

        let overrideBytes = Array("custom_name".utf8)
        let customArgs = Arguments(executablePathOverride: overrideBytes, remainingValues: rawArgs)
        #expect(customArgs.count == 2)
        #expect(customArgs.executablePathOverride == .rawBytes(overrideBytes))

        // Execute /bin/echo using Arguments with raw bytes
        let result = try Subprocess.runSync(
            executable: .at("/bin/echo"),
            arguments: args
        )
        #expect(result.status.isSuccess)
        let out = String(decoding: result.standardOutput, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        #expect(out == "arg1 arg2")
    }

    @Test("Environment raw bytes configuration, updating, and PATH lookup")
    func testEnvironmentRawBytes() throws {
        let rawEnv: [[UInt8]] = [
            Array("TEST_A=value_a".utf8),
            Array("TEST_B=value_b\0".utf8),
            Array("PATH=/custom/bin:/usr/bin".utf8),
        ]
        let env = Environment.custom(rawEnv)
        #expect(env.pathValue() == "/custom/bin:/usr/bin")

        let updated = env.updating(["TEST_A": "new_a", "TEST_C": "value_c"])
        if case .rawBytes(let entries) = updated.config {
            let strEntries = entries.map { String(decoding: $0, as: UTF8.self) }
            #expect(strEntries.contains("TEST_A=new_a"))
            #expect(strEntries.contains("TEST_C=value_c"))
            #expect(!strEntries.contains("TEST_A=value_a"))
        } else {
            Issue.record("Expected rawBytes environment configuration")
        }

        let result = try Subprocess.runSync(
            executable: .at("/bin/sh"),
            arguments: ["-c", "echo $TEST_VAR"],
            environment: .custom([Array("TEST_VAR=raw_hello".utf8)])
        )
        #expect(result.status.isSuccess)
        let out = String(decoding: result.standardOutput, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        #expect(out == "raw_hello")
    }

    @Test("Executable.name rejects path separators with spawnFailed")
    func testExecutableNameValidation() {
        let invalid = Executable.name("usr/bin/echo")
        #expect(throws: SubprocessError.self) {
            try invalid.resolveExecutablePath(withPathValue: nil)
        }

        do {
            _ = try invalid.resolveExecutablePath(withPathValue: nil)
        } catch {
            #expect(error.code == .spawnFailed)
        }
    }

    @Test("Executable resolves path via PathSpan and Environment")
    func testExecutablePathSpanAndResolve() throws {
        let path: StaticString = "/bin/echo"
        let exec = Executable.path(PathSpan(path.asStringSpan()))
        let resolved = try exec.resolveExecutablePath(in: .inherit)
        #expect(resolved == "/bin/echo")

        let nameExec = Executable.name("echo")
        let resolvedFromPath = try nameExec.resolveExecutablePath(in: .inherit)
        #expect(resolvedFromPath.hasSuffix("/echo"))
    }
}
