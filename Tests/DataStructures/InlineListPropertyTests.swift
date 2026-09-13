import PropertyBased
import Testing

import Core

@Suite("InlineList Property Tests")
struct InlineListPropertyTests {

    @Test("Property-based test: push and pop sequence invariants")
    func testPushPopProperty() async {
        let valuesGen = Gen.int(in: 1...100)
        await propertyCheck(input: valuesGen, valuesGen) { v1, v2 in
            var array = InlineList<4, Int>()
            array.append(v1)
            array.append(v2)
            #expect(array.count == 2)
            let p1 = array.popLast()
            let p2 = array.popLast()
            #expect(p1 == v2)
            #expect(p2 == v1)
            let empty = array.isEmpty
            #expect(empty)
        }
    }

    @Test("Model-based state machine property against shadow array")
    func testInlineListStateMachineProperty() async {
        let opsGen = Gen<[SmallListOp]>.smallListOps(count: 10...50, maxIndex: 16, valueRange: -500...500)
        await propertyCheck(input: opsGen) { ops in
            var array = InlineList<16, Int>()
            var shadow: [Int] = []

            for op in ops {
                switch op {
                case .append(let val):
                    if shadow.count < 16 {
                        array.append(val)
                        shadow.append(val)
                    }
                case .tryAppend(let val):
                    let didAppend = array.tryAppend(val)
                    if shadow.count < 16 {
                        #expect(didAppend)
                        shadow.append(val)
                    } else {
                        #expect(!didAppend)
                    }
                case .popLast:
                    let popped = array.popLast()
                    let expected = shadow.popLast()
                    #expect(popped == expected)
                case .update(let idx, let val):
                    if !shadow.isEmpty {
                        let validIdx = idx % shadow.count
                        array[validIdx] = val
                        shadow[validIdx] = val
                    }
                case .removeAll:
                    array.removeAll()
                    shadow.removeAll()
                }

                let count = array.count
                let isEmpty = array.isEmpty
                let isFull = array.isFull

                #expect(count == shadow.count)
                #expect(isEmpty == shadow.isEmpty)
                #expect(isFull == (shadow.count == 16))

                for i in 0..<shadow.count {
                    #expect(array[i] == shadow[i])
                }

                array.withSpan { span in
                    #expect(span.count == shadow.count)
                    for i in 0..<shadow.count {
                        #expect(span[i] == shadow[i])
                    }
                }

                let s = array.asSpan()
                #expect(s.count == shadow.count)
            }
        }
    }
}
