// Self-test fixture: every allocation kind the SIL classifier must detect.
public final class Box {
    public var value: Int
    public init(value: Int) { self.value = value }
}

public func makeBox(_ value: Int) -> Box { Box(value: value) }

public struct Holder {
    public var box: Box
    public init(value: Int) { self.box = Box(value: value) }
    public func steadyValue() -> Int { box.value + 1 }
}

public func makeArray(_ n: Int) -> [Int] {
    var out: [Int] = []
    out.reserveCapacity(n)
    for i in 0..<n { out.append(i) }
    return out
}

public func makeClosure(_ x: Int) -> () -> Int { { x } }

public func makeString(_ x: Int) -> String { "value: \(x)" }
