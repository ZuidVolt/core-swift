import Testing
@testable import Core

private struct MockPin: ~Copyable, DigitalOutput, DigitalInput {
    var state: Bool = false

    mutating func setHigh() { state = true }
    mutating func setLow() { state = false }
    mutating func toggle() { state = !state }

    var isHigh: Bool { state }
    var isLow: Bool { !state }
}

private struct GenericBlinker<Out: ~Copyable>: ~Copyable where Out: DigitalOutput {
    var output: Out

    init(output: consuming Out) {
        self.output = output
    }

    mutating func flash() {
        output.setHigh()
        output.setLow()
        output.set(true)
        output.toggle()
    }
}

private struct GenericDetector<In: ~Copyable>: ~Copyable where In: DigitalInput {
    let input: In

    init(input: consuming In) {
        self.input = input
    }

    var isTriggered: Bool {
        input.isHigh
    }
}

@Suite("HAL Traits Tests")
struct HALTests {
    @Test("DigitalOutput trait operations and default set(_:) method")
    func testDigitalOutputOperations() {
        var pin = MockPin()
        let initHigh = pin.isHigh
        let initLow = pin.isLow
        #expect(!initHigh)
        #expect(initLow)

        pin.setHigh()
        let highAfterSet = pin.isHigh
        let lowAfterSet = pin.isLow
        #expect(highAfterSet)
        #expect(!lowAfterSet)

        pin.setLow()
        let highAfterLow = pin.isHigh
        let lowAfterLow = pin.isLow
        #expect(!highAfterLow)
        #expect(lowAfterLow)

        pin.toggle()
        let highAfterToggle = pin.isHigh
        #expect(highAfterToggle)

        pin.set(false)
        let highAfterSetFalse = pin.isHigh
        #expect(!highAfterSetFalse)

        pin.set(true)
        let highAfterSetTrue = pin.isHigh
        #expect(highAfterSetTrue)
    }

    @Test("Generic drivers consuming DigitalOutput and DigitalInput without existential overhead")
    func testGenericDrivers() {
        var blinker = GenericBlinker(output: MockPin())
        blinker.flash()
        let blinkerHigh = blinker.output.isHigh
        #expect(!blinkerHigh) // flash ended with toggle after set(true), so false

        var mock = MockPin()
        mock.setHigh()
        let detector = GenericDetector(input: mock)
        let triggered = detector.isTriggered
        #expect(triggered)
    }
}
