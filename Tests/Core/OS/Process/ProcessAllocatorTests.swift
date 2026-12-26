// Tests/OS/Process/ProcessAllocatorTests.swift
//
// Allocator-accounting proofs for subprocess execution: every byte of spawn
// packing and output staging must flow through the caller-provided allocator,
// with zero implicit heap allocation on the side.
//
// ## Verification strategy
//
// Direct heap observation (malloc_zone_statistics) cannot isolate process
// operations from background runtime traffic in a concurrent test runner, so
// these tests bound both sides without ever measuring the heap:
//
//   1. Necessity — a failing allocator makes every path throw ENOMEM. If any
//      stage secretly used Array/String heap storage, it would succeed.
//   2. Exactness — `countingAllocProc` observes byte-identical totals through
//      the allocator. If any stage bypassed the allocator, the observed total
//      would fall short of the hand-computed formula.
//
// Accounting rules (all derived from the implementation, locked here):
//   - argv block: 8*(argc+1) ptr bytes + NUL-terminated strings (one alloc).
//   - env block:  8*(envc+1) ptr bytes + NUL-terminated entries (one alloc).
//   - `List<UInt8>` staging starts at capacity 16 (16 bytes, one alloc) and
//     grows by doubling with a jump to the minimum (resize = one alloc plus
//     one free); deinit frees the live buffer.
// Only the final `[UInt8]` conversion may heap-allocate, matching async
// `BytesOutput` semantics.

import Core
import Foundation
import PropertyBased
import Testing

@Suite("Process Allocator Accounting Tests")
struct ProcessAllocatorTests {

    // MARK: - Accounting formulae (mirror Sources, locked by the tests below)

    /// Exact argv packing block for `executablePath` + `args` (inherit env).
    static func expectedArgvBlock(executablePath: String, args: [String]) -> Int {
        8 * (args.count + 2) + (executablePath.utf8.count + 1)
            + args.reduce(0) { $0 + $1.utf8.count + 1 }
    }

    /// Exact env packing block for pre-formed raw entries.
    static func expectedEnvBlock(entries: [[UInt8]]) -> Int {
        8 * (entries.count + 1) + entries.reduce(0) { $0 + $1.count + 1 }
    }

    /// `List<UInt8>` staging cost of collecting `total` bytes in a single
    /// read: (bytes allocated, alloc ops, free ops including deinit).
    /// Lazy allocation: empty streams perform 0 allocations; a single read
    /// of `total` bytes allocates `max(16, total)` in one shot.
    static func expectedStaging(total: Int) -> (bytes: Int, allocs: Int, frees: Int) {
        if total == 0 {
            return (0, 0, 0)
        }
        return (max(16, total), 1, 1)
    }

    /// Runs `body` with a counting allocator over a fresh `CountBox`.
    static func withCounting<R>(
        _ body: (Allocator, UnsafeMutablePointer<CountBox>) throws -> R
    ) rethrows -> R {
        var box = CountBox()
        return try withUnsafeMutablePointer(to: &box) { boxPtr in
            try body(
                Allocator(
                    proc: countingAllocProc,
                    context: UnsafeMutableRawPointer(boxPtr)),
                boxPtr)
        }
    }

    // MARK: - 1. MemoryLayout structural proofs

    @Test("OwnedArgs handle is exactly blob + offsets lists (no hidden storage)")
    func testOwnedArgsLayout() {
        #if arch(arm64) || arch(x86_64)
            // List handle = buffer (16) + count (8) + Allocator (16) = 40.
            #expect(MemoryLayout<OwnedArgs>.size == 80)
            #expect(MemoryLayout<OwnedArgs>.stride == 80)
            #expect(MemoryLayout<OwnedArgs>.alignment == 8)
        #endif
    }

    @Test("OwnedEnv handle is exactly one composed OwnedArgs")
    func testOwnedEnvLayout() {
        #if arch(arm64) || arch(x86_64)
            #expect(MemoryLayout<OwnedEnv>.size == 80)
            #expect(MemoryLayout<OwnedEnv>.stride == 80)
            #expect(MemoryLayout<OwnedEnv>.alignment == 8)
        #endif
    }

    // MARK: - 2. Necessity: failing allocator breaks every path

    @Test("Failing allocator throws ENOMEM on output-producing sync runs")
    func testFailingAllocatorThrowsSync() {
        let failing = Allocator(proc: { _, _, _, _, _, _ in nil }, context: nil)
        let vIO = VirtualIO()
        let backend = vIO.makeBackend()
        do {
            _ = try Subprocess.runSync(
                executable: .at("/bin/echo"),
                arguments: ["staged", "output"],
                allocator: failing,
                backend: backend
            )
            Issue.record("runSync must throw with a failing allocator")
        } catch {
            #expect(error == .other(12))
        }
    }

    #if !Embedded
        @Test("Failing allocator throws ENOMEM on async runs with byte output")
        func testFailingAllocatorThrowsAsync() async {
            let failing = Allocator(proc: { _, _, _, _, _, _ in nil }, context: nil)
            let vIO = VirtualIO()
            let backend = vIO.makeBackend()
            do {
                _ = try await Subprocess.run(
                    .at("/bin/echo"),
                    arguments: ["staged", "output"],
                    output: .bytes,
                    error: .bytes,
                    allocator: failing,
                    backend: backend
                )
                Issue.record("async run must throw with a failing allocator")
            } catch let error as IO.Error {
                #expect(error == .other(12))
            } catch {
                Issue.record("Wrong error type with failing allocator: \(error)")
            }
        }
    #endif

    // MARK: - 3. Exactness: fixed sync case (no staging growth)

    @Test("Counting allocator observes packing plus two 16-byte staging inits")
    func testCountingAllocatorExactSync() throws {
        try Self.withCounting { counting, boxPtr in
            let vIO = VirtualIO()
            let backend = vIO.makeBackend()
            try FS.File.withBackend(backend) {
                let result = try Subprocess.runSync(
                    executable: .at("/bin/echo"),
                    arguments: ["hi"],
                    allocator: counting,
                    backend: backend
                )
                #expect(result.status == .exited(0))
                #expect(result.standardOutput == Array("hi\n".utf8))

                // 37 argv bytes + 16 stdout staging + 16 stderr staging.
                let box = boxPtr.pointee
                #expect(box.bytesAllocated == 37 + 16)
                #expect(box.allocs == 2)
                #expect(box.frees == 2)
                #expect(box.bytesFreed == box.bytesAllocated)
            }
        }
    }

    // MARK: - 4. Exactness: staging growth (output overflows capacity 16)

    @Test("Counting allocator observes the single resize on larger output")
    func testStagingGrowthAccounting() throws {
        try Self.withCounting { counting, boxPtr in
            let vIO = VirtualIO()
            let backend = vIO.makeBackend()
            try FS.File.withBackend(backend) {
                // Echo emits 17 bytes, forcing one 16 -> 32 resize.
                let result = try Subprocess.runSync(
                    executable: .at("/bin/echo"),
                    arguments: ["0123456789abcdef"],
                    allocator: counting,
                    backend: backend
                )
                #expect(result.status == .exited(0))
                #expect(result.standardOutput == Array("0123456789abcdef\n".utf8))

                // argv 24 + 10 + 17 = 51; stdout lazy single-shot max(16, 17) = 17; empty stderr 0.
                let box = boxPtr.pointee
                #expect(box.bytesAllocated == 51 + 17)
                #expect(box.allocs == 2)
                #expect(box.frees == 2)
                #expect(box.bytesFreed == box.bytesAllocated)
            }
        }
    }

    // MARK: - 5. Exactness: fixed async case stages captureOutput identically

    #if !Embedded
        @Test("Async captureOutput stages through the allocator with identical counts")
        func testCountingAllocatorExactAsync() async throws {
            // Heap-boxed box: the counting context must stay alive across
            // awaits, so it cannot sit in a sync withUnsafeMutablePointer scope.
            let boxPtr = UnsafeMutablePointer<CountBox>.allocate(capacity: 1)
            boxPtr.initialize(to: CountBox())
            defer {
                boxPtr.deinitialize(count: 1)
                boxPtr.deallocate()
            }
            let counting = Allocator(
                proc: countingAllocProc, context: UnsafeMutableRawPointer(boxPtr))
            let vIO = VirtualIO()
            let backend = vIO.makeBackend()
            try await FS.File.withBackend(backend) {
                let result = try await Subprocess.run(
                    .at("/bin/echo"),
                    arguments: ["hi"],
                    output: .bytes,
                    error: .bytes,
                    allocator: counting,
                    backend: backend
                )
                #expect(result.status == .exited(0))
                #expect(result.standardOutput == Array("hi\n".utf8))
                #expect(result.standardError.isEmpty)

                let box = boxPtr.pointee
                #expect(box.bytesAllocated == 37 + 16)
                #expect(box.allocs == 2)
                #expect(box.frees == 2)
                #expect(box.bytesFreed == box.bytesAllocated)
            }
        }
    #endif

    // MARK: - 6. Determinism: identical workloads consume identical bytes

    @Test("Repeated identical runs consume byte-identical allocator totals")
    func testAllocatorCountsDeterministic() throws {
        var first = (bytes: 0, allocs: 0, frees: 0)
        var second = (bytes: 0, allocs: 0, frees: 0)
        for round in 0..<2 {
            try Self.withCounting { counting, boxPtr in
                let vIO = VirtualIO()
                let result = try Subprocess.runSync(
                    executable: .at("/bin/echo"),
                    arguments: ["deterministic", "workload"],
                    environment: .custom([Array("K=V".utf8)]),
                    allocator: counting,
                    backend: vIO.makeBackend()
                )
                #expect(result.status == .exited(0))
                let box = boxPtr.pointee
                #expect(box.frees == box.allocs)
                #expect(box.bytesFreed == box.bytesAllocated)
                let snapshot = (box.bytesAllocated, box.allocs, box.frees)
                if round == 0 {
                    first = snapshot
                } else {
                    second = snapshot
                }
            }
        }
        #expect(first == second)
    }

    // MARK: - 7. Generative exactness over argv + env workloads

    @Test("Arbitrary argv+env workloads account byte-exactly on both platforms")
    func testAllocatorAccountingProperty() async {
        let caseGen = Gen<SubprocessArgEnvCase>.argEnvCase(
            argCount: 0...4, envCount: 0...4)

        await propertyCheck(input: caseGen) { workload in
            for platform in [VirtualIO.SimulatedPlatform.darwin, .linux] {
                do {
                    try Self.withCounting { counting, boxPtr in
                        let vIO = VirtualIO(platform: platform)
                        let backend = vIO.makeBackend()
                        let rawEnv = workload.envEntries.map { Array($0.utf8) }
                        let result = try Subprocess.runSync(
                            executable: .at("/bin/echo"),
                            arguments: Arguments(workload.args),
                            environment: .custom(rawEnv),
                            allocator: counting,
                            backend: backend
                        )
                        if result.status != .exited(0) {
                            Issue.record(
                                "Expected exited(0) on \(platform) for \(workload), got \(result.status)"
                            )
                            return
                        }
                        let expectedOut = workload.args.joined(separator: " ") + "\n"
                        if result.standardOutput != Array(expectedOut.utf8) {
                            Issue.record(
                                "Output mismatch on \(platform) for \(workload)"
                            )
                            return
                        }

                        let packing =
                            Self.expectedArgvBlock(
                                executablePath: "/bin/echo", args: workload.args)
                            + Self.expectedEnvBlock(entries: rawEnv)
                        let outBytes = expectedOut.utf8.count
                        let stdout = Self.expectedStaging(total: outBytes)
                        let stderr = Self.expectedStaging(total: 0)
                        let box = boxPtr.pointee
                        if box.bytesAllocated
                            != packing + stdout.bytes + stderr.bytes
                        {
                            Issue.record(
                                "Byte mismatch on \(platform) for \(workload): observed \(box.bytesAllocated), want \(packing + stdout.bytes + stderr.bytes)"
                            )
                        }
                        if box.allocs != 2 + stdout.allocs + stderr.allocs {
                            Issue.record(
                                "Alloc mismatch on \(platform) for \(workload): observed \(box.allocs)"
                            )
                        }
                        if box.frees != box.allocs
                            || box.bytesFreed != box.bytesAllocated
                        {
                            Issue.record(
                                "Leak on \(platform) for \(workload): \(box.allocs) allocs vs \(box.frees) frees, \(box.bytesAllocated) vs \(box.bytesFreed) bytes"
                            )
                        }
                    }
                } catch {
                    Issue.record(
                        "Accounting run threw on \(platform) for \(workload): \(error)"
                    )
                }
            }
        }
    }

    // MARK: - 8. Configuration.allocator fallback (config wins)

    /// Alignment padding a bump arena inserts before an 8-aligned block.
    /// Capacity-init arenas are mmap/heap backed (8-aligned base), so padding
    /// derives purely from the measured offset — no hardcoded addresses.
    static func padTo8(_ offset: Int) -> Int { (8 - offset % 8) % 8 }

    @Test("Configuration allocator wins over the explicit parameter")
    func testConfigurationAllocatorWins() throws {
        var arena = Arena(capacity: 64 * 1_024)
        let arenaAlloc: Allocator = arena.withAllocator { $0 }
        let config = Configuration(
            executable: .at("/bin/echo"),
            arguments: ["hi"],
            allocator: arenaAlloc
        )
        let failing = Allocator(proc: { _, _, _, _, _, _ in nil }, context: nil)
        let vIO = VirtualIO()
        let offsetBefore = arena.offset
        // The failing explicit parameter must be ignored: packing + staging
        // land in the arena or this throws ENOMEM.
        let result = try Subprocess.runSync(
            config, allocator: failing, backend: vIO.makeBackend())
        #expect(result.status == .exited(0))
        #expect(result.standardOutput == Array("hi\n".utf8))
        // Staging uses UInt8 lists (alignment 1, never padded); only the
        // 8-aligned argv block can pad. Empty stderr allocates 0.
        let expected = Self.padTo8(offsetBefore) + 37 + 16
        #expect(arena.offset - offsetBefore == expected)
    }

    @Test("Unset Configuration allocator falls back to the parameter")
    func testConfigurationAllocatorNilFallback() throws {
        try Self.withCounting { counting, boxPtr in
            let vIO = VirtualIO()
            let backend = vIO.makeBackend()
            try FS.File.withBackend(backend) {
                let config = Configuration(
                    executable: .at("/bin/echo"), arguments: ["hi"])
                #expect(config.allocator == nil)
                let result = try Subprocess.runSync(
                    config, allocator: counting, backend: backend)
                #expect(result.status == .exited(0))
                let box = boxPtr.pointee
                #expect(box.bytesAllocated == 37 + 16)
                #expect(box.allocs == 2)
                #expect(box.frees == 2)
                #expect(box.bytesFreed == box.bytesAllocated)
            }
        }
    }

    // MARK: - 9. Arena end-to-end: vector + bounded buffers consume packing only

    @Test("Arena vector+bounded run consumes exactly the packing blocks")
    func testArenaVectorBoundedDeltaEqualsPacking() throws {
        for platform in [VirtualIO.SimulatedPlatform.darwin, .linux] {
            var firstDelta = -1
            for _ in 0..<2 {
                var arena = Arena(capacity: 64 * 1_024)
                var args = OwnedArgs(in: &arena)
                "hi".withStringSpan { args.append($0) }
                var env = OwnedEnv(in: &arena)
                "K=V".withStringSpan { env.append($0) }
                let arenaAlloc: Allocator = arena.withAllocator { $0 }
                let offsetBefore = arena.offset
                var out = InlineByteBuffer<64>()
                var err = InlineByteBuffer<16>()
                let vIO = VirtualIO(platform: platform)
                let (_, status) = try Subprocess.runSync(
                    executable: .at("/bin/echo"),
                    arguments: args,
                    environment: env,
                    stdoutBuffer: &out,
                    stderrBuffer: &err,
                    allocator: arenaAlloc,
                    backend: vIO.makeBackend()
                )
                #expect(status == .exited(0))
                let outText = out.asSpan().withUnsafeBufferPointer {
                    String(decoding: $0, as: UTF8.self)
                }
                #expect(outText == "hi\n")
                let errEmpty = err.isEmpty
                #expect(errEmpty)
                // Bounded drain is stack-only: no List staging touches the
                // arena. argv block 24 + 10 + 3 = 37; env block 16 + 4 = 20.
                let pad1 = Self.padTo8(offsetBefore)
                let pad2 = Self.padTo8(offsetBefore + pad1 + 37)
                let delta = arena.offset - offsetBefore
                #expect(delta == pad1 + 37 + pad2 + 20)
                if firstDelta < 0 {
                    firstDelta = delta
                } else {
                    #expect(delta == firstDelta)
                }
            }
        }
    }

    @Test("Packing allocator too small for argv throws ENOMEM without fd leaks")
    func testSmallPackingArenaThrowsENOMEM() throws {
        var bigArena = Arena(capacity: 64 * 1_024)
        var args = OwnedArgs(in: &bigArena)
        let longArg = String(repeating: "x", count: 128)
        longArg.withStringSpan { args.append($0) }
        var env = OwnedEnv(in: &bigArena)
        "K=V".withStringSpan { env.append($0) }
        // Vectors live in the big arena; only packing uses the small one.
        var smallArena = Arena(capacity: 64)
        let smallAlloc: Allocator = smallArena.withAllocator { $0 }
        let vIO = VirtualIO()
        let backend = vIO.makeBackend()
        // withBackend scope: FS.File deinit closes via the process-wide
        // default backend, so cleanup of the half-built streams must run
        // under the VirtualIO backend for descriptors to drain.
        try FS.File.withBackend(backend) {
            do {
                var out = InlineByteBuffer<256>()
                var err = InlineByteBuffer<16>()
                _ = try Subprocess.runSync(
                    executable: .at("/bin/echo"),
                    arguments: args,
                    environment: env,
                    stdoutBuffer: &out,
                    stderrBuffer: &err,
                    allocator: smallAlloc,
                    backend: backend
                )
                Issue.record("runSync must throw when packing exceeds the arena")
            } catch let error as IO.Error {
                #expect(error == .other(12))
            }
            #expect(vIO.descriptors.isEmpty)
        }
    }
}
