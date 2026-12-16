#if AsyncIO
    // Sources/Core/OS/IO/Reactor/ReactorDriver.swift

    #if !Embedded && !hasFeature(Embedded)
        import Synchronization

        extension IO.Reactor {
            /// Internal worker context that runs on the dedicated demultiplexer thread.
            ///
            /// Decoupled from `Driver` to break the retain cycle between the background POSIX thread
            /// and the owning `Driver` instance, allowing clean automatic teardown in `deinit`.
            internal final class WorkerContext: TaskExecutor, Sendable {
                internal struct State: ~Copyable {
                    var jobQueue: [UnownedJob] = []
                    var registeredFds: [Int32: IO.Reactor.Interest] = [:]
                    /// At most one waiter per fd per direction (enforced with
                    /// `.busy` at registration): a second slot would silently
                    /// orphan the first continuation.
                    @diagnose(
                        ExistentialType, as: ignored,
                        reason: "Heterogeneous waiters must type-erase; stdlib continuations are any Error")
                    var readWakers: [Int32: UnsafeContinuation<Void, any Swift.Error>] = [:]
                    @diagnose(
                        ExistentialType, as: ignored,
                        reason: "Heterogeneous waiters must type-erase; stdlib continuations are any Error")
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
                    if handle != 0 {
                        _ = NativeThread.join(handle)
                    }
                }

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

                @diagnose(
                    ExistentialType, as: ignored, reason: "Structured-concurrency handles fixed by stdlib API shape")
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

                        precondition(count <= Int32(events.count), "Reactor backend over-reported event count")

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

                /// Parks until `fd` is readable, then resumes exactly once.
                ///
                /// Single waiter per fd per direction: a second concurrent waiter
                /// would silently displace the first, hanging it forever with no
                /// cancellation handle able to find it. Rejected loudly with
                /// `.busy` instead. Pair a read waiter with a write waiter freely;
                /// directions are tracked independently.
                @diagnose(
                    ExistentialType, as: ignored, reason: "Structured-concurrency handles fixed by stdlib API shape")
                func waitForRead(fd: Int32) async throws(IO.Error) {
                    if Task.isCancelled {
                        throw IO.Error.interrupted
                    }
                    do {
                        try await withTaskCancellationHandler {
                            try await withUnsafeThrowingContinuation {
                                (cont: UnsafeContinuation<Void, any Swift.Error>) in
                                if Task.isCancelled {
                                    cont.resume(throwing: IO.Error.interrupted)
                                    return
                                }
                                let ctlRes: Int32? = state.withLock { s -> Int32? in
                                    if s.readWakers[fd] != nil {
                                        return nil
                                    }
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
                                switch ctlRes {
                                case .none:
                                    // Occupied by a live waiter: reject loudly
                                    // instead of displacing it into a silent hang.
                                    cont.resume(throwing: IO.Error.busy)
                                case .some(let ctl) where ctl != 0:
                                    state.withLock { s in
                                        _ = s.readWakers.removeValue(forKey: fd)
                                        if s.writeWakers[fd] == nil {
                                            s.registeredFds.removeValue(forKey: fd)
                                        }
                                    }
                                    cont.resume(throwing: backend.lastError())
                                case .some:
                                    break  // Parked; the loop or cancel will resume.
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

                /// Parks until `fd` is writable, then resumes exactly once.
                ///
                /// Single waiter per fd per direction: a second concurrent waiter
                /// would silently displace the first, hanging it forever with no
                /// cancellation handle able to find it. Rejected loudly with
                /// `.busy` instead. Pair a write waiter with a read waiter freely;
                /// directions are tracked independently.
                @diagnose(
                    ExistentialType, as: ignored, reason: "Structured-concurrency handles fixed by stdlib API shape")
                func waitForWrite(fd: Int32) async throws(IO.Error) {
                    if Task.isCancelled {
                        throw IO.Error.interrupted
                    }
                    do {
                        try await withTaskCancellationHandler {
                            try await withUnsafeThrowingContinuation {
                                (cont: UnsafeContinuation<Void, any Swift.Error>) in
                                if Task.isCancelled {
                                    cont.resume(throwing: IO.Error.interrupted)
                                    return
                                }
                                let ctlRes: Int32? = state.withLock { s -> Int32? in
                                    if s.writeWakers[fd] != nil {
                                        return nil
                                    }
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
                                switch ctlRes {
                                case .none:
                                    // Occupied by a live waiter: reject loudly
                                    // instead of displacing it into a silent hang.
                                    cont.resume(throwing: IO.Error.busy)
                                case .some(let ctl) where ctl != 0:
                                    state.withLock { s in
                                        _ = s.writeWakers.removeValue(forKey: fd)
                                        if s.readWakers[fd] == nil {
                                            s.registeredFds.removeValue(forKey: fd)
                                        }
                                    }
                                    cont.resume(throwing: backend.lastError())
                                case .some:
                                    break  // Parked; the loop or cancel will resume.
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

                public init(backend: IO.Backend = IO.Backend.defaultBackend) throws(IO.Error) {
                    let ctx = try WorkerContext(backend: backend)
                    self.context = ctx
                    let error = Self.spawnReactorThread(context: ctx)
                    guard error == 0 else {
                        throw IO.Error.fromErrno(error)
                    }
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

                internal static func spawnReactorThread(
                    context: WorkerContext, create: NativeThread.Create = NativeThread.create
                ) -> Int32 {
                    var handle: UInt = 0
                    let error = NativeThread.createRetaining(
                        context, handle: &handle,
                        entry: { raw in
                            let pointer: UnsafeMutableRawPointer? = raw
                            let worker = Unmanaged<WorkerContext>.fromOpaque(pointer!).takeRetainedValue()
                            worker.runLoop()
                            return nil
                        }, create: create)
                    // Joinable by design (no detach): Driver.deinit joins so the
                    // thread can never outlive the backend it demultiplexes.
                    if error == 0 {
                        context.threadSlot.store(handle, ordering: .releasing)
                    }
                    return error
                }

                // MARK: - Waker Registration & Cancellation

                public func waitForRead(fd: Int32) async throws(IO.Error) {
                    try await context.waitForRead(fd: fd)
                }

                public func waitForWrite(fd: Int32) async throws(IO.Error) {
                    try await context.waitForWrite(fd: fd)
                }

                /// Waits for `fd` to become readable, using the host reactor for
                /// host backends and a poll-sleep for virtual/mock backends (see
                /// `Backend.usesHostReactor`). The sleep path keeps VirtualIO and
                /// MockBackend hermetic: no host reactor thread, no fd-table
                /// collisions, deterministic 10ms wakeups.
                public static func waitForRead(fd: Int32, backend: IO.Backend) async throws(IO.Error) {
                    if backend.usesHostReactor {
                        let driver = try host()
                        try await driver.waitForRead(fd: fd)
                    } else {
                        do {
                            try await Clock.sleep(for: .milliseconds(10))
                        } catch {
                            throw IO.Error.interrupted
                        }
                    }
                }

                /// Backend-aware counterpart to `waitForWrite(fd:)`.
                public static func waitForWrite(fd: Int32, backend: IO.Backend) async throws(IO.Error) {
                    if backend.usesHostReactor {
                        let driver = try host()
                        try await driver.waitForWrite(fd: fd)
                    } else {
                        do {
                            try await Clock.sleep(for: .milliseconds(10))
                        } catch {
                            throw IO.Error.interrupted
                        }
                    }
                }

                /// Races a read-wakeup for `fd` against an absolute monotonic deadline.
                ///
                /// Returns on wakeup (the caller re-reads); past deadlines throw
                /// `.timedOut` without suspending. Cancellation — including task
                /// cancellation — maps to `.interrupted`, matching the reactor's
                /// cancel convention, so the typed-throws vocabulary stays total.
                /// Resolves the task-local driver exactly like the unbounded path.
                @diagnose(
                    ExistentialType, as: ignored, reason: "Structured-concurrency handles fixed by stdlib API shape")
                public static func waitForRead(fd: Int32, deadline: Instant) async throws(IO.Error) {
                    if Instant.now() >= deadline {
                        throw .timedOut
                    }
                    let driver = try host()
                    do {
                        try await withThrowingTaskGroup(of: Void.self) { group in
                            group.addTask {
                                do { try await driver.waitForRead(fd: fd) } catch is CancellationError {}
                            }
                            group.addTask {
                                do { try await Clock.sleep(until: deadline) } catch {
                                    throw IO.Error.interrupted
                                }
                                throw IO.Error.timedOut
                            }
                            _ = try await group.next()
                            group.cancelAll()
                        }
                    } catch let e as IO.Error where e == .timedOut {
                        throw .timedOut
                    } catch is CancellationError {
                        throw .interrupted
                    } catch let e as IO.Error {
                        throw e
                    } catch {
                        throw .ioFailure
                    }
                }

                // MARK: - Task-Local & Shared Instance

                @TaskLocal
                public static var current: Driver?

                /// Single-entry cache for the process-wide host driver below.
                /// An explicitly-typed `throws(IO.Error)` closure propagates
                /// through `Mutex.withLock` on this toolchain, so construction
                /// happens once under the lock: first-race losers block and
                /// share the winner instead of constructing a discarded spare.
                private static let hostCache = Mutex<Driver?>(nil)

                /// The active driver: task-local `current` when installed, else
                /// the cached process-wide host driver. Throwing — never traps:
                /// the old `shared` static trapped on init failure (`try!`) and
                /// panicked off-host; callers in throwing contexts write
                /// `try Driver.host()`.
                public static func host() throws(IO.Error) -> Driver {
                    #if CORE_HAS_HOST_OS || (!CORE_FREESTANDING && !hasFeature(Embedded) && !Embedded && (canImport(Darwin) || (os(Linux) && (canImport(Glibc) || canImport(Musl)))))
                        if let current { return current }
                        if let hit = hostCache.withLock({ $0 }) { return hit }
                        // swiftlint:disable:next prefer_self_in_static_references
                        return try hostCache.withLock { (cached: inout Driver?) throws(IO.Error) -> Driver in
                            if let winner = cached { return winner }
                            let fresh = try Driver(backend: .host)
                            cached = fresh
                            return fresh
                        }
                    #else
                        panic("IO.Reactor.Driver.host requires host services; install an explicit task-local driver")
                    #endif
                }
            }
        }
    #endif

#endif
