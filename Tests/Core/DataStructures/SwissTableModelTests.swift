// Tests/Core/DataStructures/SwissTableModelTests.swift
@testable import Core
import Testing

/// Deterministic xorshift PRNG so failures are reproducible from the seed.
private struct SeededRandom {
    var state: UInt64

    init(seed: UInt64) {
        self.state = seed == 0 ? 0x9E37_79B9_7F4A_7C15 : seed
    }

    mutating func next() -> UInt64 {
        state ^= state << 13
        state ^= state >> 7
        state ^= state << 17
        return state
    }

    mutating func int(in range: Range<Int>) -> Int {
        range.lowerBound + Int(next() % UInt64(range.count))
    }
}

/// Reference model: a plain array table with linear probing and tombstones.
/// Deliberately the dumbest correct implementation - no SIMD, no H2 tags.
private struct LinearProbeModel {
    private enum State: UInt8 {
        case empty
        case occupied
        case tombstone
    }

    private var states: [State]
    private var keys: [Int]
    private var values: [Int]
    private(set) var count: Int

    init(capacity: Int) {
        states = [State](repeating: .empty, count: capacity)
        keys = [Int](repeating: 0, count: capacity)
        values = [Int](repeating: 0, count: capacity)
        count = 0
    }

    private func home(_ key: Int) -> Int {
        // Any hash is valid for the model; keep it simple and stable.
        Int(UInt(bitPattern: key) &* 0x9E37_79B9) % states.count
    }

    func get(_ key: Int) -> Int? {
        var slot = home(key)
        for _ in 0..<states.count {
            switch states[slot] {
            case .empty: return nil
            case .occupied where keys[slot] == key: return values[slot]
            case .occupied, .tombstone: slot = (slot + 1) % states.count
            }
        }
        return nil
    }

    mutating func insert(_ key: Int, _ value: Int) {
        var slot = home(key)
        var firstTombstone = -1
        for _ in 0..<states.count {
            switch states[slot] {
            case .occupied where keys[slot] == key:
                values[slot] = value
                return
            case .empty:
                let target = firstTombstone >= 0 ? firstTombstone : slot
                count += 1
                states[target] = .occupied
                keys[target] = key
                values[target] = value
                return
            case .tombstone:
                if firstTombstone < 0 { firstTombstone = slot }
                slot = (slot + 1) % states.count
            case .occupied:
                slot = (slot + 1) % states.count
            }
        }
        // Table full: overwrite the remembered tombstone if there is one.
        if firstTombstone >= 0 {
            states[firstTombstone] = .occupied
            keys[firstTombstone] = key
            values[firstTombstone] = value
            count += 1
        }
    }

    mutating func remove(_ key: Int) -> Int? {
        var slot = home(key)
        for _ in 0..<states.count {
            switch states[slot] {
            case .empty: return nil
            case .occupied where keys[slot] == key:
                states[slot] = .tombstone
                count -= 1
                return values[slot]
            case .occupied, .tombstone: slot = (slot + 1) % states.count
            }
        }
        return nil
    }

    func pairs() -> [(key: Int, value: Int)] {
        var result: [(key: Int, value: Int)] = []
        for i in 0..<states.count where states[i] == .occupied {
            result.append((keys[i], values[i]))
        }
        return result.sorted { $0.key < $1.key }
    }
}

@Suite("SwissTable engine vs linear-probe reference model")
struct SwissTableModelTests {
    private static let ops = 600

    @Test("HashMap (grows and rehashes) matches the reference model over random op sequences")
    func heapMapMatchesModel() {
        for seed in UInt64(1)...5 {
            var rng = SeededRandom(seed: seed)
            var map = HashMap<Int, Int>(initialCapacity: 16)
            var model = LinearProbeModel(capacity: 256)
            for _ in 0..<Self.ops {
                let key = rng.int(in: 0..<80)
                let value = rng.int(in: -1000..<1000)
                switch rng.int(in: 0..<4) {
                case 0, 1:
                    map[key] = value
                    model.insert(key, value)
                case 2:
                    let removed = map.removeValue(forKey: key)
                    let expected = model.remove(key)
                    #expect(removed == expected, "seed \(seed) remove(\(key))")
                default:
                    #expect(map[key] == model.get(key), "seed \(seed) get(\(key))")
                    #expect(map.contains(key: key) == (model.get(key) != nil))
                }
                #expect(map.count == model.count, "seed \(seed) count")
            }
            #expect(map.elements().map { $0.key }.sorted() == model.pairs().map { $0.key })
        }
    }

    @Test("InlineHashMap (fixed capacity, tombstones) matches the reference model")
    func inlineMapMatchesModel() {
        for seed in UInt64(11)...15 {
            var rng = SeededRandom(seed: seed)
            var map = InlineHashMap<64, Int, Int>()
            var model = LinearProbeModel(capacity: 64)
            for _ in 0..<Self.ops {
                let key = rng.int(in: 0..<48)
                let value = rng.int(in: -1000..<1000)
                switch rng.int(in: 0..<4) {
                case 0, 1:
                    if map.isFull {
                        let removed = map.removeValue(forKey: key)
                        #expect(removed == model.remove(key))
                    } else {
                        map[key] = value
                        model.insert(key, value)
                    }
                case 2:
                    let removed = map.removeValue(forKey: key)
                    #expect(removed == model.remove(key), "seed \(seed) remove(\(key))")
                default:
                    #expect(map[key] == model.get(key), "seed \(seed) get(\(key))")
                }
                #expect(map.count == model.count, "seed \(seed) count")
            }
            #expect(map.elements().map { $0.key }.sorted() == model.pairs().map { $0.key })
        }
    }

    @Test("HashSet and InlineHashSet match the reference model")
    func setsMatchModel() {
        var rng = SeededRandom(seed: 99)
        var set = HashSet<Int>(initialCapacity: 16)
        var inlineSet = InlineHashSet<64, Int>()
        var model = LinearProbeModel(capacity: 256)
        var inlineModel = LinearProbeModel(capacity: 64)
        for _ in 0..<Self.ops {
            let key = rng.int(in: 0..<48)
            switch rng.int(in: 0..<3) {
            case 0:
                set.insert(key)
                model.insert(key, key)
                if !inlineSet.isFull {
                    inlineSet.insert(key)
                    inlineModel.insert(key, key)
                }
            case 1:
                #expect(set.remove(key) == model.remove(key))
                #expect(inlineSet.remove(key) == inlineModel.remove(key))
            default:
                #expect(set.contains(key) == (model.get(key) != nil))
                #expect(inlineSet.contains(key) == (inlineModel.get(key) != nil))
            }
            #expect(set.count == model.count)
            #expect(inlineSet.count == inlineModel.count)
        }
        #expect(set.elements.sorted() == model.pairs().map { $0.key })
        #expect(inlineSet.elements.sorted() == inlineModel.pairs().map { $0.key })
    }
}
