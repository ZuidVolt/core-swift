import Core
import CorePico
import Testing

@Suite("Pico Clock Tests", .serialized)
struct PicoClockTests {
    @Test("RP2040 timer peripheral constants and conversions")
    func testPicoClockConstants() {
        #expect(CorePico::Clock.minimumResolution == .microseconds(1))
        #expect(CorePico::Clock.frequencyHz == 1_000_000)
        #expect(CorePico::Clock.defaultSpinThreshold == .microseconds(5))

        #expect(Clock.nanosecondsToMicroseconds(1_000) == 1)
        #expect(Clock.nanosecondsToMicroseconds(2_500) == 2)
        #expect(Clock.nanosecondsToMicroseconds(999) == 0)

        #expect(CorePico::Clock.microsecondsToNanoseconds(1) == 1_000)
        #expect(CorePico::Clock.microsecondsToNanoseconds(50) == 50_000)
    }

    @Test("Virtual clock advances deterministically with advanceTime")
    func testVirtualClockAdvancement() {
        let platform = VirtualPlatform(initialMicros: 10_000)
        platform.run {
            let start = Instant.now()

            platform.advanceTime(micros: 250)
            let mid = Instant.now()
            #expect(mid > start)
            #expect(start.duration(to: mid) == .microseconds(250))
            #expect(start.elapsed() == .microseconds(250))

            platform.advanceTime(by: .milliseconds(2))
            let end = Instant.now()
            #expect(end > mid)
            #expect(mid.duration(to: end) == .milliseconds(2))
            #expect(start.duration(to: end) == .microseconds(2_250))
            #expect(start.elapsed() == .microseconds(2_250))
        }
    }

    @Test("Core::Clock.sleep advances virtual time deterministically without overshoot")
    func testVirtualClockSleep() {
        let platform = VirtualPlatform()
        platform.run {
            let start = Instant.now()
            Core::Clock.sleep(.milliseconds(5))
            let elapsed = start.elapsed()
            #expect(elapsed == .milliseconds(5))
            #expect(platform.currentMicros == 5_000)
        }
    }

    @Test("Stopwatch measures virtual Pico time with microsecond accuracy")
    func testStopwatchMeasurement() {
        let platform = VirtualPlatform()
        platform.run {
            var sw = Stopwatch()
            sw.start()
            #expect(sw.isRunning)

            platform.advanceTime(micros: 123)
            #expect(sw.elapsed() == .microseconds(123))

            platform.advanceTime(micros: 77)
            #expect(sw.elapsed() == .microseconds(200))

            sw.stop()
            #expect(!sw.isRunning)
            #expect(sw.elapsed() == .microseconds(200))

            platform.advanceTime(micros: 100)
            #expect(sw.elapsed() == .microseconds(200))

            sw.reset()
            #expect(sw.elapsed() == .zero)
        }
    }
}
