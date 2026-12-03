// Sources/Core/OS/Net/Socket/BorrowedSocket.swift

extension Net {
    /// A borrowed, non-owning view over an open operating system socket descriptor.
    ///
    /// Conforms to `~Escapable`, ensuring at compile-time that this borrow cannot outlive
    /// the owning `Net.Socket`.
    public struct BorrowedSocket: ~Escapable, Copyable, BitwiseCopyable, Sendable {
        public let rawFd: Int32

        /// Borrows the socket descriptor from an owning `Net.Socket`.
        @inlinable
        @_lifetime(borrow owner)
        public init(_ owner: borrowing Net.Socket) {
            self.rawFd = owner.rawFd
        }

        /// Creates an immortal borrowed socket descriptor.
        @inlinable
        @_lifetime(immortal)
        public init(immortalRaw: Int32) {
            self.rawFd = immortalRaw
        }

        /// Non-blocking read into a `MutableByteSpan`. Retries `EINTR`:
        /// a signal delivered mid-syscall is not a read failure.
        @inlinable
        public func tryRead(into buffer: inout MutableByteSpan) throws(IO.Error) -> IO.AsyncResult<Int> {
            guard !buffer.isEmpty else { return .ready(0) }
            let backend = FS.File.backend
            while true {
                var out: IO.AsyncResult<Int>?
                var readErr: IO.Error?
                buffer.withUnsafeMutableBufferPointer { ptr in
                    let bytesRead = backend.read(rawFd, ptr.baseAddress, ptr.count)
                    if bytesRead >= 0 {
                        out = .ready(bytesRead)
                        return
                    }
                    let err = backend.lastError()
                    if err == .wouldBlock {
                        out = .wouldBlock
                        return
                    }
                    if err == .interrupted { return }  // out stays nil -> retry
                    readErr = err
                }
                if let out { return out }
                if let readErr { throw readErr }
            }
        }

        /// Non-blocking write from a `ByteSpan`. Retries `EINTR`.
        @inlinable
        public func tryWrite(from buffer: ByteSpan) throws(IO.Error) -> IO.AsyncResult<Int> {
            guard !buffer.isEmpty else { return .ready(0) }
            let backend = FS.File.backend
            while true {
                var out: IO.AsyncResult<Int>?
                var writeErr: IO.Error?
                buffer.withUnsafeBufferPointer { ptr in
                    let bytesWritten = backend.write(rawFd, ptr.baseAddress, ptr.count)
                    if bytesWritten >= 0 {
                        out = .ready(bytesWritten)
                        return
                    }
                    let err = backend.lastError()
                    if err == .wouldBlock {
                        out = .wouldBlock
                        return
                    }
                    if err == .interrupted { return }  // out stays nil -> retry
                    writeErr = err
                }
                if let out { return out }
                if let writeErr { throw writeErr }
            }
        }

        /// Non-blocking read returning a Result rather than throwing.
        @inlinable
        public func pollRead(into buffer: inout MutableByteSpan) -> Result<IO.AsyncResult<Int>, IO.Error> {
            do throws(IO.Error) {
                return .success(try tryRead(into: &buffer))
            } catch {
                return .failure(error)
            }
        }

        /// Non-blocking write returning a Result rather than throwing.
        @inlinable
        public func pollWrite(from buffer: ByteSpan) -> Result<IO.AsyncResult<Int>, IO.Error> {
            do throws(IO.Error) {
                return .success(try tryWrite(from: buffer))
            } catch {
                return .failure(error)
            }
        }

        /// `send(2)` with an explicit no-`SIGPIPE` request. Linux: passes
        /// `MSG_NOSIGNAL` when `nosignal` is set, so a write to a dead peer
        /// reports `.brokenPipe` instead of killing the process. Darwin has
        /// no per-call flag: `nosignal` is accepted but ignored — call
        /// `setNoSigpipe()` once (per-fd `SO_NOSIGPIPE`) instead. Retries
        /// `EINTR` like `tryWrite`.
        @inlinable
        public func send(from buffer: ByteSpan, nosignal: Bool) throws(IO.Error) -> IO.AsyncResult<Int> {
            guard !buffer.isEmpty else { return .ready(0) }
            let backend = FS.File.backend
            let useSendMsg = nosignal && backend.platform == .linux
            while true {
                var out: IO.AsyncResult<Int>?
                var sendErr: IO.Error?
                buffer.withUnsafeBufferPointer { ptr in
                    let sent: Int
                    if useSendMsg {
                        sent = backend.send(rawFd, ptr.baseAddress, ptr.count, 0x4000)  // MSG_NOSIGNAL
                    } else {
                        sent = backend.write(rawFd, ptr.baseAddress, ptr.count)
                    }
                    if sent >= 0 {
                        out = .ready(sent)
                        return
                    }
                    let err = backend.lastError()
                    if err == .wouldBlock {
                        out = .wouldBlock
                        return
                    }
                    if err == .interrupted { return }  // out stays nil -> retry
                    sendErr = err
                }
                if let out { return out }
                if let sendErr { throw sendErr }
            }
        }

        /// Shuts down all or part of a full-duplex socket connection.
        @inlinable
        public func shutdown(_ mode: ShutdownMode = .both) throws(IO.Error) {
            let backend = FS.File.backend
            if backend.shutdown(rawFd, mode.rawValue) != 0 {
                let err = backend.lastError()
                if err != .notConnected {
                    throw err
                }
            }
        }

        /// Shuts down all or part of a full-duplex socket connection.
        @_disfavoredOverload
        @inlinable
        public func shutdown(how mode: ShutdownMode = .both) throws(IO.Error) {
            try shutdown(mode)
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
