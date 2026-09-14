// Sources/Core/OS/Net/Socket/BorrowedSocket.swift

extension Net {
    /// A borrowed, non-owning view over an open operating system socket descriptor.
    ///
    /// Conforms to `~Escapable`, ensuring at compile-time that this borrow cannot outlive
    /// the owning `Net.Socket`.
    public struct BorrowedSocket: ~Escapable, Copyable, BitwiseCopyable, Sendable {
        public let rawFd: CInt

        /// Borrows the socket descriptor from an owning `Net.Socket`.
        @inlinable
        @_lifetime(borrow owner)
        public init(_ owner: borrowing Net.Socket) {
            self.rawFd = owner.rawFd
        }

        /// Creates an immortal borrowed socket descriptor.
        @inlinable
        @_lifetime(immortal)
        public init(immortalRaw: CInt) {
            self.rawFd = immortalRaw
        }

        /// Non-blocking read into a `MutableByteSpan`.
        @inlinable
        public func tryRead(into buffer: inout MutableByteSpan) throws(IO.Error) -> IO.AsyncResult<Int> {
            guard !buffer.isEmpty else { return .ready(0) }
            let backend = FS.File.backend
            var readErr: IO.Error?
            let res: IO.AsyncResult<Int> = buffer.withUnsafeMutableBufferPointer { ptr in
                let bytesRead = backend.read(rawFd, ptr.baseAddress, ptr.count)
                if bytesRead >= 0 {
                    return .ready(bytesRead)
                }
                let err = backend.lastError()
                if err == .wouldBlock {
                    return .wouldBlock
                }
                readErr = err
                return .ready(0)
            }
            if let readErr { throw readErr }
            return res
        }

        /// Non-blocking write from a `ByteSpan`.
        @inlinable
        public func tryWrite(from buffer: ByteSpan) throws(IO.Error) -> IO.AsyncResult<Int> {
            guard !buffer.isEmpty else { return .ready(0) }
            let backend = FS.File.backend
            var writeErr: IO.Error?
            let res: IO.AsyncResult<Int> = buffer.withUnsafeBufferPointer { ptr in
                let bytesWritten = backend.write(rawFd, ptr.baseAddress, ptr.count)
                if bytesWritten >= 0 {
                    return .ready(bytesWritten)
                }
                let err = backend.lastError()
                if err == .wouldBlock {
                    return .wouldBlock
                }
                writeErr = err
                return .ready(0)
            }
            if let writeErr { throw writeErr }
            return res
        }

        /// Shuts down all or part of a full-duplex socket connection.
        @inlinable
        public func shutdown(how: ShutdownMode = .both) throws(IO.Error) {
            let backend = FS.File.backend
            if backend.shutdown(rawFd, how.rawValue) != 0 {
                let err = backend.lastError()
                if err != .notConnected {
                    throw err
                }
            }
        }
    }
}

extension Net.Socket {
    /// Borrows this socket handle.
    @inlinable
    @_lifetime(borrow self)
    public func borrow() -> Net.BorrowedSocket {
        Net.BorrowedSocket(self)
    }
}
