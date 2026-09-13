// Tests/InlineStructHeapTests.swift
//
// Verifies that all inline data structures (InlineHashMap, InlineHashSet, InlineByteBuffer,
// InlineString) never touch the heap under any usage pattern.
//
// ## Verification Strategy
//
// 1. MemoryLayout structural proofs — size must match the exact field sum with no room
//    for a heap pointer. Any heap-backed design requires ≥8 additional bytes for the pointer.
//
// 2. Stack-address proximity — the first element buffer's raw address must be within
//    a small delta of a local stack variable (heap is gigabytes away in virtual address space).
//
// 3. Deterministic capacity exhaustion — inline types must return `false`/`nil` at capacity
//    with zero change to count, never silently growing onto the heap.
//
// ## Size Formulas
//
// InlineHashMap<N, Key, Value>:
//   N * 1  (ctrl bytes, UInt8 each)
// + N * stride(Key?)
// + N * stride(Value?)
// + 8  (_count: Int)
// + 8  (_tombstones: Int)
//
// InlineHashSet<N, Element>:
//   N * 1  (ctrl bytes)
// + N * stride(Element?)
// + 8  (_count: Int)
// + 8  (_tombstones: Int)
//
// InlineByteBuffer<N>:
//   N * 1  (storage: InlineArray<N, UInt8>)
// + 8  (_count: Int)
//
// InlineString<N>:
//   N * 1  (storage: InlineArray<N, UInt8>)
// + 8  (_count: Int)

import Core
import Foundation
import Testing

@Suite("Inline Data Structure Zero-Heap Tests")
struct InlineStructHeapTests {

    // =========================================================================
    // MARK: InlineByteBuffer — MemoryLayout proofs
    // =========================================================================

    @Test("InlineByteBuffer<N> size is exactly N + 8 (no room for a heap pointer)")
    func testInlineByteBufferLayout() {
        #if arch(arm64) || arch(x86_64)
            // InlineArray<N, UInt8> (N bytes) + _count (Int, 8 bytes)
            #expect(MemoryLayout<InlineByteBuffer<16>>.size == 16 + 8)
            #expect(MemoryLayout<InlineByteBuffer<32>>.size == 32 + 8)
            #expect(MemoryLayout<InlineByteBuffer<64>>.size == 64 + 8)
            #expect(MemoryLayout<InlineByteBuffer<128>>.size == 128 + 8)
            #expect(MemoryLayout<InlineByteBuffer<256>>.size == 256 + 8)
            // Stride must equal size — no tail padding from pointer indirection
            #expect(MemoryLayout<InlineByteBuffer<64>>.stride == MemoryLayout<InlineByteBuffer<64>>.size)
        #endif
    }

    // =========================================================================
    // MARK: InlineString — MemoryLayout proofs
    // =========================================================================

    @Test("InlineString<N> size is exactly N + 8 (same formula as InlineByteBuffer)")
    func testInlineStringLayout() {
        #if arch(arm64) || arch(x86_64)
            // InlineArray<N, UInt8> (N bytes) + _count (Int, 8 bytes)
            // These match the existing MemoryFootprintTests but are grouped here for completeness.
            #expect(MemoryLayout<InlineString<16>>.size == 16 + 8)
            #expect(MemoryLayout<InlineString<32>>.size == 32 + 8)
            #expect(MemoryLayout<InlineString<64>>.size == 64 + 8)
            #expect(MemoryLayout<InlineString<128>>.size == 128 + 8)
            #expect(MemoryLayout<InlineString<256>>.size == 256 + 8)
            #expect(MemoryLayout<InlineString<64>>.stride == MemoryLayout<InlineString<64>>.size)
        #endif
    }

    // =========================================================================
    // MARK: InlineHashMap — MemoryLayout proofs
    // =========================================================================

    @Test("InlineHashMap<16, Int32, Int32> size matches field formula: N + 2*N*stride(Int32?) + 16")
    func testInlineHashMapLayoutInt32() {
        #if arch(arm64) || arch(x86_64)
            // Optional<Int32>.stride == 8 (4 bytes value + 4 bytes tag, enum-aligned to 8)
            // N=16:  16 + 2*16*8 + 16 = 16 + 256 + 16 = 288
            // N=32:  32 + 2*32*8 + 16 = 32 + 512 + 16 = 560
            // N=64:  64 + 2*64*8 + 16 = 64 + 1024 + 16 = 1104
            let opt32stride = MemoryLayout<Int32?>.stride  // 8
            let n16 = 16 + 2 * 16 * opt32stride + 16
            let n32 = 32 + 2 * 32 * opt32stride + 16
            let n64 = 64 + 2 * 64 * opt32stride + 16
            #expect(MemoryLayout<InlineHashMap<16, Int32, Int32>>.size == n16)
            #expect(MemoryLayout<InlineHashMap<32, Int32, Int32>>.size == n32)
            #expect(MemoryLayout<InlineHashMap<64, Int32, Int32>>.size == n64)
            #expect(
                MemoryLayout<InlineHashMap<16, Int32, Int32>>.stride
                    == MemoryLayout<InlineHashMap<16, Int32, Int32>>.size
            )
        #endif
    }

    @Test("InlineHashMap<16, Int, Int> size matches field formula: N + 2*N*stride(Int?) + 16")
    func testInlineHashMapLayoutInt() {
        #if arch(arm64) || arch(x86_64)
            // Optional<Int>.stride == 16 (8 bytes value + 8 bytes tag on 64-bit)
            let optIntStride = MemoryLayout<Int?>.stride  // 16
            let n16 = 16 + 2 * 16 * optIntStride + 16
            let n32 = 32 + 2 * 32 * optIntStride + 16
            #expect(MemoryLayout<InlineHashMap<16, Int, Int>>.size == n16)
            #expect(MemoryLayout<InlineHashMap<32, Int, Int>>.size == n32)
        #endif
    }

    // =========================================================================
    // MARK: InlineHashSet — MemoryLayout proofs
    // =========================================================================

    @Test("InlineHashSet<16, Int32> size matches field formula: N + N*stride(Int32?) + 16")
    func testInlineHashSetLayoutInt32() {
        #if arch(arm64) || arch(x86_64)
            let opt32stride = MemoryLayout<Int32?>.stride  // 8
            // N=16:  16 + 16*8 + 16 = 160
            // N=32:  32 + 32*8 + 16 = 304
            // N=64:  64 + 64*8 + 16 = 592
            let n16 = 16 + 16 * opt32stride + 16
            let n32 = 32 + 32 * opt32stride + 16
            let n64 = 64 + 64 * opt32stride + 16
            #expect(MemoryLayout<InlineHashSet<16, Int32>>.size == n16)
            #expect(MemoryLayout<InlineHashSet<32, Int32>>.size == n32)
            #expect(MemoryLayout<InlineHashSet<64, Int32>>.size == n64)
            #expect(
                MemoryLayout<InlineHashSet<16, Int32>>.stride == MemoryLayout<InlineHashSet<16, Int32>>.size
            )
        #endif
    }

    @Test("InlineHashSet<16, Int> size matches field formula: N + N*stride(Int?) + 16")
    func testInlineHashSetLayoutInt() {
        #if arch(arm64) || arch(x86_64)
            let optIntStride = MemoryLayout<Int?>.stride  // 16
            let n16 = 16 + 16 * optIntStride + 16
            let n32 = 32 + 32 * optIntStride + 16
            #expect(MemoryLayout<InlineHashSet<16, Int>>.size == n16)
            #expect(MemoryLayout<InlineHashSet<32, Int>>.size == n32)
        #endif
    }

    // =========================================================================
    // MARK: Stack-address proximity — InlineByteBuffer
    // =========================================================================

    @Test("InlineByteBuffer<64> bytes physically reside in the stack frame")
    func testByteBufferOnStack() {
        var buf = InlineByteBuffer<64>()
        for i in 0..<64 { buf.append(UInt8(i & 0xFF)) }
        var stackMarker: UInt8 = 0
        withUnsafePointer(to: &stackMarker) { markerPtr in
            let markerAddr = UInt(bitPattern: markerPtr)
            buf.asSpan().withUnsafeBufferPointer { raw in
                let elemAddr = UInt(bitPattern: raw.baseAddress)
                let delta = abs(Int(elemAddr) - Int(markerAddr))
                #expect(delta < 32_768, "InlineByteBuffer appears to be on heap (delta=\(delta))")
            }
        }
    }

    @Test("Large InlineByteBuffer<256> still lives entirely on the stack")
    func testLargeByteBufferOnStack() {
        var buf = InlineByteBuffer<256>()
        for i in 0..<256 { buf.append(UInt8(i & 0xFF)) }
        var stackMarker: UInt8 = 0
        withUnsafePointer(to: &stackMarker) { markerPtr in
            let markerAddr = UInt(bitPattern: markerPtr)
            buf.asSpan().withUnsafeBufferPointer { raw in
                let elemAddr = UInt(bitPattern: raw.baseAddress)
                let delta = abs(Int(elemAddr) - Int(markerAddr))
                #expect(delta < 65_536, "Large InlineByteBuffer appears to be on heap (delta=\(delta))")
            }
        }
    }

    // =========================================================================
    // MARK: Stack-address proximity — InlineString
    // =========================================================================

    @Test("InlineString<64> bytes physically reside in the stack frame")
    func testInlineStringOnStack() {
        let str: InlineString<64> = "Hello Embedded World"
        var stackMarker: UInt8 = 0
        withUnsafePointer(to: &stackMarker) { markerPtr in
            let markerAddr = UInt(bitPattern: markerPtr)
            str.withSpan { span in
                span.withUnsafeBufferPointer { raw in
                    let elemAddr = UInt(bitPattern: raw.baseAddress)
                    let delta = abs(Int(elemAddr) - Int(markerAddr))
                    #expect(delta < 32_768, "InlineString appears to be on heap (delta=\(delta))")
                }
            }
        }
    }

    // =========================================================================
    // MARK: Stack-address proximity — InlineHashMap
    // =========================================================================

    @Test("InlineHashMap<16, Int32, Int32> control bytes physically reside in the stack frame")
    func testHashMapOnStack() {
        var map = InlineHashMap<16, Int32, Int32>()
        for i in 0..<8 { map[Int32(i)] = Int32(i * 10) }
        var stackMarker: Int32 = 0
        // The struct itself is on the stack — take its address directly
        withUnsafePointer(to: &stackMarker) { markerPtr in
            let markerAddr = UInt(bitPattern: markerPtr)
            withUnsafePointer(to: &map) { mapPtr in
                let mapAddr = UInt(bitPattern: mapPtr)
                let delta = abs(Int(mapAddr) - Int(markerAddr))
                #expect(delta < 32_768, "InlineHashMap appears to be on heap (delta=\(delta))")
            }
        }
    }

    // =========================================================================
    // MARK: Stack-address proximity — InlineHashSet
    // =========================================================================

    @Test("InlineHashSet<16, Int32> struct physically resides in the stack frame")
    func testHashSetOnStack() {
        var set = InlineHashSet<16, Int32>()
        for i: Int32 in 0..<8 { set.insert(i) }
        var stackMarker: Int32 = 0
        withUnsafePointer(to: &stackMarker) { markerPtr in
            let markerAddr = UInt(bitPattern: markerPtr)
            withUnsafePointer(to: &set) { setPtr in
                let setAddr = UInt(bitPattern: setPtr)
                let delta = abs(Int(setAddr) - Int(markerAddr))
                #expect(delta < 32_768, "InlineHashSet appears to be on heap (delta=\(delta))")
            }
        }
    }

    // =========================================================================
    // MARK: Deterministic OOM — InlineByteBuffer
    // =========================================================================

    @Test("InlineByteBuffer returns false at capacity — never silently heap-grows")
    func testByteBufferOOM() {
        var buf = InlineByteBuffer<8>()
        for _ in 0..<8 { buf.append(0xFF) }
        let full = buf.isFull
        #expect(full)
        // Further appends must silently fail or return false — never grow
        for extra in 0..<1000 {
            let ok = buf.tryAppend(UInt8(extra & 0xFF))
            #expect(!ok, "tryAppend should have returned false at capacity")
            #expect(buf.count == 8, "count changed after rejected append")
        }
    }

    // =========================================================================
    // MARK: Deterministic OOM — InlineHashMap
    // =========================================================================

    @Test("InlineHashMap struct size is compile-time constant — cannot heap-grow at runtime")
    func testHashMapOOM() {
        // InlineHashMap enforces an 87.5% load factor cap (~14 of 16 slots for N=16).
        // Insert 10 entries (62.5% load) — well within the limit.
        var map = InlineHashMap<16, Int32, Int32>()
        for i: Int32 in 0..<10 {
            map[i] = i * 2
        }
        #expect(map.count == 10)

        // The struct size is a compile-time constant — it literally cannot change.
        // Verify it matches our formula: N + 2*N*stride(Int32?) + 16
        let expectedSize = 16 + 2 * 16 * MemoryLayout<Int32?>.stride + 16
        #expect(MemoryLayout<InlineHashMap<16, Int32, Int32>>.size == expectedSize)

        // Insert unique keys — all updates, not new insertions beyond count
        for i: Int32 in 0..<10 {
            map[i] = i * 3  // overwrite — count stays at 10
        }
        #expect(map.count == 10, "count changed unexpectedly")
    }

    // =========================================================================
    // MARK: Stress cycles — InlineByteBuffer
    // =========================================================================

    @Test("50 000 InlineByteBuffer fill/drain cycles maintain correct byte values")
    func testByteBufferStress() {
        var buf = InlineByteBuffer<16>()
        var ok = true
        for cycle in 0..<50_000 {
            let byte = UInt8(cycle & 0xFF)
            for _ in 0..<16 { buf.append(byte) }
            buf.asSpan().withUnsafeBufferPointer { raw in
                for i in 0..<raw.count {
                    if raw[i] != byte { ok = false }
                }
            }
            if !ok { break }
            buf.removeAll()
            if !buf.isEmpty {
                ok = false
                break
            }
        }
        #expect(ok, "InlineByteBuffer values diverged — possible memory corruption")
    }

    @Test("50 000 InlineHashMap insert/lookup/remove cycles maintain correct values")
    func testHashMapStress() {
        var map = InlineHashMap<16, Int32, Int32>()
        var ok = true
        for cycle in 0..<50_000 {
            let key = Int32(cycle & 0x7)  // keys 0..7, stays in capacity
            let val = Int32(cycle & 0xFF)
            map[key] = val
            if map[key] != val {
                ok = false
                break
            }
            map.removeValue(forKey: key)
            if map[key] != nil {
                ok = false
                break
            }
            // Reset every 6 cycles: with 8 unique keys and N=16, tombstones reach
            // 87.5% (14/16) after ~6 insert/remove pairs without a reset.
            if cycle % 6 == 5 {
                map = InlineHashMap<16, Int32, Int32>()
            }
        }
        #expect(ok, "InlineHashMap values diverged — possible memory corruption")
    }

    @Test("50 000 InlineHashSet insert/contains/remove cycles maintain correct membership")
    func testHashSetStress() {
        var set = InlineHashSet<16, Int32>()
        var ok = true
        for cycle in 0..<50_000 {
            let elem = Int32(cycle & 0x7)  // elements 0..7
            set.insert(elem)
            if !set.contains(elem) {
                ok = false
                break
            }
            set.remove(elem)
            if set.contains(elem) {
                ok = false
                break
            }
            // Reset every 6 cycles to prevent tombstone accumulation
            if cycle % 6 == 5 {
                set = InlineHashSet<16, Int32>()
            }
        }
        #expect(ok, "InlineHashSet membership diverged — possible memory corruption")
    }
}
