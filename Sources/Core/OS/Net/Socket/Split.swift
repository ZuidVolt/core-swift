// Sources/Core/OS/Net/Socket/Split.swift

#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#endif

extension Net {
    /// The independently owned, move-only read half of a split network stream.
    @frozen
    public struct ReadHalf: ~Copyable {
        public var socket: Net.Socket

        @inlinable
        public var rawFd: Int32 { socket.rawFd }

        @inlinable
        public init(socket: consuming Net.Socket) {
            self.socket = socket
        }

        @inlinable
        public init(rawFd: Int32) {
            self.socket = Net.Socket(raw: rawFd)
        }

        /// Non-blocking read into a mutable byte span.
        @inlinable
        public func tryRead(into buffer: inout MutableByteSpan) throws(IO.Error) -> IO.AsyncResult<Int> {
            try socket.tryRead(into: &buffer)
        }

        /// Non-blocking read returning a Result rather than throwing.
        @inlinable
        public func pollRead(into buffer: inout MutableByteSpan) -> Result<IO.AsyncResult<Int>, IO.Error> {
            socket.pollRead(into: &buffer)
        }

        /// Shuts down the reading half of the connection.
        @inlinable
        public func shutdown() throws(IO.Error) {
            try socket.shutdown(.read)
        }

        /// Returns the remote peer address.
        @inlinable
        public func peerAddress() throws(IO.Error) -> Address {
            try socket.peerAddress()
        }

        #if !Embedded
            /// Reads bytes asynchronously into a mutable byte span.
            @inlinable
            public func read(into buffer: inout MutableByteSpan) async throws(IO.Error) -> Int {
                try await socket.read(into: &buffer)
            }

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

            /// Non-blocking read into an array slice.
            @inlinable
            public func tryRead(into array: inout [UInt8]) throws(IO.Error) -> IO.AsyncResult<Int> {
                try socket.tryRead(into: &array)
            }
        #endif
    }

    /// The independently owned, move-only write half of a split network stream.
    @frozen
    public struct WriteHalf: ~Copyable {
        public var socket: Net.Socket

        @inlinable
        public var rawFd: Int32 { socket.rawFd }

        @inlinable
        public init(socket: consuming Net.Socket) {
            self.socket = socket
        }

        @inlinable
        public init(rawFd: Int32) {
            self.socket = Net.Socket(raw: rawFd)
        }

        /// Writes bytes asynchronously from a byte span.
        @inlinable
        public func write(from buffer: ByteSpan) async throws(IO.Error) -> Int {
            try await socket.write(from: buffer)
        }

        /// Non-blocking write from a byte span.
        @inlinable
        public func tryWrite(from buffer: ByteSpan) throws(IO.Error) -> IO.AsyncResult<Int> {
            try socket.tryWrite(from: buffer)
        }

        /// Non-blocking write returning a Result rather than throwing.
        @inlinable
        public func pollWrite(from buffer: ByteSpan) -> Result<IO.AsyncResult<Int>, IO.Error> {
            socket.pollWrite(from: buffer)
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

            /// Non-blocking write from an array slice.
            @inlinable
            public func tryWrite(from array: [UInt8]) throws(IO.Error) -> IO.AsyncResult<Int> {
                try socket.tryWrite(from: array)
            }
        #endif

        /// Shuts down the writing half of the connection.
        @inlinable
        public func shutdown() throws(IO.Error) {
            try socket.shutdown(.write)
        }

        /// Returns the locally bound address.
        @inlinable
        public func localAddress() throws(IO.Error) -> Address {
            try socket.localAddress()
        }
    }

    /// A pair of independently owned, move-only read and write halves of a stream.
    @frozen
    public struct Split: ~Copyable {
        public var read: ReadHalf
        public var write: WriteHalf

        @inlinable
        public init(read: consuming ReadHalf, write: consuming WriteHalf) {
            self.read = read
            self.write = write
        }
    }
}
