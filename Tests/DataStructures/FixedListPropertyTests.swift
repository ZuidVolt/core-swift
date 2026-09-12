import PropertyBased
import Testing

import Core

@Suite("FixedList Property Tests")
struct FixedListPropertyTests {

    @Test("Model-based bounded operations property against shadow array")
    func testFixedListStateMachineProperty() async {
        let opsGen = Gen<[SmallListOp]>.smallListOps(count: 15...60, maxIndex: 32, valueRange: -1000...1000)
        await propertyCheck(input: opsGen) { ops in
            var arena = Arena(capacity: 64 * 1024)
            var array = FixedList<Int, 128>(in: &arena)
            var shadow: [Int] = []

            for op in ops {
                switch op {
                case .append(let val):
                    // At most 60 ops: ceiling of 128 never reached, trapping append safe.
                    array.append(val)
                    shadow.append(val)
                case .tryAppend(let val):
                    if array.tryAppend(val) {
                        shadow.append(val)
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
                let capacity = array.capacity

                #expect(count == shadow.count)
                #expect(isEmpty == shadow.isEmpty)
                #expect(capacity == 128)

                for i in 0..<shadow.count {
                    let elem = array[i]
                    #expect(elem == shadow[i])
                }

                array.withSpan { span in
                    #expect(span.count == shadow.count)
                    for i in 0..<shadow.count {
                        #expect(span[i] == shadow[i])
                    }
                }
            }
        }
    }
}
