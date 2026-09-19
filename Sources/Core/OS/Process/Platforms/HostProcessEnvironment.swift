#if !Embedded

    import CoreCxx

    #if canImport(Darwin)
        import Darwin
    #elseif canImport(Glibc)
        import Glibc
    #endif

    enum HostProcessEnvironment {
        static func pathValue() -> String? {
            #if CORE_HAS_HOST_OS || (!CORE_FREESTANDING && !hasFeature(Embedded) && !Embedded && (canImport(Darwin) || (os(Linux) && canImport(Glibc))))
                getenv("PATH").map { String(cString: $0) }
            #else
                nil
            #endif
        }

        static func borrowedEnvironment() -> UnsafePointer<UnsafePointer<CChar>?>? {
            #if CORE_HAS_HOST_OS || (!CORE_FREESTANDING && !hasFeature(Embedded) && !Embedded && (canImport(Darwin) || (os(Linux) && canImport(Glibc))))
                core_get_environ()
            #else
                nil
            #endif
        }

        static func isExecutable(_ path: UnsafePointer<CChar>) -> Bool {
            #if CORE_HAS_HOST_OS || (!CORE_FREESTANDING && !hasFeature(Embedded) && !Embedded && (canImport(Darwin) || (os(Linux) && canImport(Glibc))))
                access(path, X_OK) == 0
            #else
                false
            #endif
        }
    }

#endif
