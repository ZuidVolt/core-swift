#if Process
    // Sources/Core/OS/Process/IO/LineSplitter.swift

    #if !Embedded

        /// Splits a byte stream into LF-delimited lines for synchronous streaming
        /// capture (`runSyncStreaming`).
        ///
        /// Push counterpart to `AsyncLineSequence`: bytes in, complete lines out.
        /// LF-only by design (embedded-appropriate); `AsyncLineSequence` keeps
        /// the full Unicode separator set. A single trailing carriage return is
        /// stripped per line (shell-echo convention); empty lines are delivered,
        /// never filtered — filtering is caller policy.
        public struct SyncLineSplitter: Sendable {
            private var pending: [UInt8] = []

            public init() {}

            /// Bytes currently held awaiting a newline (unbounded only up to
            /// `maxLineLength`; the append below enforces it).
            public var pendingByteCount: Int { pending.count }

            /// Appends bytes, returning newly completed lines without delimiters.
            ///
            /// Throws `.noSpace` when the unterminated pending line exceeds
            /// `maxLineLength` — the caller tears the child down rather than
            /// growing without bound on a newline-hostile stream.
            @diagnose(
                ReturnTypeImplicitCopy, as: ignored,
                reason: "Bounded collection is the contract; maxLineLength caps growth"
            )
            public mutating func append(_ bytes: UnsafeRawBufferPointer, maxLineLength: Int) throws(IO.Error)
                -> [String] {
                pending.append(contentsOf: bytes)
                var lines: [String] = []
                while let nl = pending.firstIndex(of: 10) {
                    // Lines longer than the cap throw even when their newline
                    // has arrived: the point is bounded memory per line, not
                    // just bounded leftovers.
                    if nl > maxLineLength {
                        throw IO.Error.noSpace
                    }
                    var line = Array(pending[..<nl])
                    if line.last == 13 {
                        line.removeLast()
                    }
                    lines.append(String(decoding: line, as: UTF8.self))
                    pending.removeFirst(nl + 1)
                }
                if pending.count > maxLineLength {
                    throw IO.Error.noSpace
                }
                return lines
            }

            /// The trailing partial line at EOF, or nil when nothing is pending.
            /// Clears the splitter: a second call returns nil.
            public mutating func finish() -> String? {
                guard !pending.isEmpty else { return nil }
                var line = pending
                pending.removeAll(keepingCapacity: true)
                if line.last == 13 {
                    line.removeLast()
                }
                return String(decoding: line, as: UTF8.self)
            }
        }

    #endif

#endif
