import Core
import PropertyBased
import Testing

@Suite("SwissTable SIMD HashSet Tests")
struct HashSetTests {

    @Test("Basic insert, contains, and remove")
    func testBasicOperations() {
        var set = HashSet<String>(initialCapacity: 16)
        let empty1 = set.isEmpty
        #expect(empty1)
        #expect(set.count == 0)

        let ins1 = set.insert("apple").inserted
        #expect(ins1)
        #expect(set.count == 1)
        let containsApple1 = set.contains("apple")
        #expect(containsApple1)

        // Duplicate insert
        let ins2 = set.insert("apple").inserted
        #expect(!ins2)
        #expect(set.count == 1)

        let ins3 = set.insert("banana").inserted
        #expect(ins3)
        #expect(set.count == 2)
        let containsBanana = set.contains("banana")
        #expect(containsBanana)
        let containsCherry = set.contains("cherry")
        #expect(!containsCherry)

        // Removal
        let rem1 = set.remove("apple")
        #expect(rem1 == "apple")
        #expect(set.count == 1)
        let containsApple2 = set.contains("apple")
        #expect(!containsApple2)
        let rem2 = set.remove("apple")
        #expect(rem2 == nil)
    }

    @Test("Rehash and growth with integer elements")
    func testRehashGrowth() {
        var set = HashSet<Int>(initialCapacity: 16)
        let totalItems = 300

        for i in 0..<totalItems {
            let ins = set.insert(i).inserted
            #expect(ins)
        }
        #expect(set.count == totalItems)

        for i in 0..<totalItems {
            let containsI = set.contains(i)
            #expect(containsI)
        }

        // Delete odd numbers
        for i in stride(from: 1, to: totalItems, by: 2) {
            let rem = set.remove(i)
            #expect(rem == i)
        }
        #expect(set.count == totalItems / 2)

        for i in 0..<totalItems {
            let containsI = set.contains(i)
            if i % 2 == 1 {
                #expect(!containsI)
            } else {
                #expect(containsI)
            }
        }
    }

    @Test("FixedHashSet 100% inline stack allocation")
    func testFixedHashSet() {
        var fixedSet = InlineHashSet<16, Int>()
        let empty1 = fixedSet.isEmpty
        #expect(empty1)
        #expect(fixedSet.count == 0)

        let ins10 = fixedSet.insert(10).inserted
        #expect(ins10)
        let ins20 = fixedSet.insert(20).inserted
        #expect(ins20)
        let ins30 = fixedSet.insert(30).inserted
        #expect(ins30)
        let ins10Dup = fixedSet.insert(10).inserted
        #expect(!ins10Dup)
        #expect(fixedSet.count == 3)

        let contains10 = fixedSet.contains(10)
        #expect(contains10)
        let contains20 = fixedSet.contains(20)
        #expect(contains20)
        let contains40 = fixedSet.contains(40)
        #expect(!contains40)

        let rem20 = fixedSet.remove(20)
        #expect(rem20 == 20)
        #expect(fixedSet.count == 2)
        let contains20After = fixedSet.contains(20)
        #expect(!contains20After)

        var sum = 0
        fixedSet.forEach { val in
            sum += val
        }
        #expect(sum == 10 + 30)

        fixedSet.removeAll()
        let empty2 = fixedSet.isEmpty
        #expect(empty2)
        #expect(fixedSet.count == 0)
    }

    @Test("Unified Set APIs: Array init, update(with:), elements, and SetAlgebra")
    func testUnifiedSetAlgebraAPIs() {
        var setA = HashSet<Int>([1, 2, 3, 4])
        #expect(setA.count == 4)
        let has1 = setA.contains(1)
        let has4 = setA.contains(4)
        #expect(has1 && has4)

        // update(with:)
        let prev = setA.update(with: 2)
        #expect(prev == 2)
        let newPrev = setA.update(with: 5)
        #expect(newPrev == nil)
        #expect(setA.count == 5)

        // elements array
        let allElems = setA.elements
        #expect(allElems.count == 5)

        // Set Algebra: union, intersection, subtracting
        let setB = HashSet<Int>([4, 5, 6, 7])
        let unionSet = setA.union(setB)
        #expect(unionSet.count == 7)

        let interSet = setA.intersection(setB)
        #expect(interSet.count == 2)
        let interHas4 = interSet.contains(4)
        let interHas5 = interSet.contains(5)
        #expect(interHas4 && interHas5)

        let subSet = setA.subtracting(setB)
        #expect(subSet.count == 3)
        let subHas1 = subSet.contains(1)
        let subHas2 = subSet.contains(2)
        let subHas3 = subSet.contains(3)
        #expect(subHas1 && subHas2 && subHas3)

        // Subsets and disjoint
        let small = HashSet<Int>([1, 2])
        let isSub = small.isSubset(of: setA)
        #expect(isSub)
        let isSuper = setA.isSuperset(of: small)
        #expect(isSuper)
        let disjointSet = HashSet<Int>([8, 9, 10])
        let isDisj = setA.isDisjoint(with: disjointSet)
        #expect(isDisj)

        // FixedHashSet unified set algebra
        var fixedA = InlineHashSet<16, Int>([10, 20, 30])
        let fixedB = InlineHashSet<16, Int>([30, 40])
        let fixedHas20 = fixedA.contains(20)
        #expect(fixedHas20)
        let fixedDisj = fixedA.isDisjoint(with: fixedB)
        #expect(!fixedDisj)
        fixedA.formUnion(fixedB)
        #expect(fixedA.count == 4)
        fixedA.subtract(fixedB)
        #expect(fixedA.count == 2)
        let fixedHas10 = fixedA.contains(10)
        let fixedHas20After = fixedA.contains(20)
        #expect(fixedHas10 && fixedHas20After)
    }

    @Test("Property-based equivalence against standard Set")
    func testPropertyEquivalence() async {
        let opGen = Gen<Int>.value(in: 0...1)
        let elemGen = Gen<Int>.value(in: 0...50)

        await propertyCheck(input: opGen, elemGen) { op, elem in
            var set = HashSet<Int>(initialCapacity: 16)
            var stdSet: Set<Int> = []

            switch op {
            case 0:
                _ = set.insert(elem)
                _ = stdSet.insert(elem)
            case 1:
                _ = set.remove(elem)
                _ = stdSet.remove(elem)
            default:
                break
            }

            let setContains = set.contains(elem)
            let stdContains = stdSet.contains(elem)
            #expect(setContains == stdContains)
            #expect(set.count == stdSet.count)
        }
    }
}
