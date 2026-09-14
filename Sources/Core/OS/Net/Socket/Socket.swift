// Sources/Core/OS/Net/Socket/Socket.swift

#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#endif

extension Net {
    // MARK: - Enums

    @frozen
    public enum Domain: Sendable, BitwiseCopyable, Equatable {
        case unix
        case ipv4
        case ipv6

        @inlinable
        public func rawValue(for platform: IO.Platform = .current) -> CInt {
            switch self {
            case .unix: return 1
            case .ipv4: return 2
            case .ipv6: return platform == .linux ? 10 : 30
            }
        }
    }

    @frozen
    public enum Kind: CInt, Sendable, BitwiseCopyable, Equatable {
        case stream = 1  // SOCK_STREAM
        case datagram = 2  // SOCK_DGRAM
        case raw = 3  // SOCK_RAW
    }

    @frozen
    public enum ShutdownMode: CInt, Sendable, BitwiseCopyable, Equatable {
        case read = 0  // SHUT_RD
        case write = 1  // SHUT_WR
        case both = 2  // SHUT_RDWR
    }

    /// A unique, move-only handle owning an operating system socket descriptor.
    ///
    /// Provides zero-allocation, non-blocking network I/O operations operating over
    /// `ByteSpan` and `MutableByteSpan`. Automatically closes the underlying socket
    /// descriptor in `deinit` upon scope exit unless ownership is explicitly relinquished.
    @frozen
    public struct Socket: ~Copyable {
        public internal(set) var rawFd: CInt

        /// A connected pair of sockets returned by `Socket.makePair`.
        @frozen
        public struct Pair: ~Copyable {
            public var first: Socket
            public var second: Socket

            public init(first: consuming Socket, second: consuming Socket) {
                self.first = first
                self.second = second
            }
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

        public init(raw: CInt) {
            self.rawFd = raw
        }

        public init(file: consuming FS.File) {
            self.rawFd = file.release()
        }

        public consuming func intoFile() -> FS.File {
            FS.File(raw: release())
        }

        deinit {
            if rawFd >= 0 {
                _ = FS.File.backend.close(rawFd)
            }
        }

        /// Explicitly closes this socket, consuming ownership and reporting errors.
        public consuming func close() throws(IO.Error) {
            let fd = release()
            guard fd >= 0 else { return }
            let ret = FS.File.backend.close(fd)
            if ret != 0 {
                throw FS.File.backend.lastError()
            }
        }

        public mutating func release() -> CInt {
            let fd = rawFd
            rawFd = -1
            return fd
        }

        // MARK: - Factory Constructors

        /// Creates a new operating system socket configured with `O_CLOEXEC` and optional non-blocking mode.
        public static func make(
            domain: Domain,
            type: Kind = .stream,
            protocolNumber: CInt = 0,
            nonBlocking: Bool = true
        ) throws(IO.Error) -> Self {
            let backend = FS.File.backend
            let domVal = domain.rawValue(for: backend.platform)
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

        /// Creates an atomic pair of connected sockets.
        public static func makePair(
            domain: Domain = .unix,
            type: Kind = .stream,
            protocolNumber: CInt = 0,
            nonBlocking: Bool = true
        ) throws(IO.Error) -> Pair {
            let backend = FS.File.backend
            let domVal = domain.rawValue(for: backend.platform)
            var fd0: CInt = -1
            var fd1: CInt = -1
            let err: IO.Error? = withUnsafeTemporaryAllocation(of: CInt.self, capacity: 2) { fds in
                fds[0] = -1
                fds[1] = -1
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
                fd0 = fds[0]
                fd1 = fds[1]
                return nil
            }
            if let err {
                throw err
            }
            return Pair(first: Self(raw: fd0), second: Self(raw: fd1))
        }

        // MARK: - Connection & Listening

        /// Assigns a local address to this socket.
        public func bind(to address: borrowing Address) throws(IO.Error) {
            let backend = FS.File.backend
            let ret = address.withSockAddr { ptr, len in
                backend.bind(rawFd, ptr, len)
            }
            if ret != 0 {
                throw backend.lastError()
            }
        }

        /// Marks this socket as a passive listener for incoming connections.
        public func listen(backlog: CInt = 128) throws(IO.Error) {
            let backend = FS.File.backend
            if backend.listen(rawFd, backlog) != 0 {
                throw backend.lastError()
            }
        }

        /// Attempts to accept an incoming connection in non-blocking mode.
        public func tryAccept(nonBlocking: Bool = true) throws(IO.Error) -> IO.AsyncResult<Self> {
            let backend = FS.File.backend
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
            let backend = FS.File.backend
            var result: Result<IO.AsyncResult<Accepted>, IO.Error> = .success(.wouldBlock)
            withUnsafeTemporaryAllocation(of: UInt8.self, capacity: 128) { buf in
                buf.initialize(repeating: 0)
                var len: UInt32 = 128
                let rawPtr = UnsafeMutableRawPointer(buf.baseAddress!)
                let clientFd = backend.accept(rawFd, rawPtr, &len, nonBlocking ? 1 : 0, 1)
                if clientFd >= 0 {
                    guard let addr = Address.fromSockAddr(UnsafeRawPointer(rawPtr), length: len) else {
                        _ = backend.close(clientFd)
                        result = .failure(.invalidArgument)
                        return
                    }
                    result = .success(.ready(Accepted(socket: Self(raw: clientFd), address: addr)))
                    return
                }
                let err = backend.lastError()
                if err == .wouldBlock {
                    result = .success(.wouldBlock)
                    return
                }
                result = .failure(err)
            }
            switch consume result {
            case .success(let r): return r
            case .failure(let err): throw err
            }
        }

        /// Attempts to establish a connection to a remote socket address.
        public func tryConnect(to address: borrowing Address) throws(IO.Error) -> IO.AsyncResult<Void> {
            let backend = FS.File.backend
            let ret = address.withSockAddr { ptr, len in
                backend.connect(rawFd, ptr, len)
            }
            if ret == 0 {
                return .ready(())
            }
            let code = backend.getErrno()
            // Check for EISCONN (socket is already connected)
            if (backend.platform == .darwin && code == 56) || (backend.platform == .linux && code == 106) {
                return .ready(())
            }
            // Check for EINPROGRESS, EWOULDBLOCK / EAGAIN, or EALREADY
            if (backend.platform == .darwin && (code == 35 || code == 36 || code == 37))
                || (backend.platform == .linux && (code == 11 || code == 114 || code == 115)) {
                return .wouldBlock
            }
            throw IO.Error.fromErrno(code, platform: backend.platform)
        }

        /// Internal platform-resolved constants for socket options.
        @inlinable
        internal static func solSocket(for platform: IO.Platform) -> CInt {
            platform == .darwin ? 0xFFFF : 1
        }

        @inlinable
        internal static func soError(for platform: IO.Platform) -> CInt {
            platform == .darwin ? 0x1007 : 4
        }

        /// Verifies whether an in-flight asynchronous connection completed successfully via `SO_ERROR`.
        public func checkConnectResult() throws(IO.Error) -> Bool {
            let backend = FS.File.backend
            var err: CInt = 0
            var len = UInt32(MemoryLayout<CInt>.size)
            let level = Self.solSocket(for: backend.platform)
            let optname = Self.soError(for: backend.platform)
            let res = backend.getsockopt(rawFd, level, optname, &err, &len)
            if res != 0 {
                throw backend.lastError()
            }
            if err == 0 {
                return true
            }
            let code = err
            // Still in progress / connecting
            if (backend.platform == .darwin && (code == 35 || code == 36 || code == 37))
                || (backend.platform == .linux && (code == 11 || code == 114 || code == 115)) {
                return false
            }
            throw IO.Error.fromErrno(code, platform: backend.platform)
        }

        /// Configures `SO_REUSEADDR` to allow rapid restart of listeners during TCP `TIME_WAIT`.
        public func setReuseAddress(_ enable: Bool) throws(IO.Error) {
            let backend = FS.File.backend
            var val: CInt = enable ? 1 : 0
            let level = Self.solSocket(for: backend.platform)
            let optname: CInt = backend.platform == .darwin ? 0x0004 : 2
            let ret = backend.setsockopt(rawFd, level, optname, &val, UInt32(MemoryLayout<CInt>.size))
            if ret != 0 {
                throw backend.lastError()
            }
        }

        /// Configures `TCP_NODELAY` to disable Nagle's algorithm for low-latency streaming.
        public func setTcpNoDelay(_ enable: Bool) throws(IO.Error) {
            let backend = FS.File.backend
            var val: CInt = enable ? 1 : 0
            let level: CInt = 6  // IPPROTO_TCP
            let optname: CInt = 1  // TCP_NODELAY
            let ret = backend.setsockopt(rawFd, level, optname, &val, UInt32(MemoryLayout<CInt>.size))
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

        // MARK: - Swift 6.4 Explicit Result Overloads

        /// Explicit Result-returning overload for non-throwing hot polling loops.
        @inlinable
        public func pollRead(into buffer: inout MutableByteSpan) -> Result<IO.AsyncResult<Int>, IO.Error> {
            do throws(IO.Error) {
                return .success(try tryRead(into: &buffer))
            } catch {
                return .failure(error)
            }
        }

        /// Explicit Result-returning overload for non-throwing hot polling loops.
        @inlinable
        public func pollWrite(from buffer: ByteSpan) -> Result<IO.AsyncResult<Int>, IO.Error> {
            do throws(IO.Error) {
                return .success(try tryWrite(from: buffer))
            } catch {
                return .failure(error)
            }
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
        public func shutdown(how: ShutdownMode = .both) throws(IO.Error) {
            let backend = FS.File.backend
            if backend.shutdown(rawFd, how.rawValue) != 0 {
                let err = backend.lastError()
                if err != .notConnected {
                    throw err
                }
            }
        }

        /// Retrieves the locally-bound socket address.
        public func localAddress() throws(IO.Error) -> Address {
            let backend = FS.File.backend
            var result: Result<Address, IO.Error> = .failure(.invalidArgument)
            withUnsafeTemporaryAllocation(of: UInt8.self, capacity: 128) { buf in
                buf.initialize(repeating: 0)
                var len: UInt32 = 128
                let rawPtr = UnsafeMutableRawPointer(buf.baseAddress!)
                let ret = backend.getsockname(rawFd, rawPtr, &len)
                if ret != 0 {
                    result = .failure(backend.lastError())
                    return
                }
                guard let addr = Address.fromSockAddr(UnsafeRawPointer(rawPtr), length: len) else {
                    result = .failure(.invalidArgument)
                    return
                }
                result = .success(addr)
            }
            switch result {
            case .success(let addr): return addr
            case .failure(let err): throw err
            }
        }

        /// Retrieves the peer socket address of a connected socket.
        public func peerAddress() throws(IO.Error) -> Address {
            let backend = FS.File.backend
            var result: Result<Address, IO.Error> = .failure(.invalidArgument)
            withUnsafeTemporaryAllocation(of: UInt8.self, capacity: 128) { buf in
                buf.initialize(repeating: 0)
                var len: UInt32 = 128
                let rawPtr = UnsafeMutableRawPointer(buf.baseAddress!)
                let ret = backend.getpeername(rawFd, rawPtr, &len)
                if ret != 0 {
                    result = .failure(backend.lastError())
                    return
                }
                guard let addr = Address.fromSockAddr(UnsafeRawPointer(rawPtr), length: len) else {
                    result = .failure(.invalidArgument)
                    return
                }
                result = .success(addr)
            }
            switch result {
            case .success(let addr): return addr
            case .failure(let err): throw err
            }
        }

        /// Sets the non-blocking status flag on this socket descriptor.
        public func setNonBlocking(_ enable: Bool) throws(IO.Error) {
            let backend = FS.File.backend
            if backend.setNonBlocking(rawFd, enable ? 1 : 0) != 0 {
                throw backend.lastError()
            }
        }

        /// Queries whether the non-blocking status flag is enabled on this socket.
        public func isNonBlocking() throws(IO.Error) -> Bool {
            let backend = FS.File.backend
            let ret = backend.isNonBlocking(rawFd)
            if ret < 0 {
                throw backend.lastError()
            }
            return ret != 0
        }
    }
}
