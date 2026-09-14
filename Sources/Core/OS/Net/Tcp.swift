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

            /// An asynchronous stream of incoming TCP connections that owns the listener descriptor.
            public struct IntoIncoming: Sendable {
                @usableFromInline
                var incoming: Net.IncomingSockets

                @inlinable
                public init(rawFd: CInt) {
                    self.incoming = Net.IncomingSockets(rawFd: rawFd)
                }

                @inlinable
                public mutating func next() async throws(IO.Error) -> TcpStream? {
                    guard let s = try await incoming.next() else { return nil }
                    return TcpStream(socket: s)
                }
            }

            /// Consumes this listener and returns an asynchronous stream yielding incoming connections.
            @inlinable
            public consuming func incoming() -> IntoIncoming {
                intoIncoming()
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
                var readErr: IO.Error?
                let res = array.withUnsafeMutableBufferPointer { ptr -> IO.AsyncResult<Int> in
                    var span = MutableByteSpan(MutableSpan(_unsafeElements: ptr))
                    do throws(IO.Error) {
                        return try socket.tryRead(into: &span)
                    } catch {
                        readErr = error
                        return .ready(0)
                    }
                }
                if let readErr { throw readErr }
                return res
            }

            /// Non-blocking write from an array slice.
            public func tryWrite(from array: [UInt8]) throws(IO.Error) -> IO.AsyncResult<Int> {
                guard !array.isEmpty else { return .ready(0) }
                var writeErr: IO.Error?
                let res = array.withUnsafeBufferPointer { ptr -> IO.AsyncResult<Int> in
                    let span = ByteSpan(Span(_unsafeElements: ptr))
                    do throws(IO.Error) {
                        return try socket.tryWrite(from: span)
                    } catch {
                        writeErr = error
                        return .ready(0)
                    }
                }
                if let writeErr { throw writeErr }
                return res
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

        // MARK: - Split Halves

        /// The read half of a split TCP stream.
        public struct ReadHalf: ~Copyable {
            public var socket: Net.Socket

            @inlinable
            public var rawFd: CInt { socket.rawFd }

            @inlinable
            public init(socket: consuming Net.Socket) {
                self.socket = socket
            }

            @inlinable
            public init(rawFd: CInt) {
                self.socket = Net.Socket(raw: rawFd)
            }

            /// Reads bytes asynchronously into a mutable byte span.
            @inlinable
            public func read(into buffer: inout MutableByteSpan) async throws(IO.Error) -> Int {
                try await socket.read(into: &buffer)
            }

            #if !Embedded
                /// Reads bytes asynchronously into a mutable byte array.
                @inlinable
                public func read(into array: inout [UInt8]) async throws(IO.Error) -> Int {
                    try await socket.read(into: &array)
                }

                /// Reads bytes asynchronously into a mutable buffer pointer.
                @inlinable
                public func read(into buffer: UnsafeMutableBufferPointer<UInt8>) async throws(IO.Error) -> Int {
                    var span = MutableByteSpan(MutableSpan(_unsafeElements: buffer))
                    return try await read(into: &span)
                }
            #endif

            /// Shuts down the reading half of the connection.
            @inlinable
            public func shutdown() throws(IO.Error) {
                try socket.shutdown(how: .read)
            }

            /// Returns the remote peer address.
            @inlinable
            public func peerAddress() throws(IO.Error) -> Address {
                try socket.peerAddress()
            }
        }

        /// The write half of a split TCP stream.
        public struct WriteHalf: ~Copyable {
            public var socket: Net.Socket

            @inlinable
            public var rawFd: CInt { socket.rawFd }

            @inlinable
            public init(socket: consuming Net.Socket) {
                self.socket = socket
            }

            @inlinable
            public init(rawFd: CInt) {
                self.socket = Net.Socket(raw: rawFd)
            }

            /// Writes bytes asynchronously from a byte span.
            @inlinable
            public func write(from buffer: ByteSpan) async throws(IO.Error) -> Int {
                try await socket.write(from: buffer)
            }

            #if !Embedded
                /// Writes bytes asynchronously from a byte array.
                @inlinable
                public func write(from array: [UInt8]) async throws(IO.Error) -> Int {
                    try await socket.write(from: array)
                }

                /// Writes bytes asynchronously from a buffer pointer.
                @inlinable
                public func write(from buffer: UnsafeBufferPointer<UInt8>) async throws(IO.Error) -> Int {
                    let span = ByteSpan(Span(_unsafeElements: buffer))
                    return try await write(from: span)
                }
            #endif

            /// Shuts down the writing half of the connection.
            @inlinable
            public func shutdown() throws(IO.Error) {
                try socket.shutdown(how: .write)
            }

            /// Returns the locally bound address.
            @inlinable
            public func localAddress() throws(IO.Error) -> Address {
                try socket.localAddress()
            }
        }

        /// A pair of independently owned, move-only read and write halves of a TCP stream.
        public struct Split: ~Copyable {
            public var read: ReadHalf
            public var write: WriteHalf

            public init(read: consuming ReadHalf, write: consuming WriteHalf) {
                self.read = read
                self.write = write
            }
        }

        /// Splits the stream into independent, move-only read and write halves via descriptor duplication.
        public consuming func split() throws(IO.Error) -> Split {
            let dupFd = FS.File.backend.duplicate(socket.rawFd)
            if dupFd < 0 {
                throw FS.File.backend.lastError()
            }
            return Split(read: ReadHalf(socket: socket), write: WriteHalf(socket: Net.Socket(raw: dupFd)))
        }
    }
}
