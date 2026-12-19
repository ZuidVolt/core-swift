#if Terminal
    // Sources/Core/Terminal/Progress.swift — deterministic progress bars.
    //
    // Split down the middle, on purpose:
    // * `ProgressState` + `renderBar` are pure given an explicit `now`
    //   (virtual-clock testable, no syscalls, no allocation past the sink).
    // * `emitBar` adds only the redraw framing (`\r` + EL, or `\n` when not a
    //   tty) and stamps `lastEmittedAt` for throttling.
    // The sink is a byte closure (`(UInt8) -> Void`, the same shape as the
    // `formatUInt64` family): tests append to an array, apps write to a file,
    // embedded targets feed a UART — the library never touches I/O itself.
    // Callers decide color/tty policy via `ansi:` (pass
    // `Terminal.isTerminal()`); the bar itself carries no environment reads,
    // so every byte it emits is pinned by golden tests.

    extension Terminal {
        /// Mutable progress state. Tiny and fixed-size (two counts + two
        /// instants): safe to keep per task, per download, per file.
        /// `total == nil` (or <= 0) means indeterminate: counts, elapsed and
        /// rate render, but no bar, no percent, no ETA.
        public struct ProgressState: Sendable {
            public var total: Int64?
            public var completed: Int64
            public var startedAt: Instant
            public var lastEmittedAt: Instant

            public init(
                total: Int64? = nil,
                completed: Int64 = 0,
                startedAt: Instant = .now(),
                lastEmittedAt: Instant? = nil
            ) {
                self.total = total
                self.completed = completed
                self.startedAt = startedAt
                self.lastEmittedAt = lastEmittedAt ?? startedAt
            }

            /// Record progress. Clamps negatives (a retried unit count must not
            /// corrupt the rate math); overruns past `total` are kept as-is and
            /// display clamped at 100%.
            public mutating func advance(to completed: Int64) {
                self.completed = max(0, completed)
            }

            /// Throttle gate: true once `minInterval` has passed since the last
            /// emission. The emitter calls `markEmitted` after writing.
            public func shouldRender(at now: Instant = .now(), minInterval: Duration = .milliseconds(100)) -> Bool {
                now.durationSince(lastEmittedAt).nanoseconds >= minInterval.nanoseconds
            }

            public mutating func markEmitted(at now: Instant = .now()) {
                lastEmittedAt = now
            }

            /// Overall average rate in units/sec, or nil when no time has passed.
            /// `Double` math is deterministic for identical inputs (IEEE); the
            /// display layer below guards non-finite results to `"?"`.
            public func ratePerSecond(at now: Instant) -> Double? {
                let elapsed = now.durationSince(startedAt).asSeconds
                guard elapsed > 0 else { return nil }
                let rate = Double(max(0, completed)) / elapsed
                guard rate.isFinite, rate >= 0 else { return nil }
                return rate
            }

            /// Remaining time at the current overall rate, or nil when unknown
            /// (no total, nothing completed, or no rate yet).
            public func eta(at now: Instant) -> Duration? {
                guard let total, total > 0, completed < total,
                    let rate = ratePerSecond(at: now), rate > 0
                else { return nil }
                let seconds = Double(total - completed) / rate
                guard seconds.isFinite, seconds >= 0 else { return nil }
                return Duration(nanoseconds: Int64(min(seconds * 1_000_000_000, Double(Int64.max))))
            }
        }

        /// Render one content line (no framing, no newline) as bytes.
        /// `width` is the TOTAL line width in cells; the bar field shrinks to
        /// fit and vanishes (never negative) when the frame alone overflows.
        /// `width <= 0` emits nothing.
        public static func renderBar(_ state: ProgressState, at now: Instant, width: Int, emit: (UInt8) -> Void) {
            guard width > 0 else { return }
            let done = max(0, state.completed)
            let elapsedSeconds = now.durationSince(state.startedAt).asSecs
            let rate = rateTenths(state.ratePerSecond(at: now))
            let rateLength = rate.map { digitsBase10($0.whole) + 2 } ?? 1
            if let total = state.total, total > 0 {
                let fraction = min(1, max(0, Double(done) / Double(total)))
                let pct = Int((fraction * 100).rounded())
                // Frame overhead in bytes (frame is pure ASCII, so bytes == cells):
                // "{pct}%|" + "|" + " {done}/{total} [{elapsed}<{eta}, {rate}/s]".
                let etaSeconds = state.eta(at: now)?.asSecs
                let overhead =
                    digitsBase10(Int64(pct)) + 2 + 1 + 1 + digitsBase10(done) + 1 + digitsBase10(total) + 2
                    + clockLength(seconds: elapsedSeconds) + 1
                    + (etaSeconds.map(clockLength(seconds:)) ?? 4) + 2 + rateLength + 3
                let barCells = max(0, width - overhead)
                formatInt64(Int64(pct), emit)
                emit(UInt8(ascii: "%"))
                emit(UInt8(ascii: "|"))
                emitBarCells(fraction: fraction, cells: barCells, emit: emit)
                emit(UInt8(ascii: "|"))
                emit(UInt8(ascii: " "))
                formatInt64(done, emit)
                emit(UInt8(ascii: "/"))
                formatInt64(total, emit)
                emit(UInt8(ascii: " "))
                emit(UInt8(ascii: "["))
                emitClock(seconds: elapsedSeconds, emit: emit)
                emit(UInt8(ascii: "<"))
                if let etaSeconds {
                    emitClock(seconds: etaSeconds, emit: emit)
                } else {
                    emitUnknownClock(emit)
                }
                emit(UInt8(ascii: ","))
                emit(UInt8(ascii: " "))
                emitRate(rate, emit: emit)
                emit(UInt8(ascii: "/"))
                emit(UInt8(ascii: "s"))
                emit(UInt8(ascii: "]"))
            } else {
                // Indeterminate: counts, elapsed and rate only.
                formatInt64(done, emit)
                emit(UInt8(ascii: " "))
                emit(UInt8(ascii: "["))
                emitClock(seconds: elapsedSeconds, emit: emit)
                emit(UInt8(ascii: ","))
                emit(UInt8(ascii: " "))
                emitRate(rate, emit: emit)
                emit(UInt8(ascii: "/"))
                emit(UInt8(ascii: "s"))
                emit(UInt8(ascii: "]"))
            }
        }

        /// Streaming twin of `barLine`: renders the same bytes through `emit`
        /// without collecting them (embedded-friendly; the sink decides what
        /// storage, if any, it uses). `barLine` is this plus an Array.
        public static func emitBarLine(
            _ state: ProgressState,
            at now: Instant = .now(),
            width: Int,
            emit: (UInt8) -> Void
        ) {
            renderBar(state, at: now, width: width, emit: emit)
        }

        #if CORE_HAS_HOST_OS || !Embedded
            /// Scripting twin: collect and decode. Prefer the streaming
            /// `renderBar`/`emitBarLine` in hot loops; this allocates once
            /// (reserved up front).
            public static func barLine(_ state: ProgressState, at now: Instant = .now(), width: Int) -> String {
                var out = [UInt8]()
                out.reserveCapacity(max(0, width) + 64)
                emitBarLine(state, at: now, width: width) { out.append($0) }
                return String(decoding: out, as: UTF8.self)
            }
        #endif

        /// Emit one redraw: `\r` + EL + line when `ansi`, line + `\n`
        /// otherwise. Stamps `lastEmittedAt` for the `shouldRender` throttle.
        /// Pass `Terminal.isTerminal(fd)` for `ansi`: escape codes only reach
        /// real terminals, piped output stays a readable log. The bar itself
        /// reads no environment — a caller that honors `NO_COLOR`/`TERM=dumb`
        /// resolves that into `ansi: false` itself.
        public static func emitBar(
            _ state: inout ProgressState,
            at now: Instant = .now(),
            width: Int,
            ansi: Bool,
            to emit: (UInt8) -> Void
        ) {
            if ansi {
                emit(0x0D)  // \r
                for b in ANSI.eraseLine.utf8 { emit(b) }
            }
            renderBar(state, at: now, width: width, emit: emit)
            if !ansi {
                emit(0x0A)  // \n
            }
            state.markEmitted(at: now)
        }

        // MARK: - Line pieces (private)

        /// Byte length of `emitClock`'s output for `total` seconds.
        private static func clockLength(seconds total: Int64) -> Int {
            let s = max(0, total)
            if s / 3_600 > 0 { return digitsBase10(s / 3_600) + 1 + 2 + 1 + 2 }
            return 2 + 1 + 2
        }

        /// `mm:ss`, or `h:mm:ss` past the hour. Input is floored whole seconds.
        private static func emitClock(seconds total: Int64, emit: (UInt8) -> Void) {
            let s = max(0, total)
            let h = s / 3_600
            let m = (s % 3_600) / 60
            let r = s % 60
            func pad2(_ value: Int64) {
                if value < 10 { emit(UInt8(ascii: "0")) }
                formatInt64(value, emit)
            }
            if h > 0 {
                formatInt64(h, emit)
                emit(UInt8(ascii: ":"))
                pad2(m)
                emit(UInt8(ascii: ":"))
                pad2(r)
            } else {
                pad2(m)
                emit(UInt8(ascii: ":"))
                pad2(r)
            }
        }

        /// The `?:??` placeholder for an unknown ETA (5 bytes).
        private static func emitUnknownClock(_ emit: (UInt8) -> Void) {
            emit(UInt8(ascii: "?"))
            emit(UInt8(ascii: ":"))
            emit(UInt8(ascii: "?"))
            emit(UInt8(ascii: "?"))
        }

        /// `10.0`-style rate split into whole and tenths, or nil when unknown.
        /// Manual tenths (no float formatting): exact and deterministic. Whole
        /// part is capped at 9e15 (exactly representable), far beyond any real
        /// unit count.
        private static func rateTenths(_ rate: Double?) -> (whole: Int64, frac: Int64)? {
            guard let rate, rate.isFinite, rate >= 0 else { return nil }
            let whole = Int64(min(rate.rounded(.down), 9e15))
            var frac = Int64(((rate - rate.rounded(.down)) * 10).rounded())
            var w = whole
            if frac >= 10 {
                w += 1
                frac = 0
            } else if frac < 0 {
                frac = 0
            }
            return (w, frac)
        }

        private static func emitRate(_ rate: (whole: Int64, frac: Int64)?, emit: (UInt8) -> Void) {
            guard let rate else {
                emit(UInt8(ascii: "?"))
                return
            }
            formatInt64(rate.whole, emit)
            emit(UInt8(ascii: "."))
            formatInt64(rate.frac, emit)
        }

        /// Decimal digit count (0 has 1 digit; negatives can't occur here).
        private static func digitsBase10(_ n: Int64) -> Int {
            var v = n
            var d = 1
            while v >= 10 {
                v /= 10
                d += 1
            }
            return d
        }

        /// Full-block bar with an eighth-block partial tip. `fraction` is
        /// clamped to [0, 1] by the caller.
        private static func emitBarCells(fraction: Double, cells: Int, emit: (UInt8) -> Void) {
            if cells <= 0 { return }
            let exact = fraction * Double(cells)
            let filled = min(cells, max(0, Int(exact)))
            for _ in 0..<filled {
                emit(0xE2)
                emit(0x96)
                emit(0x88)  // █ U+2588
            }
            if filled < cells {
                let rem = min(max(Int((exact - Double(filled)) * 8), 0), 7)
                // U+258F..U+2589 (1/8 .. 7/8), each 3 UTF-8 bytes (E2 96 xx).
                var tip: UInt8 = 0
                switch rem {
                case 1: tip = 0x8F
                case 2: tip = 0x8E
                case 3: tip = 0x8D
                case 4: tip = 0x8C
                case 5: tip = 0x8B
                case 6: tip = 0x8A
                case 7: tip = 0x89
                default: break
                }
                if rem > 0 {
                    emit(0xE2)
                    emit(0x96)
                    emit(tip)
                }
                for _ in (filled + (rem > 0 ? 1 : 0))..<cells { emit(UInt8(ascii: " ")) }
            }
        }
    }

#endif
