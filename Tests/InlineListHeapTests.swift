// Tests/InlineListHeapTests.swift
//
// Verifies that InlineList<Element, N> never touches the heap under any usage pattern.
//
// ## Verification Strategy
//
// The gold standard proof is structural: if MemoryLayout<InlineList<T, N>>.size ==
// N * stride(T) + 8, there is literally no room for a heap pointer in the struct.
// Any heap-backed design would require at minimum 8 more bytes for the pointer.
//
// Supporting evidence is provided by two runtime checks:
//
//   1. Stack-address proximity — elements' raw addresses must be within 32 KiB of
//      a local stack variable, ruling out heap placement (heap is gigabytes away on
//      modern OS virtual address layouts).
//
//   2. Overflow determinism — tryAppend at capacity must return `false` with zero
//      change to count or capacity, proving there is no silent heap growth path.
//
// Note: malloc_zone_statistics cannot reliably isolate InlineList operations from
// background Swift runtime allocations in a concurrent test environment. Structural
// proofs and address proximity are the correct tools for inline-storage verification.

import Core
import Foundation
import Testing

@Suite("InlineList Zero-Heap Allocation Tests")
struct InlineListHeapTests {

    // =========================================================================
    // 1. MemoryLayout structural proofs
    //
    // These are the definitive heap-impossibility proofs. InlineList<T, N> must
    // be exactly sizeof(InlineArray<N, T>) + sizeof(Int) bytes. If a heap pointer
    // were present, the size would be at least 8 bytes larger.
    // =========================================================================

    @Test("Int64 elements: size is exactly N*8 + 8 (no room for a heap pointer)")
    func testStructuralSizeInt64() {
        #if arch(arm64) || arch(x86_64)
            // InlineArray<N, Int64> is N*8 bytes; _count (Int) is 8 bytes. Total: N*8+8.
            // A heap pointer would require ≥8 additional bytes — structurally impossible.
            #expect(MemoryLayout<InlineList<Int64, 1>>.size == 1 * 8 + 8)
            #expect(MemoryLayout<InlineList<Int64, 4>>.size == 4 * 8 + 8)
            #expect(MemoryLayout<InlineList<Int64, 8>>.size == 8 * 8 + 8)
            #expect(MemoryLayout<InlineList<Int64, 16>>.size == 16 * 8 + 8)
            #expect(MemoryLayout<InlineList<Int64, 32>>.size == 32 * 8 + 8)
            #expect(MemoryLayout<InlineList<Int64, 64>>.size == 64 * 8 + 8)
        #endif
    }

    @Test("UInt8 elements: size is exactly N*1 + 8 (no room for a heap pointer)")
    func testStructuralSizeUInt8() {
        #if arch(arm64) || arch(x86_64)
            #expect(MemoryLayout<InlineList<UInt8, 16>>.size == 16 * 1 + 8)
            #expect(MemoryLayout<InlineList<UInt8, 64>>.size == 64 * 1 + 8)
            #expect(MemoryLayout<InlineList<UInt8, 128>>.size == 128 * 1 + 8)
            #expect(MemoryLayout<InlineList<UInt8, 256>>.size == 256 * 1 + 8)
        #endif
    }

    @Test("UInt32 elements: size is exactly N*4 + 8 (no room for a heap pointer)")
    func testStructuralSizeUInt32() {
        #if arch(arm64) || arch(x86_64)
            #expect(MemoryLayout<InlineList<UInt32, 8>>.size == 8 * 4 + 8)
            #expect(MemoryLayout<InlineList<UInt32, 16>>.size == 16 * 4 + 8)
            #expect(MemoryLayout<InlineList<UInt32, 32>>.size == 32 * 4 + 8)
        #endif
    }

    @Test("stride equals size — no tail padding from indirection")
    func testStructuralStride() {
        #if arch(arm64) || arch(x86_64)
            #expect(MemoryLayout<InlineList<Int64, 8>>.stride == MemoryLayout<InlineList<Int64, 8>>.size)
            #expect(MemoryLayout<InlineList<UInt8, 64>>.stride == MemoryLayout<InlineList<UInt8, 64>>.size)
            #expect(MemoryLayout<InlineList<UInt32, 16>>.stride == MemoryLayout<InlineList<UInt32, 16>>.size)
            #expect(MemoryLayout<InlineList<Int64, 256>>.stride == MemoryLayout<InlineList<Int64, 256>>.size)
        #endif
    }

    @Test("InlineList layout matches InlineArray + count — same as InlineArray structural guarantee")
    func testLayoutMatchesInlineArray() {
        #if arch(arm64) || arch(x86_64)
            // InlineList<T, N>.size must equal InlineArray<N, T>.size + MemoryLayout<Int>.size
            let iaSize8 = MemoryLayout<InlineArray<8, Int64>>.size
            let ilSize8 = MemoryLayout<InlineList<Int64, 8>>.size
            #expect(ilSize8 == iaSize8 + MemoryLayout<Int>.size)

            let iaSize16 = MemoryLayout<InlineArray<16, UInt8>>.size
            let ilSize16 = MemoryLayout<InlineList<UInt8, 16>>.size
            #expect(ilSize16 == iaSize16 + MemoryLayout<Int>.size)
        #endif
    }

    // =========================================================================
    // 2. Stack-address proximity
    //
    // The element buffer's raw address must be within a few KiB of a stack-local
    // variable. On modern OSes the heap lives gigabytes away from the stack in
    // virtual address space, so any proximity within 64 KiB rules out heap placement.
    // =========================================================================

    @Test("InlineList<Int, 8> elements physically reside in the stack frame")
    func testElementsAreOnStack_Small() {
        var list = InlineList<Int, 8>()
        list.append(1)
        list.append(2)
        list.append(3)
        var stackMarker: Int = 0
        withUnsafePointer(to: &stackMarker) { markerPtr in
            let markerAddr = UInt(bitPattern: markerPtr)
            list.withSpan { span in
                span.withUnsafeBufferPointer { buf in
                    let elemAddr = UInt(bitPattern: buf.baseAddress)
                    let delta = abs(Int(elemAddr) - Int(markerAddr))
                    #expect(delta < 32_768, "Elements appear to be on heap (delta=\(delta) bytes)")
                }
            }
        }
    }

    @Test("InlineList<UInt8, 64> bytes physically reside in the stack frame")
    func testElementsAreOnStack_Bytes() {
        var list = InlineList<UInt8, 64>()
        for i in 0..<64 { list.append(UInt8(i & 0xFF)) }
        var stackMarker: UInt8 = 0
        withUnsafePointer(to: &stackMarker) { markerPtr in
            let markerAddr = UInt(bitPattern: markerPtr)
            list.withSpan { span in
                span.withUnsafeBufferPointer { buf in
                    let elemAddr = UInt(bitPattern: buf.baseAddress)
                    let delta = abs(Int(elemAddr) - Int(markerAddr))
                    #expect(delta < 32_768, "Bytes appear to be on heap (delta=\(delta) bytes)")
                }
            }
        }
    }

    @Test("Large InlineList<Int, 256> still lives entirely on the stack")
    func testElementsAreOnStack_Large() {
        var list = InlineList<Int, 256>()
        for i in 0..<256 { list.append(i) }
        var stackMarker: Int = 0
        withUnsafePointer(to: &stackMarker) { markerPtr in
            let markerAddr = UInt(bitPattern: markerPtr)
            list.withSpan { span in
                span.withUnsafeBufferPointer { buf in
                    let elemAddr = UInt(bitPattern: buf.baseAddress)
                    let delta = abs(Int(elemAddr) - Int(markerAddr))
                    // 256 * 8 = 2048 bytes for the list + stack frame overhead; 64 KiB is generous
                    #expect(delta < 65_536, "Large list appears to be on heap (delta=\(delta) bytes)")
                }
            }
        }
    }

    @Test("asSpan() base address is on the stack (InlineList<Float, 32>)")
    func testAsSpanAddressIsOnStack() {
        var list = InlineList<Float, 32>(repeating: 0.0)
        for i in 0..<32 { list.append(Float(i)) }
        var stackMarker: Float = 0
        withUnsafePointer(to: &stackMarker) { markerPtr in
            let markerAddr = UInt(bitPattern: markerPtr)
            let span = list.asSpan()
            span.withUnsafeBufferPointer { buf in
                let spanAddr = UInt(bitPattern: buf.baseAddress)
                let delta = abs(Int(spanAddr) - Int(markerAddr))
                #expect(delta < 32_768, "asSpan() base appears to be on heap (delta=\(delta) bytes)")
            }
        }
    }

    @Test("withMutableSpan address is on the stack")
    func testWithMutableSpanAddressIsOnStack() {
        var list = InlineList<Int32, 16>()
        for i in 0..<16 { list.append(Int32(i)) }
        var stackMarker: Int32 = 0
        withUnsafePointer(to: &stackMarker) { markerPtr in
            let markerAddr = UInt(bitPattern: markerPtr)
            list.withMutableSpan { span in
                span.withUnsafeMutableBufferPointer { buf in
                    let spanAddr = UInt(bitPattern: buf.baseAddress)
                    let delta = abs(Int(spanAddr) - Int(markerAddr))
                    #expect(delta < 32_768, "withMutableSpan base appears to be on heap (delta=\(delta) bytes)")
                    buf[0] = 999
                }
            }
        }
        #expect(list[0] == 999)
    }

    // =========================================================================
    // 3. Copyable copy independence
    //
    // When Element: Copyable, InlineList is Copyable — copies must be fully
    // independent since they are separate stack allocations (no COW, no shared
    // heap backing, no ARC).
    // =========================================================================

    @Test("Copyable copy produces independent stack storage (no shared heap backing)")
    func testCopyIsIndependentStackStorage() {
        var a = InlineList<Int, 8>()
        for i in 0..<8 { a.append(i) }
        var b = a  // bitwise stack copy
        b[0] = 999

        // Verify independence
        #expect(a[0] == 0, "Original was mutated — copy was not independent")
        #expect(b[0] == 999, "Copy was not actually stored")
        #expect(a.count == b.count)

        // Verify that a and b have different addresses (they must be separate storage)
        withUnsafePointer(to: &a) { aPtr in
            withUnsafePointer(to: &b) { bPtr in
                #expect(aPtr != bPtr, "a and b should have separate addresses")
            }
        }
    }

    @Test("Multiple copies are all independent (no aliasing)")
    func testMultipleCopiesAreAllIndependent() {
        var src = InlineList<Int, 4>()
        src.append(1)
        src.append(2)
        src.append(3)
        src.append(4)

        var c1 = src
        var c2 = src
        var c3 = src
        c1[0] = 100
        c2[0] = 200
        c3[0] = 300

        #expect(src[0] == 1, "Source mutated by c1 write")
        #expect(c1[0] == 100)
        #expect(c2[0] == 200)
        #expect(c3[0] == 300)
    }

    // =========================================================================
    // 4. Deterministic OOM: overflow never silently grows onto the heap
    // =========================================================================

    @Test("tryAppend returns false at capacity — never silently heap-grows")
    func testCapacityOverflowIsDeterministic() {
        var list = InlineList<Int, 4>()
        list.append(1)
        list.append(2)
        list.append(3)
        list.append(4)
        let full = list.isFull
        #expect(full)

        // All further tryAppend calls must return false with no side-effects
        for extra in 5..<1005 {
            let ok = list.tryAppend(extra)
            #expect(!ok, "tryAppend should have returned false")
            #expect(list.count == 4, "count changed after rejected append")
            #expect(list.capacity == 4, "capacity changed — heap growth occurred?")
        }
        // Content must be exactly what we inserted, unmutated
        #expect(list[0] == 1)
        #expect(list[1] == 2)
        #expect(list[2] == 3)
        #expect(list[3] == 4)
    }

    @Test("tryAppend at capacity 10 000 times: count and capacity remain constant")
    func testOverflowStress() {
        var list = InlineList<Int32, 8>()
        for i in 0..<8 { list.append(Int32(i)) }
        let capBefore = list.capacity
        let countBefore = list.count

        for i in 8..<10_008 {
            _ = list.tryAppend(Int32(i & 0x7FFF_FFFF))
        }

        #expect(list.capacity == capBefore, "Capacity grew — heap allocation occurred")
        #expect(list.count == countBefore, "Count changed after overflow")
    }

    // =========================================================================
    // 5. Stress cycles: correctness under heavy use
    // =========================================================================

    @Test("100 000 fill/drain stress cycles maintain correct element values")
    func testStressFillDrain() {
        var list = InlineList<Int64, 16>()
        var ok = true
        for cycle in 0..<100_000 {
            for i in 0..<16 { list.append(Int64(i) &+ Int64(cycle & 0xFF)) }
            // Verify values are correct — if heap was corrupted this would diverge
            for i in 0..<16 {
                if list[i] != Int64(i) &+ Int64(cycle & 0xFF) {
                    ok = false
                    break
                }
            }
            if !ok { break }
            list.removeAll()
            let isEmpty = list.isEmpty
            if !isEmpty {
                ok = false
                break
            }
        }
        #expect(ok, "Element values diverged during stress — possible memory corruption")
    }

    @Test("100 000 Span borrowing stress cycles maintain correct element values")
    func testStressSpanBorrowing() {
        var list = InlineList<Int64, 16>()
        for i in 0..<16 { list.append(Int64(i)) }

        var ok = true
        for iter in 0..<100_000 {
            list.withSpan { span in
                for i in 0..<span.count {
                    if span[i] != Int64(i) { ok = false }
                }
            }
            // Mutate and restore via mutableSpan every 1000 iterations
            if iter % 1000 == 0 {
                list.withMutableSpan { span in
                    for i in 0..<span.count { span[i] = Int64(i) }
                }
            }
        }
        #expect(ok, "Span values diverged during stress — possible stack/heap aliasing")
    }
}
