// Sources/Core/OS/SystemInfo.swift
//
// Zero-Foundation, cross-platform host telemetry (Darwin, Glibc, Musl) with
// `@TaskLocal` deterministic override support for VirtualIO / DST tests.

#if !Embedded
    import CoreCxx

    #if canImport(Darwin)
        import Darwin
    #elseif canImport(Glibc)
        import Glibc
    #elseif canImport(Musl)
        import Musl
    #endif

    public enum SystemInfo {
        /// Deterministic snapshot of host telemetry for testing and simulation.
        public struct Snapshot: Sendable, Equatable {
            public var cpuCoreCount: Int
            public var totalMemoryBytes: UInt64
            public var availableMemoryBytes: UInt64
            public var pageSize: Int
            public var hostname: String

            public init(
                cpuCoreCount: Int = 4,
                totalMemoryBytes: UInt64 = 4 * 1_024 * 1_024 * 1_024,
                availableMemoryBytes: UInt64 = 2 * 1_024 * 1_024 * 1_024,
                pageSize: Int = 4_096,
                hostname: String = "virtual-host"
            ) {
                self.cpuCoreCount = cpuCoreCount
                self.totalMemoryBytes = totalMemoryBytes
                self.availableMemoryBytes = availableMemoryBytes
                self.pageSize = pageSize
                self.hostname = hostname
            }
        }

        @TaskLocal
        private static var overrideSnapshot: Snapshot?

        /// Installs a deterministic `SystemInfo.Snapshot` for the synchronous scope of `body`.
        public static func withOverride<R, E: Swift.Error>(
            _ snapshot: Snapshot,
            _ body: () throws(E) -> R
        ) throws(E) -> R {
            var outcome: Result<R, E>!
            $overrideSnapshot.withValue(snapshot) {
                do throws(E) {
                    outcome = .success(try body())
                } catch {
                    outcome = .failure(error)
                }
            }
            return try outcome.get()
        }

        /// Active logical CPU cores (`sysconf(_SC_NPROCESSORS_ONLN)`).
        public static func cpuCoreCount() -> Int {
            if let snap = overrideSnapshot { return snap.cpuCoreCount }
            #if canImport(Darwin)
                let n = Darwin.sysconf(Int32(_SC_NPROCESSORS_ONLN))
                return n > 0 ? Int(n) : 1
            #elseif canImport(Glibc)
                let n = Glibc.sysconf(Int32(_SC_NPROCESSORS_ONLN))
                return n > 0 ? Int(n) : 1
            #elseif canImport(Musl)
                let n = Musl.sysconf(Int32(_SC_NPROCESSORS_ONLN))
                return n > 0 ? Int(n) : 1
            #else
                return 1
            #endif
        }

        /// System virtual memory page size in bytes.
        public static func pageSize() -> Int {
            if let snap = overrideSnapshot { return snap.pageSize }
            let sz = Int(core_page_size())
            return sz > 0 ? sz : 4_096
        }

        /// Total physical RAM in bytes.
        public static func totalMemoryBytes() -> UInt64 {
            if let snap = overrideSnapshot { return snap.totalMemoryBytes }
            #if canImport(Darwin)
                var memBytes: UInt64 = 0
                var size = MemoryLayout<UInt64>.size
                if Darwin.sysctlbyname("hw.memsize", &memBytes, &size, nil, 0) == 0 {
                    return memBytes
                }
                return 0
            #elseif canImport(Glibc)
                let pages = Glibc.sysconf(Int32(_SC_PHYS_PAGES))
                let ps = Glibc.sysconf(Int32(_SC_PAGESIZE))
                guard pages > 0, ps > 0 else { return 0 }
                return UInt64(pages) &* UInt64(ps)
            #elseif canImport(Musl)
                let pages = Musl.sysconf(Int32(_SC_PHYS_PAGES))
                let ps = Musl.sysconf(Int32(_SC_PAGESIZE))
                guard pages > 0, ps > 0 else { return 0 }
                return UInt64(pages) &* UInt64(ps)
            #else
                return 0
            #endif
        }

        /// Currently available physical RAM in bytes:
        /// - macOS: Mach `host_statistics64(HOST_VM_INFO64)` (`free + inactive + speculative`)
        /// - Linux/Musl: `/proc/meminfo` `MemAvailable:` (falling back to `MemFree + Buffers + Cached`)
        public static func availableMemoryBytes() -> UInt64 {
            if let snap = overrideSnapshot { return snap.availableMemoryBytes }
            let total = totalMemoryBytes()
            #if canImport(Darwin)
                var vmStats = vm_statistics64()
                var count = mach_msg_type_number_t(
                    MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size
                )
                let kr = withUnsafeMutablePointer(to: &vmStats) { ptr in
                    ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPtr in
                        host_statistics64(mach_host_self(), HOST_VM_INFO64, intPtr, &count)
                    }
                }
                guard kr == KERN_SUCCESS else { return total }
                var ps: vm_size_t = 0
                host_page_size(mach_host_self(), &ps)
                let availPages =
                    UInt64(vmStats.free_count)
                    &+ UInt64(vmStats.inactive_count)
                    &+ UInt64(vmStats.speculative_count)
                let avail = availPages &* UInt64(ps)
                return total > 0 ? min(avail, total) : avail
            #elseif os(Linux)
                #if FS
                    if let text = try? FS.readString(from: "/proc/meminfo"),
                        let parsed = parseLinuxMemAvailableBytes(from: text) {
                        return total > 0 ? min(parsed, total) : parsed
                    }
                #endif
                return total
            #else
                return total
            #endif
        }

        /// Pure parser for Linux `/proc/meminfo`, returning available RAM in bytes.
        public static func parseLinuxMemAvailableBytes(from meminfo: String) -> UInt64? {
            var memAvailableKiB: UInt64?
            var memFreeKiB: UInt64 = 0
            var buffersKiB: UInt64 = 0
            var cachedKiB: UInt64 = 0
            var foundFallback = false

            for line in meminfo.split(separator: "\n") {
                let parts = line.split { $0 == " " || $0 == "\t" }
                guard parts.count >= 2, let kb = UInt64(parts[1]) else { continue }
                switch parts[0] {
                case "MemAvailable:":
                    memAvailableKiB = kb
                case "MemFree:":
                    memFreeKiB = kb
                    foundFallback = true
                case "Buffers:":
                    buffersKiB = kb
                case "Cached:":
                    cachedKiB = kb
                default:
                    break
                }
            }
            if let avail = memAvailableKiB {
                return avail &* 1_024
            }
            if foundFallback {
                return (memFreeKiB &+ buffersKiB &+ cachedKiB) &* 1_024
            }
            return nil
        }

        /// Current POSIX hostname (`gethostname(2)`).
        public static func hostname() -> String {
            if let snap = overrideSnapshot { return snap.hostname }
            var result = ""
            withUnsafeTemporaryAllocation(of: CChar.self, capacity: 256) { buf in
                guard let base = buf.baseAddress else { return }
                #if canImport(Darwin)
                    let rc = Darwin.gethostname(base, buf.count - 1)
                #elseif canImport(Glibc)
                    let rc = Glibc.gethostname(base, buf.count - 1)
                #elseif canImport(Musl)
                    let rc = Musl.gethostname(base, buf.count - 1)
                #else
                    let rc: Int32 = -1
                #endif
                if rc == 0 {
                    base[buf.count - 1] = 0
                    result = String(cString: base)
                }
            }
            return result
        }

        /// Captures a complete `Snapshot` of current host telemetry.
        public static func current() -> Snapshot {
            Snapshot(
                cpuCoreCount: cpuCoreCount(),
                totalMemoryBytes: totalMemoryBytes(),
                availableMemoryBytes: availableMemoryBytes(),
                pageSize: pageSize(),
                hostname: hostname()
            )
        }
    }
#endif
