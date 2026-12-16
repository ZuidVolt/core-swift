#if AsyncIO
    #if (!CORE_FREESTANDING || CORE_ENABLE_HOST_THREADS) && !Embedded && !hasFeature(Embedded) && !arch(arm) && (canImport(Darwin) || (os(Linux) && (canImport(Glibc) || canImport(Musl))))
        #if canImport(Darwin)
            import Darwin
        #elseif os(Linux) && canImport(Glibc)
            import Glibc
        #elseif os(Linux) && canImport(Musl)
            import Musl
        #endif

        internal enum NativeSync {
            typealias MutexStorage = pthread_mutex_t
            typealias ConditionStorage = pthread_cond_t

            static func makeMutexStorage() -> MutexStorage {
                MutexStorage()
            }

            static func makeConditionStorage() -> ConditionStorage {
                ConditionStorage()
            }

            static func initializeMutex(_ mutex: UnsafeMutablePointer<MutexStorage>) -> Int32 {
                pthread_mutex_init(mutex, nil)
            }

            static func initializeCondition(_ condition: UnsafeMutablePointer<ConditionStorage>) -> Int32 {
                pthread_cond_init(condition, nil)
            }

            @discardableResult
            static func destroyMutex(_ mutex: UnsafeMutablePointer<MutexStorage>) -> Int32 {
                pthread_mutex_destroy(mutex)
            }

            @discardableResult
            static func destroyCondition(_ condition: UnsafeMutablePointer<ConditionStorage>) -> Int32 {
                pthread_cond_destroy(condition)
            }

            @discardableResult
            static func lock(_ mutex: UnsafeMutablePointer<MutexStorage>) -> Int32 {
                pthread_mutex_lock(mutex)
            }

            @discardableResult
            static func unlock(_ mutex: UnsafeMutablePointer<MutexStorage>) -> Int32 {
                pthread_mutex_unlock(mutex)
            }

            @discardableResult
            static func wait(
                _ condition: UnsafeMutablePointer<ConditionStorage>, _ mutex: UnsafeMutablePointer<MutexStorage>
            ) -> Int32 {
                pthread_cond_wait(condition, mutex)
            }

            @discardableResult
            static func signal(_ condition: UnsafeMutablePointer<ConditionStorage>) -> Int32 {
                pthread_cond_signal(condition)
            }

            @discardableResult
            static func broadcast(_ condition: UnsafeMutablePointer<ConditionStorage>) -> Int32 {
                pthread_cond_broadcast(condition)
            }
        }
    #elseif !Embedded && !hasFeature(Embedded)
        internal enum NativeSync {
            typealias MutexStorage = UInt8
            typealias ConditionStorage = UInt8

            static func makeMutexStorage() -> MutexStorage {
                MutexStorage()
            }

            static func makeConditionStorage() -> ConditionStorage {
                ConditionStorage()
            }

            static func initializeMutex(_ mutex: UnsafeMutablePointer<MutexStorage>) -> Int32 {
                NativeThread.unsupported
            }

            static func initializeCondition(_ condition: UnsafeMutablePointer<ConditionStorage>) -> Int32 {
                NativeThread.unsupported
            }

            @discardableResult
            static func destroyMutex(_ mutex: UnsafeMutablePointer<MutexStorage>) -> Int32 {
                panic("Native synchronization is unavailable")
            }

            @discardableResult
            static func destroyCondition(_ condition: UnsafeMutablePointer<ConditionStorage>) -> Int32 {
                panic("Native synchronization is unavailable")
            }

            @discardableResult
            static func lock(_ mutex: UnsafeMutablePointer<MutexStorage>) -> Int32 {
                panic("Native synchronization is unavailable")
            }

            @discardableResult
            static func unlock(_ mutex: UnsafeMutablePointer<MutexStorage>) -> Int32 {
                panic("Native synchronization is unavailable")
            }

            @discardableResult
            static func wait(
                _ condition: UnsafeMutablePointer<ConditionStorage>, _ mutex: UnsafeMutablePointer<MutexStorage>
            ) -> Int32 {
                panic("Native synchronization is unavailable")
            }

            @discardableResult
            static func signal(_ condition: UnsafeMutablePointer<ConditionStorage>) -> Int32 {
                panic("Native synchronization is unavailable")
            }

            @discardableResult
            static func broadcast(_ condition: UnsafeMutablePointer<ConditionStorage>) -> Int32 {
                panic("Native synchronization is unavailable")
            }
        }
    #endif

#endif
