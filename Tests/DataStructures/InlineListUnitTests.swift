import Testing

import Core

@Suite("InlineList Tests")
struct InlineListUnitTests {

    @Test("Basic inline array initialization and properties")
    func testBasicProperties() {
        var array = InlineList<8, Int>()
        let emptyInitially = array.isEmpty
        let fullInitially = array.isFull
        #expect(emptyInitially)
        #expect(!fullInitially)
        #expect(array.count == 0)
        #expect(array.capacity == 8)

        array.append(10)
        array.append(20)
        let emptyAfterAppend = array.isEmpty
        #expect(!emptyAfterAppend)
        #expect(array.count == 2)
        #expect(array[0] == 10)
        #expect(array[1] == 20)

        array[0] = 99
        #expect(array[0] == 99)
    }

    @Test("tryAppend handles capacity exhaustion without crashing")
    func testTryAppend() {
        var array = InlineList<3, Int>()
        let r1 = array.tryAppend(1)
        let r2 = array.tryAppend(2)
        let r3 = array.tryAppend(3)
        #expect(r1)
        #expect(r2)
        #expect(r3)

        let isFull = array.isFull
        #expect(isFull)

        let r4 = array.tryAppend(4)
        #expect(!r4)
        #expect(array.count == 3)
    }

    @Test("popLast removes elements in reverse order")
    func testPopLast() {
        var array = InlineList<4, Int>()
        array.append(100)
        array.append(200)

        let p1 = array.popLast()
        let p2 = array.popLast()
        let p3 = array.popLast()
        #expect(p1 == 200)
        #expect(p2 == 100)
        #expect(p3 == nil)

        let isEmpty = array.isEmpty
        #expect(isEmpty)
    }

    @Test("Span and MutableSpan views over active elements")
    func testSpanViews() {
        var array = InlineList<8, Int>()
        array.append(1)
        array.append(2)
        array.append(3)

        // Read-only view
        array.withSpan { span in
            #expect(span.count == 3)
            #expect(span[0] == 1)
            #expect(span[1] == 2)
            #expect(span[2] == 3)
        }

        // Mutable view
        array.withMutableSpan { span in
            span[1] = 42
        }
        #expect(array[1] == 42)

        // Lifetime-dependent asSpan()
        let s = array.asSpan()
        #expect(s.count == 3)
        #expect(s[1] == 42)
    }
}
