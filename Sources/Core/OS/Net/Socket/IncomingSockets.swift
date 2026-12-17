#if Net
    // Sources/Core/OS/Net/Socket/IncomingSockets.swift

    #if !Embedded
        extension Net {
            /// An asynchronous stream of incoming connected sockets that owns the underlying listener descriptor.
            ///
            /// Provides the common non-blocking reactor polling loop for `TcpListener.IntoIncoming`
            /// and `UnixListener.IntoIncoming`.
            public struct IncomingSockets: Sendable {
                @usableFromInline
                final class OwnedListener: @unchecked Sendable {
                    @usableFromInline
                    let rawFd: Int32

                    @usableFromInline
                    init(rawFd: Int32) {
                        self.rawFd = rawFd
                    }

                    deinit {
                        if rawFd >= 0 {
                            _ = IO.Backend.current.close(rawFd)
                        }
                    }
                }

                @usableFromInline
                let owned: OwnedListener

                @inlinable
                public init(rawFd: Int32) {
                    self.owned = OwnedListener(rawFd: rawFd)
                }

                /// Yields the next incoming connected socket, suspending on `.wouldBlock`.
                public mutating func next() async throws(IO.Error) -> Net.Socket? {
                    let backend = IO.Backend.current
                    let rawFd = owned.rawFd
                    while true {
                        if Task.isCancelled { return nil }
                        let clientFd = backend.accept(rawFd, nil, nil, 1, 1)
                        if clientFd >= 0 {
                            return Net.Socket(raw: clientFd)
                        }
                        let err = backend.lastError()
                        if err == .wouldBlock {
                            let driver = try IO.Reactor.Driver.host()
                            try await driver.waitForRead(fd: rawFd)
                            continue
                        }
                        if err == .invalidDescriptor || err == .invalidArgument || err == .notConnected {
                            return nil
                        }
                        throw err
                    }
                }
            }
        }
    #endif

#endif
