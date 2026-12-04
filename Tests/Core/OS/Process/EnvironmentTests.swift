#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif
import Testing

@testable import Core

/// Env contract tests. Each test owns its keys (suffix) and removes them on
/// exit, so parallel execution cannot cross-talk. Platform `setenv` is used
/// for setup only — Core deliberately vends no process-global mutators.
@Suite("Environment Tests")
struct EnvironmentTests {
    @Test("missing reads nil; empty name reads nil")
    func missingIsNil() {
        let k = "CORE_TEST_ENV_MISSING_X1"
        _ = k.withCString { unsetenv($0) }
        defer { _ = k.withCString { unsetenv($0) } }
        #expect(getenvValue(k) == nil)
        #expect(getenvValue("") == nil)
    }

    @Test("empty value reads as empty, not nil")
    func emptyIsEmpty() {
        let k = "CORE_TEST_ENV_EMPTY_X2"
        _ = k.withCString { unsetenv($0) }
        defer { _ = k.withCString { unsetenv($0) } }
        _ = k.withCString { setenv($0, "", 1) }
        #expect(getenvValue(k) == "")
    }

    @Test("values round-trip, including = and unicode")
    func roundTrip() {
        let k = "CORE_TEST_ENV_VALUE_X3"
        _ = k.withCString { unsetenv($0) }
        defer { _ = k.withCString { unsetenv($0) } }
        for v in ["v", "a=b=c", "Café 🎬", " spaced "] {
            _ = k.withCString { kn in v.withCString { vn in setenv(kn, vn, 1) } }
            #expect(getenvValue(k) == v)
        }
    }

    @Test("NUL byte in name fails closed")
    func nulNameIsNil() {
        #expect(getenvValue("AB\0CD") == nil)
    }

    @Test("invalid UTF-8 value repairs instead of trapping")
    func invalidUTF8Repairs() {
        let k = "CORE_TEST_ENV_UTF8_X5"
        _ = k.withCString { unsetenv($0) }
        defer { _ = k.withCString { unsetenv($0) } }
        let bytes: [CChar] = [0x41, -1, -2, 0]
        _ = bytes.withUnsafeBufferPointer { buf in
            k.withCString { kn in setenv(kn, buf.baseAddress!, 1) }
        }
        #expect(getenvValue(k) == "A\u{FFFD}\u{FFFD}")
    }

    @Test("first match wins on a synthetic duplicate-key table")
    func firstMatchWins() {
        // libc setenv/putenv dedupe, so a real duplicate-key table is
        // unconstructible through any public API — test the scan directly
        // with a synthetic table. First match is the glibc/Darwin contract.
        let table: [[UInt8]] = [
            Array("CORE_TEST_ENV_DUPE_X6=first".utf8),
            Array("CORE_TEST_ENV_DUPE_X6=second".utf8),
        ]
        #expect(envLookup("CORE_TEST_ENV_DUPE_X6", in: table) == "first")
        #expect(envLookup("CORE_TEST_ENV_MISSING_X6", in: table) == nil)
    }

    @Test("replace reads latest, like libc")
    func replaceReadsLatest() {
        let k = "CORE_TEST_ENV_REPLACE_X8"
        _ = k.withCString { unsetenv($0) }
        defer { _ = k.withCString { unsetenv($0) } }
        _ = k.withCString { kn in "one".withCString { vn in setenv(kn, vn, 1) } }
        _ = k.withCString { kn in "two".withCString { vn in setenv(kn, vn, 1) } }
        #expect(getenvValue(k) == "two")
    }

    @Test("table holds set keys with first-= split")
    func tableContents() {
        let k = "CORE_TEST_ENV_TABLE_X7"
        _ = k.withCString { unsetenv($0) }
        defer { _ = k.withCString { unsetenv($0) } }
        _ = k.withCString { kn in "a=b=c".withCString { vn in setenv(kn, vn, 1) } }
        let table = environmentTable()
        #expect(table.contains { $0.key == k && $0.value == "a=b=c" })
        #expect(!table.isEmpty)
    }

    @Test("scoped table replaces the host for reads; nesting restores")
    func scopedTable() {
        let k = "CORE_TEST_ENV_SCOPED_X9"
        _ = k.withCString { unsetenv($0) }
        defer { _ = k.withCString { unsetenv($0) } }
        _ = k.withCString { kn in "host".withCString { vn in setenv(kn, vn, 1) } }
        #expect(getenvValue(k) == "host")
        ProcessEnvironment.withTable([k: "scoped", "ONLY_IN_SCOPE": "yes"]) {
            #expect(getenvValue(k) == "scoped")
            #expect(getenvValue("ONLY_IN_SCOPE") == "yes")
            // Total replacement: the host PATH is invisible inside.
            #expect(getenvValue("PATH") == nil)
            #expect(environmentTable().map(\.key).sorted() == [k, "ONLY_IN_SCOPE"])
            ProcessEnvironment.withTable([k: "inner"]) {
                #expect(getenvValue(k) == "inner")
                #expect(getenvValue("ONLY_IN_SCOPE") == nil)
            }
            #expect(getenvValue(k) == "scoped")
        }
        #expect(getenvValue(k) == "host")
    }

    @Test("entries without = are skipped, like swift-subprocess")
    func bareEntriesSkipped() {
        // Bare names (no `=`) are creatable via putenv on glibc but rejected
        // on Darwin — pin whichever behavior the platform has, then assert
        // the skip wherever the entry could exist.
        let k = "CORE_TEST_ENV_BARE_X10"
        _ = k.withCString { unsetenv($0) }
        defer { _ = k.withCString { unsetenv($0) } }
        let buf = k.withCString { strdup($0)! }
        defer { free(buf) }
        #if canImport(Glibc) || canImport(Musl)
        #expect(putenv(buf) == 0)
        #expect(getenvValue(k) == nil)
        #expect(!environmentTable().contains { $0.key == k })
        #else
        #expect(putenv(buf) != 0)
        #expect(getenvValue(k) == nil)
        #endif
    }
}
