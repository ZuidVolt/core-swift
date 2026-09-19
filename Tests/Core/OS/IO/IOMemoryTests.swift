// Tests/OS/IO/IOMemoryTests.swift
//
// Structural zero-heap memory layout tests for IO types: Pipe, Reactor Events/Interests, and AsyncResult.

import Core
import Testing

@Suite("IO Structural Zero-Heap Memory Tests")
struct IOMemoryTests {

    @Test("IO.Pipe: exactly 8 bytes (two 4-byte File handles, zero heap)")
    func testPipeMemoryLayout() {
        #expect(MemoryLayout<IO.Pipe>.size == 8)
        #expect(MemoryLayout<IO.Pipe>.stride == 8)
        #expect(MemoryLayout<IO.Pipe>.alignment == 4)
    }

    @Test("IO.Reactor.Event: exactly 16 bytes, BitwiseCopyable")
    func testReactorEventMemoryLayout() {
        #expect(MemoryLayout<IO.Reactor.Event>.size == 16)
        #expect(MemoryLayout<IO.Reactor.Event>.stride == 16)
        #expect(MemoryLayout<IO.Reactor.Event>.alignment == 8)
    }

    @Test("IO.Reactor.Interest: exactly 4 bytes OptionSet (UInt32)")
    func testReactorInterestMemoryLayout() {
        #expect(MemoryLayout<IO.Reactor.Interest>.size == 4)
        #expect(MemoryLayout<IO.Reactor.Interest>.stride == 4)
        #expect(MemoryLayout<IO.Reactor.Interest>.alignment == 4)
    }

    @Test("IO.AsyncResult<Int>: memory layout")
    func testAsyncResultMemoryLayout() {
        #expect(MemoryLayout<IO.AsyncResult<Int>>.size == 9)
        #expect(MemoryLayout<IO.AsyncResult<Int>>.stride == 16)
        #expect(MemoryLayout<IO.AsyncResult<Int>>.alignment == 8)
    }
}
