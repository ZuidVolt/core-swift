#if FS
    #if AsyncIO
        // Sources/Core/OS/FS/BlockingExecutor.swift

        #if !Embedded && !hasFeature(Embedded)
            import Synchronization

            extension FS {
                /// A dedicated thread pool executor for blocking file and disk I/O operations (SE-0417).
                ///
                /// Offloads blocking filesystem syscalls (`read`, `write`, `open`, `stat`, directory scanning)
                /// to dedicated worker threads, preventing NVMe and disk latency from starving the Swift cooperative thread pool.
                public final class BlockingExecutor: TaskExecutor, Sendable {
                    internal final class Context: @unchecked Sendable {
                        var jobs: [UnownedJob] = []
                        var isRunning: Bool = true
                        var mutex = NativeSync.makeMutexStorage()
                        var cond = NativeSync.makeConditionStorage()
                        var unownedExecutor: UnownedTaskExecutor?

                        init() {
                            let mutexError = NativeSync.initializeMutex(&mutex)
                            guard mutexError == 0 else {
                                panic("BlockingExecutor mutex initialization failed: \(mutexError)")
                            }
                            let conditionError = NativeSync.initializeCondition(&cond)
                            guard conditionError == 0 else {
                                NativeSync.destroyMutex(&mutex)
                                panic("BlockingExecutor condition initialization failed: \(conditionError)")
                            }
                        }

                        deinit {
                            NativeSync.destroyMutex(&mutex)
                            NativeSync.destroyCondition(&cond)
                        }
                    }

                    private let context: Context
                    private let threadCount: Int

                    public init(threads: Int = 4) {
                        guard threads > 0 else {
                            panic("BlockingExecutor requires at least one worker")
                        }
                        let ctx = Context()
                        self.context = ctx
                        self.threadCount = threads
                        ctx.unownedExecutor = UnownedTaskExecutor(ordinary: self)

                        for _ in 0..<threads {
                            var handle: UInt = 0
                            let error = Self.spawnWorker(context: ctx, handle: &handle)
                            guard error == 0 else {
                                shutdown()
                                panic("BlockingExecutor thread creation failed: \(error)")
                            }
                            let detachError = NativeThread.detach(handle)
                            guard detachError == 0 else {
                                shutdown()
                                _ = NativeThread.join(handle)
                                panic("BlockingExecutor thread detach failed: \(detachError)")
                            }
                        }
                    }

                    deinit {
                        shutdown()
                    }

                    public func shutdown() {
                        NativeSync.lock(&context.mutex)
                        context.isRunning = false
                        NativeSync.broadcast(&context.cond)
                        NativeSync.unlock(&context.mutex)
                    }

                    internal static func spawnWorker(
                        context: Context, handle: inout UInt, create: NativeThread.Create = NativeThread.create
                    ) -> Int32 {
                        NativeThread.createRetaining(
                            context, handle: &handle,
                            entry: { raw in
                                let pointer: UnsafeMutableRawPointer? = raw
                                let context = Unmanaged<Context>.fromOpaque(pointer!).takeRetainedValue()
                                FS.BlockingExecutor.workerLoop(context)
                                return nil
                            }, create: create)
                    }

                    private static func workerLoop(_ ctx: Context) {
                        guard let executor = ctx.unownedExecutor else { return }
                        while true {
                            var jobToRun: UnownedJob?

                            NativeSync.lock(&ctx.mutex)
                            while ctx.jobs.isEmpty, ctx.isRunning {
                                NativeSync.wait(&ctx.cond, &ctx.mutex)
                            }

                            if !ctx.jobs.isEmpty {
                                jobToRun = ctx.jobs.removeFirst()
                            } else if !ctx.isRunning {
                                NativeSync.unlock(&ctx.mutex)
                                break
                            }
                            NativeSync.unlock(&ctx.mutex)

                            if let jobToRun {
                                jobToRun.runSynchronously(on: executor)
                            }
                        }
                    }

                    // MARK: - TaskExecutor Conformance (SE-0417)

                    public func asUnownedTaskExecutor() -> UnownedTaskExecutor {
                        UnownedTaskExecutor(ordinary: self)
                    }

                    public func enqueue(_ job: consuming ExecutorJob) {
                        let unowned = UnownedJob(job)
                        NativeSync.lock(&context.mutex)
                        context.jobs.append(unowned)
                        NativeSync.signal(&context.cond)
                        NativeSync.unlock(&context.mutex)
                    }

                    public static let shared = BlockingExecutor()
                }

                /// Runs a throwing synchronous block on the shared dedicated blocking I/O executor.
                public static func withBlockingIO<R: Sendable, E: Error>(_ body: @Sendable () throws(E) -> R)
                    async throws(E)
                    -> R {
                    try await withTaskExecutorPreference(BlockingExecutor.shared) { () async throws(E) -> R in
                        try body()
                    }
                }
            }

        #endif

    #endif
#endif
