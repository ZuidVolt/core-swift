// Tests/Core/Terminal/QueryTests.swift — width/isTerminal query legs.
//
// COLUMNS handling is hermetic via `ProcessEnvironment.withTable`
// (task-local, no process-global mutation); the ioctl/isatty legs run
// against virtual + mock backends with canned answers. The real-tty leg
// is deliberately untested here (no tty in CI): a smoke check belongs in
// a manual run, not the suite.
import Core
import Testing

@Suite("Terminal Query")
struct QueryTests {
    @Test("COLUMNS override wins when positive")
    func columnsEnv() throws {
        ProcessEnvironment.withTable(["COLUMNS": "120"]) {
            #expect(Terminal.terminalWidth() == 120)
        }
        ProcessEnvironment.withTable(["COLUMNS": "abc"]) {
            #expect(Terminal.terminalWidth(defaultColumns: 77) >= 1)
        }
        ProcessEnvironment.withTable(["COLUMNS": "0"]) {
            #expect(Terminal.terminalWidth(defaultColumns: 77) >= 1)
        }
        ProcessEnvironment.withTable(["COLUMNS": "-5"]) {
            #expect(Terminal.terminalWidth(defaultColumns: 77) >= 1)
        }
    }

    @Test("virtual backend answers ioctl deterministically")
    func virtualWidth() throws {
        for platform in [VirtualIO.SimulatedPlatform.darwin, .linux] {
            let vio = VirtualIO(platform: platform)
            vio.terminalColumns = 132
            FS.File.withBackend(vio.makeBackend()) {
                ProcessEnvironment.withTable([:]) {
                    #expect(Terminal.terminalWidth() == 132)
                }
            }
            vio.terminalColumns = 0
            FS.File.withBackend(vio.makeBackend()) {
                ProcessEnvironment.withTable([:]) {
                    #expect(Terminal.terminalWidth() == 80)
                    #expect(Terminal.terminalWidth(defaultColumns: 99) == 99)
                }
            }
        }
    }

    @Test("isTerminal follows the virtual fd set")
    func virtualIsTerminal() throws {
        for platform in [VirtualIO.SimulatedPlatform.darwin, .linux] {
            let vio = VirtualIO(platform: platform)
            vio.terminalFds = [1]
            FS.File.withBackend(vio.makeBackend()) {
                #expect(Terminal.isTerminal(1))
                #expect(!Terminal.isTerminal(2))
            }
            vio.terminalFds = []
            FS.File.withBackend(vio.makeBackend()) {
                #expect(!Terminal.isTerminal(1))
            }
        }
    }

    @Test("mock backend overrides the query")
    func mockIsTerminal() throws {
        let mock = MockBackend(base: .host)
        mock.onTerminalWidth = { 111 }
        mock.onIsTerminal = { $0 == 7 }
        FS.File.withBackend(mock.makeBackend()) {
            ProcessEnvironment.withTable([:]) {
                #expect(Terminal.terminalWidth() == 111)
            }
            #expect(Terminal.isTerminal(7))
            #expect(!Terminal.isTerminal(1))
        }
    }

    @Test("host answers are sane (positive width, consistent tty)")
    func hostSanity() throws {
        // No exact assertions: CI has no tty. Only totality — never traps,
        // never negative, never zero width.
        ProcessEnvironment.withTable([:]) {
            #expect(Terminal.terminalWidth() >= 1)
        }
    }
}
