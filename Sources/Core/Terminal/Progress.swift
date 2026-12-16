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
            if let total = state.total, total > 0 {
                let fraction = min(1, max(0, Double(done) / Double(total)))
                let pct = Int((fraction * 100).rounded())
                // Frame overhead in bytes (frame is pure ASCII, so bytes == cells):
                // "{pct}%|" + "|" + " {done}/{total} [{elapsed}<{eta}, {rate}/s]".
                let elapsed = clockString(seconds: now.durationSince(state.startedAt).asSecs)
                let eta: String
                if let e = state.eta(at: now) {
                    eta = clockString(seconds: e.asSecs)
                } else {
                    eta = "?:??"
                }
                let rate = rateString(state.ratePerSecond(at: now))
                let overhead =
                    digitsBase10(Int64(pct)) + 2 + 1 + 1 + digitsBase10(done) + 1 + digitsBase10(total) + 2
                    + elapsed.count + 1 + eta.count + 2 + rate.count + 3
                let barCells = max(0, width - overhead)
                for b in String(pct).utf8 { emit(b) }
                for b in [UInt8(ascii: "%"), UInt8(ascii: "|")] { emit(b) }
                emitBarCells(fraction: fraction, cells: barCells, emit: emit)
                emit(UInt8(ascii: "|"))
                emit(UInt8(ascii: " "))
                formatInt64(done, emit)
                emit(UInt8(ascii: "/"))
                formatInt64(total, emit)
                emit(UInt8(ascii: " "))
                emit(UInt8(ascii: "["))
                for b in elapsed.utf8 { emit(b) }
                emit(UInt8(ascii: "<"))
                for b in eta.utf8 { emit(b) }
                emit(UInt8(ascii: ","))
                emit(UInt8(ascii: " "))
                for b in rate.utf8 { emit(b) }
                emit(UInt8(ascii: "/"))
                emit(UInt8(ascii: "s"))
                emit(UInt8(ascii: "]"))
            } else {
                // Indeterminate: counts, elapsed and rate only.
                formatInt64(done, emit)
                emit(UInt8(ascii: " "))
                emit(UInt8(ascii: "["))
                let elapsed = clockString(seconds: now.durationSince(state.startedAt).asSecs)
                for b in elapsed.utf8 { emit(b) }
                emit(UInt8(ascii: ","))
                emit(UInt8(ascii: " "))
                let rate = rateString(state.ratePerSecond(at: now))
                for b in rate.utf8 { emit(b) }
                emit(UInt8(ascii: "/"))
                emit(UInt8(ascii: "s"))
                emit(UInt8(ascii: "]"))
            }
        }

        /// Scripting twin: collect and decode. Prefer the streaming `renderBar`
        /// in hot loops; this allocates once (reserved up front).
        public static func barLine(_ state: ProgressState, at now: Instant = .now(), width: Int) -> String {
            var out = [UInt8]()
            out.reserveCapacity(max(0, width) + 64)
            renderBar(state, at: now, width: width) { out.append($0) }
            return String(decoding: out, as: UTF8.self)
        }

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

        /// `mm:ss`, or `h:mm:ss` past the hour. Input is floored whole seconds.
        private static func clockString(seconds total: Int64) -> String {
            let s = max(0, total)
            let h = s / 3_600
            let m = (s % 3_600) / 60
            let r = s % 60
            func pad2(_ v: Int64) -> String {
                v < 10 ? "0\(v)" : "\(v)"
            }
            if h > 0 { return "\(h):\(pad2(m)):\(pad2(r))" }
            return "\(pad2(m)):\(pad2(r))"
        }

        /// `10.0`-style rate with exactly one fractional digit, or `"?"` when
        /// unknown. Manual tenths (no float formatting): exact and
        /// deterministic. Whole part is capped at 9e15 (exactly representable),
        /// far beyond any real unit count.
        private static func rateString(_ rate: Double?) -> String {
            guard let rate, rate.isFinite, rate >= 0 else { return "?" }
            let whole = Int(min(rate.rounded(.down), 9e15))
            var frac = Int(((rate - rate.rounded(.down)) * 10).rounded())
            var w = whole
            if frac >= 10 {
                w += 1
                frac = 0
            } else if frac < 0 {
                frac = 0
            }
            return "\(w).\(frac)"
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
                // "" + U+258F..U+2589 (1/8 .. 7/8), each 3 UTF-8 bytes.
                let tips: [[UInt8]] = [
                    [], [0xE2, 0x96, 0x8F], [0xE2, 0x96, 0x8E], [0xE2, 0x96, 0x8D],
                    [0xE2, 0x96, 0x8C], [0xE2, 0x96, 0x8B], [0xE2, 0x96, 0x8A], [0xE2, 0x96, 0x89],
                ]
                for b in tips[rem] { emit(b) }
                for _ in (filled + (rem > 0 ? 1 : 0))..<cells { emit(UInt8(ascii: " ")) }
            }
        }
    }

#endif
