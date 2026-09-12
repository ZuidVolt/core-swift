import Core
import PropertyBased
import Testing

@Suite("GenerationalPool Unit & ABA Safety Tests")
struct GenerationalPoolUnitTests {

    @Test("Basic insertion, subscript access, and count tracking")
    func testBasicOperations() {
        var pool = GenerationalPool<Int>(initialCapacity: 4)

        let k1 = pool.insert(101)
        let k2 = pool.insert(102)
        let k3 = pool.insert(103)

        let c1 = pool.count
        #expect(c1 == 3)
        let empty1 = pool.isEmpty
        #expect(!empty1)
        #expect(pool[k1] == 101)
        #expect(pool[k2] == 102)
        #expect(pool[k3] == 103)
        let hasK1 = pool.contains(k1)
        #expect(hasK1)

        // Mutation via subscript
        pool[k1] = 111
        #expect(pool[k1] == 111)
    }

    @Test("Stale handle detection and double-free safety")
    func testStaleHandleAndDoubleFree() {
        var pool = GenerationalPool<Int>(initialCapacity: 4)

        let k1 = pool.insert(100)
        let k2 = pool.insert(200)

        let removed = pool.remove(k1)
        #expect(removed == 100)
        let c1 = pool.count
        #expect(c1 == 1)

        // Accessing removed key must return nil (prevents use-after-free)
        #expect(pool[k1] == nil)
        let hasK1 = pool.contains(k1)
        #expect(!hasK1)

        // Double remove must return nil (prevents double-free corruption)
        let doubleRemove = pool.remove(k1)
        #expect(doubleRemove == nil)

        // k2 must remain completely intact
        #expect(pool[k2] == 200)
    }

    @Test("ABA problem prevention: slot reuse increments generation")
    func testABAPrevention() {
        var pool = GenerationalPool<Int>(initialCapacity: 2)

        let kOld = pool.insert(1001)
        #expect(kOld.generation == 1)

        let removed = pool.remove(kOld)
        #expect(removed == 1001)

        // Insert new item: Reuses physical slot index of kOld
        let kNew = pool.insert(2002)
        #expect(kNew.index == kOld.index)
        #expect(kNew.generation == kOld.generation + 1)

        // The old key STILL returns nil even though the physical slot is active!
        #expect(pool[kOld] == nil)
        let hasOld = pool.contains(kOld)
        #expect(!hasOld)

        // The new key accesses the replacement value
        #expect(pool[kNew] == 2002)
        let hasNew = pool.contains(kNew)
        #expect(hasNew)
    }

    @Test("removeAll resets active elements")
    func testRemoveAll() {
        var pool = GenerationalPool<Int>(initialCapacity: 8)
        let k1 = pool.insert(1)
        let k2 = pool.insert(2)

        pool.removeAll()
        let empty = pool.isEmpty
        #expect(empty)
        let c = pool.count
        #expect(c == 0)
        #expect(pool[k1] == nil)
        #expect(pool[k2] == nil)
    }

    @Test("FixedGenerationalPool inline operations and capacity bounds")
    func testFixedGenerationalPoolOperations() {
        var pool = InlineGenerationalPool<Int, 4>()
        let empty0 = pool.isEmpty
        #expect(empty0)
        let full0 = pool.isFull
        #expect(!full0)
        let cap0 = pool.capacity
        #expect(cap0 == 4)

        let k0 = pool.tryInsert(10)
        let k1 = pool.tryInsert(20)
        let k2 = pool.tryInsert(30)
        let k3 = pool.tryInsert(40)

        #expect(k0 != nil)
        #expect(k1 != nil)
        #expect(k2 != nil)
        #expect(k3 != nil)
        let count1 = pool.count
        #expect(count1 == 4)
        let full1 = pool.isFull
        #expect(full1)

        // Capacity exhausted: tryInsert returns nil
        let kOverflow = pool.tryInsert(50)
        #expect(kOverflow == nil)

        #expect(pool[k0!] == 10)
        #expect(pool[k1!] == 20)
        #expect(pool[k2!] == 30)
        #expect(pool[k3!] == 40)

        // Mutation via subscript
        pool[k1!] = 222
        #expect(pool[k1!] == 222)
    }

    @Test("FixedGenerationalPool ABA safety and recycling")
    func testFixedGenerationalPoolABASafety() {
        var pool = InlineGenerationalPool<String, 2>()

        let k1 = pool.insert("Alpha")
        #expect(k1.generation == 1)

        let removed = pool.remove(k1)
        #expect(removed == "Alpha")
        #expect(pool[k1] == nil)
        let containsK1 = pool.contains(k1)
        #expect(!containsK1)

        // Double remove must safely return nil
        #expect(pool.remove(k1) == nil)

        // Insert Beta: reuses slot with generation 2
        let k2 = pool.insert("Beta")
        #expect(k2.index == k1.index)
        #expect(k2.generation == 2)

        // Stale handle k1 returns nil
        #expect(pool[k1] == nil)
        // Active handle k2 returns "Beta"
        #expect(pool[k2] == "Beta")
    }

    @Test("FixedGenerationalPool removeAll resets correctly")
    func testFixedGenerationalPoolRemoveAll() {
        var pool = InlineGenerationalPool<Int, 8>()
        let k1 = pool.insert(100)
        let k2 = pool.insert(200)

        pool.removeAll()
        let empty1 = pool.isEmpty
        #expect(empty1)
        let count1 = pool.count
        #expect(count1 == 0)
        #expect(pool[k1] == nil)
        #expect(pool[k2] == nil)
    }
}

@Suite("GenerationalPool Property-Based Fuzzing")
struct GenerationalPoolPropertyTests {

    @Test("Differential model-based fuzzing against Dictionary shadow model")
    func testGenerationalFuzzing() async {
        let opGen = Gen.int(in: 0...2)  // 0: insert, 1: remove, 2: read
        let valGen = Gen.int(in: 1...1000)

        await propertyCheck(input: opGen, valGen) { op, val in
            var pool = GenerationalPool<Int>(initialCapacity: 8)
            var liveKeys: [SlotKey: Int] = [:]
            var deadKeys: [SlotKey] = []

            for i in 0..<20 {
                let currentOp = (op + i) % 3
                switch currentOp {
                case 0:
                    // Insert
                    let k = pool.insert(val + i)
                    liveKeys[k] = val + i
                case 1:
                    // Remove random live key
                    if let (k, expectedVal) = liveKeys.first {
                        liveKeys.removeValue(forKey: k)
                        deadKeys.append(k)
                        let removed = pool.remove(k)
                        #expect(removed == expectedVal)
                    }
                case 2:
                    // Read live keys
                    for (k, expectedVal) in liveKeys {
                        #expect(pool[k] == expectedVal)
                    }
                    // Read dead keys (must always be nil)
                    for k in deadKeys {
                        #expect(pool[k] == nil)
                    }
                default:
                    break
                }
            }
        }
    }
}
