#if Net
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

            public init(socket: consuming Socket) {
                self.socket = socket
            }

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
                backlog: Int32 = 128,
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
            public func tryAcceptWithAddress(nonBlocking: Bool = true) throws(IO.Error) -> IO.AsyncResult<Accepted> {
                switch try socket.tryAcceptWithAddress(nonBlocking: nonBlocking) {
                case .ready(let accepted):
                    return .ready(Accepted(stream: TcpStream(socket: accepted.socket), address: accepted.address))
                case .wouldBlock:
                    return .wouldBlock
                }
            }

            /// Returns the locally bound address of this listener.
            public func localAddress() throws(IO.Error) -> Address {
                try socket.localAddress()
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

                /// An asynchronous stream of incoming TCP connections that owns the listener descriptor.
                public struct IntoIncoming: Sendable {
                    @usableFromInline
                    var incoming: Net.IncomingSockets

                    public init(rawFd: Int32) {
                        self.incoming = Net.IncomingSockets(rawFd: rawFd)
                    }

                    public mutating func next() async throws(IO.Error) -> TcpStream? {
                        guard let s = try await incoming.next() else { return nil }
                        return TcpStream(socket: s)
                    }
                }

                /// Consumes this listener and returns an asynchronous stream yielding incoming connections.
                public consuming func incoming() -> IntoIncoming {
                    intoIncoming()
                }

                /// Consumes this listener and returns an asynchronous stream owning the underlying descriptor.
                public consuming func intoIncoming() -> IntoIncoming {
                    IntoIncoming(rawFd: socket.release())
                }
            #endif
        }

        /// A zero-cost, move-only connected TCP stream socket preventing accept/listen misuse at compile time.
        @frozen
        public struct TcpStream: ~Copyable {
            public var socket: Socket

            public init(socket: consuming Socket) {
                self.socket = socket
            }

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
            public func setTcpNoDelay(_ enable: Bool) throws(IO.Error) {
                try socket.setTcpNoDelay(enable)
            }

            /// Attempts a non-blocking connection to a remote TCP endpoint.
            public func tryConnect(to address: borrowing Address) throws(IO.Error) -> IO.AsyncResult<Void> {
                try socket.tryConnect(to: address)
            }

            #if AsyncIO
                /// Creates a TCP stream and synchronously completes a
                /// non-blocking connect (embedded-friendly: `poll` + clock,
                /// no async runtime).
                public static func connect(to address: borrowing Address, timeout: Duration?) throws(IO.Error) -> Self {
                    let dom = try domain(for: address)
                    let sock = try Socket.make(domain: dom, type: .stream, nonBlocking: true)
                    try sock.connect(to: address, timeout: timeout)
                    return Self(socket: sock)
                }
            #endif

            /// Non-blocking read into a `MutableByteSpan`.
            public func tryRead(into buffer: inout MutableByteSpan) throws(IO.Error) -> IO.AsyncResult<Int> {
                try socket.tryRead(into: &buffer)
            }

            /// Non-blocking write from a `ByteSpan`.
            public func tryWrite(from buffer: ByteSpan) throws(IO.Error) -> IO.AsyncResult<Int> {
                try socket.tryWrite(from: buffer)
            }

            /// Non-blocking read returning a Result rather than throwing.
            public func pollRead(into buffer: inout MutableByteSpan) -> Result<IO.AsyncResult<Int>, IO.Error> {
                socket.pollRead(into: &buffer)
            }

            /// Non-blocking write returning a Result rather than throwing.
            public func pollWrite(from buffer: ByteSpan) -> Result<IO.AsyncResult<Int>, IO.Error> {
                socket.pollWrite(from: buffer)
            }

            /// Shuts down transmission and/or reception.
            public func shutdown(_ mode: ShutdownMode = .both) throws(IO.Error) {
                try socket.shutdown(how: mode)
            }

            /// Returns the remote peer address of this stream.
            public func peerAddress() throws(IO.Error) -> Address {
                try socket.peerAddress()
            }

            /// Returns the locally bound address of this stream.
            public func localAddress() throws(IO.Error) -> Address {
                try socket.localAddress()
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
                public func read(into buffer: inout MutableByteSpan) async throws(IO.Error) -> Int {
                    try await socket.read(into: &buffer)
                }

                /// Writes asynchronously from `buffer`, suspending on `.wouldBlock`.
                public func write(from buffer: ByteSpan) async throws(IO.Error) -> Int {
                    try await socket.write(from: buffer)
                }

                /// Reads asynchronously into a Swift standard `[UInt8]` array.
                public func read(into array: inout [UInt8]) async throws(IO.Error) -> Int {
                    try await socket.read(into: &array)
                }

                /// Writes asynchronously from a Swift standard `[UInt8]` array.
                public func write(from array: [UInt8]) async throws(IO.Error) -> Int {
                    try await socket.write(from: array)
                }

                /// Non-blocking read into an array slice.
                public func tryRead(into array: inout [UInt8]) throws(IO.Error) -> IO.AsyncResult<Int> {
                    try socket.tryRead(into: &array)
                }

                /// Non-blocking write from an array slice.
                public func tryWrite(from array: [UInt8]) throws(IO.Error) -> IO.AsyncResult<Int> {
                    try socket.tryWrite(from: array)
                }
            #endif

            // MARK: - Split Halves

            public typealias ReadHalf = Net.ReadHalf
            public typealias WriteHalf = Net.WriteHalf
            public typealias Split = Net.Split

            #if !Embedded
                /// Splits the stream into independent, move-only read and write halves via descriptor duplication.
                ///
                /// Requires a backend that implements `dup`; the embedded default
                /// traps, so this is unavailable there.
                public consuming func split() throws(IO.Error) -> Split {
                    let backend = IO.Backend.current
                    let dupFd = backend.duplicate(socket.rawFd)
                    if dupFd < 0 {
                        throw backend.lastError()
                    }
                    return Split(read: ReadHalf(socket: socket), write: WriteHalf(socket: Net.Socket(raw: dupFd)))
                }
            #endif
        }
    }

#endif
