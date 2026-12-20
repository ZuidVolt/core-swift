#if Net
    // Sources/Core/OS/Net/Net.swift

    /// The `Net` namespace encapsulates network sockets, TCP/Unix streams, listeners,
    /// and zero-heap URL primitives.
    ///
    /// Direct analog to Rust's `std::net` and Odin's `core:net`.
    public enum Net {
        // MARK: - Address Factory Shortcuts

        /// Creates an IPv4 loopback address (`127.0.0.1:port`).
        @inlinable
        public static func loopbackIPv4(port: UInt16) -> Address {
            Address.loopbackIPv4(port: port)
        }

        /// Creates an IPv4 wildcard bind address (`0.0.0.0:port`).
        @inlinable
        public static func anyIPv4(port: UInt16) -> Address {
            Address.anyIPv4(port: port)
        }

        /// Creates an IPv6 loopback address (`[::1]:port`).
        @inlinable
        public static func loopbackIPv6(port: UInt16) -> Address {
            Address.loopbackIPv6(port: port)
        }

        /// Creates an IPv6 wildcard bind address (`[::]:port`).
        @inlinable
        public static func anyIPv6(port: UInt16) -> Address {
            Address.anyIPv6(port: port)
        }

        // MARK: - Socket Pair

        #if !Embedded
            /// Creates a connected pair of sockets within the given domain and socket kind.
            @inlinable
            public static func socketPair(
                domain: Domain = .unix,
                type: Kind = .stream,
                nonBlocking: Bool = true
            ) throws(IO.Error) -> Socket.Pair {
                try Socket.makePair(domain: domain, type: type, nonBlocking: nonBlocking)
            }
        #endif

        // MARK: - High-Level Transport Listen & Connect

        /// Binds and starts listening on a TCP address.
        @inlinable
        public static func listen(
            on address: borrowing Address,
            backlog: Int32 = 128,
            reuseAddress: Bool = true
        ) throws(IO.Error) -> TcpListener {
            try TcpListener.bind(to: address, backlog: backlog, reuseAddress: reuseAddress)
        }

        /// Binds and starts listening on a Unix domain socket path address.
        @inlinable
        public static func listenUnix(
            on address: borrowing Address,
            backlog: Int32 = 128
        ) throws(IO.Error) -> UnixListener {
            try UnixListener.bind(to: address, backlog: backlog)
        }

        #if !Embedded
            /// Asynchronously connects a TCP stream to the given address.
            @inlinable
            public static func connect(to address: borrowing Address) async throws(IO.Error) -> TcpStream {
                try await TcpStream.connect(to: address)
            }

            /// Asynchronously connects a Unix domain stream to the given address.
            @inlinable
            public static func connectUnix(to address: borrowing Address) async throws(IO.Error) -> UnixStream {
                try await UnixStream.connect(to: address)
            }
        #endif
    }

#endif
