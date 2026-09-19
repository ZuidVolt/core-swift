// Tests/ErrorHandling/OutcomeBridgeTests.swift
//
// Sealing faults from explicit-allocator buffers into Outcomes, plus the
// hot-path Optional → Result/Outcome pipeline lifts. Fault vocabulary lives
// in Support/ErrorFixtures.swift; counting allocator in AllocationHelpers.swift.

import Core
import Testing

@Suite("Outcome Allocator Bridge Tests")
struct OutcomeBridgeTests {

    @Test("seal faults from an explicit-allocator List with one upfront alloc")
    func testSealFromList() {
        var box = CountBox()
        withUnsafeMutablePointer(to: &box) { boxPtr in
            let alloc = Allocator(
                proc: countingAllocProc,
                context: UnsafeMutableRawPointer(boxPtr)
            )
            var scratch = List<CodeFault>(capacity: 4, allocator: alloc)
            scratch.append(.full)
            scratch.append(.corrupt)
            scratch.append(.timeout)
            #expect(boxPtr.pointee.allocs == 1, "Accumulation must use the single upfront buffer")

            let outcome = Outcome<Int, CodeFault>(value: 42, faults: scratch)
            #expect(outcome.value == 42)
            let sealed = outcome.faults
            #expect(sealed == [.full, .corrupt, .timeout])
            #expect(outcome.isPerfect == false)
            // Sealing copies into compiler-managed storage: allocator untouched.
            #expect(boxPtr.pointee.allocs == 1, "Seal must not allocate through the explicit allocator")
        }
    }

    @Test("seal faults from a Span view")
    func testSealFromSpan() {
        var scratch = List<CodeFault>(capacity: 4)
        scratch.append(.corrupt)
        scratch.append(.timeout)
        let outcome = scratch.withSpan { span in
            Outcome<Int, CodeFault>(value: 7, faults: span)
        }
        #expect(outcome.value == 7)
        let sealed = outcome.faults
        #expect(sealed == [.corrupt, .timeout])
    }

    @Test("record(contentsOf:) flushes scratch buffers into diagnostics")
    func testRecordContentsOf() {
        var scratch = List<CodeFault>(capacity: 4)
        scratch.append(.full)
        scratch.append(.timeout)
        var outcome = Outcome<Int, CodeFault>.pure(1)
        outcome.record(contentsOf: scratch)
        let flushed = outcome.faults
        #expect(flushed == [.full, .timeout])
        outcome.record(.corrupt)
        let afterDirect = outcome.faults
        #expect(afterDirect == [.full, .timeout, .corrupt])

        // Span variant merges slices without retaining the view.
        scratch.withSpan { span in
            outcome.record(contentsOf: span.extracting(0..<1))
        }
        let afterSpan = outcome.faults
        #expect(afterSpan == [.full, .timeout, .corrupt, .full])
    }

    @Test("empty bridge sources seal to perfect outcomes")
    func testEmptyBridgeSealsPerfect() {
        let empty = List<CodeFault>(capacity: 0)
        let outcome = Outcome<Int, CodeFault>(value: 1, faults: empty)
        #expect(outcome.isPerfect)
        #expect(outcome.value == 1)
    }
}
