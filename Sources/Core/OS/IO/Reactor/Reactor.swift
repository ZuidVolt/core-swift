#if AsyncIO
    // Sources/Core/OS/IO/Reactor/Reactor.swift

    extension IO {
        /// An event demultiplexing engine wrapping the operating system's native event queue
        /// (`kqueue` on Darwin, `epoll` on Linux).
        ///
        /// Conforms to `~Copyable`, guaranteeing zero heap allocations, zero handle duplication,
        /// and deterministic RAII cleanup upon exiting scope.
        @frozen
        public struct Reactor: ~Copyable {
            public internal(set) var rawFd: Int32

            // MARK: - Lifecycle

            public init(raw: Int32) {
                self.rawFd = raw
            }

            deinit {
                if rawFd >= 0 {
                    _ = IO.Backend.current.close(rawFd)
                }
            }

            public mutating func release() -> Int32 {
                let fd = rawFd
                rawFd = -1
                return fd
            }

            /// Creates a new native event demultiplexer instance.
            public static func make(cloexec: Bool = true) throws(IO.Error) -> Self {
                let backend = IO.Backend.current
                let fd = backend.reactorCreate(cloexec ? 1 : 0)
                if fd < 0 {
                    throw backend.lastError()
                }
                return Self(raw: fd)
            }

            // MARK: - Descriptor Interest Control

            /// Registers interest in events on the target file descriptor.
            public func register(
                fd: Int32,
                interests: Interest = .defaultRead,
                token: UInt64
            ) throws(IO.Error) {
                let backend = IO.Backend.current
                let ret = backend.reactorCtl(rawFd, 1, fd, interests.rawValue, token)  // ADD
                if ret != 0 {
                    throw backend.lastError()
                }
            }

            /// Modifies previously registered interest on the target file descriptor.
            public func modify(
                fd: Int32,
                interests: Interest,
                token: UInt64
            ) throws(IO.Error) {
                let backend = IO.Backend.current
                let ret = backend.reactorCtl(rawFd, 2, fd, interests.rawValue, token)  // MOD
                if ret != 0 {
                    throw backend.lastError()
                }
            }

            /// Unregisters interest in events on the target file descriptor.
            public func unregister(fd: Int32) throws(IO.Error) {
                let backend = IO.Backend.current
                let ret = backend.reactorCtl(rawFd, 3, fd, 0, 0)  // DEL
                if ret != 0 {
                    throw backend.lastError()
                }
            }

            // MARK: - Socket & File Overloads

            #if Net
                public func register(
                    _ socket: borrowing Net.Socket,
                    interests: Interest = .defaultRead,
                    token: UInt64
                ) throws(IO.Error) {
                    try register(fd: socket.rawFd, interests: interests, token: token)
                }

                public func modify(
                    _ socket: borrowing Net.Socket,
                    interests: Interest,
                    token: UInt64
                ) throws(IO.Error) {
                    try modify(fd: socket.rawFd, interests: interests, token: token)
                }

                public func unregister(_ socket: borrowing Net.Socket) throws(IO.Error) {
                    try unregister(fd: socket.rawFd)
                }
            #endif

            #if FS
                public func register(
                    _ file: borrowing FS.File,
                    interests: Interest = .defaultRead,
                    token: UInt64
                ) throws(IO.Error) {
                    try register(fd: file.rawFd, interests: interests, token: token)
                }

                public func modify(
                    _ file: borrowing FS.File,
                    interests: Interest,
                    token: UInt64
                ) throws(IO.Error) {
                    try modify(fd: file.rawFd, interests: interests, token: token)
                }

                public func unregister(_ file: borrowing FS.File) throws(IO.Error) {
                    try unregister(fd: file.rawFd)
                }
            #endif

            // MARK: - Polling Primitives

            /// Polls the reactor for readiness events into a mutable buffer pointer.
            public func poll(
                into buffer: UnsafeMutableBufferPointer<Event>,
                timeout: Duration? = nil
            ) throws(IO.Error) -> Int {
                guard !buffer.isEmpty else { return 0 }
                let backend = IO.Backend.current
                let timeoutNanos: Int64 = timeout.map { max(0, $0.nanoseconds) } ?? -1
                let rawPtr = UnsafeMutableRawPointer(buffer.baseAddress!)
                let maxEvents = Int32(buffer.count)
                let count = backend.reactorPoll(rawFd, rawPtr, maxEvents, timeoutNanos)
                if count >= 0 {
                    precondition(count <= maxEvents, "Reactor backend over-reported event count")
                    return Int(count)
                }
                throw backend.lastError()
            }

            /// Embedded-friendly synchronous poll into a stack or inline `MutableSpan<Event>`.
            public func poll(
                into events: inout MutableSpan<Event>,
                timeout: Duration? = nil
            ) throws(IO.Error) -> Int {
                guard !events.isEmpty else { return 0 }
                var result: Result<Int, IO.Error> = .success(0)
                events.withUnsafeMutableBufferPointer { buf in
                    do throws(IO.Error) {
                        result = .success(try poll(into: buf, timeout: timeout))
                    } catch {
                        result = .failure(error)
                    }
                }
                switch result {
                case .success(let n): return n
                case .failure(let err): throw err
                }
            }

            #if !Embedded
                /// Synchronous poll into a standard heap-allocated Array buffer.
                public func poll(
                    into events: inout [Event],
                    timeout: Duration? = nil
                ) throws(IO.Error) -> Int {
                    guard !events.isEmpty else { return 0 }
                    var result: Result<Int, IO.Error> = .success(0)
                    events.withUnsafeMutableBufferPointer { buf in
                        do throws(IO.Error) {
                            result = .success(try poll(into: buf, timeout: timeout))
                        } catch {
                            result = .failure(error)
                        }
                    }
                    switch result {
                    case .success(let n): return n
                    case .failure(let err): throw err
                    }
                }
            #endif

            // MARK: - Swift 6.4 Explicit Result Overloads

            /// Explicit Result-returning overload for non-throwing hot polling loops.
            public func pollEvents(
                into buffer: UnsafeMutableBufferPointer<Event>,
                timeout: Duration? = nil
            ) -> Result<Int, IO.Error> {
                do throws(IO.Error) {
                    return .success(try poll(into: buffer, timeout: timeout))
                } catch {
                    return .failure(error)
                }
            }

            /// Explicit Result-returning overload for non-throwing hot polling loops.
            public func pollEvents(
                into events: inout MutableSpan<Event>,
                timeout: Duration? = nil
            ) -> Result<Int, IO.Error> {
                do throws(IO.Error) {
                    return .success(try poll(into: &events, timeout: timeout))
                } catch {
                    return .failure(error)
                }
            }
        }
    }

#endif
