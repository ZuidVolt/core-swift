import Testing

import Core

@Suite("SPSC Ring Buffer Tests")
struct SPSCRingBufferTests {

    @Test("Basic capacity, empty, and full states")
    func testBasicProperties() {
        var ring = SPSCRingBuffer<8, UInt8>()
        let cap = ring.capacity
        #expect(cap == 8)
        let count0 = ring.count
        #expect(count0 == 0)
        let avail0 = ring.availableCapacity
        #expect(avail0 == 8)
        let empty0 = ring.isEmpty
        #expect(empty0)
        let full0 = ring.isFull
        #expect(!full0)

        for i in 0..<8 {
            let pushed = ring.push(UInt8(i + 1))
            #expect(pushed)
        }

        let count8 = ring.count
        #expect(count8 == 8)
        let avail8 = ring.availableCapacity
        #expect(avail8 == 0)
        let empty8 = ring.isEmpty
        #expect(!empty8)
        let full8 = ring.isFull
        #expect(full8)

        // Overflow attempt
        let overPushed = ring.push(99)
        #expect(!overPushed)
        let countOver = ring.count
        #expect(countOver == 8)

        // Pop in FIFO order
        for i in 0..<8 {
            let val = ring.pop()
            #expect(val == UInt8(i + 1))
        }

        let emptyFinal = ring.isEmpty
        #expect(emptyFinal)
        let popFinal = ring.pop()
        #expect(popFinal == nil)
    }

    @Test("Peek and clear behavior")
    func testPeekAndClear() {
        var ring = SPSCRingBuffer<4, Int32>()
        let peek0 = ring.peek()
        #expect(peek0 == nil)

        _ = ring.push(10)
        _ = ring.push(20)
        let peek10 = ring.peek()
        #expect(peek10 == 10)
        let count2 = ring.count
        #expect(count2 == 2)

        _ = ring.pop()
        let peek20 = ring.peek()
        #expect(peek20 == 20)

        ring.clear()
        let emptyClear = ring.isEmpty
        #expect(emptyClear)
        let countClear = ring.count
        #expect(countClear == 0)
        let popClear = ring.pop()
        #expect(popClear == nil)
        let peekClear = ring.peek()
        #expect(peekClear == nil)
    }

    @Test("Circular wraparound data integrity")
    func testCircularWraparound() {
        var ring = SPSCRingBuffer<4, UInt32>()

        // Perform 50 cycles of push and pop that constantly advance head and tail past buffer capacity
        for cycle in 0..<50 {
            let valA = UInt32(cycle * 2)
            let valB = UInt32(cycle * 2 + 1)

            let pA = ring.push(valA)
            let pB = ring.push(valB)
            #expect(pA)
            #expect(pB)

            let rA = ring.pop()
            let rB = ring.pop()
            #expect(rA == valA)
            #expect(rB == valB)

            let empty = ring.isEmpty
            #expect(empty)
        }
    }

    @Test("ByteSpan bulk push and pop")
    func testBulkByteOperations() {
        var ring = SPSCRingBuffer<16, UInt8>()

        let input: [UInt8] = [10, 20, 30, 40, 50, 60]
        let pushed = input.withSpan { span in
            let bSpan = ByteSpan(span)
            return ring.push(contentsOf: bSpan)
        }
        #expect(pushed == 6)
        let count6 = ring.count
        #expect(count6 == 6)

        var output = [UInt8](repeating: 0, count: 4)
        let popped = output.withMutableByteSpan { span in
            ring.pop(into: &span)
        }
        #expect(popped == 4)
        #expect(output == [10, 20, 30, 40])
        let count2 = ring.count
        #expect(count2 == 2)
        let val50 = ring.pop()
        let val60 = ring.pop()
        #expect(val50 == 50)
        #expect(val60 == 60)
        let empty = ring.isEmpty
        #expect(empty)
    }

    @Test("Concurrent Producer and Consumer with pointer handles")
    func testConcurrentSPSC() async {
        let totalItems = 5_000
        let ringPtr = UnsafeMutablePointer<SPSCRingBuffer<256, Int>>.allocate(capacity: 1)
        ringPtr.initialize(to: SPSCRingBuffer<256, Int>(repeating: 0))
        defer {
            ringPtr.deinitialize(count: 1)
            ringPtr.deallocate()
        }

        let producer = SPSCRingBuffer<256, Int>.Producer(buffer: ringPtr)
        let consumer = SPSCRingBuffer<256, Int>.Consumer(buffer: ringPtr)

        await withTaskGroup(of: Void.self) { group in
            // Producer task
            group.addTask {
                for i in 0..<totalItems {
                    while !producer.push(i) {
                        await Task.yield()
                    }
                }
            }

            // Consumer task
            group.addTask {
                var received = 0
                while received < totalItems {
                    if let val = consumer.pop() {
                        #expect(val == received)
                        received += 1
                    } else {
                        await Task.yield()
                    }
                }
            }
        }
    }
}
