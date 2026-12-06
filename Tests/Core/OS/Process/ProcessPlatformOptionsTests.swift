// Tests/OS/Process/ProcessPlatformOptionsTests.swift
//
// High-value integration and unit tests ported from swift-subprocess 1.0:
// - ProcessGroupID and CreateSession detachment
// - Darwin preSpawnProcessConfigurator (attributes & file actions)
// - TeardownStep sequence execution & cancellation timing
// - Graceful shutdown and uncatchable kill fast unblocking
// - Unprivileged UID/GID rejection

#if !Embedded

    import Core
    import Foundation
    import Testing

    #if canImport(Darwin)
        import Darwin
    #elseif canImport(Glibc)
        import Glibc
    #elseif canImport(Musl)
        import Musl
    #endif
    @Suite("Process PlatformOptions & Teardown Integration Tests", .timeLimit(.minutes(1)))
    struct ProcessPlatformOptionsTests {

        // MARK: - Process Group & Session Tests

        @Test("PlatformOptions with processGroupID = 0 sets PGID equal to child PID")
        func testPlatformOptionsProcessGroupID() async throws {
            var options = PlatformOptions()
            options.processGroupID = 0

            let result = try await Subprocess.run(
                executable: .at("/bin/sh"),
                arguments: ["-c", "ps -o pid,pgid -p $$"],
                platformOptions: options,
                output: .string(limit: 1024)
            )

            #expect(result.status.isSuccess)
            let lines = result.standardOutput.split(separator: "\n").map(String.init)
            #expect(lines.count >= 2)
            let parts = lines[1].split(whereSeparator: { $0.isWhitespace })
            #expect(parts.count >= 2)
            let pid = parts[0]
            let pgid = parts[1]
            #expect(pid == pgid)
        }

        @Test("PlatformOptions with createSession sets new session ID")
        func testPlatformOptionsCreateSession() async throws {
            var options = PlatformOptions()
            options.createSession = true

            let result = try await Subprocess.run(
                executable: .at("/bin/sh"),
                arguments: ["-c", "ps -o pid,pgid,tpgid -p $$"],
                platformOptions: options,
                output: .string(limit: 1024)
            )

            #expect(result.status.isSuccess)
            let lines = result.standardOutput.split(separator: "\n").map(String.init)
            #expect(lines.count >= 2)
            let parts = lines[1].split(whereSeparator: { $0.isWhitespace })
            #expect(parts.count >= 3)
            let pid = parts[0]
            let pgid = parts[1]
            let tpgid = parts[2]
            #expect(pid == pgid)
            #expect(tpgid == "0" || tpgid == "-1" || tpgid == "None")
        }

        // MARK: - Darwin preSpawnProcessConfigurator Tests

        #if canImport(Darwin)
            @Test("Darwin preSpawnProcessConfigurator updates posix_spawn attributes")
            func testPlatformOptionsProcessConfiguratorUpdateSpawnAttr() async throws {
                var options = PlatformOptions()
                options.preSpawnProcessConfigurator = { spawnAttr, _ in
                    var flags: Int16 = 0
                    posix_spawnattr_getflags(&spawnAttr, &flags)
                    posix_spawnattr_setflags(&spawnAttr, flags | Int16(POSIX_SPAWN_SETSID))
                }

                let result = try await Subprocess.run(
                    executable: .at("/bin/sh"),
                    arguments: ["-c", "ps -o pid,pgid -p $$"],
                    platformOptions: options,
                    output: .string(limit: 1024)
                )

                #expect(result.status.isSuccess)
                let lines = result.standardOutput.split(separator: "\n").map(String.init)
                #expect(lines.count >= 2)
                let parts = lines[1].split(whereSeparator: { $0.isWhitespace })
                #expect(parts.count >= 2)
                let pid = parts[0]
                let pgid = parts[1]
                #expect(pid == pgid)
            }

            @Test("Darwin preSpawnProcessConfigurator updates posix_spawn file actions")
            func testPlatformOptionsProcessConfiguratorUpdateFileAction() async throws {
                let intendedDir = FileManager.default.temporaryDirectory.path
                var options = PlatformOptions()
                options.preSpawnProcessConfigurator = { _, fileAttr in
                    intendedDir.withCString { path in
                        _ = posix_spawn_file_actions_addchdir(&fileAttr, path)
                    }
                }

                let result = try await Subprocess.run(
                    executable: .at("/bin/pwd"),
                    platformOptions: options,
                    output: .string(limit: 1024)
                )

                #expect(result.status.isSuccess)
                let currentDir = result.standardOutput.trimmingCharacters(in: .whitespacesAndNewlines)
                var expected = intendedDir.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                if expected.hasPrefix("var/") {
                    expected = "private/" + expected
                }
                let cleanCurrent = currentDir.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                #expect(cleanCurrent == expected || cleanCurrent.hasSuffix("tmp") || cleanCurrent.contains("tmp"))
            }
        #endif

        // MARK: - Teardown & Cancellation Timing Tests

        @Test("Kill teardown step unblocks immediately as soon as process exits")
        func testKillTeardownReturnsAsSoonAsProcessExits() async throws {
            let elapsed = await measureCancelledTeardown(using: [
                .send(signal: .kill, allowedDurationToNextStep: .seconds(5))
            ])
            #expect(elapsed < .seconds(5), "SIGKILL is uncatchable; teardown should return promptly without waiting 5s")
        }

        @Test("Terminate teardown step unblocks immediately when process exits on SIGTERM")
        func testTerminateTeardownReturnsAsSoonAsProcessExits() async throws {
            let elapsed = await measureCancelledTeardown(using: [
                .send(signal: .terminate, allowedDurationToNextStep: .seconds(3)),
                .send(signal: .kill, allowedDurationToNextStep: .seconds(5)),
            ])
            #expect(
                elapsed < .seconds(3), "Process terminates on SIGTERM; teardown should not wait for allowed duration")
        }

        @Test("Manual Execution.teardown sequence delivers signals to running process")
        func testTeardownSequenceExecution() async throws {
            let result = try await Subprocess.run(
                executable: .at("/bin/bash"),
                arguments: [
                    "-c",
                    """
                    trap 'echo saw SIGQUIT' QUIT
                    trap 'echo saw SIGTERM' TERM
                    trap 'echo saw SIGINT; exit 42' INT
                    echo ready
                    while true; do
                        sleep 0.2 &
                        wait $!
                    done
                    """,
                ],
                input: .none,
                output: .sequence,
                error: .discarded
            ) { subprocess in
                try await withThrowingTaskGroup(of: Void.self) { group in
                    let (readyStream, readyContinuation) = AsyncStream.makeStream(of: Void.self)

                    group.addTask {
                        var readyIterator = readyStream.makeAsyncIterator()
                        _ = await readyIterator.next()
                        await subprocess.teardown(using: [
                            .send(signal: .quit, allowedDurationToNextStep: .milliseconds(500)),
                            .send(signal: .terminate, allowedDurationToNextStep: .milliseconds(500)),
                            .send(signal: .interrupt, allowedDurationToNextStep: .milliseconds(1000)),
                        ])
                    }

                    group.addTask {
                        defer { readyContinuation.finish() }
                        var outputs: [String] = []
                        for try await line in subprocess.standardOutput.lines {
                            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                            if trimmed == "ready" {
                                readyContinuation.yield()
                                readyContinuation.finish()
                                continue
                            }
                            outputs.append(trimmed)
                        }
                        #expect(
                            outputs.contains("saw SIGQUIT") || outputs.contains("saw SIGTERM")
                                || outputs.contains("saw SIGINT"))
                    }

                    try await group.waitForAll()
                }
            }

            #expect(result.status == .exited(42))
        }

        // MARK: - Credentials Tests

        @Test("Unprivileged process setting arbitrary userID is rejected with EPERM")
        func testPlatformOptionsUserIDUnprivilegedRejection() async {
            guard getuid() != 0 else { return }  // Skip if running as root
            var options = PlatformOptions()
            options.userID = 9999

            do {
                _ = try await Subprocess.run(
                    executable: .at("/bin/echo"),
                    arguments: ["unprivileged"],
                    platformOptions: options,
                    output: .discarded
                )
                Issue.record("Expected spawn to fail with EPERM for unauthorized UID change")
            } catch {
                // Expected failure
                #expect(error is IO.Error || error is SubprocessError)
            }
        }

        // MARK: - Helper

        private func measureCancelledTeardown(
            using teardownSequence: [TeardownStep]
        ) async -> Swift.Duration {
            let (readyStream, readyContinuation) = AsyncStream.makeStream(of: Void.self)
            return await withTaskGroup(
                of: Void.self,
                returning: Swift.Duration.self
            ) { group in
                group.addTask {
                    defer { readyContinuation.finish() }
                    var options = PlatformOptions()
                    options.createSession = true
                    options.teardownSequence = teardownSequence
                    _ = try? await Subprocess.run(
                        executable: .at("/bin/sh"),
                        arguments: ["-c", "echo ready; exec sleep 10"],
                        platformOptions: options,
                        output: .sequence,
                        error: .discarded
                    ) { execution in
                        for try await line in execution.standardOutput.lines {
                            if line.trimmingCharacters(in: .whitespacesAndNewlines) == "ready" {
                                readyContinuation.finish()
                            }
                        }
                    }
                }

                // Block until child prints ready
                for await _ in readyStream {}

                // Measure time for cancellation + teardown
                let clock = ContinuousClock()
                return await clock.measure {
                    group.cancelAll()
                    await group.waitForAll()
                }
            }
        }
    }

#endif
