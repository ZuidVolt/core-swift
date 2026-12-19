#if FS
    #if AsyncIO
        // Sources/Core/OS/FS/File+Async.swift

        #if !Embedded

            extension FS.File {
                /// Reads into `buffer` asynchronously for pollable descriptors (pipes, FIFOs, terminals, sockets),
                /// suspending via `IO.Reactor.Driver` when `.wouldBlock` is encountered.
                ///
                /// Executes an optimistic inline fast-path: if data is already available in the descriptor buffer,
                /// completes immediately with zero allocations and zero task suspensions.
                ///
                /// Delegates to `readBefore` with an unreachable deadline so all async
                /// reads share one suspend path: each `.wouldBlock` costs a task-group
                /// spawn where the old loop paid one continuation registration. Kept
                /// deliberately — reunify only on measured hot-path evidence.
                @inlinable
                public func readAsync(into buffer: inout MutableByteSpan) async throws(IO.Error) -> Int {
                    guard !buffer.isEmpty else { return 0 }
                    return try await readBefore(into: &buffer, deadline: Instant(rawTicks: .max))
                }

                /// Writes from `buffer` asynchronously for pollable descriptors (pipes, FIFOs, terminals, sockets),
                /// suspending via `IO.Reactor.Driver` when `.wouldBlock` is encountered.
                ///
                /// Executes an optimistic inline fast-path: if buffer space is available in the kernel buffer,
                /// completes immediately with zero allocations and zero task suspensions.
                @inlinable
                public func writeAsync(from buffer: ByteSpan) async throws(IO.Error) -> Int {
                    guard !buffer.isEmpty else { return 0 }
                    let backend = Self.backend
                    while true {
                        let n = buffer.withUnsafeBufferPointer { ptr in
                            backend.write(rawFd, ptr.baseAddress, ptr.count)
                        }
                        if n >= 0 {
                            return n
                        }
                        let err = backend.lastError()
                        if err == .interrupted {
                            continue
                        }
                        if err == .wouldBlock {
                            let driver = try IO.Reactor.Driver.host()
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
                    return try await readBefore(into: &array, deadline: Instant(rawTicks: .max))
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
                                let driver = try IO.Reactor.Driver.host()
                                try await driver.waitForWrite(fd: rawFd)
                                continue
                            }
                            throw attemptErr
                        }
                    }
                }

                // MARK: - Deadline Reads

                /// Reads into `buffer` asynchronously, bounded by an absolute monotonic deadline.
                ///
                /// Single-shot `readAsync` semantics plus a deadline: the fast path returns
                /// data or EOF immediately when ready; on `.wouldBlock` a reactor wakeup
                /// races the remaining time and expiry throws `.timedOut` with the
                /// descriptor left usable for a later call with a fresh deadline.
                /// `.interrupted` retries without consulting the deadline.
                ///
                /// Cancellation (including task cancellation) surfaces as `.interrupted`,
                /// matching the reactor's cancel convention — never as a foreign error.
                /// Reactor wakeups require a host-backed pollable descriptor: on other
                /// backends the wait is still bounded by the deadline, but readiness
                /// delivery is backend-defined (a virtual fd may report a registration
                /// error immediately or sleep until the deadline, depending on host
                /// fd-table collision — never longer than the deadline).
                @inlinable
                public func readBefore(into buffer: inout MutableByteSpan, deadline: Instant) async throws(IO.Error)
                    -> Int {
                    guard !buffer.isEmpty else { return 0 }
                    let backend = Self.backend
                    while true {
                        let n = buffer.withUnsafeMutableBufferPointer { ptr in
                            backend.read(rawFd, ptr.baseAddress, ptr.count)
                        }
                        if n >= 0 {
                            return n
                        }
                        let err = backend.lastError()
                        if err == .interrupted {
                            continue
                        }
                        if err == .wouldBlock {
                            try await IO.Reactor.Driver.waitForRead(fd: rawFd, deadline: deadline)
                            continue
                        }
                        throw err
                    }
                }

                /// Reads into `buffer` asynchronously, bounded by a monotonic timeout from now.
                ///
                /// Convenience over the `Instant` overload (`deadline = .now() + timeout`).
                @inlinable
                public func readBefore(into buffer: inout MutableByteSpan, timeout: Duration) async throws(IO.Error)
                    -> Int {
                    try await readBefore(into: &buffer, deadline: Instant.now() + timeout)
                }

                /// Reads into a Swift standard `[UInt8]` array asynchronously, bounded by an
                /// absolute monotonic deadline. Same contract as the span overload.
                public func readBefore(into array: inout [UInt8], deadline: Instant) async throws(IO.Error) -> Int {
                    guard !array.isEmpty else { return 0 }
                    let backend = Self.backend
                    while true {
                        var attemptCount: Int = -1
                        var attemptErr: IO.Error?
                        array.withUnsafeMutableBytes { rawBuf in
                            guard let base = rawBuf.baseAddress else { return }
                            let n = backend.read(rawFd, base, rawBuf.count)
                            if n >= 0 {
                                attemptCount = n
                            } else {
                                let err = backend.lastError()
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
                                try await IO.Reactor.Driver.waitForRead(fd: rawFd, deadline: deadline)
                                continue
                            }
                            throw attemptErr
                        }
                    }
                }

                /// Reads into a Swift standard `[UInt8]` array asynchronously, bounded by a
                /// monotonic timeout from now. Convenience over the `Instant` overload.
                public func readBefore(into array: inout [UInt8], timeout: Duration) async throws(IO.Error) -> Int {
                    try await readBefore(into: &array, deadline: Instant.now() + timeout)
                }
            }

        #endif

    #endif
#endif
