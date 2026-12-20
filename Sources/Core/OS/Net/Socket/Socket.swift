#if Net
    // Sources/Core/OS/Net/Socket/Socket.swift

    extension Net {
        // MARK: - Enums

        @frozen
        public enum Domain: Sendable, BitwiseCopyable, Equatable {
            case unix
            case ipv4
            case ipv6

            /// The stack's address-family number for this domain.
            public func rawValue(for platform: IO.Platform = .current) -> Int32 {
                rawValue(for: platform.socketABI)
            }

            internal func rawValue(for abi: IO.SocketABI) -> Int32 {
                switch self {
                case .unix: return 1
                case .ipv4: return 2
                case .ipv6: return abi.ipv6Family
                }
            }
        }

        @frozen
        public enum Kind: Int32, Sendable, BitwiseCopyable, Equatable {
            case stream = 1  // SOCK_STREAM
            case datagram = 2  // SOCK_DGRAM
            case raw = 3  // SOCK_RAW
        }

        @frozen
        public enum ShutdownMode: Int32, Sendable, BitwiseCopyable, Equatable {
            case read = 0  // SHUT_RD
            case write = 1  // SHUT_WR
            case both = 2  // SHUT_RDWR
        }

        /// A unique, move-only handle owning an operating system socket descriptor.
        ///
        /// Provides zero-allocation, non-blocking network I/O operations operating over
        /// `ByteSpan` and `MutableByteSpan`. Automatically closes the underlying socket
        /// descriptor in `deinit` upon scope exit unless ownership is explicitly relinquished.
        ///
        /// ## Backend scope
        ///
        /// `deinit` and `close()` dispatch through `IO.Backend.current` at the
        /// moment they run, not through the backend that created the descriptor.
        /// Keep a socket inside the `IO.Backend.with` scope that created it
        /// (`VirtualIO`, `MockBackend`, firmware hook tables): one that escapes may
        /// be closed through the wrong hook, closing an unrelated descriptor that
        /// reused the number. A backend-identity token would cost at least one
        /// byte in a handle that is deliberately exactly 4 bytes, so the scope
        /// rule is the contract instead.
        @frozen
        public struct Socket: ~Copyable {
            public internal(set) var rawFd: Int32

            /// A connected pair of sockets returned by `Socket.makePair`.
            @frozen
            public struct Pair: ~Copyable {
                public var first: Socket
                public var second: Socket

                public init(first: consuming Socket, second: consuming Socket) {
                    self.first = first
                    self.second = second
                }

                /// Surrenders one side of the pair, closing the other on the way
                /// out: joint lifetime ends here, and the survivor is
                /// independently owned. (A tuple return is impossible —
                /// tuples cannot hold noncopyable elements.)
                public consuming func intoFirst() -> Socket { self.first }

                /// Surrenders one side of the pair, closing the other on the way
                /// out. See `intoFirst`.
                public consuming func intoSecond() -> Socket { self.second }
            }

            /// An accepted socket connection bundled with its remote peer address.
            @frozen
            public struct Accepted: ~Copyable {
                public var socket: Socket
                public var address: Address

                public init(socket: consuming Socket, address: Address) {
                    self.socket = socket
                    self.address = address
                }
            }

            // MARK: - Lifecycle

            public init(raw: Int32) {
                self.rawFd = raw
            }

            #if FS
                public init(file: consuming FS.File) {
                    self.rawFd = file.release()
                }

                public consuming func intoFile() -> FS.File {
                    FS.File(raw: release())
                }
            #endif

            deinit {
                if rawFd >= 0 {
                    _ = IO.Backend.current.close(rawFd)
                }
            }

            /// Explicitly closes this socket, consuming ownership and reporting errors.
            public consuming func close() throws(IO.Error) {
                let fd = release()
                guard fd >= 0 else { return }
                let backend = IO.Backend.current
                let ret = backend.close(fd)
                if ret != 0 {
                    throw backend.lastError()
                }
            }

            public mutating func release() -> Int32 {
                let fd = rawFd
                rawFd = -1
                return fd
            }

            // MARK: - Factory Constructors

            /// Creates a new operating system socket configured with `O_CLOEXEC` and optional non-blocking mode.
            public static func make(
                domain: Domain,
                type: Kind = .stream,
                protocolNumber: Int32 = 0,
                nonBlocking: Bool = true
            ) throws(IO.Error) -> Self {
                let backend = IO.Backend.current
                Net.Address.checkSockAddrABI(backend)
                let abi = backend.resolvedSocketABI
                let domVal = domain.rawValue(for: abi)
                let fd = backend.socket(
                    domVal,
                    type.rawValue,
                    protocolNumber,
                    nonBlocking ? 1 : 0,
                    1  // CLOEXEC
                )
                if fd < 0 {
                    throw backend.lastError()
                }
                return Self(raw: fd)
            }

            #if !Embedded
                /// Creates an atomic pair of connected sockets.
                ///
                /// Requires a backend that implements `socketpair`; the
                /// embedded default traps, so this is unavailable there.
                public static func makePair(
                    domain: Domain = .unix,
                    type: Kind = .stream,
                    protocolNumber: Int32 = 0,
                    nonBlocking: Bool = true
                ) throws(IO.Error) -> Pair {
                    let backend = IO.Backend.current
                    Net.Address.checkSockAddrABI(backend)
                    let abi = backend.resolvedSocketABI
                    let domVal = domain.rawValue(for: abi)
                    var fdsOut: (Int32, Int32) = (-1, -1)
                    let err: IO.Error? = withUnsafeTemporaryAllocation(of: Int32.self, capacity: 2) { fds in
                        let ret = backend.socketpair(
                            domVal,
                            type.rawValue,
                            protocolNumber,
                            nonBlocking ? 1 : 0,
                            1,  // CLOEXEC
                            fds.baseAddress
                        )
                        if ret != 0 {
                            return backend.lastError()
                        }
                        fdsOut = (fds[0], fds[1])
                        return nil
                    }
                    if let err { throw err }
                    return Pair(first: Self(raw: fdsOut.0), second: Self(raw: fdsOut.1))
                }
            #endif

            // MARK: - Connection & Listening

            /// Assigns a local address to this socket.
            public func bind(to address: borrowing Address) throws(IO.Error) {
                let backend = IO.Backend.current
                let ret = address.withSockAddr(abi: backend.resolvedSocketABI) { ptr, len in
                    backend.bind(rawFd, ptr, len)
                }
                if ret != 0 {
                    throw backend.lastError()
                }
            }

            /// Marks this socket as a passive listener for incoming connections.
            public func listen(backlog: Int32 = 128) throws(IO.Error) {
                let backend = IO.Backend.current
                if backend.listen(rawFd, backlog) != 0 {
                    throw backend.lastError()
                }
            }

            /// Attempts to accept an incoming connection in non-blocking mode.
            public func tryAccept(nonBlocking: Bool = true) throws(IO.Error) -> IO.AsyncResult<Self> {
                let backend = IO.Backend.current
                let clientFd = backend.accept(rawFd, nil, nil, nonBlocking ? 1 : 0, 1)
                if clientFd >= 0 {
                    return .ready(Self(raw: clientFd))
                }
                let err = backend.lastError()
                if err == .wouldBlock {
                    return .wouldBlock
                }
                throw err
            }

            /// Attempts to accept an incoming connection in non-blocking mode, capturing its remote peer address.
            public func tryAcceptWithAddress(nonBlocking: Bool = true) throws(IO.Error) -> IO.AsyncResult<Accepted> {
                let backend = IO.Backend.current
                var accepted: Accepted?
                var wouldBlock = false
                var outErr: IO.Error?
                withUnsafeTemporaryAllocation(of: UInt64.self, capacity: 16) { buf in
                    buf.initialize(repeating: 0)
                    var len: UInt32 = 128
                    let rawPtr = UnsafeMutableRawPointer(buf.baseAddress!)
                    let clientFd = backend.accept(rawFd, rawPtr, &len, nonBlocking ? 1 : 0, 1)
                    if clientFd >= 0 {
                        guard
                            let addr = Address.fromSockAddr(
                                UnsafeRawPointer(rawPtr), length: len, abi: backend.resolvedSocketABI)
                        else {
                            _ = backend.close(clientFd)
                            outErr = IO.Error.invalidArgument
                            return
                        }
                        accepted = Accepted(socket: Self(raw: clientFd), address: addr)
                        return
                    }
                    let err = backend.lastError()
                    if err == .wouldBlock {
                        wouldBlock = true
                        return
                    }
                    outErr = err
                }
                if let outErr { throw outErr }
                if wouldBlock { return .wouldBlock }
                if let accepted { return .ready(accepted) }
                throw IO.Error.invalidArgument
            }

            /// Attempts to establish a connection to a remote socket address.
            public func tryConnect(to address: borrowing Address) throws(IO.Error) -> IO.AsyncResult<Void> {
                let backend = IO.Backend.current
                let ret = address.withSockAddr(abi: backend.resolvedSocketABI) { ptr, len in
                    backend.connect(rawFd, ptr, len)
                }
                if ret == 0 {
                    return .ready(())
                }
                let code = backend.getErrno()
                let abi = backend.resolvedSocketABI
                // EISCONN: the socket is already connected.
                if abi.isAlreadyConnected(code) {
                    return .ready(())
                }
                // EINPROGRESS, EWOULDBLOCK / EAGAIN, or EALREADY.
                if abi.isConnectInProgress(code) {
                    return .wouldBlock
                }
                throw IO.Error.fromErrno(code, abi: abi)
            }

            /// Verifies whether an in-flight asynchronous connection completed successfully via `SO_ERROR`.
            public func checkConnectResult() throws(IO.Error) -> Bool {
                let backend = IO.Backend.current
                let abi = backend.resolvedSocketABI
                var err: Int32 = 0
                var len = UInt32(MemoryLayout<Int32>.size)
                let res = backend.getsockopt(rawFd, abi.solSocket, abi.soError, &err, &len)
                if res != 0 {
                    throw backend.lastError()
                }
                if err == 0 {
                    return true
                }
                // Still in progress / connecting.
                if abi.isConnectInProgress(err) {
                    return false
                }
                throw IO.Error.fromErrno(err, abi: abi)
            }

            #if AsyncIO
                /// Starts a non-blocking connect and synchronously waits for it
                /// to resolve.
                ///
                /// Embedded-friendly: waits with `poll(2)` and measures the
                /// deadline on the monotonic clock - no async runtime, no
                /// allocation. `timeout == nil` waits indefinitely; a finite
                /// timeout throws `.timedOut` once it expires. A reported
                /// connect error is thrown as its typed `IO.Error`.
                public func connect(to address: borrowing Address, timeout: Duration?) throws(IO.Error) {
                    switch try tryConnect(to: address) {
                    case .ready:
                        return
                    case .wouldBlock:
                        break
                    }

                    let deadline = timeout.map { Instant.now().advanced(by: $0) }
                    var allowZeroProbe = true
                    while true {
                        var waitTimeout: Duration?
                        if let deadline {
                            let left = deadline.durationSince(Instant.now())
                            if left <= .zero {
                                // A zero timeout is a single probe, never a busy spin.
                                if !allowZeroProbe { throw IO.Error.timedOut }
                                waitTimeout = .zero
                            } else {
                                waitTimeout = left
                            }
                            allowZeroProbe = false
                        }
                        if try waitWritable(timeout: waitTimeout) {
                            if try checkConnectResult() { return }
                        } else if deadline != nil {
                            throw IO.Error.timedOut
                        }
                    }
                }
            #endif

            /// Configures `SO_REUSEADDR` to allow rapid restart of listeners during TCP `TIME_WAIT`.
            public func setReuseAddress(_ enable: Bool) throws(IO.Error) {
                let backend = IO.Backend.current
                let abi = backend.resolvedSocketABI
                var val: Int32 = enable ? 1 : 0
                let ret = backend.setsockopt(
                    rawFd, abi.solSocket, abi.soReuseAddr, &val, UInt32(MemoryLayout<Int32>.size))
                if ret != 0 {
                    throw backend.lastError()
                }
            }

            /// Configures `SO_REUSEPORT` (essential for mDNS / Matter commissioning alongside system daemons).
            public func setReusePort(_ enable: Bool) throws(IO.Error) {
                let backend = IO.Backend.current
                let abi = backend.resolvedSocketABI
                var val: Int32 = enable ? 1 : 0
                let ret = backend.setsockopt(
                    rawFd, abi.solSocket, abi.soReusePort, &val, UInt32(MemoryLayout<Int32>.size))
                if ret != 0 {
                    throw backend.lastError()
                }
            }

            /// Configures `SO_BROADCAST` to allow UDP broadcast datagrams.
            public func setBroadcast(_ enable: Bool) throws(IO.Error) {
                let backend = IO.Backend.current
                let abi = backend.resolvedSocketABI
                var val: Int32 = enable ? 1 : 0
                let ret = backend.setsockopt(
                    rawFd, abi.solSocket, abi.soBroadcast, &val, UInt32(MemoryLayout<Int32>.size))
                if ret != 0 {
                    throw backend.lastError()
                }
            }

            /// Configures IPv4 `IP_TTL` (time-to-live hop limit).
            public func setTTL(_ ttl: UInt8) throws(IO.Error) {
                let backend = IO.Backend.current
                let abi = backend.resolvedSocketABI
                var val = Int32(ttl)
                let level: Int32 = 0  // IPPROTO_IP
                let ret = backend.setsockopt(
                    rawFd, level, abi.ipTTL, &val, UInt32(MemoryLayout<Int32>.size))
                if ret != 0 {
                    throw backend.lastError()
                }
            }

            /// Opts this socket out of `SIGPIPE` process death (opt-in).
            /// Darwin: sets per-fd `SO_NOSIGPIPE`, so writes to a dead peer
            /// report `.brokenPipe` instead of killing the process. Set it while
            /// the peer is alive — Darwin rejects it on a dead socket (EINVAL).
            /// Linux: no-op — Linux has no per-fd equivalent; pass `nosignal: true`
            /// to `send(from:nosignal:)` for per-call `MSG_NOSIGNAL` instead.
            public func setNoSigpipe() throws(IO.Error) {
                let backend = IO.Backend.current
                let abi = backend.resolvedSocketABI
                guard abi.supportsNoSigPipe else { return }
                let one: Int32 = 1
                let ret = withUnsafeBytes(of: one) { ptr in
                    backend.setsockopt(
                        rawFd, abi.solSocket, 0x1022, ptr.baseAddress, UInt32(MemoryLayout<Int32>.size))  // SO_NOSIGPIPE
                }
                if ret != 0 {
                    throw backend.lastError()
                }
            }

            /// Configures `TCP_NODELAY` to disable Nagle's algorithm for low-latency streaming.
            public func setTcpNoDelay(_ enable: Bool) throws(IO.Error) {
                let backend = IO.Backend.current
                var val: Int32 = enable ? 1 : 0
                let level: Int32 = 6  // IPPROTO_TCP
                let optname: Int32 = 1  // TCP_NODELAY
                let ret = backend.setsockopt(rawFd, level, optname, &val, UInt32(MemoryLayout<Int32>.size))
                if ret != 0 {
                    throw backend.lastError()
                }
            }

            /// Configures `SO_SNDBUF`. The kernel may clamp to its system maximum and
            /// (Linux) double the requested size; this setter passes `bytes` through unchanged.
            public func setSendBufferSize(_ bytes: Int32) throws(IO.Error) {
                guard bytes > 0 else { throw IO.Error.invalidArgument }
                let backend = IO.Backend.current
                let abi = backend.resolvedSocketABI
                var val = bytes
                let ret = backend.setsockopt(
                    rawFd, abi.solSocket, abi.soSendBuf, &val, UInt32(MemoryLayout<Int32>.size))
                if ret != 0 {
                    throw backend.lastError()
                }
            }

            /// Configures `SO_RCVBUF`. See `setSendBufferSize(_:)` for kernel clamping semantics.
            public func setReceiveBufferSize(_ bytes: Int32) throws(IO.Error) {
                guard bytes > 0 else { throw IO.Error.invalidArgument }
                let backend = IO.Backend.current
                let abi = backend.resolvedSocketABI
                var val = bytes
                let ret = backend.setsockopt(
                    rawFd, abi.solSocket, abi.soRecvBuf, &val, UInt32(MemoryLayout<Int32>.size))
                if ret != 0 {
                    throw backend.lastError()
                }
            }

            // MARK: - Data Transfer Primitives

            /// Non-blocking read into a `MutableByteSpan`.
            public func tryRead(into buffer: inout MutableByteSpan) throws(IO.Error) -> IO.AsyncResult<Int> {
                try self.borrow().tryRead(into: &buffer)
            }

            /// Non-blocking write from a `ByteSpan`.
            public func tryWrite(from buffer: ByteSpan) throws(IO.Error) -> IO.AsyncResult<Int> {
                try self.borrow().tryWrite(from: buffer)
            }

            #if AsyncIO
                /// Synchronous readiness wait (`poll(2)`). See `BorrowedSocket.waitReady(for:timeout:)`.
                public func waitReady(
                    for interest: IO.Reactor.Interest,
                    timeout: Duration?
                ) throws(IO.Error) -> IO.Reactor.Event.Flags {
                    try self.borrow().waitReady(for: interest, timeout: timeout)
                }

                /// Waits until readable (or hangup/error) within `timeout`.
                public func waitReadable(timeout: Duration?) throws(IO.Error) -> Bool {
                    try self.borrow().waitReadable(timeout: timeout)
                }

                /// Waits until writable (or hangup/error) within `timeout`.
                public func waitWritable(timeout: Duration?) throws(IO.Error) -> Bool {
                    try self.borrow().waitWritable(timeout: timeout)
                }
            #endif

            /// `send(2)` with an explicit no-`SIGPIPE` request. See
            /// `BorrowedSocket.send(from:nosignal:)` for the platform contract.
            public func send(from buffer: ByteSpan, nosignal: Bool) throws(IO.Error) -> IO.AsyncResult<Int> {
                try self.borrow().send(from: buffer, nosignal: nosignal)
            }

            // MARK: - Swift 6.4 Explicit Result Overloads

            /// Explicit Result-returning overload for non-throwing hot polling loops.
            public func pollRead(into buffer: inout MutableByteSpan) -> Result<IO.AsyncResult<Int>, IO.Error> {
                borrow().pollRead(into: &buffer)
            }

            /// Explicit Result-returning overload for non-throwing hot polling loops.
            public func pollWrite(from buffer: ByteSpan) -> Result<IO.AsyncResult<Int>, IO.Error> {
                borrow().pollWrite(from: buffer)
            }

            /// Explicit Result-returning overload for non-throwing accept polling loops.
            public func pollAccept(nonBlocking: Bool = true) -> Result<IO.AsyncResult<Self>, IO.Error> {
                do throws(IO.Error) {
                    return .success(try tryAccept(nonBlocking: nonBlocking))
                } catch {
                    return .failure(error)
                }
            }

            // MARK: - Control & Metadata

            /// Shuts down all or part of a full-duplex socket connection.
            public func shutdown(_ mode: ShutdownMode = .both) throws(IO.Error) {
                try borrow().shutdown(mode)
            }

            /// Shuts down all or part of a full-duplex socket connection.
            @_disfavoredOverload
            public func shutdown(how mode: ShutdownMode = .both) throws(IO.Error) {
                try shutdown(mode)
            }

            /// Runs one `getsockname`/`getpeername` against `backend`, resolving
            /// its ABI once for both the error mapping and the sockaddr parse.
            @inline(always)
            @inlinable
            internal func getSockAddress(
                _ backend: borrowing IO.Backend,
                using hook: GetSockNameHook
            ) throws(IO.Error) -> Address {
                let abi = backend.resolvedSocketABI
                var result: Address?
                var outErr: IO.Error?
                withUnsafeTemporaryAllocation(of: UInt64.self, capacity: 16) { buf in
                    buf.initialize(repeating: 0)
                    var len: UInt32 = 128
                    let rawPtr = UnsafeMutableRawPointer(buf.baseAddress!)
                    let ret = hook(backend.context, rawFd, rawPtr, &len)
                    if ret != 0 {
                        outErr = IO.Error.fromErrno(backend.getErrno(), abi: abi)
                        return
                    }
                    guard let addr = Address.fromSockAddr(UnsafeRawPointer(rawPtr), length: len, abi: abi) else {
                        outErr = IO.Error.invalidArgument
                        return
                    }
                    result = addr
                }
                if let outErr { throw outErr }
                if let result { return result }
                throw IO.Error.invalidArgument
            }

            /// Retrieves the locally-bound socket address.
            public func localAddress() throws(IO.Error) -> Address {
                let backend = IO.Backend.current
                return try getSockAddress(backend, using: backend.getSockNameHook)
            }

            /// Retrieves the peer socket address of a connected socket.
            public func peerAddress() throws(IO.Error) -> Address {
                let backend = IO.Backend.current
                return try getSockAddress(backend, using: backend.getPeerNameHook)
            }

            /// Sets the non-blocking status flag on this socket descriptor.
            public func setNonBlocking(_ enable: Bool) throws(IO.Error) {
                let backend = IO.Backend.current
                if backend.setNonBlocking(rawFd, enable ? 1 : 0) != 0 {
                    throw backend.lastError()
                }
            }

            /// Queries whether the non-blocking status flag is enabled on this socket.
            public func isNonBlocking() throws(IO.Error) -> Bool {
                let backend = IO.Backend.current
                let ret = backend.isNonBlocking(rawFd)
                if ret < 0 {
                    throw backend.lastError()
                }
                return ret != 0
            }
        }
    }

#endif
