#if Process
    #if !Embedded

        import CoreCxx

        #if canImport(Darwin)
            import Darwin
        #elseif canImport(Glibc)
            import Glibc
        #elseif canImport(Musl)
            import Musl
        #endif

        enum HostProcessEnvironment {
            static func pathValue() -> String? {
                #if CORE_HAS_HOST_OS || (!CORE_FREESTANDING && !hasFeature(Embedded) && !Embedded && (canImport(Darwin) || (os(Linux) && (canImport(Glibc) || canImport(Musl)))))
                    getenv("PATH").map { String(cString: $0) }
                #else
                    nil
                #endif
            }

            static func borrowedEnvironment() -> UnsafePointer<UnsafePointer<CChar>?>? {
                #if CORE_HAS_HOST_OS || (!CORE_FREESTANDING && !hasFeature(Embedded) && !Embedded && (canImport(Darwin) || (os(Linux) && (canImport(Glibc) || canImport(Musl)))))
                    core_get_environ()
                #else
                    nil
                #endif
            }

            static func isExecutable(_ path: UnsafePointer<CChar>) -> Bool {
                FS.File.backend.access(path, 1) == 0
            }
        }

    #endif

#endif
