// Tests/Core/ErrorHandling/OutcomeStorageTests.swift
//
// Drafting-lane coverage for storage-generic Outcomes:
// - `[E]` (the forwarding alias) and `InlineFaults` must agree with a model
//   across every combinator: faults are never lost, reordered or duplicated.
// - Fault storage must be placeable in an Arena or fully inline without
//   touching the compiler-managed heap.
// - Fault payloads with ARC resources must be released exactly once.

import Core
import PropertyBased
import Testing

// MARK: - Lifecycle fixtures

/// Shared deinit-visible counters. The suite is single-threaded; the unchecked
/// conformance keeps the fixture usable as a `Sendable` fault payload.
final class FaultResourceCounter: @unchecked Sendable {
    var live = 0
    var created = 0
}

final class FaultResource: @unchecked Sendable {
    let counter: FaultResourceCounter

    init(counter: FaultResourceCounter) {
        self.counter = counter
        counter.live += 1
        counter.created += 1
    }

    deinit {
        counter.live -= 1
    }
}

struct TrackedFault: Error, Sendable {
    let resource: FaultResource

    init(counter: FaultResourceCounter) {
        self.resource = FaultResource(counter: counter)
    }
}

// MARK: - Storage behavior

@Suite("Outcome Storage Tests")
struct OutcomeStorageTests {

    @Test("inline storage runs the full combinator pipeline")
    func testInlineCombinators() {
        var first = InlineOutcome<Int, ParseFault, 8>(value: 1)
        first.record(.invalidToken)

        let mapped = first.map { $0 * 2 }
        #expect(mapped.value == 2)
        #expect(mapped.faults.elements == [.invalidToken])

        let chained = mapped.flatMap { value in
            var next = InlineOutcome<Int, ParseFault, 8>(value: value + 1)
            next.record(.missingSemicolon)
            return next
        }
        #expect(chained.value == 3)
        #expect(chained.faults.elements == [.invalidToken, .missingSemicolon])

        let zipped = first.zip(chained)
        #expect(zipped.value == (1, 3))
        #expect(zipped.faults.elements == [.invalidToken, .invalidToken, .missingSemicolon])

        let recovered = first.recover { faults in
            InlineOutcome<Int, ParseFault, 8>(value: faults.count)
        }
        #expect(recovered.value == 1)
        #expect(recovered.isPerfect)

        let retyped: Outcome<Int, CodeFault> = first.mapFaults { _ in .corrupt }
        #expect(retyped.value == 1)
        #expect(retyped.faults == [.corrupt])
    }

    @Test("inline outcomes seal from List and Span bridges")
    func testInlineSeals() {
        var scratch = List<CodeFault>(capacity: 4)
        scratch.append(.full)
        scratch.append(.timeout)

        let fromList = InlineOutcome<Int, CodeFault, 4>(value: 7, faults: scratch)
        #expect(fromList.value == 7)
        #expect(fromList.faults.elements == [.full, .timeout])

        let fromSpan = scratch.withSpan { span in
            InlineOutcome<Int, CodeFault, 4>(value: 8, faults: span)
        }
        #expect(fromSpan.faults.elements == [.full, .timeout])

        var merged = InlineOutcome<Int, CodeFault, 4>(value: 9)
        merged.record(contentsOf: scratch)
        #expect(merged.faults.elements == [.full, .timeout])
    }

    @Test("collectOutcome concatenates inline fault stores")
    func testCollectInline() {
        var a = InlineOutcome<Int, ParseFault, 16>(value: 1)
        a.record(.invalidToken)
        var b = InlineOutcome<Int, ParseFault, 16>(value: 2)
        b.record(.missingSemicolon)
        b.record(.badArity(1))

        let combined: InlineOutcome<[Int], ParseFault, 16> = [a, b].collectOutcome()
        #expect(combined.value == [1, 2])
        #expect(combined.faults.elements == [.invalidToken, .missingSemicolon, .badArity(1)])
    }

    @Test("collectOutcome(into:) decouples aggregate capacity from element capacity")
    func testCollectIntoWiderStore() {
        // Each element can hold 2 faults, but the aggregate needs 4: the plain
        // form would reuse capacity 2 and trap, the explicit sink does not.
        var a = InlineOutcome<Int, ParseFault, 2>(value: 1)
        a.record(.invalidToken)
        a.record(.missingSemicolon)
        var b = InlineOutcome<Int, ParseFault, 2>(value: 2)
        b.record(.badArity(1))
        b.record(.badArity(2))

        let combined: InlineOutcome<[Int], ParseFault, 16> =
            [a, b].collectOutcome(into: InlineFaults<16, ParseFault>.self)
        #expect(combined.value == [1, 2])
        #expect(combined.faults.elements == [.invalidToken, .missingSemicolon, .badArity(1), .badArity(2)])
    }

    @Test("mapFaults(into:) keeps bounded storage")
    func testMapFaultsInto() {
        var source = InlineOutcome<Int, ParseFault, 4>(value: 3)
        source.record(.invalidToken)
        source.record(.missingSemicolon)

        let mapped: InlineOutcome<Int, CodeFault, 4> =
            source.mapFaults({ _ in CodeFault.corrupt }, into: InlineFaults<4, CodeFault>.self)
        #expect(mapped.value == 3)
        #expect(mapped.faults.elements == [.corrupt, .corrupt])
    }

    @Test("default and inline storage have the same value/exit semantics")
    func testExitParity() throws {
        let defaultOutcome = Outcome<Int, ParseFault>(value: 5, faults: [.invalidToken, .badArity(2)])
        var inlineOutcome = InlineOutcome<Int, ParseFault, 4>(value: 5)
        inlineOutcome.record(.invalidToken)
        inlineOutcome.record(.badArity(2))

        #expect(defaultOutcome.toTuple().0 == inlineOutcome.toTuple().0)
        #expect(defaultOutcome.toTuple().1 == inlineOutcome.faults.elements)

        let defaultResult = defaultOutcome.toAccumulatedResult()
        let inlineResult = inlineOutcome.toAccumulatedResult()
        switch (defaultResult, inlineResult) {
        case (.failure(let lhs), .failure(let rhs)):
            #expect(lhs.faults == rhs.faults)
        default:
            Issue.record("Expected both to be failures")
        }

        let unpackedInline: Int = inlineOutcome.unpack { value, faults in value + faults.count }
        #expect(unpackedInline == 7)
    }

    @Test("fault resources are released exactly once")
    func testFaultLifecycle() {
        let counter = FaultResourceCounter()
        do {
            var arrayOutcome = Outcome<Int, TrackedFault>(value: 0)
            for _ in 0..<4 {
                arrayOutcome.record(TrackedFault(counter: counter))
            }
            #expect(counter.live == 4)

            // Copies share the same fault payloads; they must not duplicate them.
            let mapped = arrayOutcome.map { $0 + 1 }
            let zipped = mapped.zip(arrayOutcome)
            #expect(counter.live == 4)
            #expect(zipped.faults.count == 8)

            var inlineFaults = InlineFaults<8, TrackedFault>()
            for _ in 0..<4 {
                inlineFaults.append(TrackedFault(counter: counter))
            }
            #expect(counter.live == 8)
            do {
                let inlineCopy = inlineFaults
                #expect(counter.live == 8)
                #expect(inlineCopy.count == 4)
            }

            inlineFaults.removeAll()
            #expect(counter.live == 4, "removeAll must release every inline payload")
            inlineFaults.append(TrackedFault(counter: counter))
            #expect(counter.live == 5, "removed slots must be reusable")
        }
        #expect(counter.live == 0, "every fault payload must be destroyed exactly once")
        #expect(counter.created == 9)
    }
}

// MARK: - Property-based differential model

@Suite("Outcome Storage Property Tests")
struct OutcomeStoragePropertyTests {

    enum ModelFault: Error, Sendable, Equatable {
        case alpha
        case beta(Int)
        case gamma
    }

    enum ModelThrown: Error, Sendable, Equatable {
        case boom
    }

    static func fault(_ state: Int) -> ModelFault {
        switch state % 3 {
        case 0: return .alpha
        case 1: return .beta(state % 7)
        default: return .gamma
        }
    }

    /// Applies the same pseudo-random operation sequence to default and inline
    /// storage and checks both against a plain-array model after every step.
    @Test("default and inline storage match a model over random op sequences")
    func testStorageDifferential() async {
        await propertyCheck(input: Gen.int(in: 0...10_000)) { seed in
            var modelValue = 0
            var modelFaults: [ModelFault] = []

            var arrayOutcome = Outcome<Int, ModelFault>.pure(0)
            var inlineOutcome = InlineOutcome<Int, ModelFault, 16>(value: 0)

            var state = seed
            for step in 0..<6 {
                state = state &* 1_103_515_245 &+ 12_345
                let op = (state >> 16) % 6
                let fault = Self.fault(state)

                switch op {
                case 0:
                    arrayOutcome.record(fault)
                    inlineOutcome.record(fault)
                    modelFaults.append(fault)
                case 1:
                    arrayOutcome = arrayOutcome.appending(fault)
                    inlineOutcome = inlineOutcome.appending(fault)
                    modelFaults.append(fault)
                case 2:
                    arrayOutcome = arrayOutcome.map { $0 + step }
                    inlineOutcome = inlineOutcome.map { $0 + step }
                    modelValue += step
                case 3:
                    arrayOutcome = arrayOutcome.flatMap { value in
                        Outcome<Int, ModelFault>(value: value * 2, faults: [fault])
                    }
                    inlineOutcome = inlineOutcome.flatMap { value in
                        var next = InlineOutcome<Int, ModelFault, 16>(value: value * 2)
                        next.record(fault)
                        return next
                    }
                    modelValue *= 2
                    modelFaults.append(fault)
                case 4:
                    let other = Outcome<Int, ModelFault>(value: step, faults: [fault])
                    var inlineOther = InlineOutcome<Int, ModelFault, 16>(value: step)
                    inlineOther.record(fault)
                    arrayOutcome = arrayOutcome.zip(other).map { $0.0 + $0.1 }
                    inlineOutcome = inlineOutcome.zip(inlineOther).map { $0.0 + $0.1 }
                    modelValue += step
                    modelFaults.append(fault)
                default:
                    // tryMap is typed-throws: faults ride through untouched.
                    do {
                        arrayOutcome = try arrayOutcome.tryMap { value throws(ModelThrown) in value + 1 }
                        inlineOutcome = try inlineOutcome.tryMap { value throws(ModelThrown) in value + 1 }
                        modelValue += 1
                    } catch {
                        Issue.record("tryMap unexpectedly threw")
                    }
                }

                #expect(arrayOutcome.value == modelValue)
                #expect(arrayOutcome.faults == modelFaults)
                #expect(inlineOutcome.value == modelValue)
                #expect(inlineOutcome.faults.elements == modelFaults)
                #expect(inlineOutcome.faults.elements == arrayOutcome.faults)
            }
        }
    }
}

// MARK: - FaultStore conformance

@inline(never)
func storeSummary<S: FaultStore>(_ store: S) -> (count: Int, isEmpty: Bool) {
    (store.count, store.isEmpty)
}

@inline(never)
func storeSnapshot<S: FaultStore>(_ store: S) -> [S.Element] {
    store.elements
}

/// Guards the public `Array: FaultStore` conformance: generic code must accept
/// arrays, and the stdlib `append(contentsOf:)` overloads must keep resolving
/// exactly as before the conformance existed.
@Suite("Array FaultStore Conformance Tests")
struct ArrayFaultStoreConformanceTests {
    @Test("generic FaultStore code accepts Array without ambiguity")
    func testArrayAsFaultStore() {
        let numbers = [3, 1, 2]
        let summary = storeSummary(numbers)
        #expect(summary.count == 3)
        #expect(!summary.isEmpty)
        #expect(storeSnapshot(numbers) == [3, 1, 2])
        #expect(storeSummary([] as [Int]).isEmpty)

        let nested: [[Int]] = [[1], [2]]
        #expect(storeSummary(nested).count == 2)

        // Existing stdlib overloads must keep resolving exactly as before.
        var target = [1, 2]
        target.append(contentsOf: [3, 4])
        target.append(contentsOf: ArraySlice([5]))
        target.append(contentsOf: UnsafeBufferPointer(start: nil, count: 0))
        #expect(target == [1, 2, 3, 4, 5])

        // The unique-name requirement is callable directly.
        var store = [10]
        store.appendFaults(contentsOf: [20, 30])
        #expect(store == [10, 20, 30])
        #expect(store.first == 10)
        var seen: [Int] = []
        store.forEachElement { seen.append($0) }
        #expect(seen == [10, 20, 30])
    }
}

// MARK: - Allocation behavior

@Suite("Outcome Storage Allocation Tests")
struct OutcomeStorageAllocationTests {

    @Test("arena-backed fault accumulation uses one backing allocation and no frees")
    func testArenaBackedAccumulation() {
        var box = CountBox()
        withUnsafeMutablePointer(to: &box) { boxPtr in
            let counting = Allocator(
                proc: countingAllocProc,
                context: UnsafeMutableRawPointer(boxPtr)
            )
            let capacity = 256
            guard let raw = counting.allocate(bytes: capacity, alignment: 16) else {
                Issue.record("arena backing allocation failed")
                return
            }
            defer { counting.deallocate(pointer: raw, bytes: capacity) }

            var arena = Arena(buffer: UnsafeMutableRawBufferPointer(start: raw, count: capacity))
            var scratch = List<CodeFault>(in: &arena, capacity: 8)
            scratch.append(.full)
            scratch.append(.corrupt)
            scratch.append(.timeout)

            // The hot-path tier accumulates in arena memory: no allocator calls.
            #expect(boxPtr.pointee.allocs == 1, "only the arena backing is allocated")
            #expect(boxPtr.pointee.frees == 0)

            // Sealing copies once into compiler-managed diagnostic storage.
            let sealed = Outcome<Int, CodeFault>(value: 42, faults: scratch)
            #expect(sealed.faults == [.full, .corrupt, .timeout])
            #expect(boxPtr.pointee.allocs == 1, "the seal must not allocate through the explicit allocator")
        }
    }

    @Test("inline fault storage issues no allocator requests, even when sealed")
    func testInlineStorageSealedProbe() {
        Allocator.probing(over: .system) { _, probe in
            probe.seal(trapping: true)

            var outcome = InlineOutcome<Int, CodeFault, 16>(value: 0)
            for _ in 0..<4 {
                outcome.record(.corrupt)
            }
            let chained = outcome.flatMap { value in
                var next = InlineOutcome<Int, CodeFault, 16>(value: value + 1)
                next.record(.timeout)
                return next
            }
            #expect(chained.value == 1)
            #expect(chained.faults.count == 5)
            #expect(probe.statistics.allocations == 0)
            #expect(probe.statistics.deniedAfterSeal == 0)
        }
    }
}
