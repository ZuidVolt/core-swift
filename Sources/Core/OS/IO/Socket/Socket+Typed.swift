// Sources/Core/OS/IO/Socket/Socket+Typed.swift

extension IO {
    /// A zero-cost, move-only listening TCP socket preventing read/write misuse at compile time.
    @frozen
    public struct TcpListener: ~Copyable {
        public var socket: IO.Socket

        @inlinable
        public init(socket: consuming IO.Socket) {
            self.socket = socket
        }

        @inlinable
        public consuming func intoSocket() -> IO.Socket {
            socket
        }

        /// Binds and marks a non-blocking TCP socket as listening on the specified address.
        public static func bind(
            to address: borrowing IO.Socket.Address,
            backlog: CInt = 128,
            nonBlocking: Bool = true
        ) throws(IO.Error) -> Self {
            let sock = try IO.Socket.make(domain: .ipv4, type: .stream, nonBlocking: nonBlocking)
            try sock.bind(to: address)
            try sock.listen(backlog: backlog)
            return Self(socket: sock)
        }

        /// Non-blocking attempt to accept an incoming TCP connection.
        @inlinable
        public func tryAccept(nonBlocking: Bool = true) throws(IO.Error) -> AsyncResult<TcpStream> {
            switch try socket.tryAccept(nonBlocking: nonBlocking) {
            case .ready(let client):
                return .ready(TcpStream(socket: client))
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
        #endif

        /// Returns the locally bound address of this listener.
        @inlinable
        public func localAddress() throws(IO.Error) -> IO.Socket.Address {
            try socket.localAddress()
        }
    }

    /// A zero-cost, move-only connected TCP stream socket preventing accept/listen misuse at compile time.
    @frozen
    public struct TcpStream: ~Copyable {
        public var socket: IO.Socket

        @inlinable
        public init(socket: consuming IO.Socket) {
            self.socket = socket
        }

        @inlinable
        public consuming func intoSocket() -> IO.Socket {
            socket
        }

        /// Creates a new TCP stream socket handle.
        public static func make(nonBlocking: Bool = true) throws(IO.Error) -> Self {
            let sock = try IO.Socket.make(domain: .ipv4, type: .stream, nonBlocking: nonBlocking)
            return Self(socket: sock)
        }

        /// Attempts a non-blocking connection to a remote TCP endpoint.
        public func tryConnect(to address: borrowing IO.Socket.Address) throws(IO.Error) -> AsyncResult<Void> {
            try socket.tryConnect(to: address)
        }

        #if !Embedded
            /// Connects to a remote TCP address asynchronously, suspending on `.wouldBlock`.
            public static func connect(to address: borrowing IO.Socket.Address) async throws(IO.Error) -> Self {
                let sock = try IO.Socket.make(domain: .ipv4, type: .stream, nonBlocking: true)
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
        #endif

        /// Non-blocking read into a `MutableByteSpan`.
        @inlinable
        public func tryRead(into buffer: inout MutableByteSpan) throws(IO.Error) -> AsyncResult<Int> {
            try socket.tryRead(into: &buffer)
        }

        /// Non-blocking write from a `ByteSpan`.
        @inlinable
        public func tryWrite(from buffer: ByteSpan) throws(IO.Error) -> AsyncResult<Int> {
            try socket.tryWrite(from: buffer)
        }

        /// Shuts down transmission and/or reception.
        @inlinable
        public func shutdown(_ mode: IO.Socket.ShutdownMode = .both) throws(IO.Error) {
            try socket.shutdown(how: mode)
        }

        /// Returns the remote peer address of this stream.
        @inlinable
        public func peerAddress() throws(IO.Error) -> IO.Socket.Address {
            try socket.peerAddress()
        }

        /// Returns the locally bound address of this stream.
        @inlinable
        public func localAddress() throws(IO.Error) -> IO.Socket.Address {
            try socket.localAddress()
        }
    }

    /// A zero-cost, move-only listening Unix domain socket.
    @frozen
    public struct UnixListener: ~Copyable {
        public var socket: IO.Socket

        @inlinable
        public init(socket: consuming IO.Socket) {
            self.socket = socket
        }

        @inlinable
        public consuming func intoSocket() -> IO.Socket {
            socket
        }

        /// Binds and marks a non-blocking Unix domain socket as listening.
        public static func bind(
            to address: borrowing IO.Socket.Address,
            backlog: CInt = 128,
            nonBlocking: Bool = true
        ) throws(IO.Error) -> Self {
            let sock = try IO.Socket.make(domain: .unix, type: .stream, nonBlocking: nonBlocking)
            try sock.bind(to: address)
            try sock.listen(backlog: backlog)
            return Self(socket: sock)
        }

        /// Non-blocking attempt to accept an incoming Unix domain connection.
        @inlinable
        public func tryAccept(nonBlocking: Bool = true) throws(IO.Error) -> AsyncResult<UnixStream> {
            switch try socket.tryAccept(nonBlocking: nonBlocking) {
            case .ready(let client):
                return .ready(UnixStream(socket: client))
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
        #endif

        /// Returns the locally bound address of this listener.
        @inlinable
        public func localAddress() throws(IO.Error) -> IO.Socket.Address {
            try socket.localAddress()
        }
    }

    /// A zero-cost, move-only connected Unix domain stream socket.
    @frozen
    public struct UnixStream: ~Copyable {
        public var socket: IO.Socket

        @frozen
        public struct Pair: ~Copyable {
            public var first: UnixStream
            public var second: UnixStream

            @inlinable
            public init(first: consuming UnixStream, second: consuming UnixStream) {
                self.first = first
                self.second = second
            }
        }

        @inlinable
        public init(socket: consuming IO.Socket) {
            self.socket = socket
        }

        @inlinable
        public consuming func intoSocket() -> IO.Socket {
            socket
        }

        /// Creates a connected pair of Unix domain stream sockets.
        public static func makePair(nonBlocking: Bool = true) throws(IO.Error) -> Pair {
            let pair = try IO.Socket.makePair(domain: .unix, type: .stream, nonBlocking: nonBlocking)
            return Pair(first: Self(socket: pair.first), second: Self(socket: pair.second))
        }

        #if !Embedded
            /// Connects to a remote Unix domain address asynchronously, suspending on `.wouldBlock`.
            public static func connect(to address: borrowing IO.Socket.Address) async throws(IO.Error) -> Self {
                let sock = try IO.Socket.make(domain: .unix, type: .stream, nonBlocking: true)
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
        #endif

        /// Non-blocking read into a `MutableByteSpan`.
        @inlinable
        public func tryRead(into buffer: inout MutableByteSpan) throws(IO.Error) -> AsyncResult<Int> {
            try socket.tryRead(into: &buffer)
        }

        /// Non-blocking write from a `ByteSpan`.
        @inlinable
        public func tryWrite(from buffer: ByteSpan) throws(IO.Error) -> AsyncResult<Int> {
            try socket.tryWrite(from: buffer)
        }

        /// Shuts down transmission and/or reception.
        @inlinable
        public func shutdown(_ mode: IO.Socket.ShutdownMode = .both) throws(IO.Error) {
            try socket.shutdown(how: mode)
        }

        /// Returns the remote peer address of this stream.
        @inlinable
        public func peerAddress() throws(IO.Error) -> IO.Socket.Address {
            try socket.peerAddress()
        }

        /// Returns the locally bound address of this stream.
        @inlinable
        public func localAddress() throws(IO.Error) -> IO.Socket.Address {
            try socket.localAddress()
        }
    }
}
