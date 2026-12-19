import Core
import PropertyBased
import Testing

@Suite("SwissTable SIMD HashMap Tests")
struct HashMapTests {

    @Test("Basic insert, lookup, and overwrite")
    func testBasicOperations() {
        var map = HashMap<String, Int>(initialCapacity: 16)
        let empty1 = map.isEmpty
        #expect(empty1)
        #expect(map.count == 0)

        // Insert new keys
        let r1 = map.insert(key: "alpha", value: 100)
        #expect(r1.inserted == true)
        #expect(r1.oldValue == nil)
        #expect(map.count == 1)
        let empty2 = map.isEmpty
        #expect(!empty2)
        #expect(map["alpha"] == 100)

        let r2 = map.insert(key: "beta", value: 200)
        #expect(r2.inserted == true)
        #expect(r2.oldValue == nil)
        #expect(map.count == 2)
        #expect(map["beta"] == 200)

        // Overwrite existing key
        let r3 = map.insert(key: "alpha", value: 150)
        #expect(r3.inserted == false)
        #expect(r3.oldValue == 100)
        #expect(map.count == 2)
        #expect(map["alpha"] == 150)

        // Subscript lookup
        #expect(map["nonexistent"] == nil)
        let hasAlpha = map.contains(key: "alpha")
        #expect(hasAlpha)
        let hasGamma = map.contains(key: "gamma")
        #expect(!hasGamma)
    }

    @Test("Removal and tombstone recycling")
    func testRemovalAndTombstoneRecycling() {
        var map = HashMap<Int, String>(initialCapacity: 16)

        for i in 0..<10 {
            map.insert(key: i, value: "val_\(i)")
        }
        #expect(map.count == 10)

        // Remove elements
        let removed5 = map.removeValue(forKey: 5)
        #expect(removed5 == "val_5")
        #expect(map.count == 9)
        let has5 = map.contains(key: 5)
        #expect(!has5)
        #expect(map[5] == nil)

        let removedNonexistent = map.removeValue(forKey: 999)
        #expect(removedNonexistent == nil)
        #expect(map.count == 9)

        // Reinserting recycled key should succeed seamlessly
        let reinserted = map.insert(key: 5, value: "new_5")
        #expect(reinserted.inserted == true)
        #expect(map.count == 10)
        #expect(map[5] == "new_5")
    }

    @Test("Dynamic rehash and capacity growth across many items")
    func testRehashGrowth() {
        var map = HashMap<Int, Int>(initialCapacity: 16)
        let totalItems = 500

        for i in 0..<totalItems {
            map.insert(key: i, value: i * 10)
        }

        #expect(map.count == totalItems)
        #expect(map.capacity >= totalItems)

        // Verify all values are preserved post-rehash
        for i in 0..<totalItems {
            #expect(map[i] == i * 10)
        }

        // Remove half the elements
        for i in stride(from: 0, to: totalItems, by: 2) {
            let old = map.removeValue(forKey: i)
            #expect(old == i * 10)
        }
        #expect(map.count == totalItems / 2)

        // Verify remaining elements
        for i in 0..<totalItems {
            if i % 2 == 0 {
                #expect(map[i] == nil)
            } else {
                #expect(map[i] == i * 10)
            }
        }
    }

    @Test("Arena-allocated HashMap")
    func testArenaAllocation() {
        var arena = Arena(virtualReservation: 2 * 1024 * 1024)
        var map = HashMap<String, Int>(in: &arena, initialCapacity: 16)

        map["node_a"] = 1
        map["node_b"] = 2
        map["node_c"] = 3

        #expect(map.count == 3)
        #expect(map["node_a"] == 1)
        #expect(map["node_b"] == 2)
        #expect(map["node_c"] == 3)
    }

    @Test("FixedHashMap 100% inline stack allocation")
    func testFixedHashMap() {
        var fixedMap = InlineHashMap<16, Int, Int>()
        let empty1 = fixedMap.isEmpty
        #expect(empty1)
        #expect(fixedMap.count == 0)
        #expect(fixedMap.capacity == 16)

        fixedMap[10] = 100
        fixedMap[20] = 200
        fixedMap[30] = 300

        #expect(fixedMap.count == 3)
        #expect(fixedMap[10] == 100)
        #expect(fixedMap[20] == 200)
        #expect(fixedMap[30] == 300)
        #expect(fixedMap[40] == nil)

        let old = fixedMap.removeValue(forKey: 20)
        #expect(old == 200)
        #expect(fixedMap.count == 2)
        #expect(fixedMap[20] == nil)

        // forEach traversal
        var sumKeys = 0
        var sumVals = 0
        fixedMap.forEach { k, v in
            sumKeys += k
            sumVals += v
        }
        #expect(sumKeys == 10 + 30)
        #expect(sumVals == 100 + 300)

        fixedMap.removeAll()
        let empty2 = fixedMap.isEmpty
        #expect(empty2)
        #expect(fixedMap.count == 0)
    }

    @Test("Unified Dictionary APIs: subscript default, updateValue, keys, values, reserveCapacity")
    func testUnifiedDictionaryAPIs() {
        var map = HashMap<String, Int>(uniqueKeysWithValues: [("cat", 1), ("dog", 2)])
        #expect(map.count == 2)
        #expect(map["cat"] == 1)
        #expect(map["dog"] == 2)

        // Subscript with default value and in-place modification
        map["cat", default: 0] += 10
        #expect(map["cat"] == 11)
        map["bird", default: 0] += 5
        #expect(map["bird"] == 5)
        #expect(map.count == 3)

        // updateValue
        let replaced = map.updateValue(99, forKey: "cat")
        #expect(replaced == 11)
        #expect(map["cat"] == 99)
        let newlyAdded = map.updateValue(77, forKey: "fish")
        #expect(newlyAdded == nil)
        #expect(map["fish"] == 77)

        // keys, values, elements
        let allKeys = map.keys
        #expect(allKeys.count == 4)
        #expect(
            allKeys.contains("cat") && allKeys.contains("dog") && allKeys.contains("bird") && allKeys.contains("fish"))

        let allVals = map.values
        #expect(allVals.count == 4)
        #expect(allVals.contains(99) && allVals.contains(2) && allVals.contains(5) && allVals.contains(77))

        let elems = map.elements()
        #expect(elems.count == 4)

        // reserveCapacity and removeAll keepingCapacity
        map.reserveCapacity(64)
        #expect(map.capacity >= 64)
        map.removeAll(keepingCapacity: true)
        let emptyAfter = map.isEmpty
        #expect(emptyAfter)
        #expect(map.count == 0)
        #expect(map.capacity >= 64)

        // FixedHashMap unified APIs
        var fixed = InlineHashMap<16, String, Int>(uniqueKeysWithValues: [("x", 10)])
        fixed["x", default: 0] += 5
        #expect(fixed["x"] == 15)
        fixed["y", default: 0] += 20
        #expect(fixed["y"] == 20)
        let oldX = fixed.updateValue(100, forKey: "x")
        #expect(oldX == 15)
        #expect(fixed.keys.count == 2)
        #expect(fixed.values.count == 2)
        #expect(fixed.elements().count == 2)
    }

    @Test("Property-based equivalence against standard Dictionary")
    func testPropertyEquivalence() async {
        let opGen = Gen<Int>.value(in: 0...2)
        let keyGen = Gen<Int>.value(in: 0...50)
        let valGen = Gen<Int>.value(in: -1000...1000)

        await propertyCheck(input: opGen, keyGen, valGen) { op, k, v in
            var map = HashMap<Int, Int>(initialCapacity: 16)
            var stdDict: [Int: Int] = [:]

            switch op {
            case 0:
                map[k] = v
                stdDict[k] = v
            case 1:
                _ = map.removeValue(forKey: k)
                _ = stdDict.removeValue(forKey: k)
            default:
                break
            }

            #expect(map[k] == stdDict[k])
            #expect(map.count == stdDict.count)
            let containsMap = map.contains(key: k)
            let containsStd = (stdDict[k] != nil)
            #expect(containsMap == containsStd)
        }
    }

    @Test("no-argument init resolves instead of being ambiguous")
    func defaultInit() {
        let map = HashMap<Int, Int>()
        let count = map.count
        let isEmpty = map.isEmpty
        #expect(count == 0)
        #expect(isEmpty)
    }

    /// Key whose probe placement is fully controlled: H2 tag 1, initial group 0
    /// for a 32-slot table. Equality is by `id`, so distinct keys collide.
    private struct ProbeKey: Hashable {
        let id: Int
        var hashValue: Int { 1 }
        func hash(into hasher: inout Hasher) { hasher.combine(id) }
        static func == (lhs: ProbeKey, rhs: ProbeKey) -> Bool { lhs.id == rhs.id }
    }

    @Test("tombstone recycling never clobbers a live entry or duplicates a key")
    func testTombstoneRecyclingSafety() {
        var map = HashMap<ProbeKey, Int>(initialCapacity: 32)
        for i in 0..<16 { map[ProbeKey(id: i)] = i }  // fills group 0
        map[ProbeKey(id: 16)] = 16  // spills into group 1
        #expect(map.count == 17)

        #expect(map.removeValue(forKey: ProbeKey(id: 5)) == 5)
        // id 16 lives in group 1. Counting the tombstone as empty would stop the
        // probe in group 0 and insert a duplicate of id 16 there.
        map[ProbeKey(id: 16)] = 160
        #expect(map.count == 16)
        #expect(map[ProbeKey(id: 16)] == 160)

        #expect(map.removeValue(forKey: ProbeKey(id: 7)) == 7)
        // Group 0 is now full (14 live + 2 tombstones); the insert must recycle
        // the first tombstone, not the occupied slot after it.
        map[ProbeKey(id: 100)] = 100
        #expect(map.count == 16)
        for i in 0..<16 where i != 5 && i != 7 {
            #expect(map[ProbeKey(id: i)] == i, "live entry \(i) was clobbered")
        }
        #expect(map[ProbeKey(id: 100)] == 100)
    }
}
