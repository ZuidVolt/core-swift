// Tests/OS/Process/ProcessUpstreamPortsTests.swift
//
// Ports of high-value swift-subprocess real-IO tests onto VirtualIO.
// Synchronous subset (runSync-based); async ports live in ProcessAsyncTests.
// Every test runs on darwin × linux simulated platforms with zero host syscalls.
//
// Deliberately NOT ported here (see parity doc): timing races, PGID/session
// and fd-inheritance semantics, grandchildren lifecycles, reaper stress,
// pipe backpressure beyond short reads (unbounded VirtualIO pipes), and
// host-only resolution paths (name lookup still consults host access()).

import Core
import Foundation
import Testing

@Suite("Upstream Port: Environment Validation")
struct EnvValidationPortsTests {

    @Test("Sync spawn maps invalid environments to invalidArgument")
    func testSyncInvalidEnvMapping() throws {
        let cases: [Environment] = [
            .inherit.updating(["key=": "value"]),
            .inherit.updating(["0key": "value"]),
            .custom(["0k": "v"]),
            .custom([Array("novalue".utf8)]),
        ]
        for env in cases {
            let vIO = VirtualIO()
            do {
                _ = try Subprocess.runSync(
                    executable: .at("/bin/echo"),
                    arguments: ["x"],
                    environment: env,
                    backend: vIO.makeBackend()
                )
                Issue.record("Expected invalidArgument for \(env)")
            } catch {
                #expect(error == .invalidArgument)
            }
        }
    }

    @Test("Trailing-NUL-terminated entries validate cleanly")
    func testTrailingNULTerminatedEntryValid() throws {
        let vIO = VirtualIO()
        let result = try Subprocess.runSync(
            executable: .at("/bin/echo"),
            arguments: ["ok"],
            environment: .custom([Array("OK=1\0".utf8)]),
            backend: vIO.makeBackend()
        )
        #expect(result.status == .exited(0))
        #expect(result.utf8Output == "ok\n")
    }

    @Test("Vector spawn validates environment entries")
    func testVectorInvalidEnvMapping() throws {
        var arena = Arena(capacity: 64 * 1_024)
        var args = OwnedArgs(in: &arena)
        "x".withStringSpan { args.append($0) }
        var env = OwnedEnv(in: &arena)
        "0k=v".withStringSpan { env.append($0.asSpan()) }
        let arenaAlloc: Allocator = arena.withAllocator { $0 }
        let vIO = VirtualIO()
        do {
            _ = try Subprocess.runSync(
                executable: .at("/bin/echo"),
                arguments: args,
                environment: env,
                allocator: arenaAlloc,
                backend: vIO.makeBackend()
            )
            Issue.record("Expected invalidArgument for digit-leading vector entry")
        } catch {
            #expect(error == .invalidArgument)
        }
    }
}

@Suite("Upstream Port: PATH Resolution Logic")
struct PathLogicPortsTests {

    @Test("possibleExecutablePaths preserves order and drops duplicates")
    func testPathOrderAndDedup() {
        #expect(
            Executable.possibleExecutablePaths(in: "/bin:/usr/bin:/bin") == ["/bin", "/usr/bin"])
    }

    @Test("possibleExecutablePaths skips empty and relative entries")
    func testPathSkipsEmptyAndRelative() {
        #expect(Executable.possibleExecutablePaths(in: "/bin::relative:./x:../y:/usr/bin") == ["/bin", "/usr/bin"])
        #expect(Executable.possibleExecutablePaths(in: "") == Executable.defaultSearchPaths)
    }

    @Test("Nil PATH falls back to non-empty absolute default search paths")
    func testDefaultSearchPaths() {
        let defaults = Executable.defaultSearchPaths
        #expect(!defaults.isEmpty)
        #expect(defaults.allSatisfy { $0.hasPrefix("/") })
        #expect(Executable.possibleExecutablePaths(in: nil) == defaults)
    }
}

@Suite("Upstream Port: Environment Roundtrips")
struct EnvRoundtripPortsTests {

    @Test("Inherit override merges a single variable")
    func testInheritOverrideMerge() throws {
        for platform in [VirtualIO.SimulatedPlatform.darwin, .linux] {
            let vIO = VirtualIO(platform: platform)
            let result = try Subprocess.runSync(
                executable: .at("/usr/bin/env"),
                environment: .inherit.updating(["PORTED_VAR": "PORTED_VALUE"]),
                backend: vIO.makeBackend()
            )
            #expect(result.status == .exited(0))
            let lines = result.utf8Output.split(separator: "\n").map(String.init)
            #expect(lines.contains("PORTED_VAR=PORTED_VALUE"))
        }
    }

    @Test("Custom environment isolates to exactly the given entries")
    func testCustomExactEnv() throws {
        for platform in [VirtualIO.SimulatedPlatform.darwin, .linux] {
            let vIO = VirtualIO(platform: platform)
            let result = try Subprocess.runSync(
                executable: .at("/usr/bin/env"),
                environment: .custom(["ONLY_VAR": "1"]),
                backend: vIO.makeBackend()
            )
            #expect(result.status == .exited(0))
            #expect(result.utf8Output == "ONLY_VAR=1\n")
        }
    }

    @Test("Custom updating adds and removes entries")
    func testCustomUpdatingAddRemove() throws {
        let vIO = VirtualIO()
        let added = try Subprocess.runSync(
            executable: .at("/usr/bin/env"),
            environment: .custom(["A": "1"]).updating(["B": "2"]),
            backend: vIO.makeBackend()
        )
        #expect(added.status == .exited(0))
        let addedLines = Set(added.utf8Output.split(separator: "\n").map(String.init))
        #expect(addedLines == Set(["A=1", "B=2"]))
        let removed = try Subprocess.runSync(
            executable: .at("/usr/bin/env"),
            environment: .custom(["A": "1"]).updating(["A": nil]),
            backend: vIO.makeBackend()
        )
        #expect(removed.status == .exited(0))
        #expect(removed.utf8Output.isEmpty)
    }

    @Test("Unset variables surface as missing via probe exit codes")
    func testUnsetVariableProbe() throws {
        for platform in [VirtualIO.SimulatedPlatform.darwin, .linux] {
            let vIO = VirtualIO(platform: platform)
            // printenv-style probe: exit 1 when the variable is absent.
            vIO.registerProcessHandler(path: "/bin/unset_probe") { _, _, env, _, _, _ in
                env["VANISHED"] == nil ? 1 : 0
            }
            let missing = try Subprocess.runSync(
                executable: .at("/bin/unset_probe"),
                environment: .custom(["OTHER": "x"]),
                backend: vIO.makeBackend()
            )
            #expect(missing.status == .exited(1))
            let present = try Subprocess.runSync(
                executable: .at("/bin/unset_probe"),
                environment: .custom(["VANISHED": "y"]),
                backend: vIO.makeBackend()
            )
            #expect(present.status == .exited(0))
        }
    }

    @Test("Raw byte entries merge with updates")
    func testRawBytesUpdating() throws {
        let vIO = VirtualIO()
        let result = try Subprocess.runSync(
            executable: .at("/usr/bin/env"),
            environment: .custom([Array("RAW=1".utf8)]).updating(["COOKED": "2"]),
            backend: vIO.makeBackend()
        )
        #expect(result.status == .exited(0))
        let lines = Set(result.utf8Output.split(separator: "\n").map(String.init))
        #expect(lines == Set(["RAW=1", "COOKED=2"]))
    }
}

@Suite("Upstream Port: No-Input and Empty Output")
struct NoInputPortsTests {

    @Test("Discarded output smoke test exits zero")
    func testDiscardedSmoke() throws {
        for platform in [VirtualIO.SimulatedPlatform.darwin, .linux] {
            let vIO = VirtualIO(platform: platform)
            let result = try Subprocess.runSync(
                executable: .at("/bin/echo"),
                arguments: ["hello", "world"],
                backend: vIO.makeBackend()
            )
            #expect(result.status == .exited(0))
        }
    }

    @Test("Null stdin gives immediate EOF with empty output")
    func testNullStdinEOF() throws {
        for platform in [VirtualIO.SimulatedPlatform.darwin, .linux] {
            let vIO = VirtualIO(platform: platform)
            let result = try Subprocess.runSync(
                executable: .at("/bin/cat"),
                stdin: .null,
                backend: vIO.makeBackend()
            )
            #expect(result.status == .exited(0))
            #expect(result.standardOutput.isEmpty)
        }
    }
}

@Suite("Upstream Port: Wait Semantics")
struct WaitSemanticsPortsTests {

    @Test("Signaled status re-observes identically on second wait")
    func testSignaledReobserve() throws {
        let vIO = VirtualIO()
        let backend = vIO.makeBackend()
        try FS.File.withBackend(backend) {
            var child = try Subprocess.spawn(
                Configuration(executable: .at("/bin/echo"), arguments: ["x"]),
                backend: backend
            )
            _ = backend.processKill(child.pid, -1, 15, 0)
            let first = try child.wait()
            #expect(first == .signaled(15))
            #expect(!first.isSuccess)
            let second = try child.wait()
            #expect(second == .signaled(15))
        }
    }
}

@Suite("Upstream Port: Named Executables")
struct NamedExecutablePortsTests {

    @Test("Name resolves via explicit PATH and runs the echo builtin")
    func testNamedResolveExplicitPath() throws {
        // Deterministic: fixed /bin PATH (host access()), VirtualIO execution.
        for platform in [VirtualIO.SimulatedPlatform.darwin, .linux] {
            let vIO = VirtualIO(platform: platform)
            let result = try Subprocess.runSync(
                executable: .name("echo"),
                arguments: ["named", "lookup"],
                environment: .custom(["PATH": "/bin"]),
                backend: vIO.makeBackend()
            )
            #expect(result.status == .exited(0))
            #expect(result.utf8Output == "named lookup\n")
        }
    }
}
