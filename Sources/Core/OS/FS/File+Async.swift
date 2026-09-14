// Sources/Core/OS/FS/File+Async.swift

#if !Embedded

    extension FS.File {
        /// Reads into `buffer` asynchronously for pollable descriptors (pipes, FIFOs, terminals, sockets),
        /// suspending via `IO.Reactor.Driver` when `.wouldBlock` is encountered.
        ///
        /// Executes an optimistic inline fast-path: if data is already available in the descriptor buffer,
        /// completes immediately with zero allocations and zero task suspensions.
        @inlinable
        public func readAsync(into buffer: inout MutableByteSpan) async throws(IO.Error) -> Int {
            guard !buffer.isEmpty else { return 0 }
            while true {
                let n = buffer.withUnsafeMutableBufferPointer { ptr in
                    Self.backend.read(rawFd, ptr.baseAddress, ptr.count)
                }
                if n >= 0 {
                    return n
                }
                let err = IO.Error.fromErrno()
                if err == .interrupted {
                    continue
                }
                if err == .wouldBlock {
                    let driver = IO.Reactor.Driver.current ?? IO.Reactor.Driver.shared
                    try await driver.waitForRead(fd: rawFd)
                    continue
                }
                throw err
            }
        }

        /// Writes from `buffer` asynchronously for pollable descriptors (pipes, FIFOs, terminals, sockets),
        /// suspending via `IO.Reactor.Driver` when `.wouldBlock` is encountered.
        ///
        /// Executes an optimistic inline fast-path: if buffer space is available in the kernel buffer,
        /// completes immediately with zero allocations and zero task suspensions.
        @inlinable
        public func writeAsync(from buffer: ByteSpan) async throws(IO.Error) -> Int {
            guard !buffer.isEmpty else { return 0 }
            while true {
                let n = buffer.withUnsafeBufferPointer { ptr in
                    Self.backend.write(rawFd, ptr.baseAddress, ptr.count)
                }
                if n >= 0 {
                    return n
                }
                let err = IO.Error.fromErrno()
                if err == .interrupted {
                    continue
                }
                if err == .wouldBlock {
                    let driver = IO.Reactor.Driver.current ?? IO.Reactor.Driver.shared
                    try await driver.waitForWrite(fd: rawFd)
                    continue
                }
                throw err
            }
        }

        // MARK: - Hosted Array Conveniences

        /// Reads into a Swift standard `[UInt8]` array asynchronously.
        public func readAsync(into array: inout [UInt8]) async throws(IO.Error) -> Int {
            guard !array.isEmpty else { return 0 }
            while true {
                var attemptCount: Int = -1
                var attemptErr: IO.Error?
                array.withUnsafeMutableBytes { rawBuf in
                    guard let base = rawBuf.baseAddress else { return }
                    let n = Self.backend.read(rawFd, base, rawBuf.count)
                    if n >= 0 {
                        attemptCount = n
                    } else {
                        let err = IO.Error.fromErrno()
                        attemptErr = err
                    }
                }
                if attemptCount >= 0 {
                    return attemptCount
                }
                if let attemptErr {
                    if attemptErr == .interrupted {
                        continue
                    }
                    if attemptErr == .wouldBlock {
                        let driver = IO.Reactor.Driver.current ?? IO.Reactor.Driver.shared
                        try await driver.waitForRead(fd: rawFd)
                        continue
                    }
                    throw attemptErr
                }
            }
        }

        /// Writes from a Swift standard `[UInt8]` array asynchronously.
        public func writeAsync(from array: [UInt8]) async throws(IO.Error) -> Int {
            guard !array.isEmpty else { return 0 }
            while true {
                var attemptCount: Int = -1
                var attemptErr: IO.Error?
                array.withUnsafeBytes { rawBuf in
                    guard let base = rawBuf.baseAddress else { return }
                    let n = Self.backend.write(rawFd, base, rawBuf.count)
                    if n >= 0 {
                        attemptCount = n
                    } else {
                        let err = IO.Error.fromErrno()
                        attemptErr = err
                    }
                }
                if attemptCount >= 0 {
                    return attemptCount
                }
                if let attemptErr {
                    if attemptErr == .interrupted {
                        continue
                    }
                    if attemptErr == .wouldBlock {
                        let driver = IO.Reactor.Driver.current ?? IO.Reactor.Driver.shared
                        try await driver.waitForWrite(fd: rawFd)
                        continue
                    }
                    throw attemptErr
                }
            }
        }
    }

#endif
