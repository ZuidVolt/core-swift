// Tests/OutcomeTests.swift
//
// Behavioral parity with the py2c `Base` Outcome design, plus proofs for the
// explicit-allocator copy-in bridges and the hot-path Optional -> Result/Outcome
// pipeline lifts.
//
// NOTE: `#expect` cannot capture property access on `~Copyable` values, so reads
// of `List`-backed state are hoisted into locals first (same pattern as the pool
// and builder heap tests).

import Core
import Testing

// MARK: - Test faults

enum ParseFault: Error, Sendable, Equatable {
    case invalidToken
    case missingSemicolon
    case badArity(Int)
}

/// Trivially relocatable fault for the explicit-allocator bridges
/// (`List<E>` requires `E: BitwiseCopyable` for memcpy relocation).
enum CodeFault: Error, Sendable, Equatable, BitwiseCopyable {
    case full
    case corrupt
    case timeout
}

@Suite("Outcome Behavioral Tests")
struct OutcomeBehaviorTests {

    @Test("pure is perfect, record/appending accumulate")
    func testAccumulation() {
        var outcome = Outcome<Int, ParseFault>.pure(1)
        #expect(outcome.isPerfect)
        outcome.record(.invalidToken)
        let faultsAfterRecord = outcome.faults
        #expect(faultsAfterRecord == [.invalidToken])
        let next = outcome.appending(.missingSemicolon)
        #expect(next.value == 1)
        let faultsAfterAppend = next.faults
        #expect(faultsAfterAppend == [.invalidToken, .missingSemicolon])
    }

    @Test("map carries faults, mapFaults retypes them")
    func testMapTransforms() {
        let outcome = Outcome<Int, ParseFault>(value: 21, faults: [.invalidToken])
        let mapped = outcome.map { $0 * 2 }
        #expect(mapped.value == 42)
        let mappedFaults = mapped.faults
        #expect(mappedFaults == [.invalidToken])

        let retyped = outcome.mapFaults { _ in CodeFault.corrupt }
        let retypedFaults = retyped.faults
        #expect(retypedFaults == [.corrupt])
        #expect(retyped.value == 21)
    }

    @Test("flatMap concatenates both fault arrays, zip tuples values")
    func testFlatMapAndZip() {
        let first = Outcome<Int, ParseFault>(value: 1, faults: [.invalidToken])
        let chained = first.flatMap { v in
            Outcome<String, ParseFault>(value: "v\(v)", faults: [.missingSemicolon])
        }
        #expect(chained.value == "v1")
        let chainedFaults = chained.faults
        #expect(chainedFaults == [.invalidToken, .missingSemicolon])

        let second = Outcome<String, ParseFault>(value: "ok", faults: [.badArity(2)])
        let zipped = first.zip(second)
        #expect(zipped.value == (1, "ok"))
        let zippedFaults = zipped.faults
        #expect(zippedFaults == [.invalidToken, .badArity(2)])
    }

    @Test("recover branches only when faults exist")
    func testRecover() {
        let clean = Outcome<Int, ParseFault>.pure(7)
        let kept = clean.recover { _ in Outcome(value: -1, faults: []) }
        #expect(kept.value == 7)

        let dirty = Outcome<Int, ParseFault>(value: 7, faults: [.invalidToken])
        let fixed = dirty.recover { _ in Outcome(value: 0, faults: []) }
        #expect(fixed.value == 0)
        #expect(fixed.isPerfect)
    }

    @Test("lossy exits keep first fault only")
    func testLossyExits() throws {
        let dirty = Outcome<Int, ParseFault>(value: 5, faults: [.invalidToken, .missingSemicolon])
        let asResult = dirty.toResult()
        switch asResult {
        case .success: Issue.record("Expected failure")
        case .failure(let fault): #expect(fault == .invalidToken)
        }

        do {
            _ = try dirty.orThrow()
            Issue.record("Expected throw")
        } catch {
            #expect(error == .invalidToken)
        }

        let clean = Outcome<Int, ParseFault>.pure(9)
        let cleanResult = clean.toResult()
        switch cleanResult {
        case .success(let value): #expect(value == 9)
        case .failure: Issue.record("Expected success")
        }
        let unwrapped = try clean.orThrow()
        #expect(unwrapped == 9)
    }

    @Test("lossless exits preserve every fault")
    func testLosslessExits() throws {
        let dirty = Outcome<Int, ParseFault>(value: 5, faults: [.invalidToken, .missingSemicolon])

        let accumulated = dirty.toAccumulatedResult()
        switch accumulated {
        case .success: Issue.record("Expected failure")
        case .failure(let wrapper):
            #expect(wrapper.faults == [.invalidToken, .missingSemicolon])
        }

        do {
            _ = try dirty.orThrowAll()
            Issue.record("Expected throw")
        } catch {
            var seen: [ParseFault] = []
            for fault in error { seen.append(fault) }
            #expect(seen == [.invalidToken, .missingSemicolon])
        }

        let (value, faults) = dirty.toTuple()
        #expect(value == 5)
        #expect(faults == [.invalidToken, .missingSemicolon])

        let unpacked: String = dirty.unpack { v, fs in "\(v):\(fs.count)" }
        #expect(unpacked == "5:2")
    }

    @Test("tryMap bridges typed-throwing closures, tapError observes")
    func testTryMapAndTap() throws {
        enum IOError: Error, Equatable { case writeFailed }
        let outcome = Outcome<Int, ParseFault>(value: 3, faults: [.invalidToken])

        let doubled = try outcome.tryMap { (v: Int) throws(IOError) in v * 2 }
        #expect(doubled.value == 6)
        let doubledFaults = doubled.faults
        #expect(doubledFaults == [.invalidToken])

        do {
            _ = try outcome.tryMap { (_: Int) throws(IOError) in throw IOError.writeFailed }
            Issue.record("Expected throw")
        } catch {
            #expect(error == .writeFailed)
        }

        var tapped: [ParseFault] = []
        let returned = outcome.tapError { tapped = $0 }
        #expect(tapped == [.invalidToken])
        #expect(returned.value == 3)

        var cleanTapped = false
        _ = Outcome<Int, ParseFault>.pure(1).tapError { _ in cleanTapped = true }
        #expect(!cleanTapped)
    }

    @Test("collectOutcome preserves all values and faults")
    func testCollectOutcome() {
        let outcomes = [
            Outcome(value: 1, faults: [] as [ParseFault]),
            Outcome(value: 2, faults: [.invalidToken]),
            Outcome(value: 3, faults: [.missingSemicolon, .badArity(1)]),
        ]
        let combined: Outcome<[Int], ParseFault> = outcomes.collectOutcome()
        #expect(combined.value == [1, 2, 3])
        let combinedFaults = combined.faults
        #expect(combinedFaults == [.invalidToken, .missingSemicolon, .badArity(1)])
    }
}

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

@Suite("Result and Optional Pipeline Tests")
struct ResultOptionalPipelineTests {

    @Test("tap and tapError observe without mutating")
    func testTaps() {
        var seenSuccess: Int? = nil
        var seenFailure: ParseFault? = nil
        let ok: Result<Int, ParseFault> = .success(5)
        let returned = ok.tap { seenSuccess = $0 }.tapError { seenFailure = $0 }
        #expect(seenSuccess == 5)
        #expect(seenFailure == nil)
        switch returned {
        case .success(let value): #expect(value == 5)
        case .failure: Issue.record("Expected success")
        }

        let err: Result<Int, ParseFault> = .failure(.invalidToken)
        _ = err.tap { _ in seenSuccess = -1 }.tapError { seenFailure = $0 }
        #expect(seenFailure == .invalidToken)
        #expect(seenSuccess == 5)
    }

    @Test("mapError, recover, eraseToAnyError, toOutcome")
    func testResultTransforms() {
        let err: Result<Int, ParseFault> = .failure(.badArity(3))
        let remapped = err.mapError { _ in CodeFault.corrupt }
        switch remapped {
        case .success: Issue.record("Expected failure")
        case .failure(let fault): #expect(fault == .corrupt)
        }

        let recovered = err.recover { _ in .success(0) }
        switch recovered {
        case .success(let value): #expect(value == 0)
        case .failure: Issue.record("Expected recovery")
        }

        let erased: Result<Int, any Error> = err.eraseToAnyError { v in
            Result<Int, CodeFault>.success(v)
        }
        switch erased {
        case .success: Issue.record("Expected failure")
        case .failure(let fault): #expect(fault is ParseFault)
        }

        let nilable: Result<Int?, ParseFault> = .failure(.missingSemicolon)
        let asOutcome = nilable.toOutcome()
        #expect(asOutcome.value == nil)
        let outcomeFaults = asOutcome.faults
        #expect(outcomeFaults == [.missingSemicolon])
    }

    @Test("Optional orThrow, toResult, filter, unwrap-recording")
    func testOptionalLifts() throws {
        let present: Int? = 11
        let unwrapped = try present.orThrow(ParseFault.invalidToken)
        #expect(unwrapped == 11)

        let absent: Int? = nil
        do {
            _ = try absent.orThrow(ParseFault.invalidToken)
            Issue.record("Expected throw")
        } catch {
            #expect(error == .invalidToken)
        }

        let asResult = absent.toResult(error: ParseFault.missingSemicolon)
        switch asResult {
        case .success: Issue.record("Expected failure")
        case .failure(let fault): #expect(fault is ParseFault)
        }

        #expect(present.filter { $0 > 10 } == 11)
        #expect(present.filter { $0 > 100 } == nil)

        let repaired = absent.unwrap(default: -1, recording: ParseFault.invalidToken)
        #expect(repaired.value == -1)
        let repairedFaults = repaired.faults
        #expect(repairedFaults == [.invalidToken])

        let intact = present.unwrap(default: -1, recording: ParseFault.invalidToken)
        #expect(intact.value == 11)
        #expect(intact.isPerfect)
    }

    @Test("hot-path Optional lifts once into a Result pipeline")
    func testHotPathLift() {
        // Mirrors the pool fast path: Optional per element, Result per batch.
        var pool = BoundedGenerationalPool<Int, 4>()
        var hits = 0
        for i in 0..<4 {
            if let key = pool.tryInsert(i) {
                let lifted = pool[key].toResult(error: ParseFault.invalidToken)
                hits += (try? lifted.orThrow()) ?? -100
            }
        }
        #expect(hits == 6)
        let miss = pool[SlotKey(index: 99, generation: 1)].toResult(error: ParseFault.invalidToken)
        switch miss {
        case .success: Issue.record("Expected failure")
        case .failure: break
        }
    }
}
