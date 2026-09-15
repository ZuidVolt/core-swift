// Tests/OS/Process/ProcessPropertyTests.swift
//
// Generative property-based testing for Subprocess on VirtualIO backends.
// Mirrors Tests/OS/IO/VirtualIOPropertyTests.swift and
// Tests/OS/Net/VirtualSocketPropertyTests.swift: Darwin × Linux matrix,
// fault injection, chunked stress, and concurrency isolation — all in-memory,
// zero host syscalls (no real posix_spawn).

import Core
import Foundation
import PropertyBased
import Testing

@Suite("Process VirtualIO Property Tests")
struct ProcessPropertyTests {

    // MARK: - 1. Argv echo roundtrip identity

    @Test("Arbitrary argv roundtrips exactly through VirtualIO echo on both platforms")
    func testArgvEchoRoundtripProperty() async {
        let argsGen = Gen<[String]>.argList(count: 0...8)

        await propertyCheck(input: argsGen) { args in
            for platform in [VirtualIO.SimulatedPlatform.darwin, .linux] {
                let vIO = VirtualIO(platform: platform)
                do {
                    let result = try Subprocess.runSync(
                        executable: .at("/bin/echo"),
                        arguments: Arguments(args),
                        backend: vIO.makeBackend()
                    )
                    let expected = args.joined(separator: " ") + "\n"
                    let actual = String(decoding: result.standardOutput, as: UTF8.self)
                    if actual != expected {
                        Issue.record(
                            "argv roundtrip mismatch on \(platform): expected \(expected.debugDescription), got \(actual.debugDescription)"
                        )
                    }
                    if result.status != .exited(0) {
                        Issue.record("Expected exited(0) on \(platform), got \(result.status)")
                    }
                } catch {
                    Issue.record("argv roundtrip threw on \(platform) for \(args): \(error)")
                }
            }
        }
    }

    // MARK: - 2. Hosted Arguments vs allocator-backed ArgVector equivalence

    @Test("ArgVector packs identically to hosted Arguments across argv+env workloads")
    func testArgVectorEquivalenceProperty() async {
        let caseGen = Gen<SubprocessArgEnvCase>.argEnvCase()

        await propertyCheck(input: caseGen) { workload in
            for platform in [VirtualIO.SimulatedPlatform.darwin, .linux] {
                do {
                    let rawEnv = workload.envEntries.map { Array($0.utf8) }

                    // Hosted path (heap String/Array).
                    let hostedIO = VirtualIO(platform: platform)
                    let hosted = try Subprocess.runSync(
                        executable: .at("/bin/echo"),
                        arguments: Arguments(workload.args),
                        environment: .custom(rawEnv),
                        backend: hostedIO.makeBackend()
                    )

                    // Vector path (arena-backed blob+offsets, borrowed).
                    var arena = Arena(capacity: 64 * 1_024)
                    var argsVec = ArgVector(in: &arena)
                    for arg in workload.args {
                        var a = arg
                        a.withUTF8 { buf in
                            argsVec.append(Span(_unsafeElements: buf))
                        }
                    }
                    var envVec = EnvVector(in: &arena)
                    for entry in workload.envEntries {
                        var e = entry
                        e.withUTF8 { buf in
                            envVec.append(Span(_unsafeElements: buf))
                        }
                    }
                    let arenaAlloc: Allocator = arena.withAllocator { $0 }
                    let vectorIO = VirtualIO(platform: platform)
                    let vectored = try Subprocess.runSync(
                        executable: .at("/bin/echo"),
                        arguments: argsVec,
                        environment: envVec,
                        allocator: arenaAlloc,
                        backend: vectorIO.makeBackend()
                    )

                    if hosted.standardOutput != vectored.standardOutput {
                        Issue.record(
                            "ArgVector mismatch on \(platform) for \(workload): hosted \(hosted.standardOutput.count) bytes, vectored \(vectored.standardOutput.count) bytes"
                        )
                    }
                    if hosted.status != vectored.status {
                        Issue.record("Status mismatch on \(platform): \(hosted.status) vs \(vectored.status)")
                    }
                } catch {
                    Issue.record("ArgVector equivalence threw on \(platform) for \(workload): \(error)")
                }
            }
        }
    }

    // MARK: - 3. Env builtin roundtrip (order-insensitive)

    @Test("Arbitrary env entries roundtrip through VirtualIO env builtin as a set")
    func testEnvBuiltinRoundtripProperty() async {
        let envGen = Gen<[String]>.envEntries(count: 0...8)

        await propertyCheck(input: envGen) { entries in
            for platform in [VirtualIO.SimulatedPlatform.darwin, .linux] {
                let vIO = VirtualIO(platform: platform)
                do {
                    let raw = entries.map { Array($0.utf8) }
                    let result = try Subprocess.runSync(
                        executable: .at("/usr/bin/env"),
                        environment: .custom(raw),
                        backend: vIO.makeBackend()
                    )
                    let actual = String(decoding: result.standardOutput, as: UTF8.self)
                    let actualLines = actual.isEmpty ? [] : actual.split(separator: "\n").map(String.init)
                    if Set(actualLines) != Set(entries) {
                        Issue.record(
                            "env roundtrip mismatch on \(platform): expected \(entries), got \(actualLines)"
                        )
                    }
                } catch {
                    Issue.record("env roundtrip threw on \(platform) for \(entries): \(error)")
                }
            }
        }
    }

    // MARK: - 4. Exit code propagation

    @Test("Handler exit codes surface exactly as TerminationStatus")
    func testExitCodeProperty() async {
        let codeGen = Gen<Int>.exitCode()

        await propertyCheck(input: codeGen) { code in
            for platform in [VirtualIO.SimulatedPlatform.darwin, .linux] {
                let vIO = VirtualIO(platform: platform)
                vIO.registerProcessHandler(path: "/bin/exit_probe") { _, _, _, _, _, _ in
                    Int32(code)
                }
                do {
                    let result = try Subprocess.runSync(
                        executable: .at("/bin/exit_probe"),
                        backend: vIO.makeBackend()
                    )
                    if result.status != .exited(Int32(code)) {
                        Issue.record("Expected exited(\(code)) on \(platform), got \(result.status)")
                    }
                    if result.status.isSuccess != (code == 0) {
                        Issue.record("isSuccess wrong for code \(code) on \(platform)")
                    }
                    if result.status.exitCode != Int32(code) {
                        Issue.record("exitCode wrong for code \(code) on \(platform)")
                    }
                } catch {
                    Issue.record("exit probe threw on \(platform) for code \(code): \(error)")
                }
            }
        }
    }

    // MARK: - 5. argv[0] override transmission

    @Test("executablePathOverride reaches argv[0] on hosted and vector paths")
    func testArgv0OverrideProperty() async {
        let argsGen = Gen<[String]>.argList(count: 0...6)

        await propertyCheck(input: argsGen) { args in
            for platform in [VirtualIO.SimulatedPlatform.darwin, .linux] {
                let dump: @Sendable (VirtualIO, [String], [String: String], Int32, Int32, Int32) -> Int32 = {
                    io, argv, _, _, stdoutFd, _ in
                    if stdoutFd >= 0 {
                        let text = argv.joined(separator: "\u{1F}")
                        let bytes = Array(text.utf8)
                        bytes.withUnsafeBytes { raw in
                            if let base = raw.baseAddress {
                                _ = io.write(fd: stdoutFd, buf: base, count: raw.count)
                            }
                        }
                    }
                    return 0
                }
                let useOverride = (args.count % 2 == 0)
                let override = useOverride ? "custom_argv0" : nil

                do {
                    // Hosted path.
                    let hostedIO = VirtualIO(platform: platform)
                    hostedIO.registerProcessHandler(path: "/bin/argv0_probe", handler: dump)
                    let hostedArgs = Arguments(
                        executablePathOverride: override, remainingValues: args)
                    let hosted = try Subprocess.runSync(
                        executable: .at("/bin/argv0_probe"),
                        arguments: hostedArgs,
                        backend: hostedIO.makeBackend()
                    )
                    let hostedFields = String(decoding: hosted.standardOutput, as: UTF8.self)
                        .split(separator: "\u{1F}", omittingEmptySubsequences: false).map(String.init)
                    let expectedFirst = override ?? "/bin/argv0_probe"
                    if hostedFields.first != expectedFirst || Array(hostedFields.dropFirst()) != args {
                        Issue.record(
                            "hosted argv0 mismatch on \(platform): got \(hostedFields), want [\(expectedFirst)] + \(args)"
                        )
                    }

                    // Vector path.
                    var arena = Arena(capacity: 64 * 1_024)
                    var argsVec = ArgVector(in: &arena)
                    for arg in args {
                        var a = arg
                        a.withUTF8 { buf in
                            argsVec.append(Span(_unsafeElements: buf))
                        }
                    }
                    let envVec = EnvVector(in: &arena)
                    let overrideBytes = override.map { Array($0.utf8) }
                    let arenaAlloc: Allocator = arena.withAllocator { $0 }
                    let vectorIO = VirtualIO(platform: platform)
                    vectorIO.registerProcessHandler(path: "/bin/argv0_probe", handler: dump)
                    let vectored = try Subprocess.runSync(
                        executable: .at("/bin/argv0_probe"),
                        arguments: argsVec,
                        environment: envVec,
                        argv0Override: overrideBytes,
                        allocator: arenaAlloc,
                        backend: vectorIO.makeBackend()
                    )
                    let vectorFields = String(decoding: vectored.standardOutput, as: UTF8.self)
                        .split(separator: "\u{1F}", omittingEmptySubsequences: false).map(String.init)
                    if vectorFields.first != expectedFirst || Array(vectorFields.dropFirst()) != args {
                        Issue.record(
                            "vector argv0 mismatch on \(platform): got \(vectorFields), want [\(expectedFirst)] + \(args)"
                        )
                    }
                } catch {
                    Issue.record("argv0 probe threw on \(platform) for \(args): \(error)")
                }
            }
        }
    }

    // MARK: - 6. Chunked output stress

    @Test("Echo output is exact under simulated 1/3/7-byte short reads")
    func testChunkedOutputProperty() async {
        let argsGen = Gen<[String]>.argList(count: 1...8)

        await propertyCheck(input: argsGen) { args in
            for chunkSize in [1, 3, 7] {
                for platform in [VirtualIO.SimulatedPlatform.darwin, .linux] {
                    let vIO = VirtualIO(platform: platform)
                    vIO.maxChunkSize = chunkSize
                    do {
                        let result = try Subprocess.runSync(
                            executable: .at("/bin/echo"),
                            arguments: Arguments(args),
                            backend: vIO.makeBackend()
                        )
                        let expected = args.joined(separator: " ") + "\n"
                        let actual = String(decoding: result.standardOutput, as: UTF8.self)
                        if actual != expected {
                            Issue.record(
                                "chunked mismatch (chunk \(chunkSize), \(platform)): expected \(expected.debugDescription), got \(actual.debugDescription)"
                            )
                        }
                    } catch {
                        Issue.record("chunked echo threw (chunk \(chunkSize), \(platform)): \(error)")
                    }
                }
            }
        }
    }

    // MARK: - 7. Fault injection: EINTR recovery

    @Test("Synchronous drain retries transparently after simulated EINTR")
    func testInterruptedReadRecovery() throws {
        for platform in [VirtualIO.SimulatedPlatform.darwin, .linux] {
            let vIO = VirtualIO(platform: platform)
            vIO.faultNextReadErrno = 4  // EINTR
            let result = try Subprocess.runSync(
                executable: .at("/bin/echo"),
                arguments: ["after", "interrupt"],
                backend: vIO.makeBackend()
            )
            #expect(result.status == .exited(0))
            let out = String(decoding: result.standardOutput, as: UTF8.self)
            #expect(out == "after interrupt\n")
        }
    }

    // MARK: - 8. Executable-not-found mapping

    @Test("Unknown executables under a missing directory throw notFound")
    func testExecutableNotFoundProperty() async {
        let nameGen = Gen<String>.argToken(length: 1...16)

        await propertyCheck(input: nameGen) { name in
            for platform in [VirtualIO.SimulatedPlatform.darwin, .linux] {
                let vIO = VirtualIO(platform: platform)
                var threwNotFound = false
                do {
                    _ = try Subprocess.runSync(
                        executable: .at("/nonexistent_dir_xyz/\(name)"),
                        backend: vIO.makeBackend()
                    )
                } catch let error as IO.Error {
                    threwNotFound = (error == .notFound)
                } catch {
                    threwNotFound = false
                }
                if !threwNotFound {
                    Issue.record("Expected IO.Error.notFound on \(platform) for \(name)")
                }
            }
        }
    }

    // MARK: - 9. Concurrent backend isolation

    @Test("Concurrent tasks on separate VirtualIO backends show no crosstalk")
    func testConcurrentBackendIsolation() async throws {
        let payloads = ["alpha", "bravo", "charlie", "delta"]
        try await withThrowingTaskGroup(of: String.self) { group in
            for payload in payloads {
                group.addTask {
                    let vIO = VirtualIO.darwin()
                    let result = try Subprocess.runSync(
                        executable: .at("/bin/echo"),
                        arguments: [payload],
                        backend: vIO.makeBackend()
                    )
                    return String(decoding: result.standardOutput, as: UTF8.self)
                }
            }
            var seen: [String] = []
            for try await out in group {
                seen.append(out.trimmingCharacters(in: .whitespacesAndNewlines))
            }
            #expect(Set(seen) == Set(payloads))
        }
    }

    // MARK: - 10. Interior-NUL truncation (C-string boundary)

    @Test("Args with interior NUL truncate at the NUL without crashing")
    func testNULTruncationProperty() async {
        let argsGen = Gen<[String]>.argListWithNUL()

        await propertyCheck(input: argsGen) { args in
            for platform in [VirtualIO.SimulatedPlatform.darwin, .linux] {
                let vIO = VirtualIO(platform: platform)
                vIO.registerProcessHandler(path: "/bin/nul_probe") { io, argv, _, _, stdoutFd, _ in
                    if stdoutFd >= 0 {
                        let text = argv.joined(separator: "\u{1F}")
                        let bytes = Array(text.utf8)
                        bytes.withUnsafeBytes { raw in
                            if let base = raw.baseAddress {
                                _ = io.write(fd: stdoutFd, buf: base, count: raw.count)
                            }
                        }
                    }
                    return 0
                }
                do {
                    let result = try Subprocess.runSync(
                        executable: .at("/bin/nul_probe"),
                        arguments: Arguments(args),
                        backend: vIO.makeBackend()
                    )
                    let fields = String(decoding: result.standardOutput, as: UTF8.self)
                        .split(separator: "\u{1F}", omittingEmptySubsequences: false).map(String.init)
                    let expected = ["/bin/nul_probe"] + args.map { String($0.prefix { $0 != "\0" }) }
                    if fields != expected {
                        Issue.record(
                            "NUL truncation mismatch on \(platform): got \(fields.debugDescription), want \(expected.debugDescription)"
                        )
                    }
                } catch {
                    Issue.record("NUL probe threw on \(platform) for \(args.debugDescription): \(error)")
                }
            }
        }
    }
}
