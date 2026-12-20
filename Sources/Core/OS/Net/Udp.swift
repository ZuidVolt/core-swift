#if Net
    // Sources/Core/OS/Net/Udp.swift
    //
    // Zero-allocation, stack-first UDP datagram socket (IPv4 & IPv6) over IO.Backend.
    // Designed to work identically on macOS/Linux hosts, VirtualIO DST, and bare-metal
    // ESP32-C6 (lwIP Wi-Fi 6 & OpenThread IPv6 / Matter).

    extension Net {
        /// A move-only (`~Copyable`) UDP datagram socket supporting both connectionless
        /// (`trySendTo` / `tryRecvFrom`) and connected (`connect` + `trySend` / `tryRecv`) I/O.
        public struct UdpSocket: ~Copyable {
            @usableFromInline
            internal var socket: Net.Socket

            @usableFromInline
            internal init(socket: consuming Net.Socket) {
                self.socket = socket
            }

            /// Underlying raw file descriptor.
            @inlinable
            public var rawFd: Int32 {
                socket.rawFd
            }

            /// Creates and binds a UDP socket to `address` (IPv4 or IPv6).
            public static func bind(
                _ address: Net.Address,
                nonBlocking: Bool = true,
                reuseAddress: Bool = true
            ) throws(IO.Error) -> Net.UdpSocket {
                let domain: Net.Domain
                switch address {
                case .ipv4: domain = .ipv4
                case .ipv6: domain = .ipv6
                case .unix: throw .invalidArgument
                }
                let sock = try Net.Socket.make(domain: domain, type: .datagram, nonBlocking: nonBlocking)
                if reuseAddress {
                    try sock.setReuseAddress(true)
                }
                try sock.bind(to: address)
                return Net.UdpSocket(socket: sock)
            }

            /// Connects this UDP socket to a default remote peer `address`.
            /// Once connected, `trySend(_:)` and `tryRecv(into:)` send/receive exclusively with that peer.
            public func connect(to address: Net.Address) throws(IO.Error) {
                switch try socket.tryConnect(to: address) {
                case .ready:
                    return
                case .wouldBlock:
                    // A datagram connect has no handshake to wait for:
                    // SO_ERROR is the completion signal. If the stack still
                    // reports progress, say so instead of silently claiming
                    // a connection that does not exist yet.
                    if try !socket.checkConnectResult() {
                        throw IO.Error.wouldBlock
                    }
                }
            }

            /// Non-blocking connectionless datagram send (`sendto(2)`) from a `ByteSpan`.
            public func trySendTo(_ buffer: ByteSpan, to address: Net.Address) throws(IO.Error) -> IO.AsyncResult<Int> {
                let backend = IO.Backend.current
                let abi = backend.resolvedSocketABI
                let fd = socket.rawFd
                var sent = 0
                var sendErr: IO.Error?

                buffer.withUnsafeBufferPointer { src in
                    address.withSockAddr(abi: abi) { addrPtr, addrLen in
                        while true {
                            let rc = backend.sendTo(fd, src.baseAddress, src.count, 0, addrPtr, addrLen)
                            if rc >= 0 {
                                sent = rc
                                return
                            }
                            let err = IO.Error.fromErrno(backend.getErrno(), abi: abi)
                            if err == .interrupted { continue }
                            sendErr = err
                            return
                        }
                    }
                }

                if let err = sendErr {
                    if err == .wouldBlock { return .wouldBlock }
                    throw err
                }
                return .ready(sent)
            }

            /// Non-blocking connectionless datagram receive (`recvfrom(2)`) into a `MutableByteSpan`.
            /// Returns `.ready((bytesRead, from))` with the sender's `Net.Address`, or `.wouldBlock`.
            public func tryRecvFrom(
                into buffer: inout MutableByteSpan
            ) throws(IO.Error) -> IO.AsyncResult<(bytesRead: Int, from: Net.Address)> {
                let backend = IO.Backend.current
                let abi = backend.resolvedSocketABI
                let fd = socket.rawFd
                var addrLen: UInt32 = 128
                var received = 0
                var recvErr: IO.Error?
                var peer: Net.Address?

                Net.Address.withSockAddrScratch { rawAddr, capacity in
                    buffer.withUnsafeMutableBufferPointer { dst in
                        while true {
                            addrLen = UInt32(capacity)
                            let rc = backend.recvFrom(fd, dst.baseAddress, dst.count, 0, rawAddr, &addrLen)
                            if rc >= 0 {
                                received = rc
                                return
                            }
                            let err = IO.Error.fromErrno(backend.getErrno(), abi: abi)
                            if err == .interrupted { continue }
                            recvErr = err
                            return
                        }
                    }
                    if recvErr == nil {
                        peer = Net.Address.fromSockAddr(UnsafeRawPointer(rawAddr), length: addrLen, abi: abi)
                    }
                }

                if let err = recvErr {
                    if err == .wouldBlock { return .wouldBlock }
                    throw err
                }
                guard let from = peer else {
                    throw .invalidArgument
                }
                return .ready((bytesRead: received, from: from))
            }

            /// Non-blocking send on a connected UDP socket.
            public func trySend(_ buffer: ByteSpan) throws(IO.Error) -> IO.AsyncResult<Int> {
                try socket.tryWrite(from: buffer)
            }

            /// Non-blocking receive on a connected UDP socket.
            public func tryRecv(into buffer: inout MutableByteSpan) throws(IO.Error) -> IO.AsyncResult<Int> {
                try socket.tryRead(into: &buffer)
            }

            /// Returns the local bound address (useful after binding to port 0).
            public func localAddress() throws(IO.Error) -> Net.Address {
                try socket.localAddress()
            }

            /// Returns the connected remote peer address.
            public func peerAddress() throws(IO.Error) -> Net.Address {
                try socket.peerAddress()
            }

            /// Enables or disables non-blocking mode on this socket.
            public func setNonBlocking(_ enabled: Bool) throws(IO.Error) {
                try socket.setNonBlocking(enabled)
            }

            /// Configures `SO_BROADCAST` on this UDP socket.
            public func setBroadcast(_ enable: Bool) throws(IO.Error) {
                try socket.setBroadcast(enable)
            }

            /// Configures `SO_REUSEPORT` on this UDP socket.
            public func setReusePort(_ enable: Bool) throws(IO.Error) {
                try socket.setReusePort(enable)
            }

            /// Configures IPv4 `IP_TTL` on this UDP socket.
            public func setTTL(_ ttl: UInt8) throws(IO.Error) {
                try socket.setTTL(ttl)
            }

            /// Closes the underlying socket descriptor.
            public consuming func close() throws(IO.Error) {
                try socket.close()
            }
        }
    }
#endif
