#if Net
    // Sources/Core/OS/Net/Unix.swift

    extension Net {
        /// A zero-cost, move-only listening Unix domain socket.
        @frozen
        public struct UnixListener: ~Copyable {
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

            /// Binds and marks a non-blocking Unix domain socket as listening.
            public static func bind(
                to address: borrowing Address,
                backlog: Int32 = 128,
                nonBlocking: Bool = true
            ) throws(IO.Error) -> Self {
                let sock = try Socket.make(domain: .unix, type: .stream, nonBlocking: nonBlocking)
                try sock.bind(to: address)
                try sock.listen(backlog: backlog)
                return Self(socket: sock)
            }

            /// Non-blocking attempt to accept an incoming Unix domain connection.
            public func tryAccept(nonBlocking: Bool = true) throws(IO.Error) -> IO.AsyncResult<UnixStream> {
                switch try socket.tryAccept(nonBlocking: nonBlocking) {
                case .ready(let client):
                    return .ready(UnixStream(socket: client))
                case .wouldBlock:
                    return .wouldBlock
                }
            }

            /// An accepted Unix domain stream bundled with its remote peer address.
            @frozen
            public struct Accepted: ~Copyable {
                public var stream: UnixStream
                public var address: Address

                public init(stream: consuming UnixStream, address: Address) {
                    self.stream = stream
                    self.address = address
                }
            }

            /// Non-blocking attempt to accept an incoming Unix domain connection capturing its peer address.
            public func tryAcceptWithAddress(nonBlocking: Bool = true) throws(IO.Error) -> IO.AsyncResult<Accepted> {
                switch try socket.tryAcceptWithAddress(nonBlocking: nonBlocking) {
                case .ready(let accepted):
                    return .ready(Accepted(stream: UnixStream(socket: accepted.socket), address: accepted.address))
                case .wouldBlock:
                    return .wouldBlock
                }
            }

            #if !Embedded
                /// Accepts an incoming Unix connection asynchronously, suspending on `.wouldBlock`.
                public func accept(nonBlocking: Bool = true) async throws(IO.Error) -> UnixStream {
                    let client = try await socket.accept(nonBlocking: nonBlocking)
                    return UnixStream(socket: client)
                }

                /// Accepts an incoming Unix connection asynchronously with its peer address, suspending on `.wouldBlock`.
                public func acceptWithAddress(nonBlocking: Bool = true) async throws(IO.Error) -> Accepted {
                    let accepted = try await socket.acceptWithAddress(nonBlocking: nonBlocking)
                    return Accepted(stream: UnixStream(socket: accepted.socket), address: accepted.address)
                }

                /// An asynchronous stream of incoming Unix connections that owns the listener descriptor.
                public struct IntoIncoming: Sendable {
                    @usableFromInline
                    var incoming: Net.IncomingSockets

                    public init(rawFd: Int32) {
                        self.incoming = Net.IncomingSockets(rawFd: rawFd)
                    }

                    public mutating func next() async throws(IO.Error) -> UnixStream? {
                        guard let s = try await incoming.next() else { return nil }
                        return UnixStream(socket: s)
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

            /// Returns the locally bound address of this listener.
            public func localAddress() throws(IO.Error) -> Address {
                try socket.localAddress()
            }
        }

        /// A zero-cost, move-only connected Unix domain stream socket.
        @frozen
        public struct UnixStream: ~Copyable {
            public var socket: Socket

            @frozen
            public struct Pair: ~Copyable {
                public var first: UnixStream
                public var second: UnixStream

                public init(first: consuming UnixStream, second: consuming UnixStream) {
                    self.first = first
                    self.second = second
                }
            }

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

            #if !Embedded
                /// Creates a connected pair of Unix domain stream sockets.
                ///
                /// Requires a backend that implements `socketpair`; the embedded
                /// default traps, so this is unavailable there.
                public static func makePair(nonBlocking: Bool = true) throws(IO.Error) -> Pair {
                    let pair = try Socket.makePair(domain: .unix, type: .stream, nonBlocking: nonBlocking)
                    return Pair(first: Self(socket: pair.first), second: Self(socket: pair.second))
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

            /// `send(2)` with an explicit no-`SIGPIPE` request. See
            /// `BorrowedSocket.send(from:nosignal:)` for the platform contract.
            public func send(from buffer: ByteSpan, nosignal: Bool) throws(IO.Error) -> IO.AsyncResult<Int> {
                try socket.send(from: buffer, nosignal: nosignal)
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
                /// Connects to a remote Unix domain address asynchronously, suspending on `.wouldBlock`.
                public static func connect(to address: borrowing Address) async throws(IO.Error) -> Self {
                    let sock = try Socket.make(domain: .unix, type: .stream, nonBlocking: true)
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
