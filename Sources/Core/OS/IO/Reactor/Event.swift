#if AsyncIO
    // Sources/Core/OS/IO/Reactor/Event.swift

    extension IO.Reactor {
        /// A single readiness event delivered by `IO.Reactor.poll`.
        ///
        /// Bitwise-identical in memory to C++ `core_reactor_event_t` (16 bytes, 8-byte alignment).
        @frozen
        public struct Event: BitwiseCopyable, Sendable, Equatable {
            /// The 64-bit user token associated with the monitored descriptor.
            public var token: UInt64

            /// The event readiness flags.
            public var flags: Flags

            /// The errno or status code associated with any event errors (0 if none).
            public var error: Int32

            @inlinable
            public init(token: UInt64, flags: Flags, error: Int32 = 0) {
                self.token = token
                self.flags = flags
                self.error = error
            }

            /// Readiness flags for an event demultiplexer notification.
            @frozen
            public struct Flags: OptionSet, Sendable, BitwiseCopyable, Equatable {
                public let rawValue: UInt32

                @inlinable
                public init(rawValue: UInt32) {
                    self.rawValue = rawValue
                }

                /// The monitored descriptor is ready for non-blocking read operations.
                public static let readable = Self(rawValue: 1 << 0)

                /// The monitored descriptor is ready for non-blocking write operations.
                public static let writable = Self(rawValue: 1 << 1)

                /// The remote peer disconnected or closed the connection (`EPOLLHUP` / `EV_EOF`).
                public static let hangup = Self(rawValue: 1 << 2)

                /// An exceptional error condition occurred on the descriptor (`EPOLLERR` / `EV_ERROR`).
                public static let error = Self(rawValue: 1 << 3)
            }
        }
    }

#endif
