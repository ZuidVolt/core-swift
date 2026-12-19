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

// Stack-promoted class instance and non-escaping closure context: these must
// never be classified as heap.

public final class StackNode {
    public var x: Int
    public init(x: Int) { self.x = x }
}

@inline(never)
func peekNode(_ node: StackNode) -> Int { node.x }

@inline(never)
func callIt(_ body: () -> Int) -> Int { body() }

func promoted(_ n: Int) -> Int {
    let node = StackNode(x: n)
    return peekNode(node)
}

func closureOnStack(_ n: Int) -> Int {
    callIt { n + 1 }
}

public func stackEntry(_ n: Int) -> Int { promoted(n) + closureOnStack(n) }
