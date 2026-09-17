// Sources/Core/OS/IO/Reactor/ReactorDriver.swift

#if !Embedded
    import Synchronization

    #if canImport(Darwin)
        import Darwin
    #elseif canImport(Glibc)
        import Glibc
    #endif

    extension IO.Reactor {
        /// Internal worker context that runs on the dedicated demultiplexer thread.
        ///
        /// Decoupled from `Driver` to break the retain cycle between the background POSIX thread
        /// and the owning `Driver` instance, allowing clean automatic teardown in `deinit`.
        internal final class WorkerContext: TaskExecutor, Sendable {
            internal struct State: ~Copyable {
                var jobQueue: [UnownedJob] = []
                var registeredFds: [Int32: IO.Reactor.Interest] = [:]
                var readWakers: [Int32: UnsafeContinuation<Void, any Swift.Error>] = [:]
                var writeWakers: [Int32: UnsafeContinuation<Void, any Swift.Error>] = [:]
            }

            internal let state: Mutex<State>
            internal let isRunning: Atomic<Bool>
            internal let backend: IO.Backend
            internal let reactorFd: Int32
            internal let wakeReadFd: Int32
            internal let wakeWriteFd: Int32
            internal static let wakeToken: UInt64 = 0xFFFF_FFFF_FFFF_FFFF
            /// Reactor pthread handle as an address. Stored by the creator before the
            /// thread can run, so no synchronization beyond the store/load pair is needed.
            internal let threadSlot = Atomic<UInt>(0)
            private let joinOnce = Atomic<Bool>(false)

            init(backend: IO.Backend) throws(IO.Error) {
                self.backend = backend
                let rFd = backend.reactorCreate(1)  // CLOEXEC
                if rFd < 0 {
                    throw backend.lastError()
                }
                self.reactorFd = rFd

                var pipes: (Int32, Int32) = (-1, -1)
                var pipeErr: IO.Error?
                withUnsafeTemporaryAllocation(of: Int32.self, capacity: 2) { fds in
                    if backend.pipe(fds.baseAddress, 1 | 2) != 0 {
                        pipeErr = backend.lastError()
                        return
                    }
                    pipes = (fds[0], fds[1])
                }
                if let pipeErr {
                    _ = backend.close(rFd)
                    throw pipeErr
                }
                let (rPipe, wPipe) = pipes
                self.wakeReadFd = rPipe
                self.wakeWriteFd = wPipe

                let ctlRes = backend.reactorCtl(
                    rFd,
                    1,  // ADD
                    rPipe,
                    IO.Reactor.Interest.defaultRead.rawValue,
                    Self.wakeToken
                )
                if ctlRes != 0 {
                    _ = backend.close(rPipe)
                    _ = backend.close(wPipe)
                    _ = backend.close(rFd)
                    throw backend.lastError()
                }

                self.state = Mutex(State())
                self.isRunning = Atomic(true)
            }

            deinit {
                stop()
                _ = backend.close(wakeWriteFd)
                _ = backend.close(wakeReadFd)
                _ = backend.close(reactorFd)
            }

            func stop() {
                if isRunning.exchange(false, ordering: .relaxed) {
                    wakeLoop()
                }
            }

            /// Signals the loop to stop and blocks until the reactor thread has
            /// exited. Idempotent. `Driver.deinit` joins so backend state always
            /// outlives thread use — a detached thread could otherwise touch a
            /// deallocated (e.g. test-local VirtualIO) backend.
            func joinLoop() {
                if joinOnce.exchange(true, ordering: .acquiringAndReleasing) { return }
                stop()
                let handle = threadSlot.load(ordering: .acquiring)
                if handle != 0, let thread = Self.threadFromUInt(handle) {
                    pthread_join(thread, nil)
                }
            }

            #if canImport(Darwin)
                internal static func threadToUInt(_ thread: pthread_t) -> UInt {
                    UInt(bitPattern: thread)
                }

                internal static func threadFromUInt(_ value: UInt) -> pthread_t? {
                    pthread_t(bitPattern: value)
                }
            #elseif canImport(Glibc)
                internal static func threadToUInt(_ thread: pthread_t) -> UInt {
                    UInt(thread)
                }

                internal static func threadFromUInt(_ value: UInt) -> pthread_t? {
                    value == 0 ? nil : pthread_t(value)
                }
            #endif

            // MARK: - TaskExecutor Conformance (SE-0417)

            func asUnownedTaskExecutor() -> UnownedTaskExecutor {
                UnownedTaskExecutor(ordinary: self)
            }

            func enqueue(_ job: consuming ExecutorJob) {
                let unowned = UnownedJob(job)
                state.withLock { s in
                    s.jobQueue.append(unowned)
                }
                wakeLoop()
            }

            // MARK: - Loop & Signaling

            func wakeLoop() {
                var byte: UInt8 = 1
                _ = withUnsafeBytes(of: &byte) { ptr in
                    backend.write(wakeWriteFd, ptr.baseAddress, 1)
                }
            }

            private func drainWakePipe() {
                var drainBuf = [UInt8](repeating: 0, count: 64)
                while true {
                    let n = drainBuf.withUnsafeMutableBufferPointer { ptr in
                        backend.read(wakeReadFd, ptr.baseAddress, ptr.count)
                    }
                    if n <= 0 { break }
                }
            }

            private func drainJobs(on executor: UnownedTaskExecutor) {
                var pending: [UnownedJob] = []
                state.withLock { s in
                    if !s.jobQueue.isEmpty {
                        pending = s.jobQueue
                        s.jobQueue.removeAll(keepingCapacity: true)
                    }
                }
                for job in pending {
                    job.runSynchronously(on: executor)
                }
            }

            func runLoop() {
                let unownedExecutor = asUnownedTaskExecutor()
                let backend = self.backend
                var events = [IO.Reactor.Event](
                    repeating: IO.Reactor.Event(token: 0, flags: []),
                    count: 64
                )

                while isRunning.load(ordering: .relaxed) {
                    drainJobs(on: unownedExecutor)

                    let count = events.withUnsafeMutableBufferPointer { buf in
                        backend.reactorPoll(reactorFd, buf.baseAddress, Int32(buf.count), 50_000_000)  // 50ms
                    }

                    if count < 0 {
                        let err = backend.lastError()
                        if err == .interrupted {
                            continue
                        }
                        break
                    }

                    guard count > 0 else { continue }

                    var shouldDrainWake = false
                    for i in 0..<Int(count) {
                        if events[i].token == Self.wakeToken {
                            shouldDrainWake = true
                            break
                        }
                    }
                    if shouldDrainWake {
                        drainWakePipe()
                    }

                    var readyWakers: [UnsafeContinuation<Void, any Swift.Error>] = []
                    readyWakers.reserveCapacity(Int(count) * 2)

                    state.withLock { s in
                        for i in 0..<Int(count) {
                            let ev = events[i]

                            if ev.token == Self.wakeToken {
                                continue
                            }

                            let fd = Int32(ev.token)
                            let isHangupOrError = ev.flags.contains(.hangup) || ev.flags.contains(.error)

                            if ev.flags.contains(.readable) || isHangupOrError {
                                if let cont = s.readWakers.removeValue(forKey: fd) {
                                    readyWakers.append(cont)
                                }
                            }
                            if ev.flags.contains(.writable) || isHangupOrError {
                                if let cont = s.writeWakers.removeValue(forKey: fd) {
                                    readyWakers.append(cont)
                                }
                            }

                            // If severed or no wakers remaining, unregister from demultiplexer
                            if isHangupOrError || (s.readWakers[fd] == nil && s.writeWakers[fd] == nil) {
                                s.registeredFds.removeValue(forKey: fd)
                                _ = backend.reactorCtl(reactorFd, 3 /* DEL */, fd, 0, 0)
                            } else {
                                // One direction still waiting: rearm with MOD to avoid Linux EPOLLONESHOT masking
                                var remaining: IO.Reactor.Interest = []
                                if s.readWakers[fd] != nil { remaining.formUnion(.read) }
                                if s.writeWakers[fd] != nil { remaining.formUnion(.write) }
                                s.registeredFds[fd] = remaining
                                _ = backend.reactorCtl(
                                    reactorFd,
                                    2,  // MOD
                                    fd,
                                    remaining.union(.oneShot).rawValue,
                                    UInt64(fd)
                                )
                            }
                        }
                    }

                    for cont in readyWakers {
                        cont.resume(returning: ())
                    }
                }
            }

            // MARK: - Waker Registration & Cancellation

            func waitForRead(fd: Int32) async throws(IO.Error) {
                do {
                    try await withTaskCancellationHandler {
                        try await withUnsafeThrowingContinuation { (cont: UnsafeContinuation<Void, any Swift.Error>) in
                            let ctlRes = state.withLock { s -> Int32 in
                                s.readWakers[fd] = cont
                                let isRegistered = s.registeredFds[fd] != nil
                                var desired: IO.Reactor.Interest = [.read]
                                if s.writeWakers[fd] != nil {
                                    desired.formUnion(.write)
                                }
                                s.registeredFds[fd] = desired
                                let op: Int32 = isRegistered ? 2 /* MOD */ : 1 /* ADD */
                                return backend.reactorCtl(
                                    reactorFd,
                                    op,
                                    fd,
                                    desired.union(.oneShot).rawValue,
                                    UInt64(fd)
                                )
                            }
                            if ctlRes != 0 {
                                state.withLock { s in
                                    _ = s.readWakers.removeValue(forKey: fd)
                                    if s.writeWakers[fd] == nil {
                                        s.registeredFds.removeValue(forKey: fd)
                                    }
                                }
                                cont.resume(throwing: backend.lastError())
                            }
                        }
                    } onCancel: {
                        let cont = state.withLock { s -> UnsafeContinuation<Void, any Swift.Error>? in
                            let c = s.readWakers.removeValue(forKey: fd)
                            if s.writeWakers[fd] != nil {
                                s.registeredFds[fd] = .write
                                _ = backend.reactorCtl(
                                    reactorFd,
                                    2,  // MOD
                                    fd,
                                    IO.Reactor.Interest.defaultWrite.union(.oneShot).rawValue,
                                    UInt64(fd)
                                )
                            } else {
                                s.registeredFds.removeValue(forKey: fd)
                                _ = backend.reactorCtl(reactorFd, 3 /* DEL */, fd, 0, 0)
                            }
                            return c
                        }
                        cont?.resume(throwing: IO.Error.interrupted)
                    }
                } catch let ioErr as IO.Error {
                    throw ioErr
                } catch {
                    throw IO.Error.interrupted
                }
            }

            func waitForWrite(fd: Int32) async throws(IO.Error) {
                do {
                    try await withTaskCancellationHandler {
                        try await withUnsafeThrowingContinuation { (cont: UnsafeContinuation<Void, any Swift.Error>) in
                            let ctlRes = state.withLock { s -> Int32 in
                                s.writeWakers[fd] = cont
                                let isRegistered = s.registeredFds[fd] != nil
                                var desired: IO.Reactor.Interest = [.write]
                                if s.readWakers[fd] != nil {
                                    desired.formUnion(.read)
                                }
                                s.registeredFds[fd] = desired
                                let op: Int32 = isRegistered ? 2 /* MOD */ : 1 /* ADD */
                                return backend.reactorCtl(
                                    reactorFd,
                                    op,
                                    fd,
                                    desired.union(.oneShot).rawValue,
                                    UInt64(fd)
                                )
                            }
                            if ctlRes != 0 {
                                state.withLock { s in
                                    _ = s.writeWakers.removeValue(forKey: fd)
                                    if s.readWakers[fd] == nil {
                                        s.registeredFds.removeValue(forKey: fd)
                                    }
                                }
                                cont.resume(throwing: backend.lastError())
                            }
                        }
                    } onCancel: {
                        let cont = state.withLock { s -> UnsafeContinuation<Void, any Swift.Error>? in
                            let c = s.writeWakers.removeValue(forKey: fd)
                            if s.readWakers[fd] != nil {
                                s.registeredFds[fd] = .read
                                _ = backend.reactorCtl(
                                    reactorFd,
                                    2,  // MOD
                                    fd,
                                    IO.Reactor.Interest.defaultRead.union(.oneShot).rawValue,
                                    UInt64(fd)
                                )
                            } else {
                                s.registeredFds.removeValue(forKey: fd)
                                _ = backend.reactorCtl(reactorFd, 3 /* DEL */, fd, 0, 0)
                            }
                            return c
                        }
                        cont?.resume(throwing: IO.Error.interrupted)
                    }
                } catch let ioErr as IO.Error {
                    throw ioErr
                } catch {
                    throw IO.Error.interrupted
                }
            }
        }

        /// A dedicated thread event demultiplexer conforming to `TaskExecutor` (SE-0417).
        ///
        /// Manages an `IO.Reactor` event loop on a pinned POSIX thread, waking suspended async
        /// continuations upon descriptor readiness with zero thread hops.
        ///
        /// Synchronized via `Synchronization.Mutex` and `Atomic<Bool>`. Zero `@unchecked Sendable`,
        /// zero `nonisolated(unsafe)`, zero legacy Foundation or Dispatch dependencies.
        public final class Driver: TaskExecutor, Sendable {
            internal let context: WorkerContext
            public var backend: IO.Backend { context.backend }

            // MARK: - Lifecycle

            public init(backend: IO.Backend = FS.File.defaultBackend) throws(IO.Error) {
                let ctx = try WorkerContext(backend: backend)
                self.context = ctx
                spawnReactorThread(context: ctx)
            }

            deinit {
                context.joinLoop()
            }

            public func stop() {
                context.stop()
            }

            // MARK: - TaskExecutor Conformance (SE-0417)

            public func asUnownedTaskExecutor() -> UnownedTaskExecutor {
                context.asUnownedTaskExecutor()
            }

            public func enqueue(_ job: consuming ExecutorJob) {
                context.enqueue(job)
            }

            // MARK: - POSIX Thread Management

            private func spawnReactorThread(context: WorkerContext) {
                let unmanagedContext = Unmanaged.passRetained(context).toOpaque()
                var thread: pthread_t?

                #if canImport(Darwin)
                    let ret = pthread_create(
                        &thread, nil,
                        { ctx in
                            let worker = Unmanaged<WorkerContext>.fromOpaque(ctx).takeRetainedValue()
                            worker.runLoop()
                            return nil
                        }, unmanagedContext)
                #elseif canImport(Glibc)
                    var thr: pthread_t = 0
                    let ret = pthread_create(
                        &thr, nil,
                        { ctx in
                            let worker = Unmanaged<WorkerContext>.fromOpaque(ctx!).takeRetainedValue()
                            worker.runLoop()
                            return nil
                        }, unmanagedContext)
                    thread = thr
                #endif

                precondition(ret == 0, "pthread_create failed: \(ret)")
                // Joinable by design (no detach): Driver.deinit joins so the
                // thread can never outlive the backend it demultiplexes.
                if let thread {
                    context.threadSlot.store(WorkerContext.threadToUInt(thread), ordering: .releasing)
                }
            }

            // MARK: - Waker Registration & Cancellation

            public func waitForRead(fd: Int32) async throws(IO.Error) {
                try await context.waitForRead(fd: fd)
            }

            public func waitForWrite(fd: Int32) async throws(IO.Error) {
                try await context.waitForWrite(fd: fd)
            }

            // MARK: - Task-Local & Shared Instance

            @TaskLocal
            public static var current: Driver?

            public static let shared: Driver = {
                #if !CORE_FREESTANDING && !Embedded && !hasFeature(Embedded) && !arch(arm) && (canImport(Darwin) || (os(Linux) && canImport(Glibc)))
                    return try! Driver(backend: .host)
                #else
                    panic("IO.Reactor.Driver.shared requires host services; install an explicit task-local driver")
                #endif
            }()
        }
    }
#endif
