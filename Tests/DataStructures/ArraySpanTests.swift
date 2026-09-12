import Testing

import Core

@Suite("Array & ContiguousArray Span Bridge Tests")
struct ArraySpanTests {

    @Test("Standard Swift Array lends Span and MutableSpan")
    func testArrayBridges() {
        var standard = [1, 2, 3, 4]
        standard.withMutableSpan { s in
            s[0] = 77
        }
        #expect(standard[0] == 77)

        standard.withSpan { s in
            #expect(s.count == 4)
            #expect(s[0] == 77)
        }
    }

    @Test("ContiguousArray lends Span and MutableSpan")
    func testContiguousArrayBridges() {
        var contiguous: ContiguousArray<Int> = [5, 6, 7]
        contiguous.withMutableSpan { s in
            s[2] = 99
        }
        #expect(contiguous[2] == 99)

        contiguous.withSpan { s in
            #expect(s.count == 3)
            #expect(s[2] == 99)
        }
    }
}
