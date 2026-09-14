// Sources/Core/OS/Net/Tcp.swift

extension Net {
    @inlinable
    internal static func domain(for address: borrowing Address) throws(IO.Error) -> Domain {
        switch address {
        case .ipv4:
            return .ipv4
        case .ipv6:
            return .ipv6
        case .unix:
            throw IO.Error.invalidArgument
        }
    }

    /// A zero-cost, move-only listening TCP socket preventing read/write misuse at compile time.
    @frozen
    public struct TcpListener: ~Copyable {
        public var socket: Socket

        @inlinable
        public init(socket: consuming Socket) {
            self.socket = socket
        }

        @inlinable
        public consuming func intoSocket() -> Socket {
            socket
        }

        /// Explicitly closes this listener, consuming ownership and reporting errors.
        public consuming func close() throws(IO.Error) {
            try socket.close()
        }

        /// Binds and marks a non-blocking TCP socket as listening on the specified address.
        public static func bind(
            to address: borrowing Address,
            backlog: CInt = 128,
            reuseAddress: Bool = true,
            nonBlocking: Bool = true
        ) throws(IO.Error) -> Self {
            let dom = try domain(for: address)
            let sock = try Socket.make(domain: dom, type: .stream, nonBlocking: nonBlocking)
            if reuseAddress {
                try sock.setReuseAddress(true)
            }
            try sock.bind(to: address)
            try sock.listen(backlog: backlog)
            return Self(socket: sock)
        }

        /// Non-blocking attempt to accept an incoming TCP connection.
        @inlinable
        public func tryAccept(nonBlocking: Bool = true) throws(IO.Error) -> IO.AsyncResult<TcpStream> {
            switch try socket.tryAccept(nonBlocking: nonBlocking) {
            case .ready(let client):
                return .ready(TcpStream(socket: client))
            case .wouldBlock:
                return .wouldBlock
            }
        }

        /// An accepted TCP stream bundled with its remote peer address.
        @frozen
        public struct Accepted: ~Copyable {
            public var stream: TcpStream
            public var address: Address

            public init(stream: consuming TcpStream, address: Address) {
                self.stream = stream
                self.address = address
            }
        }

        /// Non-blocking attempt to accept an incoming TCP connection capturing its peer address.
        @inlinable
        public func tryAcceptWithAddress(nonBlocking: Bool = true) throws(IO.Error) -> IO.AsyncResult<Accepted> {
            switch try socket.tryAcceptWithAddress(nonBlocking: nonBlocking) {
            case .ready(let accepted):
                return .ready(Accepted(stream: TcpStream(socket: accepted.socket), address: accepted.address))
            case .wouldBlock:
                return .wouldBlock
            }
        }

        #if !Embedded
            /// Accepts an incoming TCP connection asynchronously, suspending on `.wouldBlock`.
            public func accept(nonBlocking: Bool = true) async throws(IO.Error) -> TcpStream {
                let client = try await socket.accept(nonBlocking: nonBlocking)
                return TcpStream(socket: client)
            }

            /// Accepts an incoming TCP connection asynchronously with its peer address, suspending on `.wouldBlock`.
            public func acceptWithAddress(nonBlocking: Bool = true) async throws(IO.Error) -> Accepted {
                let accepted = try await socket.acceptWithAddress(nonBlocking: nonBlocking)
                return Accepted(stream: TcpStream(socket: accepted.socket), address: accepted.address)
            }

            /// An asynchronous stream of incoming TCP connections borrowing the listener descriptor.
            public struct Incoming: Sendable {
                public let rawFd: CInt

                @inlinable
                public init(rawFd: CInt) {
                    self.rawFd = rawFd
                }

                public mutating func next() async throws(IO.Error) -> TcpStream? {
                    let backend = FS.File.backend
                    while true {
                        if Task.isCancelled { return nil }
                        let clientFd = backend.accept(rawFd, nil, nil, 1, 1)
                        if clientFd >= 0 {
                            return TcpStream(socket: Net.Socket(raw: clientFd))
                        }
                        let err = backend.lastError()
                        if err == .wouldBlock {
                            let driver = IO.Reactor.Driver.current ?? IO.Reactor.Driver.shared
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

            /// An asynchronous stream of incoming TCP connections that owns the listener descriptor.
            public struct IntoIncoming: Sendable {
                @usableFromInline
                final class OwnedListener: @unchecked Sendable {
                    @usableFromInline
                    let rawFd: CInt

                    @usableFromInline
                    init(rawFd: CInt) { self.rawFd = rawFd }

                    deinit {
                        if rawFd >= 0 {
                            _ = FS.File.backend.close(rawFd)
                        }
                    }
                }

                @usableFromInline
                let owned: OwnedListener

                @inlinable
                public init(rawFd: CInt) {
                    self.owned = OwnedListener(rawFd: rawFd)
                }

                public mutating func next() async throws(IO.Error) -> TcpStream? {
                    let backend = FS.File.backend
                    let rawFd = owned.rawFd
                    while true {
                        if Task.isCancelled { return nil }
                        let clientFd = backend.accept(rawFd, nil, nil, 1, 1)
                        if clientFd >= 0 {
                            return TcpStream(socket: Net.Socket(raw: clientFd))
                        }
                        let err = backend.lastError()
                        if err == .wouldBlock {
                            let driver = IO.Reactor.Driver.current ?? IO.Reactor.Driver.shared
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

            /// Returns an asynchronous stream yielding incoming connections while the listener remains in scope.
            @inlinable
            public func incoming() -> Incoming {
                Incoming(rawFd: socket.rawFd)
            }

            /// Consumes this listener and returns an asynchronous stream owning the underlying descriptor.
            @inlinable
            public consuming func intoIncoming() -> IntoIncoming {
                IntoIncoming(rawFd: socket.release())
            }
        #endif

        /// Returns the locally bound address of this listener.
        @inlinable
        public func localAddress() throws(IO.Error) -> Address {
            try socket.localAddress()
        }
    }

    /// A zero-cost, move-only connected TCP stream socket preventing accept/listen misuse at compile time.
    @frozen
    public struct TcpStream: ~Copyable {
        public var socket: Socket

        @inlinable
        public init(socket: consuming Socket) {
            self.socket = socket
        }

        @inlinable
        public consuming func intoSocket() -> Socket {
            socket
        }

        /// Explicitly closes this stream, consuming ownership and reporting errors.
        public consuming func close() throws(IO.Error) {
            try socket.close()
        }

        /// Creates a new TCP stream socket handle.
        public static func make(domain: Domain = .ipv4, nonBlocking: Bool = true) throws(IO.Error) -> Self {
            let sock = try Socket.make(domain: domain, type: .stream, nonBlocking: nonBlocking)
            return Self(socket: sock)
        }

        /// Configures `TCP_NODELAY` to disable Nagle's algorithm for low-latency streaming.
        @inlinable
        public func setTcpNoDelay(_ enable: Bool) throws(IO.Error) {
            try socket.setTcpNoDelay(enable)
        }

        /// Attempts a non-blocking connection to a remote TCP endpoint.
        public func tryConnect(to address: borrowing Address) throws(IO.Error) -> IO.AsyncResult<Void> {
            try socket.tryConnect(to: address)
        }

        #if !Embedded
            /// Connects to a remote TCP address asynchronously, suspending on `.wouldBlock`.
            public static func connect(to address: borrowing Address) async throws(IO.Error) -> Self {
                let dom = try domain(for: address)
                let sock = try Socket.make(domain: dom, type: .stream, nonBlocking: true)
                try await sock.connect(to: address)
                return Self(socket: sock)
            }

            /// Reads asynchronously into `buffer`, suspending on `.wouldBlock`.
            @inlinable
            public func read(into buffer: inout MutableByteSpan) async throws(IO.Error) -> Int {
                try await socket.read(into: &buffer)
            }

            /// Writes asynchronously from `buffer`, suspending on `.wouldBlock`.
            @inlinable
            public func write(from buffer: ByteSpan) async throws(IO.Error) -> Int {
                try await socket.write(from: buffer)
            }

            /// Reads asynchronously into a Swift standard `[UInt8]` array.
            @inlinable
            public func read(into array: inout [UInt8]) async throws(IO.Error) -> Int {
                try await socket.read(into: &array)
            }

            /// Writes asynchronously from a Swift standard `[UInt8]` array.
            @inlinable
            public func write(from array: [UInt8]) async throws(IO.Error) -> Int {
                try await socket.write(from: array)
            }

            /// Non-blocking read into an array slice.
            public func tryRead(into array: inout [UInt8]) throws(IO.Error) -> IO.AsyncResult<Int> {
                guard !array.isEmpty else { return .ready(0) }
                var res: Result<IO.AsyncResult<Int>, IO.Error> = .failure(.invalidArgument)
                array.withUnsafeMutableBufferPointer { ptr in
                    var span = MutableByteSpan(MutableSpan(_unsafeElements: ptr))
                    do throws(IO.Error) {
                        res = .success(try socket.tryRead(into: &span))
                    } catch {
                        res = .failure(error)
                    }
                }
                switch res {
                case .success(let r): return r
                case .failure(let err): throw err
                }
            }

            /// Non-blocking write from an array slice.
            public func tryWrite(from array: [UInt8]) throws(IO.Error) -> IO.AsyncResult<Int> {
                guard !array.isEmpty else { return .ready(0) }
                var res: Result<IO.AsyncResult<Int>, IO.Error> = .failure(.invalidArgument)
                array.withUnsafeBufferPointer { ptr in
                    let span = ByteSpan(Span(_unsafeElements: ptr))
                    do throws(IO.Error) {
                        res = .success(try socket.tryWrite(from: span))
                    } catch {
                        res = .failure(error)
                    }
                }
                switch res {
                case .success(let r): return r
                case .failure(let err): throw err
                }
            }
        #endif

        /// Non-blocking read into a `MutableByteSpan`.
        @inlinable
        public func tryRead(into buffer: inout MutableByteSpan) throws(IO.Error) -> IO.AsyncResult<Int> {
            try socket.tryRead(into: &buffer)
        }

        /// Non-blocking write from a `ByteSpan`.
        @inlinable
        public func tryWrite(from buffer: ByteSpan) throws(IO.Error) -> IO.AsyncResult<Int> {
            try socket.tryWrite(from: buffer)
        }

        /// Shuts down transmission and/or reception.
        @inlinable
        public func shutdown(_ mode: ShutdownMode = .both) throws(IO.Error) {
            try socket.shutdown(how: mode)
        }

        /// Returns the remote peer address of this stream.
        @inlinable
        public func peerAddress() throws(IO.Error) -> Address {
            try socket.peerAddress()
        }

        /// Returns the locally bound address of this stream.
        @inlinable
        public func localAddress() throws(IO.Error) -> Address {
            try socket.localAddress()
        }
    }
}
