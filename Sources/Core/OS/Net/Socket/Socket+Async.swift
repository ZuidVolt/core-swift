#if Net
    // Sources/Core/OS/Net/Socket/Socket+Async.swift

    #if !Embedded

        extension Net.Socket {
            /// Reads into `buffer` asynchronously, suspending on `.wouldBlock` without blocking threads.
            ///
            /// Executes an optimistic non-blocking fast-path on the caller thread: if data is already available
            /// in the socket receive buffer, completes immediately with zero allocations and zero task suspensions.
            @inlinable
            public func read(into buffer: inout MutableByteSpan) async throws(IO.Error) -> Int {
                while true {
                    // 1. Optimistic fast-path: attempt inline non-blocking read
                    switch try tryRead(into: &buffer) {
                    case .ready(let n):
                        return n
                    case .wouldBlock:
                        break
                    }

                    // 2. Slow-path: suspend on the active or shared ReactorDriver
                    let driver = try IO.Reactor.Driver.host()
                    try await driver.waitForRead(fd: rawFd)
                }
            }

            /// Writes from `buffer` asynchronously, suspending on `.wouldBlock` without blocking threads.
            ///
            /// Executes an optimistic non-blocking fast-path on the caller thread: if buffer space is already available
            /// in the socket send buffer, completes immediately with zero allocations and zero task suspensions.
            @inlinable
            public func write(from buffer: ByteSpan) async throws(IO.Error) -> Int {
                while true {
                    // 1. Optimistic fast-path: attempt inline non-blocking write
                    switch try tryWrite(from: buffer) {
                    case .ready(let n):
                        return n
                    case .wouldBlock:
                        break
                    }

                    // 2. Slow-path: suspend on the active or shared ReactorDriver
                    let driver = try IO.Reactor.Driver.host()
                    try await driver.waitForWrite(fd: rawFd)
                }
            }

            /// Accepts an incoming connection asynchronously, suspending on `.wouldBlock`.
            ///
            /// Executes an optimistic non-blocking fast-path: if an incoming connection is already pending
            /// in the listener backlog, returns the accepted socket immediately.
            public func accept(nonBlocking: Bool = true) async throws(IO.Error) -> Net.Socket {
                while true {
                    // 1. Optimistic fast-path: attempt inline non-blocking accept
                    switch try tryAccept(nonBlocking: nonBlocking) {
                    case .ready(let client):
                        return client
                    case .wouldBlock:
                        break
                    }

                    // 2. Slow-path: suspend on the active or shared ReactorDriver
                    let driver = try IO.Reactor.Driver.host()
                    try await driver.waitForRead(fd: rawFd)
                }
            }

            /// Accepts an incoming connection asynchronously with its peer address, suspending on `.wouldBlock`.
            public func acceptWithAddress(nonBlocking: Bool = true) async throws(IO.Error) -> Net.Socket.Accepted {
                while true {
                    // 1. Optimistic fast-path: attempt inline non-blocking accept
                    switch try tryAcceptWithAddress(nonBlocking: nonBlocking) {
                    case .ready(let res):
                        return res
                    case .wouldBlock:
                        break
                    }

                    // 2. Slow-path: suspend on the active or shared ReactorDriver
                    let driver = try IO.Reactor.Driver.host()
                    try await driver.waitForRead(fd: rawFd)
                }
            }

            /// Connects to a remote address asynchronously, suspending on `.wouldBlock`.
            public func connect(to address: borrowing Net.Address) async throws(IO.Error) {
                // 1. Optimistic fast-path: attempt inline connection
                switch try tryConnect(to: address) {
                case .ready:
                    return
                case .wouldBlock:
                    break
                }

                // 2. Slow-path: suspend on the active or shared ReactorDriver until writable, then check SO_ERROR
                let driver = try IO.Reactor.Driver.host()
                while true {
                    try await driver.waitForWrite(fd: rawFd)
                    if try checkConnectResult() {
                        return
                    }
                }
            }

            // MARK: - Hosted Array Conveniences

            /// Non-blocking read into a Swift standard `[UInt8]` array slice.
            public func tryRead(into array: inout [UInt8]) throws(IO.Error) -> IO.AsyncResult<Int> {
                guard !array.isEmpty else { return .ready(0) }
                var readErr: IO.Error?
                let res = array.withUnsafeMutableBufferPointer { ptr -> IO.AsyncResult<Int> in
                    var span = MutableByteSpan(MutableSpan(_unsafeElements: ptr))
                    do throws(IO.Error) {
                        return try tryRead(into: &span)
                    } catch {
                        readErr = error
                        return .ready(0)
                    }
                }
                if let readErr { throw readErr }
                return res
            }

            /// Non-blocking write from a Swift standard `[UInt8]` array slice.
            public func tryWrite(from array: [UInt8]) throws(IO.Error) -> IO.AsyncResult<Int> {
                guard !array.isEmpty else { return .ready(0) }
                var writeErr: IO.Error?
                let res = array.withUnsafeBufferPointer { ptr -> IO.AsyncResult<Int> in
                    let span = ByteSpan(Span(_unsafeElements: ptr))
                    do throws(IO.Error) {
                        return try tryWrite(from: span)
                    } catch {
                        writeErr = error
                        return .ready(0)
                    }
                }
                if let writeErr { throw writeErr }
                return res
            }

            /// Reads into a Swift standard `[UInt8]` array asynchronously.
            public func read(into array: inout [UInt8]) async throws(IO.Error) -> Int {
                while true {
                    switch try tryRead(into: &array) {
                    case .ready(let n):
                        return n
                    case .wouldBlock:
                        break
                    }

                    let driver = try IO.Reactor.Driver.host()
                    try await driver.waitForRead(fd: rawFd)
                }
            }

            /// Writes from a Swift standard `[UInt8]` array asynchronously.
            public func write(from array: [UInt8]) async throws(IO.Error) -> Int {
                while true {
                    switch try tryWrite(from: array) {
                    case .ready(let n):
                        return n
                    case .wouldBlock:
                        break
                    }

                    let driver = try IO.Reactor.Driver.host()
                    try await driver.waitForWrite(fd: rawFd)
                }
            }
        }

    #endif

#endif
