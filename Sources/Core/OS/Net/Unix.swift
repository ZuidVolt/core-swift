// Sources/Core/OS/Net/Unix.swift

extension Net {
    /// A zero-cost, move-only listening Unix domain socket.
    @frozen
    public struct UnixListener: ~Copyable {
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

        /// Binds and marks a non-blocking Unix domain socket as listening.
        public static func bind(
            to address: borrowing Address,
            backlog: CInt = 128,
            nonBlocking: Bool = true
        ) throws(IO.Error) -> Self {
            let sock = try Socket.make(domain: .unix, type: .stream, nonBlocking: nonBlocking)
            try sock.bind(to: address)
            try sock.listen(backlog: backlog)
            return Self(socket: sock)
        }

        /// Non-blocking attempt to accept an incoming Unix domain connection.
        @inlinable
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
        @inlinable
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

            /// An asynchronous stream of incoming Unix connections borrowing the listener descriptor.
            public struct Incoming: Sendable {
                public let rawFd: CInt

                @inlinable
                public init(rawFd: CInt) {
                    self.rawFd = rawFd
                }

                public mutating func next() async throws(IO.Error) -> UnixStream? {
                    let backend = FS.File.backend
                    while true {
                        if Task.isCancelled { return nil }
                        let clientFd = backend.accept(rawFd, nil, nil, 1, 1)
                        if clientFd >= 0 {
                            return UnixStream(socket: Net.Socket(raw: clientFd))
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

            /// An asynchronous stream of incoming Unix connections that owns the listener descriptor.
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

                public mutating func next() async throws(IO.Error) -> UnixStream? {
                    let backend = FS.File.backend
                    let rawFd = owned.rawFd
                    while true {
                        if Task.isCancelled { return nil }
                        let clientFd = backend.accept(rawFd, nil, nil, 1, 1)
                        if clientFd >= 0 {
                            return UnixStream(socket: Net.Socket(raw: clientFd))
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

    /// A zero-cost, move-only connected Unix domain stream socket.
    @frozen
    public struct UnixStream: ~Copyable {
        public var socket: Socket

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

        /// Creates a connected pair of Unix domain stream sockets.
        public static func makePair(nonBlocking: Bool = true) throws(IO.Error) -> Pair {
            let pair = try Socket.makePair(domain: .unix, type: .stream, nonBlocking: nonBlocking)
            return Pair(first: Self(socket: pair.first), second: Self(socket: pair.second))
        }

        #if !Embedded
            /// Connects to a remote Unix domain address asynchronously, suspending on `.wouldBlock`.
            public static func connect(to address: borrowing Address) async throws(IO.Error) -> Self {
                let sock = try Socket.make(domain: .unix, type: .stream, nonBlocking: true)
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
