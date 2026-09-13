// Tests/ListTests.swift
import Core
import PropertyBased
import Testing

#if !Embedded
    import Foundation
#endif

@Suite("List Dynamic Array Tests")
struct ListTests {
    @Test("List initializers and default state")
    func testInitializers() {
        // Default init with default capacity
        let list1 = List<Int>()
        let c1 = list1.count
        let cap1 = list1.capacity
        let e1 = list1.isEmpty
        let f1 = list1.first
        let l1 = list1.last
        #expect(c1 == 0)
        #expect(cap1 >= 16)
        #expect(e1)
        #expect(f1 == nil)
        #expect(l1 == nil)

        // Zero capacity lazy init
        let list2 = List<Int>(capacity: 0)
        let c2 = list2.count
        let cap2 = list2.capacity
        let e2 = list2.isEmpty
        #expect(c2 == 0)
        #expect(cap2 == 0)
        #expect(e2)

        // Repeating init
        let list3 = List<Int>(repeating: 42, count: 5)
        let c3 = list3.count
        let cap3 = list3.capacity
        #expect(c3 == 5)
        #expect(cap3 >= 5)
        for i in 0..<5 {
            let elem = list3[i]
            #expect(elem == 42)
        }

        // Sequence init
        let list4 = List<Int>(contentsOf: 10...14)
        let c4 = list4.count
        #expect(c4 == 5)
        for (i, val) in (10...14).enumerated() {
            let elem = list4[i]
            #expect(elem == val)
        }

        // Span copy init
        list4.withSpan { span in
            let list5 = List<Int>(span: span)
            let c5 = list5.count
            let eq = list5 == list4
            #expect(c5 == 5)
            #expect(eq)
        }

        #if !Embedded
            // Swift Array init
            let arr = [100, 200, 300]
            let list6 = List<Int>(arr)
            let c6 = list6.count
            let a0 = list6[0]
            let a1 = list6[1]
            let a2 = list6[2]
            #expect(c6 == 3)
            #expect(a0 == 100)
            #expect(a1 == 200)
            #expect(a2 == 300)
        #endif
    }

    @Test("List dynamic geometric growth across 1,000 elements")
    func testAppendAndGeometricGrowth() {
        var list = List<Int>(capacity: 2)
        #expect(list.capacity == 2)

        for i in 0..<1000 {
            list.append(i * 2)
            #expect(list.count == i + 1)
            #expect(list.capacity >= list.count)
        }

        #expect(list.count == 1000)
        for i in 0..<1000 {
            #expect(list[i] == i * 2)
        }

        #expect(list.first == 0)
        #expect(list.last == 1998)
    }

    @Test("List append(contentsOf:) from sequences, spans, and borrowing lists")
    func testAppendContentsOf() {
        var list = List<Int>()
        list.append(contentsOf: [1, 2, 3])
        #expect(list.count == 3)

        list.withSpan { span in
            var other = List<Int>()
            other.append(contentsOf: span)
            #expect(other.count == 3)
            #expect(other[0] == 1 && other[1] == 2 && other[2] == 3)
        }

        var second = List<Int>()
        second.append(contentsOf: [4, 5, 6])
        list.append(contentsOf: second)
        #expect(list.count == 6)
        #expect(list[3] == 4 && list[4] == 5 && list[5] == 6)
    }

    @Test("List insertion and shifting")
    func testInsert() {
        var list = List<Int>()
        list.append(10)
        list.append(30)

        // Insert in middle
        list.insert(20, at: 1)
        #expect(list.count == 3)
        #expect(list[0] == 10)
        #expect(list[1] == 20)
        #expect(list[2] == 30)

        // Insert at head
        list.insert(0, at: 0)
        #expect(list.count == 4)
        #expect(list[0] == 0)
        #expect(list[1] == 10)

        // Insert at tail
        list.insert(40, at: 4)
        #expect(list.count == 5)
        #expect(list[4] == 40)
    }

    @Test("List remove(at:) and shift left")
    func testRemoveAt() {
        var list = List<Int>()
        for i in 0..<5 {
            list.append(i * 10)
        }  // [0, 10, 20, 30, 40]

        // Remove from middle
        let removedMiddle = list.remove(at: 2)
        #expect(removedMiddle == 20)
        #expect(list.count == 4)
        #expect(list[0] == 0)
        #expect(list[1] == 10)
        #expect(list[2] == 30)
        #expect(list[3] == 40)

        // Remove first
        let removedFirst = list.removeFirst()
        #expect(removedFirst == 0)
        #expect(list.count == 3)
        #expect(list[0] == 10)

        // Remove last
        let removedLast = list.removeLast()
        #expect(removedLast == 40)
        #expect(list.count == 2)
        #expect(list[0] == 10)
        #expect(list[1] == 30)
    }

    @Test("List swapRemove(at:) matching Rust Vec semantics")
    func testSwapRemove() {
        var list = List<Int>()
        list.append(10)
        list.append(20)
        list.append(30)
        list.append(40)

        // swapRemove at index 1: replaced by last element (40), count becomes 3
        let removed = list.swapRemove(at: 1)
        #expect(removed == 20)
        #expect(list.count == 3)
        #expect(list[0] == 10)
        #expect(list[1] == 40)
        #expect(list[2] == 30)

        // swapRemove at last index
        let removedLast = list.swapRemove(at: 2)
        #expect(removedLast == 30)
        #expect(list.count == 2)
        #expect(list[0] == 10)
        #expect(list[1] == 40)
    }

    @Test("List popLast and removeAll options")
    func testPopLastAndRemoveAll() {
        var list = List<Int>()
        #expect(list.popLast() == nil)

        list.append(1)
        list.append(2)
        let pop2 = list.popLast()
        let c1 = list.count
        let pop1 = list.popLast()
        let popNil = list.popLast()
        let isEmpty = list.isEmpty
        #expect(pop2 == 2)
        #expect(c1 == 1)
        #expect(pop1 == 1)
        #expect(popNil == nil)
        #expect(isEmpty)

        // removeAll keeping capacity
        list.append(10)
        list.append(20)
        let cap = list.capacity
        list.removeAll(keepingCapacity: true)
        #expect(list.count == 0)
        #expect(list.capacity == cap)

        // removeAll releasing capacity
        list.append(30)
        list.removeAll(keepingCapacity: false)
        #expect(list.count == 0)
        #expect(list.capacity == 0)
    }

    @Test("List reserveCapacity and shrinkToFit")
    func testReserveCapacityAndShrinkToFit() {
        var list = List<Int>()
        list.reserveCapacity(128)
        #expect(list.capacity >= 128)
        #expect(list.count == 0)

        list.append(1)
        list.append(2)
        list.append(3)
        #expect(list.count == 3)

        list.shrinkToFit()
        #expect(list.count == 3)
        #expect(list.capacity == 3)
        #expect(list[0] == 1 && list[1] == 2 && list[2] == 3)

        list.removeAll(keepingCapacity: true)
        list.shrinkToFit()
        #expect(list.count == 0)
        #expect(list.capacity == 0)
    }

    @Test("List swapAt and subscript modification")
    func testSwapAtAndSubscript() {
        var list = List<Int>()
        list.append(10)
        list.append(20)
        list.append(30)

        list.swapAt(0, 2)
        #expect(list[0] == 30)
        #expect(list[2] == 10)

        list[1] += 5
        #expect(list[1] == 25)
    }

    @Test("List search, iteration, and predicates")
    func testSearchAndIteration() {
        var list = List<Int>()
        list.append(5)
        list.append(10)
        list.append(15)

        var sum = 0
        list.forEach { sum += $0 }
        #expect(sum == 30)

        let has10 = list.contains(10)
        let has99 = list.contains(99)
        let hasGt12 = list.contains { $0 > 12 }
        let hasGt20 = list.contains { $0 > 20 }
        #expect(has10)
        #expect(!has99)
        #expect(hasGt12)
        #expect(!hasGt20)

        let idx15 = list.firstIndex(of: 15)
        let idx99 = list.firstIndex(of: 99)
        let idxEven = list.firstIndex(where: { $0 % 2 == 0 })
        #expect(idx15 == 2)
        #expect(idx99 == nil)
        #expect(idxEven == 1)
    }

    @Test("List zero-copy span lending and in-place mutation")
    func testZeroCopySpans() {
        var list = List<Int>()
        list.append(1)
        list.append(2)
        list.append(3)

        // Read-only span borrowing
        list.withSpan { span in
            #expect(span.count == 3)
            #expect(span[0] == 1)
            #expect(span[1] == 2)
            #expect(span[2] == 3)
        }

        // Mutable span borrowing
        list.withMutableSpan { span in
            span[0] = 100
            span[1] = 200
        }

        #expect(list[0] == 100)
        #expect(list[1] == 200)
    }

    @Test("List Equatable semantics")
    func testEquatable() {
        var a = List<Int>()
        a.append(1)
        a.append(2)

        var b = List<Int>()
        b.append(1)
        b.append(2)

        var c = List<Int>()
        c.append(1)
        c.append(3)

        let abEq = (a == b)
        let acNeq = (a != c)
        #expect(abEq)
        #expect(acNeq)
    }

    @Test("List Arena allocator integration")
    func testArenaAllocation() {
        var arena = Arena(capacity: 8192)
        var list = List<Int>(in: &arena, capacity: 4)
        for i in 0..<16 {
            list.append(i)
        }
        #expect(list.count == 16)
        for i in 0..<16 {
            #expect(list[i] == i)
        }
    }

    #if !Embedded
        @Test("List Swift Array bidirectional interop")
        func testSwiftArrayInterop() {
            let swiftArray = [1, 2, 3, 4, 5]

            // Convert Swift Array -> List
            let list = List(swiftArray)
            #expect(list.count == 5)

            // Convert List -> Swift Array via method
            let exportedArray = list.toArray()
            #expect(exportedArray == swiftArray)

            // Convert List -> Swift ContiguousArray via method
            let exportedContiguous = list.toContiguousArray()
            #expect(Array(exportedContiguous) == swiftArray)

            // Convert List -> Swift Array via Array(list) initializer
            let arrayFromList = Array(list)
            #expect(arrayFromList == swiftArray)

            // Convert List -> Swift ContiguousArray via ContiguousArray(list) initializer
            let contiguousFromList = ContiguousArray(list)
            #expect(Array(contiguousFromList) == swiftArray)
        }
    #endif

    @Test("List UInt8 specialization: ByteSpan, ByteWriter, and StringSpan")
    func testUInt8Specialization() {
        var byteList = List<UInt8>()
        byteList.append(UInt8(ascii: "H"))
        byteList.append(UInt8(ascii: "e"))
        byteList.append(UInt8(ascii: "l"))
        byteList.append(UInt8(ascii: "l"))
        byteList.append(UInt8(ascii: "o"))

        byteList.withStringSpan { span in
            let spanCount = span.count
            let isHello = (span == "Hello")
            #expect(spanCount == 5)
            #expect(isHello)
        }

        byteList.withByteSpan { byteSpan in
            #expect(byteSpan.count == 5)
            #expect(byteSpan[0] == UInt8(ascii: "H"))
        }

        byteList.withByteWriter { writer in
            #expect(writer.bytesWritten == 0)
            writer.writeUInt8(UInt8(ascii: "!"))
            #expect(writer.bytesWritten == 1)
        }
        #expect(byteList[0] == UInt8(ascii: "!"))

        byteList.withByteReader { reader in
            let b0 = reader.readUInt8()
            #expect(b0 == UInt8(ascii: "!"))
        }
    }

    @Test("Model-based differential fuzzing: List against standard Swift Array")
    func testListStateMachineProperty() async {
        let opsGen = Gen<[ListOp]>.listOps(count: 20...80, maxIndex: 32, valueRange: -1000...1000)
        await propertyCheck(input: opsGen) { ops in
            var list = List<Int>(capacity: 4)
            var shadow: [Int] = []

            for op in ops {
                switch op {
                case .append(let val):
                    list.append(val)
                    shadow.append(val)
                case .insert(let idx, let val):
                    let safeIdx = shadow.isEmpty ? 0 : (idx % (shadow.count + 1))
                    list.insert(val, at: safeIdx)
                    shadow.insert(val, at: safeIdx)
                case .remove(let idx):
                    if !shadow.isEmpty {
                        let safeIdx = idx % shadow.count
                        let listVal = list.remove(at: safeIdx)
                        let shadowVal = shadow.remove(at: safeIdx)
                        #expect(listVal == shadowVal)
                    }
                case .swapRemove(let idx):
                    if !shadow.isEmpty {
                        let safeIdx = idx % shadow.count
                        let listVal = list.swapRemove(at: safeIdx)
                        let shadowVal = shadow[safeIdx]  // capture before overwrite
                        let lastIdx = shadow.count - 1
                        if safeIdx != lastIdx {
                            shadow[safeIdx] = shadow[lastIdx]
                        }
                        shadow.removeLast()
                        #expect(listVal == shadowVal)
                    }
                case .popLast:
                    let listVal = list.popLast()
                    let shadowVal = shadow.popLast()
                    #expect(listVal == shadowVal)
                case .update(let idx, let val):
                    if !shadow.isEmpty {
                        let safeIdx = idx % shadow.count
                        list[safeIdx] = val
                        shadow[safeIdx] = val
                    }
                case .swapAt(let i, let j):
                    if !shadow.isEmpty {
                        let safeI = i % shadow.count
                        let safeJ = j % shadow.count
                        list.swapAt(safeI, safeJ)
                        shadow.swapAt(safeI, safeJ)
                    }
                case .reserveCapacity(let cap):
                    list.reserveCapacity(cap)
                    #expect(list.capacity >= cap)
                case .shrinkToFit:
                    list.shrinkToFit()
                    #expect(list.capacity == list.count)
                case .removeAll(let keepingCap):
                    list.removeAll(keepingCapacity: keepingCap)
                    shadow.removeAll(keepingCapacity: keepingCap)
                }

                #expect(list.count == shadow.count)
                for i in 0..<shadow.count {
                    #expect(list[i] == shadow[i])
                }
            }
        }
    }
}
