#if AsyncIO
    #if CORE_HAS_THREADS || ((!CORE_FREESTANDING || CORE_ENABLE_HOST_THREADS) && !Embedded && !hasFeature(Embedded) && (canImport(Darwin) || (os(Linux) && (canImport(Glibc) || canImport(Musl)))))
        #if canImport(Darwin)
            import Darwin
        #elseif os(Linux) && canImport(Glibc)
            import Glibc
        #elseif os(Linux) && canImport(Musl)
            import Musl
        #endif
    #endif

    #if !Embedded && !hasFeature(Embedded)
        internal enum NativeThread {
            #if canImport(Darwin)
                typealias Entry = @convention(c) (UnsafeMutableRawPointer) -> UnsafeMutableRawPointer?
            #else
                typealias Entry = @convention(c) (UnsafeMutableRawPointer?) -> UnsafeMutableRawPointer?
            #endif

            typealias Create = (UnsafeMutablePointer<UInt>, Entry, UnsafeMutableRawPointer) -> Int32

            static let unsupported: Int32 = -1

            static func create(
                _ handle: UnsafeMutablePointer<UInt>, entry: @escaping Entry, context: UnsafeMutableRawPointer
            ) -> Int32 {
                handle.pointee = 0
                #if CORE_HAS_THREADS || ((!CORE_FREESTANDING || CORE_ENABLE_HOST_THREADS) && (canImport(Darwin) || (os(Linux) && (canImport(Glibc) || canImport(Musl)))))
                    #if canImport(Darwin) || (os(Linux) && canImport(Musl))
                        var thread: pthread_t?
                        let error = pthread_create(&thread, nil, entry, context)
                        if error == 0, let thread {
                            handle.pointee = UInt(bitPattern: thread)
                        }
                    #elseif os(Linux) && canImport(Glibc)
                        var thread: pthread_t = 0
                        let error = pthread_create(&thread, nil, entry, context)
                        if error == 0 {
                            handle.pointee = UInt(thread)
                        }
                    #endif
                    return error
                #else
                    return unsupported
                #endif
            }

            static func createRetaining<Context: AnyObject>(
                _ context: Context,
                handle: inout UInt,
                entry: @escaping Entry,
                create: Create = Self.create
            ) -> Int32 {
                let retained = Unmanaged.passRetained(context)
                handle = 0
                let error = create(&handle, entry, retained.toOpaque())
                if error != 0 {
                    retained.release()
                    handle = 0
                }
                return error
            }

            static func join(_ handle: UInt) -> Int32 {
                #if (!CORE_FREESTANDING || CORE_ENABLE_HOST_THREADS) && !arch(arm) && (canImport(Darwin) || (os(Linux) && (canImport(Glibc) || canImport(Musl))))
                    guard handle != 0 else { return 22 }
                    #if canImport(Darwin) || (os(Linux) && canImport(Musl))
                        guard let thread = pthread_t(bitPattern: handle) else { return 22 }
                    #elseif os(Linux) && canImport(Glibc)
                        let thread = pthread_t(handle)
                    #endif
                    return pthread_join(thread, nil)
                #else
                    return unsupported
                #endif
            }

            static func detach(_ handle: UInt) -> Int32 {
                #if (!CORE_FREESTANDING || CORE_ENABLE_HOST_THREADS) && !arch(arm) && (canImport(Darwin) || (os(Linux) && (canImport(Glibc) || canImport(Musl))))
                    guard handle != 0 else { return 22 }
                    #if canImport(Darwin) || (os(Linux) && canImport(Musl))
                        guard let thread = pthread_t(bitPattern: handle) else { return 22 }
                    #elseif os(Linux) && canImport(Glibc)
                        let thread = pthread_t(handle)
                    #endif
                    return pthread_detach(thread)
                #else
                    return unsupported
                #endif
            }
        }
    #endif

#endif
