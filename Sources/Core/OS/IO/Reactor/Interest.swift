#if AsyncIO
    // Sources/Core/OS/IO/Reactor/Interest.swift

    extension IO.Reactor {
        /// Event interest registration mask for `IO.Reactor`.
        @frozen
        public struct Interest: OptionSet, Sendable, BitwiseCopyable, Equatable {
            public let rawValue: UInt32

            @inlinable
            public init(rawValue: UInt32) {
                self.rawValue = rawValue
            }

            /// Interest in read readiness (data available or EOF).
            public static let read = Self(rawValue: 1 << 0)

            /// Interest in write readiness (buffer space available).
            public static let write = Self(rawValue: 1 << 1)

            /// Edge-triggered notification mode (`EPOLLET` on Linux, `EV_CLEAR` on Darwin).
            public static let edgeTriggered = Self(rawValue: 1 << 2)

            /// One-shot notification mode (`EPOLLONESHOT` on Linux, `EV_ONESHOT` on Darwin).
            public static let oneShot = Self(rawValue: 1 << 3)

            /// Default edge-triggered read interest.
            public static let defaultRead: Interest = [.read, .edgeTriggered]

            /// Default edge-triggered write interest.
            public static let defaultWrite: Interest = [.write, .edgeTriggered]

            /// Default edge-triggered read and write interest.
            public static let defaultReadWrite: Interest = [.read, .write, .edgeTriggered]
        }
    }

#endif
