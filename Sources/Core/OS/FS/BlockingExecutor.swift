// Sources/Core/OS/FS/BlockingExecutor.swift

#if !Embedded
    import Synchronization

    #if canImport(Darwin)
        import Darwin
    #elseif canImport(Glibc)
        import Glibc
    #endif

    extension FS {
        /// A dedicated thread pool executor for blocking file and disk I/O operations (SE-0417).
        ///
        /// Offloads blocking filesystem syscalls (`read`, `write`, `open`, `stat`, directory scanning)
        /// to dedicated worker threads, preventing NVMe and disk latency from starving the Swift cooperative thread pool.
        public final class BlockingExecutor: TaskExecutor, Sendable {
            private final class Context: @unchecked Sendable {
                var jobs: [UnownedJob] = []
                var isRunning: Bool = true
                var mutex = pthread_mutex_t()
                var cond = pthread_cond_t()
                var unownedExecutor: UnownedTaskExecutor?

                init() {
                    pthread_mutex_init(&mutex, nil)
                    pthread_cond_init(&cond, nil)
                }

                deinit {
                    pthread_mutex_destroy(&mutex)
                    pthread_cond_destroy(&cond)
                }
            }

            private let context: Context
            private let threadCount: Int

            public init(threads: Int = 4) {
                let ctx = Context()
                self.context = ctx
                self.threadCount = threads
                ctx.unownedExecutor = UnownedTaskExecutor(ordinary: self)

                for _ in 0..<threads {
                    let unmanagedCtx = Unmanaged.passRetained(ctx).toOpaque()
                    var thr: pthread_t?
                    #if canImport(Darwin)
                        pthread_create(
                            &thr, nil,
                            { rawCtx in
                                let c = Unmanaged<Context>.fromOpaque(rawCtx).takeRetainedValue()
                                FS.BlockingExecutor.workerLoop(c)
                                return nil
                            }, unmanagedCtx)
                    #elseif canImport(Glibc)
                        var t: pthread_t = 0
                        pthread_create(
                            &t, nil,
                            { rawCtx in
                                let c = Unmanaged<Context>.fromOpaque(rawCtx!).takeRetainedValue()
                                FS.BlockingExecutor.workerLoop(c)
                                return nil
                            }, unmanagedCtx)
                        thr = t
                    #endif
                    if let thr {
                        pthread_detach(thr)
                    }
                }
            }

            deinit {
                shutdown()
            }

            public func shutdown() {
                pthread_mutex_lock(&context.mutex)
                context.isRunning = false
                pthread_cond_broadcast(&context.cond)
                pthread_mutex_unlock(&context.mutex)
            }

            private static func workerLoop(_ ctx: Context) {
                guard let executor = ctx.unownedExecutor else { return }
                while true {
                    var jobToRun: UnownedJob?

                    pthread_mutex_lock(&ctx.mutex)
                    while ctx.jobs.isEmpty, ctx.isRunning {
                        pthread_cond_wait(&ctx.cond, &ctx.mutex)
                    }

                    if !ctx.jobs.isEmpty {
                        jobToRun = ctx.jobs.removeFirst()
                    } else if !ctx.isRunning {
                        pthread_mutex_unlock(&ctx.mutex)
                        break
                    }
                    pthread_mutex_unlock(&ctx.mutex)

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
                pthread_mutex_lock(&context.mutex)
                context.jobs.append(unowned)
                pthread_cond_signal(&context.cond)
                pthread_mutex_unlock(&context.mutex)
            }

            public static let shared = BlockingExecutor()
        }

        /// Runs a throwing synchronous block on the shared dedicated blocking I/O executor.
        public static func withBlockingIO<R: Sendable>(_ body: @Sendable () throws -> R) async throws -> R {
            try await withTaskExecutorPreference(BlockingExecutor.shared) {
                try body()
            }
        }
    }

#endif
