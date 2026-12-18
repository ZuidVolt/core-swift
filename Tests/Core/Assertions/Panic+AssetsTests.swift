// Tests/PanicTests.swift
//
// Proves the panic-hook system (the AssertFatalAdapter pattern): with a
// recording hook installed, assertion violations become ordinary recorded
// events and the test runner survives — instead of the trapped-child /
// spinning-helper death observed with raw fatalError.
//
// The recorder crosses the C-convention hook boundary with plain C values
// only (message/file copied out inside the hook, line as UInt32, context as
// an opaque box pointer). No locks: suites are `.serialized` and hook swaps
// are scoped, matching the `Allocator.default` single-owner contract.
//
// NOTE: `#expect` cannot capture property access on `~Copyable` values, so
// recorder state is read into locals first.

import Core
import PropertyBased
import Testing

// MARK: - Recording hook (test-target interceptor, host only)

private struct PanicRecord: Sendable {
    var message: String
    var line: UInt32
}

private struct PanicBox {
    var records: [PanicRecord] = []
}

private func recordingPanicHook(
    message: UnsafePointer<CChar>?,
    file: UnsafePointer<CChar>?,
    line: UInt32,
    context: UnsafeMutableRawPointer?
) {
    guard let context else { return }
    let box = context.assumingMemoryBound(to: PanicBox.self)
    box.pointee.records.append(
        PanicRecord(
            message: message.map { String(cString: $0) } ?? "<none>",
            line: line
        )
    )
}

@Suite("Panic Hook Tests", .serialized)
struct PanicHookTests {

    private func withRecorder<R>(_ body: () throws -> R) rethrows -> ([PanicRecord], R) {
        var box = PanicBox()
        return try withUnsafeMutablePointer(to: &box) { boxPtr in
            let result = try Panic.withHook(
                PanicHandler(hook: recordingPanicHook, context: UnsafeMutableRawPointer(boxPtr)),
                body
            )
            return (boxPtr.pointee.records, result)
        }
    }

    @Test("violations record instead of trapping, runner survives")
    func testRecordsInsteadOfTrapping() {
        let (records, _) = withRecorder {
            runtimePrecondition(false, "boom-pre")
            runtimePostcondition(false, "boom-post")
            runtimeAssert(false, "boom-assert")
        }
        #expect(records.count == 3)
        #expect(records[0].message.contains("Precondition Failed: boom-pre"))
        #expect(records[1].message.contains("Postcondition Failed: boom-post"))
        #expect(records[2].message.contains("Assertion Failed: boom-assert"))
    }

    @Test("StaticString overloads deliver byte-identical messages without interpolation")
    func testStaticOverloadsByteIdentical() {
        let (records, _) = withRecorder {
            let dynamic: String = "same-text"
            runtimeAssert(false, dynamic)  // String path: formats via interpolation
            runtimeAssert(false, "same-text")  // Static path: stack assembly, zero heap
            runtimePrecondition(false, "same-pre")
            runtimePostcondition(positive: false, negative: true, "same-tiger")
        }
        #expect(records.count == 4)
        // Byte-identical across paths: the static overloads preserve the exact
        // prefix + message format (this test also pins overload resolution:
        // literals must keep resolving, not go ambiguous).
        #expect(records[0].message == records[1].message)
        #expect(records[1].message == "Assertion Failed: same-text")
        #expect(records[2].message == "Precondition Failed: same-pre")
        #expect(records[3].message == "Postcondition (Positive Space) Failed: same-tiger")
    }

    @Test("passing checks record nothing and cost one branch")
    func testPassingChecksSilent() {
        let (records, value) = withRecorder {
            runtimePrecondition(true, "never")
            runtimePostcondition(positive: true, negative: true, "never")
            runtimeAssert(1 == 1, "never")
            return 42
        }
        #expect(records.isEmpty)
        #expect(value == 42)
    }

    @Test("tiger overloads report positive and negative space separately")
    func testTigerSpaces() {
        let (records, _) = withRecorder {
            runtimePrecondition(positive: false, negative: true, "range")
            runtimePostcondition(positive: true, negative: false, "sealed")
        }
        #expect(records.count == 2)
        #expect(records[0].message.contains("Positive Space"))
        #expect(records[1].message.contains("Negative Space"))
    }

    @Test("violations record under propertyCheck, every iteration")
    func testRecordsUnderPropertyCheck() async {
        // Explicit box storage: withUnsafeMutablePointer cannot span await.
        let boxPtr = UnsafeMutablePointer<PanicBox>.allocate(capacity: 1)
        boxPtr.initialize(to: PanicBox())
        defer {
            boxPtr.deinitialize(count: 1)
            boxPtr.deallocate()
        }
        await Panic.withHook(
            PanicHandler(hook: recordingPanicHook, context: UnsafeMutableRawPointer(boxPtr))
        ) {
            await propertyCheck(input: Gen.int(in: 0...10)) { _ in
                runtimeAssert(false, "always-fails")
            }
        }
        let count = boxPtr.pointee.records.count
        #expect(count == 100)
    }

    @Test("withHook restores the previous handler on exit")
    func testHookRestoration() {
        var outerBox = PanicBox()
        withUnsafeMutablePointer(to: &outerBox) { outerPtr in
            let outer = PanicHandler(hook: recordingPanicHook, context: UnsafeMutableRawPointer(outerPtr))
            Panic.withHook(outer) {
                var innerBox = PanicBox()
                withUnsafeMutablePointer(to: &innerBox) { innerPtr in
                    let inner = PanicHandler(hook: recordingPanicHook, context: UnsafeMutableRawPointer(innerPtr))
                    Panic.withHook(inner) {
                        runtimeAssert(false, "inner")
                    }
                    let innerCount = innerPtr.pointee.records.count
                    #expect(innerCount == 1)
                }
                runtimeAssert(false, "outer")
            }
            let outerCount = outerPtr.pointee.records.count
            #expect(outerCount == 1)
            let outerMessage = outerPtr.pointee.records.first?.message ?? ""
            #expect(outerMessage.contains("outer"))
        }
    }

    @Test("line numbers arrive intact through the hook")
    func testLineNumbers() {
        let expectedLine: UInt
        let records: [PanicRecord]
        (records, expectedLine) = withRecorder {
            let line: UInt = #line + 1
            runtimeAssert(false, "line-probe")
            return line
        }
        #expect(records.count == 1)
        #expect(records[0].line == UInt32(expectedLine))
    }

    @Test("PanicMessage overloads: InlineString diagnostics assemble without ambiguity")
    func testPanicMessageOverloads() {
        let (records, _) = withRecorder {
            var m = InlineString<64>()
            m.writeString("count=")
            m.writeInt(42)
            runtimePrecondition(false, m)
            runtimePrecondition(positive: false, negative: true, m)
            runtimeAssert(false, m)
            runtimeAssert(false, "count=42" as StaticString)  // existing stack path
        }
        #expect(records.count == 4)
        #expect(records[0].message == "Precondition Failed: count=42")
        #expect(records[1].message == "Precondition (Positive Space) Failed: count=42")
        #expect(records[2].message == "Assertion Failed: count=42")
        // Byte-identical hook output between the old StaticString reporter and
        // the new generic PanicMessage reporter for the same message.
        #expect(records[3].message == records[2].message)
    }
}

// Compile-only probes: `panic` must accept a dynamic `InlineString` message,
// and a literal must keep resolving to the existing StaticString overload
// (no ambiguity). Never called: `panic` traps by design.
private func panicInlineStringCompileProbe(_ m: InlineString<64>) {
    panic(m)
}

private func panicLiteralCompileProbe() {
    panic("literal")
}
