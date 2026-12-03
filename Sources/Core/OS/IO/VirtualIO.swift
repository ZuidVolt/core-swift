// Sources/Core/OS/IO/VirtualIO.swift
//
// In-memory Virtual IO Backend simulating Darwin and Linux kernel I/O behaviors.
// Enables testing cross-platform descriptor logic, error recovery, partial I/O,
// and property-based test cases without real filesystem I/O strain or platform compilation dependencies.

#if !Embedded
    import CoreCxx
    import Synchronization

    public final class VirtualIO: @unchecked Sendable {
        public enum SimulatedPlatform: Sendable, Equatable {
            case darwin
            case linux
        }

        public final class VirtualFile: @unchecked Sendable {
            public var data: [UInt8]
            public var permissions: FS.Permissions
            public var mtimeNanos: Int64
            public var isLocked: Bool
            public var lockOp: Int32
            public var isPipe: Bool
            public var pipeBuffer: [UInt8]
            public var isWriteClosed: Bool
            /// Set when the last read end closes: later writes fail with
            /// EPIPE, like a real pipe with no readers.
            public var isReadClosed: Bool
            /// Open pipe ends sharing this file. Duplicated ends count
            /// separately, so closing one end (e.g. after dup2 in spawn)
            /// does not fake EOF/EPIPE while siblings stay open — matching
            /// kernel reference counting.
            public var openReadEnds: Int
            public var openWriteEnds: Int

            public init(
                data: [UInt8] = [],
                permissions: FS.Permissions = .defaultFile,
                mtimeNanos: Int64 = 1_700_000_000_000_000_000,
                isPipe: Bool = false
            ) {
                self.data = data
                self.permissions = permissions
                self.mtimeNanos = mtimeNanos
                self.isLocked = false
                self.lockOp = 0
                self.isPipe = isPipe
                self.pipeBuffer = []
                self.isWriteClosed = false
                self.isReadClosed = false
                self.openReadEnds = 0
                self.openWriteEnds = 0
            }
        }

        public struct DescriptorEntry: @unchecked Sendable {
            public var file: VirtualFile
            public var offset: Int64
            public var isReadAllowed: Bool
            public var isWriteAllowed: Bool
            public var isAppend: Bool
            public var isNonBlocking: Bool
            public var isPipeReadEnd: Bool
            public var isPipeWriteEnd: Bool
            public var path: String?
            public var isDirectory: Bool

            public init(
                file: VirtualFile,
                offset: Int64,
                isReadAllowed: Bool,
                isWriteAllowed: Bool,
                isAppend: Bool,
                isNonBlocking: Bool,
                isPipeReadEnd: Bool,
                isPipeWriteEnd: Bool,
                path: String? = nil,
                isDirectory: Bool = false
            ) {
                self.file = file
                self.offset = offset
                self.isReadAllowed = isReadAllowed
                self.isWriteAllowed = isWriteAllowed
                self.isAppend = isAppend
                self.isNonBlocking = isNonBlocking
                self.isPipeReadEnd = isPipeReadEnd
                self.isPipeWriteEnd = isPipeWriteEnd
                self.path = path
                self.isDirectory = isDirectory
            }
        }

        public final class VirtualSocket: @unchecked Sendable {
            public var domain: Int32
            public var type: Int32
            public var protocolNumber: Int32
            public var isNonBlocking: Bool
            public var isListening: Bool
            public var backlog: Int
            public var pendingConnections: [Int32]
            public var isConnected: Bool
            public var peerFd: Int32?
            public var localAddress: [UInt8]
            public var peerAddress: [UInt8]

            public var rxBuffer: [UInt8]
            public var rxCapacity: Int
            public var isRxShutdown: Bool
            public var isTxShutdown: Bool
            public var isClosed: Bool

            public var faultNextAcceptErrno: Int32?
            public var faultNextConnectErrno: Int32?

            public init(
                domain: Int32,
                type: Int32,
                protocolNumber: Int32,
                isNonBlocking: Bool = false,
                rxCapacity: Int = 65_536
            ) {
                self.domain = domain
                self.type = type
                self.protocolNumber = protocolNumber
                self.isNonBlocking = isNonBlocking
                self.isListening = false
                self.backlog = 0
                self.pendingConnections = []
                self.isConnected = false
                self.peerFd = nil
                self.localAddress = []
                self.peerAddress = []
                self.rxBuffer = []
                self.rxCapacity = rxCapacity
                self.isRxShutdown = false
                self.isTxShutdown = false
                self.isClosed = false
                self.faultNextAcceptErrno = nil
                self.faultNextConnectErrno = nil
            }
        }

        public final class VirtualReactor: @unchecked Sendable {
            public struct Event: BitwiseCopyable {
                public var token: UInt64
                public var flags: UInt32
                public var error: Int32

                public init(token: UInt64, flags: UInt32, error: Int32) {
                    self.token = token
                    self.flags = flags
                    self.error = error
                }
            }
            public struct Interest {
                public var targetFd: Int32
                public var events: UInt32
                public var token: UInt64
                public var isDisarmed: Bool = false

                public init(targetFd: Int32, events: UInt32, token: UInt64, isDisarmed: Bool = false) {
                    self.targetFd = targetFd
                    self.events = events
                    self.token = token
                    self.isDisarmed = isDisarmed
                }
            }
            public var interests: [Int32: Interest] = [:]

            public init() {}
        }

        public enum VirtualDescriptor: @unchecked Sendable {
            case file(DescriptorEntry)
            case socket(VirtualSocket)
            case reactor(VirtualReactor)

            @inlinable
            public var asFile: DescriptorEntry? {
                get {
                    if case .file(let f) = self { return f }
                    return nil
                }
                set {
                    if let newValue { self = .file(newValue) }
                }
            }

            @inlinable
            public var asSocket: VirtualSocket? {
                if case .socket(let s) = self { return s }
                return nil
            }

            @inlinable
            public var asReactor: VirtualReactor? {
                if case .reactor(let r) = self { return r }
                return nil
            }

            @inlinable
            public var file: VirtualFile? {
                if case .file(let f) = self { return f.file }
                return nil
            }
        }

        public let platform: SimulatedPlatform
        private let errnoStorage = Atomic<Int32>(0)
        public var lastErrno: Int32 {
            get { errnoStorage.load(ordering: .relaxed) }
            set { errnoStorage.store(newValue, ordering: .relaxed) }
        }
        public var files: [String: VirtualFile] = [:]
        /// Explicitly created directories (mkdir). The file table is flat and
        /// implicit — a file at `a/b/c` does not require `a` or `a/b` here —
        /// but `rmdir` emptiness checks and `EEXIST` on re-mkdir consult both.
        /// Open-with-create stays lenient (no parent check): pre-existing test
        /// ergonomics depend on it. The asymmetry (strict mkdir, lenient
        /// create) is deliberate and documented, not an oversight.
        public var directories: Set<String> = []
        /// Virtual working directory for `getcwd` and relative-`realpath`
        /// anchoring. No `chdir` hook exists yet; tests set this directly.
        /// Defaults to `/`, matching the flat table's implicit root.
        public var currentDirectory: String = "/"
        /// Virtual terminal width in columns for `terminalWidth`. No ioctl
        /// exists virtually; tests set this directly. Defaults to 80.
        public var terminalColumns: Int = 80
        /// Fds that count as terminals for `isTerminal`. Defaults to the
        /// standard trio, matching an interactive session; tests remove
        /// entries to simulate pipes and files.
        public var terminalFds: Set<Int32> = [0, 1, 2]
        public var descriptors: [Int32: VirtualDescriptor] = [:]

        @diagnose(ReturnTypeImplicitCopy, as: ignored, reason: "Test-double state snapshot; not a hot path")
        public var sockets: [Int32: VirtualSocket] {
            stateLock.withLock { _ in
                var res: [Int32: VirtualSocket] = [:]
                for (k, v) in descriptors {
                    if case .socket(let s) = v { res[k] = s }
                }
                return res
            }
        }

        @diagnose(ReturnTypeImplicitCopy, as: ignored, reason: "Test-double state snapshot; not a hot path")
        public var reactors: [Int32: VirtualReactor] {
            stateLock.withLock { _ in
                var res: [Int32: VirtualReactor] = [:]
                for (k, v) in descriptors {
                    if case .reactor(let r) = v { res[k] = r }
                }
                return res
            }
        }

        private var nextFd: Int32 = 100

        public struct VirtualProcess: Sendable {
            public var pid: Int32
            public var exitStatus: Int32
            public var isExited: Bool
            public var terminationSignal: Int32
            public var path: String
            public var arguments: [String]
            public var environment: [String: String]
            public var stdinFd: Int32
            public var stdoutFd: Int32
            public var stderrFd: Int32

            public init(
                pid: Int32,
                exitStatus: Int32 = 0,
                isExited: Bool = true,
                terminationSignal: Int32 = 0,
                path: String = "",
                arguments: [String] = [],
                environment: [String: String] = [:],
                stdinFd: Int32 = -1,
                stdoutFd: Int32 = -1,
                stderrFd: Int32 = -1
            ) {
                self.pid = pid
                self.exitStatus = exitStatus
                self.isExited = isExited
                self.terminationSignal = terminationSignal
                self.path = path
                self.arguments = arguments
                self.environment = environment
                self.stdinFd = stdinFd
                self.stdoutFd = stdoutFd
                self.stderrFd = stderrFd
            }
        }

        public typealias VirtualProcessHandler =
            @Sendable (VirtualIO, [String], [String: String], Int32, Int32, Int32) -> Int32
        public var processes: [Int32: VirtualProcess] = [:]
        public var processHandlers: [String: VirtualProcessHandler] = [:]
        private var nextPid: Int32 = 2_000
        /// Guards `processes` and `nextPid` for hold-mode tests that finish
        /// processes from a second task while the first blocks in wait.
        private let processLock: Mutex<Void> = Mutex(())
        /// Guards all descriptor/file/socket/reactor tables, `nextFd`,
        /// `lastErrno`, and counters. Taken in the C-hook forwarders (never in
        /// the POSIX methods themselves: openat nests into open) and in short
        /// spawn regions. Lock-order rule: never acquire stateLock while
        /// holding processLock, and never call a POSIX method while holding
        /// either lock — processLock regions stay POSIX-free, spawn builtins
        /// use the locked helpers below. Direct method calls bypass this lock
        /// and remain single-threaded-test-only; concurrent access must go
        /// through a backend. `lastErrno` under concurrency is best-effort
        /// (POSIX keeps it thread-local; a shared double cannot).
        let stateLock = Mutex(())
        /// When true, spawned processes stay unexited until `finishProcess`
        /// or an untrapped signal. Configure before spawning.
        public var holdProcessesRunning = false
        /// Signals recorded but not acted on while held (except SIGKILL,
        /// which always exits). Makes teardown timing testable in memory.
        public var trappedSignals: Set<Int32> = []

        // Fault injection & instrumentation hooks
        public var faultNextReadErrno: Int32?
        public var faultNextWriteErrno: Int32?
        /// Sustained read fault: the next `remaining` reads fail with
        /// `errno`, then reads proceed normally. Unlike the one-shot
        /// `faultNextReadErrno`, this exercises retry loops over multiple
        /// failures (e.g. async capture's wouldBlock sleep-retry) and is
        /// self-bounding: it auto-expires, so a test cannot hang forever
        /// on a fault that never clears.
        public var faultRepeatedRead: (errno: Int32, remaining: Int)?
        /// Sustained write fault: the next `remaining` writes fail with
        /// `errno`, then writes proceed normally. Mirrors
        /// `faultRepeatedRead` for the input-feeder retry loop
        /// (`StandardInputWriter.write`): EINTR and wouldBlock must be
        /// retried transparently, every other errno must throw
        /// `failedToWriteToSubprocess` instead of truncating. Self-bounding:
        /// auto-expires, so a test cannot hang on a fault that never clears.
        public var faultRepeatedWrite: (errno: Int32, remaining: Int)?
        /// Opt-in pipe capacity for hermetic backpressure tests. `nil`
        /// (default) keeps writes unbounded — the standing behavior every
        /// handler-based test relies on (one-shot spawn-time handlers cannot
        /// retry, so a global cap would silently truncate them; proven by
        /// mutant). Set to bound a specific test's pipes: writes past the
        /// buffered byte count fail with `wouldBlock`, modeling a real pipe
        /// buffer and letting tests reproduce sequential-drain wedges and
        /// writer/reader interleave requirements without host syscalls.
        /// Applies to runtime writes only; staged-stdin preload bypasses it.
        public var pipeCapacity: Int?
        public var maxChunkSize: Int?
        public var readCount: Int = 0
        public var writeCount: Int = 0

        public init(platform: SimulatedPlatform = .darwin) {
            self.platform = platform
        }

        public static func darwin() -> VirtualIO {
            VirtualIO(platform: .darwin)
        }

        public static func linux() -> VirtualIO {
            VirtualIO(platform: .linux)
        }

        public var wouldBlockErrno: Int32 {
            platform == .darwin ? 35 : 11
        }

        public var connectionResetErrno: Int32 {
            platform == .darwin ? 54 : 104
        }

        public var timedOutErrno: Int32 {
            platform == .darwin ? 60 : 110
        }

        // MARK: - POSIX Implementation

        private func _openLocked(path: String, flags: Int32, mode: UInt32) -> Int32 {
            lastErrno = 0
            let isReadWrite = (flags & 2) != 0
            let isWriteOnly = (flags & 1) != 0
            let isReadOnly = !isReadWrite && !isWriteOnly

            // Platform-exact decode through the canonical table: FS.Flags
            // emits backend-appropriate bits via posixFlags(for:), so decode
            // the matching table only (never OR both tables: shared bit
            // positions would misconfigure the open).
            let bits = platform == .darwin ? FS.OpenFlagBits.darwin : FS.OpenFlagBits.linux
            let isCreate = (flags & bits.create) != 0
            let isExcl = (flags & bits.exclusive) != 0
            let isTrunc = (flags & bits.truncate) != 0
            let isAppend = (flags & bits.append) != 0
            let isNonBlock = (flags & bits.nonBlocking) != 0

            // Note: Darwin O_SYMLINK (0x200000) is not a directory marker and
            // is no longer decoded as one; only O_DIRECTORY per table counts.
            let isDirectory = (flags & bits.directory) != 0

            if isDirectory {
                let file = files[path] ?? VirtualFile(permissions: FS.Permissions(rawValue: mode))
                files[path] = file
                let fd = nextFd
                nextFd += 1
                descriptors[fd] = .file(
                    DescriptorEntry(
                        file: file,
                        offset: 0,
                        isReadAllowed: true,
                        isWriteAllowed: false,
                        isAppend: false,
                        isNonBlocking: isNonBlock,
                        isPipeReadEnd: false,
                        isPipeWriteEnd: false,
                        path: path,
                        isDirectory: true
                    ))
                return fd
            }

            if path == "/dev/null" {
                let file = files["/dev/null"] ?? VirtualFile(permissions: .defaultFile)
                files["/dev/null"] = file
                let fd = nextFd
                nextFd += 1
                descriptors[fd] = .file(
                    DescriptorEntry(
                        file: file,
                        offset: 0,
                        isReadAllowed: true,
                        isWriteAllowed: true,
                        isAppend: false,
                        isNonBlocking: isNonBlock,
                        isPipeReadEnd: false,
                        isPipeWriteEnd: false,
                        path: "/dev/null",
                        isDirectory: false
                    ))
                return fd
            }

            if let existing = files[path] {
                if isCreate, isExcl {
                    lastErrno = 17  // EEXIST
                    return -1
                }
                if isTrunc, isWriteOnly || isReadWrite {
                    existing.data.removeAll(keepingCapacity: true)
                    existing.mtimeNanos += 1_000_000
                }
                let fd = nextFd
                nextFd += 1
                descriptors[fd] = .file(
                    DescriptorEntry(
                        file: existing,
                        offset: isAppend ? Int64(existing.data.count) : 0,
                        isReadAllowed: isReadOnly || isReadWrite,
                        isWriteAllowed: isWriteOnly || isReadWrite,
                        isAppend: isAppend,
                        isNonBlocking: isNonBlock,
                        isPipeReadEnd: false,
                        isPipeWriteEnd: false,
                        path: path,
                        isDirectory: false
                    ))
                return fd
            }
            if !isCreate {
                lastErrno = 2  // ENOENT
                return -1
            }
            let newFile = VirtualFile(permissions: FS.Permissions(rawValue: mode))
            files[path] = newFile
            let fd = nextFd
            nextFd += 1
            descriptors[fd] = .file(
                DescriptorEntry(
                    file: newFile,
                    offset: 0,
                    isReadAllowed: isReadOnly || isReadWrite,
                    isWriteAllowed: isWriteOnly || isReadWrite,
                    isAppend: isAppend,
                    isNonBlocking: isNonBlock,
                    isPipeReadEnd: false,
                    isPipeWriteEnd: false,
                    path: path,
                    isDirectory: false
                ))
            return fd
        }

        public func open(path: String, flags: Int32, mode: UInt32) -> Int32 {
            stateLock.withLock { _ in
                _openLocked(path: path, flags: flags, mode: mode)
            }
        }

        public func openat(dirfd: Int32, path: String, flags: Int32, mode: UInt32) -> Int32 {
            stateLock.withLock { _ in
                lastErrno = 0
                if path.hasPrefix("/") {
                    return _openLocked(path: path, flags: flags, mode: mode)
                }
                guard case .file(let dirEntry)? = descriptors[dirfd] else {
                    lastErrno = 9  // EBADF
                    return -1
                }
                guard dirEntry.isDirectory else {
                    lastErrno = 20  // ENOTDIR
                    return -1
                }
                let basePath = dirEntry.path ?? ""
                let resolved = basePath.hasSuffix("/") ? "\(basePath)\(path)" : "\(basePath)/\(path)"
                return _openLocked(path: resolved, flags: flags, mode: mode)
            }
        }

        public func close(fd: Int32) -> Int32 {
            stateLock.withLock { _ in
                guard let desc = descriptors.removeValue(forKey: fd) else {
                    lastErrno = 9  // EBADF
                    return -1
                }
                switch desc {
                case .socket(let sock):
                    let hasOtherRefs = descriptors.values.contains {
                        if case .socket(let other) = $0 { return other === sock }
                        return false
                    }
                    if !hasOtherRefs {
                        sock.isClosed = true
                        sock.isRxShutdown = true
                        sock.isTxShutdown = true
                        if let peerFd = sock.peerFd, case .socket(let peer)? = descriptors[peerFd] {
                            peer.isRxShutdown = true
                        }
                    }
                    return 0

                case .reactor:
                    return 0

                case .file(let entry):
                    if entry.file.isPipe {
                        if entry.isPipeWriteEnd {
                            entry.file.openWriteEnds -= 1
                            if entry.file.openWriteEnds <= 0 {
                                entry.file.isWriteClosed = true
                            }
                        }
                        if entry.isPipeReadEnd {
                            entry.file.openReadEnds -= 1
                            if entry.file.openReadEnds <= 0 {
                                entry.file.isReadClosed = true
                            }
                        }
                    }
                    return 0
                }
            }
        }

        public func read(fd: Int32, buf: UnsafeMutableRawPointer?, count: Int) -> Int {
            stateLock.withLock { _ in
                readCount += 1
                if let fault = faultNextReadErrno {
                    faultNextReadErrno = nil
                    lastErrno = fault
                    return -1
                }
                if var repeated = faultRepeatedRead, repeated.remaining > 0 {
                    repeated.remaining -= 1
                    faultRepeatedRead = repeated.remaining > 0 ? repeated : nil
                    lastErrno = repeated.errno
                    return -1
                }
                guard let buf, count >= 0 else {
                    lastErrno = 9  // EBADF
                    return -1
                }
                guard let desc = descriptors[fd] else {
                    lastErrno = 9  // EBADF
                    return -1
                }
                switch desc {
                case .socket(let sock):
                    if sock.isClosed {
                        lastErrno = 9
                        return -1
                    }
                    let maxToRead = maxChunkSize.map { min(count, $0) } ?? count
                    if sock.rxBuffer.isEmpty {
                        if sock.isRxShutdown
                            || (sock.peerFd != nil && (descriptors[sock.peerFd!]?.asSocket?.isClosed ?? true))
                        {
                            return 0  // EOF
                        }
                        // Empty with the peer still open is not EOF: a blocking
                        // host read would wait for data or EOF. VirtualIO cannot
                        // suspend the thread, so report wouldBlock on blocking
                        // fds too — it composes with reactor waits and retry
                        // loops, while spurious EOF silently truncates readers.
                        lastErrno = wouldBlockErrno
                        return -1
                    }
                    let available = min(sock.rxBuffer.count, maxToRead)
                    sock.rxBuffer.withUnsafeBytes { raw in
                        buf.copyMemory(from: raw.baseAddress!, byteCount: available)
                    }
                    sock.rxBuffer.removeFirst(available)
                    return available

                case .file(var entry):
                    guard entry.isReadAllowed else {
                        lastErrno = 9  // EBADF
                        return -1
                    }

                    if entry.path == "/dev/null" {
                        return 0  // EOF
                    }

                    let maxToRead = maxChunkSize.map { min(count, $0) } ?? count

                    if entry.file.isPipe {
                        // Trickle release: a non-empty reservoir refills the
                        // buffer (up to capacity) whenever a read finds it
                        // drained, so EOF below provably means the writer is
                        // done, not merely outpaced.
                        let dripKey = ObjectIdentifier(entry.file)
                        if entry.file.pipeBuffer.isEmpty, let rest = dripReservoir[dripKey], !rest.isEmpty {
                            let quantum = min(rest.count, pipeCapacity ?? rest.count)
                            entry.file.pipeBuffer.append(contentsOf: rest.prefix(quantum))
                            let remaining = rest.dropFirst(quantum)
                            dripReservoir[dripKey] = remaining.isEmpty ? nil : Array(remaining)
                        }
                        if entry.file.pipeBuffer.isEmpty {
                            if entry.file.isWriteClosed {
                                return 0  // EOF on pipe
                            }
                            // Same contract as the socket branch above: empty
                            // with the writer open is not EOF.
                            lastErrno = wouldBlockErrno
                            return -1
                        }
                        let available = min(entry.file.pipeBuffer.count, maxToRead)
                        entry.file.pipeBuffer.withUnsafeBytes { raw in
                            buf.copyMemory(from: raw.baseAddress!, byteCount: available)
                        }
                        entry.file.pipeBuffer.removeFirst(available)
                        return available
                    }
                    let fileData = entry.file.data
                    let offset = Int(entry.offset)
                    if offset >= fileData.count {
                        return 0  // EOF
                    }
                    let available = min(fileData.count - offset, maxToRead)
                    fileData.withUnsafeBytes { raw in
                        buf.copyMemory(from: raw.baseAddress! + offset, byteCount: available)
                    }
                    entry.offset += Int64(available)
                    descriptors[fd] = .file(entry)
                    return available

                case .reactor:
                    lastErrno = 9  // EBADF
                    return -1
                }
            }
        }

        public func write(fd: Int32, buf: UnsafeRawPointer?, count: Int) -> Int {
            stateLock.withLock { _ in
                writeCount += 1
                if let fault = faultNextWriteErrno {
                    faultNextWriteErrno = nil
                    lastErrno = fault
                    return -1
                }
                if var repeated = faultRepeatedWrite, repeated.remaining > 0 {
                    repeated.remaining -= 1
                    faultRepeatedWrite = repeated.remaining > 0 ? repeated : nil
                    lastErrno = repeated.errno
                    return -1
                }
                guard let buf, count >= 0 else {
                    lastErrno = 9  // EBADF
                    return -1
                }
                guard let desc = descriptors[fd] else {
                    lastErrno = 9  // EBADF
                    return -1
                }
                switch desc {
                case .socket(let sock):
                    if sock.isClosed {
                        lastErrno = 9
                        return -1
                    }
                    if sock.isTxShutdown {
                        lastErrno = 32  // EPIPE
                        return -1
                    }
                    guard let peerFd = sock.peerFd, let peer = descriptors[peerFd]?.asSocket, !peer.isClosed,
                        !peer.isRxShutdown
                    else {
                        lastErrno = 32  // EPIPE
                        return -1
                    }
                    if peer.rxBuffer.count >= peer.rxCapacity {
                        if sock.isNonBlocking {
                            lastErrno = wouldBlockErrno
                            return -1
                        }
                    }
                    let availableSpace = max(0, peer.rxCapacity - peer.rxBuffer.count)
                    if availableSpace == 0 {
                        lastErrno = wouldBlockErrno
                        return -1
                    }
                    let maxToWrite = maxChunkSize.map { min(count, $0) } ?? count
                    let toWrite = min(maxToWrite, availableSpace)
                    let byteBuf = UnsafeRawBufferPointer(start: buf, count: toWrite)
                    peer.rxBuffer.append(contentsOf: byteBuf)
                    return toWrite

                case .file(var entry):
                    guard entry.isWriteAllowed else {
                        lastErrno = 9  // EBADF
                        return -1
                    }

                    if entry.path == "/dev/null" {
                        return count  // Absorbs writes
                    }

                    let maxToWrite = maxChunkSize.map { min(count, $0) } ?? count

                    if entry.file.isPipe {
                        if entry.file.isReadClosed {
                            lastErrno = 32  // EPIPE: no readers
                            return -1
                        }
                        // Opt-in backpressure: bound buffered bytes, report
                        // wouldBlock at capacity like a real full pipe. The
                        // default (nil) stays unbounded; see pipeCapacity.
                        let room: Int
                        if let cap = pipeCapacity {
                            room = max(0, cap - entry.file.pipeBuffer.count)
                            if room == 0 {
                                lastErrno = wouldBlockErrno
                                return -1
                            }
                        } else {
                            room = maxToWrite
                        }
                        let capped = min(maxToWrite, room)
                        let typedBuf = buf.assumingMemoryBound(to: UInt8.self)
                        for i in 0..<capped {
                            entry.file.pipeBuffer.append(typedBuf[i])
                        }
                        return capped
                    }
                    let typedBuf = buf.assumingMemoryBound(to: UInt8.self)
                    var offset = Int(entry.offset)
                    if entry.isAppend {
                        offset = entry.file.data.count
                    }

                    let requiredCapacity = offset + maxToWrite
                    if entry.file.data.count < requiredCapacity {
                        entry.file.data.append(
                            contentsOf: repeatElement(0, count: requiredCapacity - entry.file.data.count))
                    }
                    for i in 0..<maxToWrite {
                        entry.file.data[offset + i] = typedBuf[i]
                    }
                    entry.offset = Int64(offset + maxToWrite)
                    descriptors[fd] = .file(entry)
                    entry.file.mtimeNanos += 1_000_000
                    return maxToWrite

                case .reactor:
                    lastErrno = 9  // EBADF
                    return -1
                }
            }
        }

        public func pread(fd: Int32, buf: UnsafeMutableRawPointer?, count: Int, offset: Int64) -> Int {
            stateLock.withLock { _ in
                guard case .file(let entry)? = descriptors[fd], let buf, count >= 0, offset >= 0 else {
                    lastErrno = 9  // EBADF
                    return -1
                }
                guard !entry.file.isPipe else {
                    lastErrno = 29  // ESPIPE
                    return -1
                }
                guard entry.isReadAllowed else {
                    lastErrno = 9
                    return -1
                }
                let off = Int(offset)
                if off >= entry.file.data.count { return 0 }
                let available = min(entry.file.data.count - off, count)
                entry.file.data.withUnsafeBytes { raw in
                    buf.copyMemory(from: raw.baseAddress! + off, byteCount: available)
                }
                return available
            }
        }

        public func pwrite(fd: Int32, buf: UnsafeRawPointer?, count: Int, offset: Int64) -> Int {
            stateLock.withLock { _ in
                guard case .file(let entry)? = descriptors[fd], let buf, count >= 0, offset >= 0 else {
                    lastErrno = 9  // EBADF
                    return -1
                }
                guard !entry.file.isPipe else {
                    lastErrno = 29  // ESPIPE
                    return -1
                }
                guard entry.isWriteAllowed else {
                    lastErrno = 9
                    return -1
                }
                let off = Int(offset)
                let required = off + count
                if entry.file.data.count < required {
                    entry.file.data.append(contentsOf: repeatElement(0, count: required - entry.file.data.count))
                }
                let typedBuf = buf.assumingMemoryBound(to: UInt8.self)
                for i in 0..<count {
                    entry.file.data[off + i] = typedBuf[i]
                }
                entry.file.mtimeNanos += 1_000_000
                return count
            }
        }

        public func seek(fd: Int32, offset: Int64, whence: Int32) -> Int64 {
            stateLock.withLock { _ in
                guard case .file(var entry)? = descriptors[fd] else {
                    lastErrno = 9  // EBADF
                    return -1
                }
                if entry.file.isPipe {
                    lastErrno = 29  // ESPIPE
                    return -1
                }
                var newOffset: Int64 = 0
                switch whence {
                case 0:  // SEEK_SET
                    newOffset = offset
                case 1:  // SEEK_CUR
                    newOffset = entry.offset + offset
                case 2:  // SEEK_END
                    newOffset = Int64(entry.file.data.count) + offset
                default:
                    lastErrno = 22  // EINVAL
                    return -1
                }
                if newOffset < 0 {
                    lastErrno = 22  // EINVAL
                    return -1
                }
                entry.offset = newOffset
                descriptors[fd] = .file(entry)
                return newOffset
            }
        }

        public func sync(fd: Int32) -> Int32 {
            stateLock.withLock { _ in
                guard descriptors[fd] != nil else {
                    lastErrno = 9
                    return -1
                }
                return 0
            }
        }

        public func pipe(fds: UnsafeMutablePointer<Int32>?, flags: Int32) -> Int32 {
            stateLock.withLock { _ in
                guard let fds else {
                    lastErrno = 14  // EFAULT
                    return -1
                }
                let pipeFile = VirtualFile(isPipe: true)
                pipeFile.openReadEnds = 1
                pipeFile.openWriteEnds = 1
                let readFd = nextFd
                let writeFd = nextFd + 1
                nextFd += 2

                let isNonBlock = (flags & 2) != 0
                descriptors[readFd] = .file(
                    DescriptorEntry(
                        file: pipeFile,
                        offset: 0,
                        isReadAllowed: true,
                        isWriteAllowed: false,
                        isAppend: false,
                        isNonBlocking: isNonBlock,
                        isPipeReadEnd: true,
                        isPipeWriteEnd: false
                    ))
                descriptors[writeFd] = .file(
                    DescriptorEntry(
                        file: pipeFile,
                        offset: 0,
                        isReadAllowed: false,
                        isWriteAllowed: true,
                        isAppend: false,
                        isNonBlocking: isNonBlock,
                        isPipeReadEnd: false,
                        isPipeWriteEnd: true
                    ))
                fds[0] = readFd
                fds[1] = writeFd
                return 0
            }
        }

        public func flock(fd: Int32, op: Int32) -> Int32 {
            stateLock.withLock { _ in
                guard case .file(let entry)? = descriptors[fd] else {
                    lastErrno = 9
                    return -1
                }
                let isUnlock = (op & 8) != 0
                let isShared = (op & 1) != 0
                let isExclusive = (op & 2) != 0
                let isNonBlock = (op & 4) != 0

                if isUnlock {
                    entry.file.isLocked = false
                    entry.file.lockOp = 0
                    return 0
                }

                if entry.file.isLocked {
                    if isNonBlock {
                        lastErrno = wouldBlockErrno
                        return -1
                    }
                }

                entry.file.isLocked = true
                entry.file.lockOp = isShared ? 1 : (isExclusive ? 2 : 0)
                return 0
            }
        }

        public func stat(
            fd: Int32,
            size: UnsafeMutablePointer<UInt64>?,
            mode: UnsafeMutablePointer<UInt32>?,
            mtime: UnsafeMutablePointer<Int64>?
        ) -> Int32 {
            stateLock.withLock { _ in
                guard case .file(let entry)? = descriptors[fd] else {
                    lastErrno = 9
                    return -1
                }
                size?.pointee = UInt64(entry.file.data.count)
                var stMode: UInt32 = entry.file.permissions.rawValue
                if entry.file.isPipe {
                    stMode |= 0o010000  // S_IFIFO
                } else {
                    stMode |= 0o100000  // S_IFREG
                }
                mode?.pointee = stMode
                mtime?.pointee = entry.file.mtimeNanos
                return 0
            }
        }

        public func truncate(fd: Int32, length: Int64) -> Int32 {
            stateLock.withLock { _ in
                guard case .file(let entry)? = descriptors[fd], length >= 0 else {
                    lastErrno = 9
                    return -1
                }
                if entry.file.isPipe {
                    lastErrno = 22
                    return -1
                }
                let len = Int(length)
                if entry.file.data.count > len {
                    entry.file.data.removeSubrange(len..<entry.file.data.count)
                } else if entry.file.data.count < len {
                    entry.file.data.append(contentsOf: repeatElement(0, count: len - entry.file.data.count))
                }
                entry.file.mtimeNanos += 1_000_000
                return 0
            }
        }

        public func duplicate(fd: Int32) -> Int32 {
            stateLock.withLock { _ in
                guard let desc = descriptors[fd] else {
                    lastErrno = 9
                    return -1
                }
                let newFd = nextFd
                nextFd += 1
                switch desc {
                case .file(let entry):
                    if entry.file.isPipe {
                        if entry.isPipeReadEnd {
                            entry.file.openReadEnds += 1
                        }
                        if entry.isPipeWriteEnd {
                            entry.file.openWriteEnds += 1
                        }
                    }
                    descriptors[newFd] = .file(entry)
                    return newFd
                case .socket(let sock):
                    descriptors[newFd] = .socket(sock)
                    return newFd
                case .reactor(let reactor):
                    descriptors[newFd] = .reactor(reactor)
                    return newFd
                }
            }
        }

        public func isNonBlocking(fd: Int32) -> Int32 {
            stateLock.withLock { _ in
                guard let desc = descriptors[fd] else {
                    lastErrno = 9
                    return -1
                }
                switch desc {
                case .file(let entry):
                    return entry.isNonBlocking ? 1 : 0
                case .socket(let sock):
                    return sock.isNonBlocking ? 1 : 0
                case .reactor:
                    return 0
                }
            }
        }

        public func setNonBlocking(fd: Int32, enable: Int32) -> Int32 {
            stateLock.withLock { _ in
                guard let desc = descriptors[fd] else {
                    lastErrno = 9
                    return -1
                }
                switch desc {
                case .file(var entry):
                    entry.isNonBlocking = (enable != 0)
                    descriptors[fd] = .file(entry)
                    return 0
                case .socket(let sock):
                    sock.isNonBlocking = (enable != 0)
                    return 0
                case .reactor:
                    return 0
                }
            }
        }

        public func writev(fd: Int32, iovs: UnsafeRawPointer?, count: Int32) -> Int {
            guard let iovs, count > 0 else { return 0 }
            let ptr = iovs.assumingMemoryBound(to: IOVec.self)
            var totalWritten = 0
            for i in 0..<Int(count) {
                let vec = ptr[i]
                guard let base = vec.base, vec.len > 0 else { continue }
                let n = write(fd: fd, buf: base, count: vec.len)
                if n < 0 { return totalWritten > 0 ? totalWritten : -1 }
                totalWritten += n
                if n < vec.len { break }
            }
            return totalWritten
        }

        public func readv(fd: Int32, iovs: UnsafeMutableRawPointer?, count: Int32) -> Int {
            guard let iovs, count > 0 else { return 0 }
            let ptr = iovs.assumingMemoryBound(to: IOVec.self)
            var totalRead = 0
            for i in 0..<Int(count) {
                let vec = ptr[i]
                guard let base = vec.base, vec.len > 0 else { continue }
                let n = read(fd: fd, buf: base, count: vec.len)
                if n < 0 { return totalRead > 0 ? totalRead : -1 }
                totalRead += n
                if n < vec.len { break }
            }
            return totalRead
        }

        public func unlink(path: String) -> Int32 {
            stateLock.withLock { _ in
                guard files.removeValue(forKey: path) != nil else {
                    lastErrno = 2  // ENOENT
                    return -1
                }
                return 0
            }
        }

        public func rename(oldPath: String, newPath: String) -> Int32 {
            stateLock.withLock { _ in
                guard let file = files.removeValue(forKey: oldPath) else {
                    lastErrno = 2  // ENOENT
                    return -1
                }
                files[newPath] = file
                return 0
            }
        }

        /// Explicit directory creation over the flat table. Trailing slashes
        /// are stripped (except root, which always exists → EEXIST). The
        /// parent must exist explicitly, be implied by existing entries, or
        /// be `/` — mirroring host `mkdir` ENOENT instead of the table's
        /// otherwise permissive implicit directories.
        public func mkdir(path: String, permissions: UInt32 = 0o755) -> Int32 {
            stateLock.withLock { _ in
                var p = path
                while p.count > 1, p.hasSuffix("/") { p.removeLast() }
                if p.isEmpty || p == "/" || files[p] != nil || directories.contains(p) {
                    lastErrno = 17  // EEXIST
                    return -1
                }
                let parent: String = {
                    guard let slash = p.lastIndex(of: "/") else { return "" }
                    return slash == p.startIndex ? "/" : String(p[..<slash])
                }()
                let parentOK: Bool = {
                    if parent.isEmpty || parent == "/" { return true }
                    if directories.contains(parent) { return true }
                    let prefix = parent + "/"
                    return files.keys.contains { $0.hasPrefix(prefix) }
                        || directories.contains { $0.hasPrefix(prefix) }
                }()
                guard parentOK else {
                    lastErrno = 2  // ENOENT
                    return -1
                }
                directories.insert(p)
                if files[p] == nil {
                    files[p] = VirtualFile(permissions: FS.Permissions(rawValue: permissions))
                }
                return 0
            }
        }

        /// Remove an empty explicitly-created directory. Files at the path
        /// report ENOTDIR; non-empty directories report ENOTEMPTY (66 on
        /// Darwin, 39 on Linux — platform tables, never a shared constant).
        public func rmdir(path: String) -> Int32 {
            stateLock.withLock { _ in
                var p = path
                while p.count > 1, p.hasSuffix("/") { p.removeLast() }
                if files[p] != nil, !directories.contains(p) {
                    lastErrno = 20  // ENOTDIR
                    return -1
                }
                guard directories.contains(p) else {
                    lastErrno = 2  // ENOENT
                    return -1
                }
                let prefix = p == "/" ? "/" : p + "/"
                let hasChildren =
                    files.keys.contains { $0 != p && $0.hasPrefix(prefix) }
                    || directories.contains { $0 != p && $0.hasPrefix(prefix) }
                if hasChildren {
                    lastErrno = platform == .darwin ? 66 : 39  // ENOTEMPTY
                    return -1
                }
                directories.remove(p)
                if let f = files[p], f.data.isEmpty {
                    files.removeValue(forKey: p)
                }
                return 0
            }
        }

        /// Child names via prefix scan over the flat table (explicit dirs
        /// plus implied parents). Unsorted, without `.`/`..` (there are none
        /// in the table). Missing paths (no entry, no children, not root)
        /// report ENOENT; files report ENOTDIR.
        public func listdir(
            path: String,
            visitCtx: UnsafeMutableRawPointer?,
            visit: ListDirVisit?
        ) -> Int32 {
            guard let visit else {
                stateLock.withLock { _ in lastErrno = 22 }  // EINVAL
                return -1
            }
            return stateLock.withLock { _ in
                var p = path
                while p.count > 1, p.hasSuffix("/") { p.removeLast() }
                if p.isEmpty {
                    lastErrno = 2  // ENOENT
                    return -1
                }
                if files[p] != nil, !directories.contains(p) {
                    lastErrno = 20  // ENOTDIR
                    return -1
                }
                let prefix = p == "/" ? "/" : p + "/"
                var seen = Set<String>()
                var found = p == "/" || directories.contains(p)
                func emit(_ key: String) {
                    guard key.hasPrefix(prefix) else { return }
                    var rest = key.dropFirst(prefix.count)
                    if let slash = rest.firstIndex(of: "/") { rest = rest[..<slash] }
                    guard !rest.isEmpty else { return }
                    let name = String(rest)
                    if seen.insert(name).inserted {
                        found = true
                        name.withCString { visit(visitCtx, $0) }
                    }
                }
                for key in files.keys { emit(key) }
                for dir in directories { emit(dir) }
                guard found else {
                    lastErrno = 2  // ENOENT
                    return -1
                }
                return 0
            }
        }

        /// Report the virtual working directory. Always succeeds when the
        /// buffer fits (ERANGE otherwise); see `currentDirectory`.
        public func getcwd(buf: UnsafeMutableRawPointer?, count: Int) -> Int32 {
            guard let buf else { return -1 }
            return stateLock.withLock { _ in
                let bytes = Array(currentDirectory.utf8)
                guard bytes.count + 1 <= count else {
                    lastErrno = 34  // ERANGE
                    return -1
                }
                let dst = buf.assumingMemoryBound(to: UInt8.self)
                for (i, b) in bytes.enumerated() { dst[i] = b }
                dst[bytes.count] = 0
                return 0
            }
        }

        /// Lexical realpath: normalize (`.`/`..` resolved textually, relative
        /// paths anchored at `currentDirectory`), requiring the target to
        /// exist (exact entry, implied parent chain, or root) like host
        /// `realpath`. No symlinks exist in the table, so there is nothing
        /// to resolve — documented divergence, not a gap.
        public func realpath(path: String, buf: UnsafeMutableRawPointer?, count: Int) -> Int32 {
            guard let buf else { return -1 }
            return stateLock.withLock { _ in
                var p = path
                if !p.hasPrefix("/") {
                    p = currentDirectory == "/" ? "/" + p : currentDirectory + "/" + p
                }
                guard
                    let norm =
                        (p.withStringSpan { span -> String? in
                            var out = PathBuffer<4_096>()
                            guard case .success = PathSpan(span).normalize(into: &out) else { return nil }
                            return out.toPathSpan().toString()
                        }), !norm.isEmpty
                else {
                    lastErrno = 34  // ERANGE (normalization overflow)
                    return -1
                }
                let exists =
                    norm == "/" || files[norm] != nil || directories.contains(norm)
                    || files.keys.contains { $0.hasPrefix(norm == "/" ? "/" : norm + "/") }
                    || directories.contains { $0.hasPrefix(norm == "/" ? "/" : norm + "/") }
                guard exists else {
                    lastErrno = 2  // ENOENT
                    return -1
                }
                let bytes = Array(norm.utf8)
                guard bytes.count + 1 <= count else {
                    lastErrno = 34  // ERANGE
                    return -1
                }
                let dst = buf.assumingMemoryBound(to: UInt8.self)
                for (i, b) in bytes.enumerated() { dst[i] = b }
                dst[bytes.count] = 0
                return 0
            }
        }

        // MARK: - Socket Operations

        private func _socketLocked(
            domain: Int32, type: Int32, protocolNumber: Int32, nonblocking: Int32, cloexec: Int32
        ) -> Int32 {
            let fd = nextFd
            nextFd += 1
            let sock = VirtualSocket(
                domain: domain,
                type: type,
                protocolNumber: protocolNumber,
                isNonBlocking: nonblocking != 0
            )
            descriptors[fd] = .socket(sock)
            return fd
        }

        public func socket(domain: Int32, type: Int32, protocolNumber: Int32, nonblocking: Int32, cloexec: Int32)
            -> Int32
        {
            stateLock.withLock { _ in
                _socketLocked(
                    domain: domain, type: type, protocolNumber: protocolNumber, nonblocking: nonblocking,
                    cloexec: cloexec)
            }
        }

        public func socketpair(
            domain: Int32,
            type: Int32,
            protocolNumber: Int32,
            nonblocking: Int32,
            cloexec: Int32,
            fds: UnsafeMutablePointer<Int32>?
        ) -> Int32 {
            stateLock.withLock { _ in
                guard let fds else {
                    lastErrno = 14  // EFAULT
                    return -1
                }
                let fd1 = _socketLocked(
                    domain: domain, type: type, protocolNumber: protocolNumber, nonblocking: nonblocking,
                    cloexec: cloexec)
                let fd2 = _socketLocked(
                    domain: domain, type: type, protocolNumber: protocolNumber, nonblocking: nonblocking,
                    cloexec: cloexec)
                guard case .socket(let s1)? = descriptors[fd1], case .socket(let s2)? = descriptors[fd2] else {
                    lastErrno = 9
                    return -1
                }
                s1.isConnected = true
                s1.peerFd = fd2
                s2.isConnected = true
                s2.peerFd = fd1
                fds[0] = fd1
                fds[1] = fd2
                return 0
            }
        }

        public func bind(fd: Int32, addr: UnsafeRawPointer?, addrlen: UInt32) -> Int32 {
            stateLock.withLock { _ in
                guard case .socket(let sock)? = descriptors[fd], let addr, addrlen > 0 else {
                    lastErrno = 9  // EBADF
                    return -1
                }
                let addrBytes = Array(UnsafeRawBufferPointer(start: addr, count: Int(addrlen)))
                for (otherFd, otherDesc) in descriptors where otherFd != fd {
                    if case .socket(let otherSock) = otherDesc {
                        if otherSock.localAddress == addrBytes, otherSock.isListening || otherSock.isConnected {
                            lastErrno = (platform == .darwin ? 48 : 98)  // EADDRINUSE
                            return -1
                        }
                    }
                }
                sock.localAddress = addrBytes
                return 0
            }
        }

        public func listen(fd: Int32, backlog: Int32) -> Int32 {
            stateLock.withLock { _ in
                guard case .socket(let sock)? = descriptors[fd] else {
                    lastErrno = 9
                    return -1
                }
                sock.isListening = true
                sock.backlog = max(1, Int(backlog))
                return 0
            }
        }

        public func accept(
            fd: Int32,
            addr: UnsafeMutableRawPointer?,
            addrlen: UnsafeMutablePointer<UInt32>?,
            nonblocking: Int32,
            cloexec: Int32
        ) -> Int32 {
            stateLock.withLock { _ in
                guard case .socket(let listener)? = descriptors[fd], listener.isListening else {
                    lastErrno = 22  // EINVAL
                    return -1
                }
                if let fault = listener.faultNextAcceptErrno {
                    listener.faultNextAcceptErrno = nil
                    lastErrno = fault
                    return -1
                }
                if listener.pendingConnections.isEmpty {
                    lastErrno = wouldBlockErrno
                    return -1
                }
                let clientFd = listener.pendingConnections.removeFirst()
                guard case .socket(let clientSock)? = descriptors[clientFd] else {
                    lastErrno = wouldBlockErrno
                    return -1
                }
                if nonblocking != 0 {
                    clientSock.isNonBlocking = true
                }
                if let addr, let addrlen {
                    precondition(clientSock.peerAddress.count <= Int(UInt32.max))
                    let copyCount = min(Int(addrlen.pointee), clientSock.peerAddress.count)
                    if copyCount > 0 {
                        clientSock.peerAddress.withUnsafeBytes { raw in
                            addr.copyMemory(from: raw.baseAddress!, byteCount: copyCount)
                        }
                    }
                    addrlen.pointee = UInt32(clientSock.peerAddress.count)
                }
                return clientFd
            }
        }

        public func connect(fd: Int32, addr: UnsafeRawPointer?, addrlen: UInt32) -> Int32 {
            stateLock.withLock { _ in
                guard case .socket(let sock)? = descriptors[fd], let addr, addrlen > 0 else {
                    lastErrno = 9
                    return -1
                }
                if let fault = sock.faultNextConnectErrno {
                    sock.faultNextConnectErrno = nil
                    lastErrno = fault
                    return -1
                }
                let targetAddr = Array(UnsafeRawBufferPointer(start: addr, count: Int(addrlen)))
                var foundListener: (Int32, VirtualSocket)?
                for (lFd, lDesc) in descriptors {
                    if case .socket(let lSock) = lDesc, lSock.isListening, lSock.localAddress == targetAddr {
                        foundListener = (lFd, lSock)
                        break
                    }
                }
                guard let (_, listener) = foundListener else {
                    lastErrno = (platform == .darwin ? 61 : 111)  // ECONNREFUSED
                    return -1
                }
                if listener.pendingConnections.count >= listener.backlog {
                    lastErrno = (platform == .darwin ? 61 : 111)  // ECONNREFUSED (queue full)
                    return -1
                }
                let serverFd = nextFd
                nextFd += 1
                let serverSock = VirtualSocket(
                    domain: sock.domain,
                    type: sock.type,
                    protocolNumber: sock.protocolNumber,
                    isNonBlocking: false
                )
                serverSock.isConnected = true
                serverSock.peerFd = fd
                serverSock.localAddress = targetAddr
                serverSock.peerAddress = sock.localAddress

                sock.isConnected = true
                sock.peerFd = serverFd
                sock.peerAddress = targetAddr

                descriptors[serverFd] = .socket(serverSock)
                listener.pendingConnections.append(serverFd)
                return 0
            }
        }

        public func shutdown(fd: Int32, how: Int32) -> Int32 {
            stateLock.withLock { _ in
                guard case .socket(let sock)? = descriptors[fd] else {
                    lastErrno = 9
                    return -1
                }
                if how == 0 || how == 2 {
                    sock.isRxShutdown = true
                }
                if how == 1 || how == 2 {
                    sock.isTxShutdown = true
                    if let peerFd = sock.peerFd, case .socket(let peer)? = descriptors[peerFd] {
                        peer.isRxShutdown = true
                    }
                }
                return 0
            }
        }

        public func getsockname(fd: Int32, addr: UnsafeMutableRawPointer?, addrlen: UnsafeMutablePointer<UInt32>?)
            -> Int32
        {
            stateLock.withLock { _ in
                guard case .socket(let sock)? = descriptors[fd], let addr, let addrlen else {
                    lastErrno = 9
                    return -1
                }
                let copyCount = min(Int(addrlen.pointee), sock.localAddress.count)
                if copyCount > 0 {
                    sock.localAddress.withUnsafeBytes { raw in
                        addr.copyMemory(from: raw.baseAddress!, byteCount: copyCount)
                    }
                }
                addrlen.pointee = UInt32(sock.localAddress.count)
                return 0
            }
        }

        public func getpeername(fd: Int32, addr: UnsafeMutableRawPointer?, addrlen: UnsafeMutablePointer<UInt32>?)
            -> Int32
        {
            stateLock.withLock { _ in
                guard case .socket(let sock)? = descriptors[fd], let addr, let addrlen else {
                    lastErrno = 9
                    return -1
                }
                guard sock.isConnected else {
                    lastErrno = (platform == .darwin ? 57 : 107)  // ENOTCONN
                    return -1
                }
                let copyCount = min(Int(addrlen.pointee), sock.peerAddress.count)
                if copyCount > 0 {
                    sock.peerAddress.withUnsafeBytes { raw in
                        addr.copyMemory(from: raw.baseAddress!, byteCount: copyCount)
                    }
                }
                addrlen.pointee = UInt32(sock.peerAddress.count)
                return 0
            }
        }

        public func setsockopt(fd: Int32, level: Int32, optname: Int32, optval: UnsafeRawPointer?, optlen: UInt32)
            -> Int32
        {
            stateLock.withLock { _ in
                guard case .socket? = descriptors[fd] else {
                    lastErrno = 9
                    return -1
                }
                return 0
            }
        }

        public func getsockopt(
            fd: Int32, level: Int32, optname: Int32, optval: UnsafeMutableRawPointer?,
            optlen: UnsafeMutablePointer<UInt32>?
        ) -> Int32 {
            stateLock.withLock { _ in
                guard case .socket(let sock)? = descriptors[fd] else {
                    lastErrno = 9
                    return -1
                }
                let expectedLevel: Int32 = platform == .darwin ? 0xFFFF : 1
                let expectedErrorOpt: Int32 = platform == .darwin ? 0x1007 : 4
                if level != expectedLevel {
                    lastErrno = 92  // ENOPROTOOPT
                    return -1
                }
                if optname == expectedErrorOpt {
                    if let optval, let optlen, optlen.pointee >= 4 {
                        let errVal: Int32 = sock.faultNextConnectErrno ?? 0
                        sock.faultNextConnectErrno = nil
                        UnsafeMutableRawPointer(optval).storeBytes(of: errVal, as: Int32.self)
                        optlen.pointee = 4
                        return 0
                    }
                }
                return 0
            }
        }

        // MARK: - Reactor Operations

        public func reactorCreate(cloexec: Int32) -> Int32 {
            stateLock.withLock { _ in
                let fd = nextFd
                nextFd += 1
                descriptors[fd] = .reactor(VirtualReactor())
                return fd
            }
        }

        public func reactorCtl(reactorFd: Int32, op: Int32, targetFd: Int32, interests: UInt32, token: UInt64) -> Int32
        {
            stateLock.withLock { _ in
                guard case .reactor(let reactor)? = descriptors[reactorFd] else {
                    lastErrno = 9
                    return -1
                }
                if platform == .linux {
                    if op == 1 {  // ADD
                        if reactor.interests[targetFd] != nil {
                            lastErrno = 17  // EEXIST
                            return -1
                        }
                    } else if op == 2 {  // MOD
                        if reactor.interests[targetFd] == nil {
                            lastErrno = 2  // ENOENT
                            return -1
                        }
                    }
                }
                if op == 3 {  // DEL
                    reactor.interests.removeValue(forKey: targetFd)
                    return 0
                }
                reactor.interests[targetFd] = VirtualReactor.Interest(
                    targetFd: targetFd, events: interests, token: token, isDisarmed: false
                )
                return 0
            }
        }

        public func reactorPoll(
            reactorFd: Int32, events: UnsafeMutableRawPointer?, maxEvents: Int32, timeoutNanos: Int64
        )
            -> Int32
        {
            // Compute under the lock; the bounded sleep below runs unlocked so
            // background poll loops never serialize all backend traffic.
            let triggered: Int32 = stateLock.withLock { _ in
                guard case .reactor(let reactor)? = descriptors[reactorFd], let events, maxEvents > 0 else {
                    lastErrno = 9
                    return -1
                }
                let eventsPtr = events.assumingMemoryBound(to: VirtualReactor.Event.self)
                var triggered = 0

                for (targetFd, interest) in reactor.interests {
                    if interest.isDisarmed { continue }
                    if triggered >= Int(maxEvents) { break }
                    var flags: UInt32 = 0
                    if let desc = descriptors[targetFd] {
                        switch desc {
                        case .socket(let sock):
                            if (interest.events & 1) != 0 {
                                if sock.isListening {
                                    if !sock.pendingConnections.isEmpty {
                                        flags |= 1
                                    }
                                } else if !sock.rxBuffer.isEmpty || sock.isRxShutdown
                                    || (sock.peerFd != nil && (descriptors[sock.peerFd!]?.asSocket?.isClosed ?? true))
                                {
                                    flags |= 1
                                }
                            }
                            if (interest.events & 2) != 0 {
                                if sock.isConnected, !sock.isTxShutdown {
                                    if let peerFd = sock.peerFd, let peer = descriptors[peerFd]?.asSocket {
                                        if peer.rxBuffer.count < peer.rxCapacity {
                                            flags |= 2
                                        }
                                    }
                                }
                            }
                            if sock.isClosed || (sock.isRxShutdown && sock.isTxShutdown) {
                                flags |= 4  // hangup
                            }
                        case .file(let entry):
                            if (interest.events & 1) != 0 {
                                if entry.isPipeReadEnd {
                                    if !entry.file.pipeBuffer.isEmpty || entry.file.isWriteClosed {
                                        flags |= 1
                                    }
                                } else {
                                    flags |= 1
                                }
                            }
                            if (interest.events & 2) != 0 {
                                if entry.isPipeWriteEnd {
                                    if entry.file.pipeBuffer.count < 65_536 {
                                        flags |= 2
                                    }
                                } else {
                                    flags |= 2
                                }
                            }
                        case .reactor:
                            break
                        }
                    }

                    if flags != 0 {
                        eventsPtr[triggered] = VirtualReactor.Event(token: interest.token, flags: flags, error: 0)
                        triggered += 1
                        if (interest.events & 8) != 0 {  // ONESHOT
                            reactor.interests[targetFd]?.isDisarmed = true
                        }
                    }
                }
                return Int32(triggered)
            }
            if triggered == 0, timeoutNanos > 0 {
                // Sleep up to timeoutNanos (capped at 10ms) to prevent busy-spinning in background reactor workers.
                let sleepNanos = min(timeoutNanos, 10_000_000)
                hostWaitNanos(sleepNanos)
            }
            return triggered
        }

        // MARK: - Process Execution

        public func processPreparation(
            inheritedEnvironment: [[UInt8]] = [],
            fallbackPathValue: String? = nil
        ) -> ProcessPreparation {
            ProcessPreparation(
                inheritedEnvironment: inheritedEnvironment,
                fallbackPathValue: fallbackPathValue
            ) { [self] path in
                let basename = path.split(separator: "/").last.map(String.init) ?? path
                return processHandlers[path] != nil || processHandlers[basename] != nil
                    || ["echo", "true", "false", "env", "cat"].contains(basename)
            }
        }

        public func registerProcessHandler(path: String, handler: @escaping VirtualProcessHandler) {
            // Explicit return selects the Void withLock overload under
            // warnings-as-errors (single-expression bodies infer generic R).
            stateLock.withLock { _ in
                processHandlers[path] = handler
                return
            }
        }

        /// Staged standard input, consumed by the next spawns of `path`.
        ///
        /// Batch/redirect stdin only: handlers run synchronously at spawn and
        /// empty pipes read EOF, so truly interactive prompt-response sessions
        /// cannot be simulated — preload the fixed input instead. The fixture
        /// persists until replaced or cleared; reads after exhaustion see EOF
        /// via the normal empty-pipe rule.
        public var stagedStdin: [String: [UInt8]] = [:]

        /// Preloads fixed stdin bytes for spawns of `path` (see `stagedStdin`).
        public func registerStdin(_ bytes: [UInt8], forPath path: String) {
            // Explicit return: see registerProcessHandler.
            stateLock.withLock { _ in
                stagedStdin[path] = bytes
                return
            }
        }

        /// Removes any staged stdin for `path`.
        public func clearStdin(forPath path: String) {
            // Explicit return: see registerProcessHandler.
            stateLock.withLock { _ in
                stagedStdin.removeValue(forKey: path)
                return
            }
        }

        /// Trickle-feed reservoir per pipe, keyed by the underlying file's
        /// identity. `stageDrip` appends; the pipe read path releases into
        /// the buffer refill-to-capacity whenever a read finds it drained.
        /// Models a writer that always has more data — pair with
        /// `pipeCapacity` for hermetic flood tests. Keyed by file, not fd:
        /// a pipe's read and write ends are different fds over one shared
        /// `VirtualFile`, and the stager only ever sees the handler's end.
        /// A non-empty reservoir suppresses EOF structurally (the writer is
        /// alive by definition); EOF needs an exhausted reservoir AND a
        /// closed write end. Stdout and stderr drip independently.
        public var dripReservoir: [ObjectIdentifier: [UInt8]] = [:]

        /// Stages trickle-feed bytes for a pipe: held in the reservoir and
        /// released into the pipe buffer as the reader drains it, instead of
        /// landing all at once like a handler write. Call from a process
        /// handler with its stdout/stderr fds to simulate a flooding child
        /// through a bounded pipe (`pipeCapacity`); without a capacity the
        /// first drained read releases everything (degenerates to preload).
        /// Runs outside lock regions (handlers are invoked unlocked), so it
        /// takes `stateLock` itself; the read path touches the dict directly
        /// under its own lock.
        public func stageDrip(_ bytes: [UInt8], to fd: Int32) {
            guard !bytes.isEmpty, fd >= 0 else { return }
            stateLock.withLock { _ in
                guard let file = descriptors[fd]?.file else { return }
                dripReservoir[ObjectIdentifier(file), default: []].append(contentsOf: bytes)
                return
            }
        }

        /// Read/write for spawn builtins: the builtins run outside any
        /// lock region, and `read`/`write` now acquire `stateLock` internally.
        func lockedWrite(fd: Int32, buf: UnsafeRawPointer?, count: Int) -> Int {
            self.write(fd: fd, buf: buf, count: count)
        }

        func lockedRead(fd: Int32, buf: UnsafeMutableRawPointer?, count: Int) -> Int {
            self.read(fd: fd, buf: buf, count: count)
        }

        public func processSpawn(
            path: String,
            argv: UnsafePointer<UnsafePointer<CChar>?>,
            envp: UnsafePointer<UnsafePointer<CChar>?>?,
            actions: UnsafeRawPointer?,
            outPid: UnsafeMutablePointer<Int32>?,
            outPidFd: UnsafeMutablePointer<Int32>?
        ) -> Int32 {
            lastErrno = 0
            var args: [String] = []
            var curArgv = argv
            while let ptr = curArgv.pointee {
                args.append(String(cString: ptr))
                curArgv += 1
            }

            var env: [String: String] = [:]
            if let envp {
                var cur = envp
                while let ptr = cur.pointee {
                    let str = String(cString: ptr)
                    if let eq = str.firstIndex(of: "=") {
                        let k = String(str[..<eq])
                        let v = String(str[str.index(after: eq)...])
                        env[k] = v
                    }
                    cur += 1
                }
            }

            let typedActions = actions?.assumingMemoryBound(to: core_spawn_file_actions_t.self)
            let stdinFd = typedActions?.pointee.stdin_fd ?? -1
            let stdoutFd = typedActions?.pointee.stdout_fd ?? -1
            let stderrFd = typedActions?.pointee.stderr_fd ?? -1

            let pid: Int32 = processLock.withLock { _ in
                let pid = nextPid
                nextPid += 1
                return pid
            }
            outPid?.pointee = pid
            outPidFd?.pointee = -1

            let basename = path.split(separator: "/").last.map(String.init) ?? path
            var exitCode: Int32 = 0

            // Staged stdin: preload the pipe buffer so the handler observes
            // batch input deterministically. Reads past exhaustion hit the
            // normal empty-pipe EOF rule.
            stateLock.withLock { _ in
                if stdinFd >= 0,
                    let fixture = stagedStdin[path] ?? stagedStdin[basename],
                    !fixture.isEmpty,
                    descriptors[stdinFd]?.file?.isPipe == true
                {
                    descriptors[stdinFd]?.file?.pipeBuffer.append(contentsOf: fixture)
                }

                // The child holds the stdin read end past finishSpawn's child-end
                // close (which only drops the parent's copy): count it so parent
                // writes do not EPIPE while the child can still read. Write-side
                // accounting is deliberately untouched — async EOF detection
                // depends on its current eager shape.
                if stdinFd >= 0, descriptors[stdinFd]?.file?.isPipe == true {
                    descriptors[stdinFd]?.file?.openReadEnds += 1
                }
            }

            // Builtins must loop on short writes: `maxChunkSize` fault injection
            // (and pipe backpressure) can return fewer bytes than requested.
            func writeAll(fd: Int32, bytes: [UInt8]) {
                bytes.withUnsafeBytes { raw in
                    guard let base = raw.baseAddress else { return }
                    var done = 0
                    while done < raw.count {
                        let n = lockedWrite(fd: fd, buf: base.advanced(by: done), count: raw.count - done)
                        if n <= 0 {
                            if n < 0, lastErrno == 4 { continue }  // EINTR retry
                            break
                        }
                        done += Int(n)
                    }
                }
            }

            let handlerToRun = stateLock.withLock { _ in processHandlers[path] ?? processHandlers[basename] }
            if let handler = handlerToRun {
                exitCode = handler(self, args, env, stdinFd, stdoutFd, stderrFd)
            } else if basename == "echo" {
                let text = args.dropFirst().joined(separator: " ") + "\n"
                if stdoutFd >= 0 {
                    writeAll(fd: stdoutFd, bytes: Array(text.utf8))
                }
                exitCode = 0
            } else if basename == "true" {
                exitCode = 0
            } else if basename == "false" {
                exitCode = 1
            } else if basename == "env" {
                var output = ""
                for (k, v) in env {
                    output += "\(k)=\(v)\n"
                }
                if stdoutFd >= 0 {
                    writeAll(fd: stdoutFd, bytes: Array(output.utf8))
                }
                exitCode = 0
            } else if basename == "cat" {
                if stdinFd >= 0, stdoutFd >= 0 {
                    var buf = [UInt8](repeating: 0, count: 4_096)
                    while true {
                        let readBytes = buf.withUnsafeMutableBytes { raw in
                            lockedRead(fd: stdinFd, buf: raw.baseAddress!, count: raw.count)
                        }
                        if readBytes <= 0 { break }
                        let chunk = Array(buf[0..<readBytes])
                        writeAll(fd: stdoutFd, bytes: chunk)
                    }
                }
                exitCode = 0
            } else if stateLock.withLock({ _ in files[path] != nil || files["/" + path] != nil }) {
                exitCode = 0
            } else {
                lastErrno = 2  // ENOENT
                return 2
            }

            processLock.withLock { _ in
                processes[pid] = VirtualProcess(
                    pid: pid,
                    exitStatus: exitCode,
                    isExited: !holdProcessesRunning,
                    terminationSignal: 0,
                    path: path,
                    arguments: args,
                    environment: env,
                    stdinFd: stdinFd,
                    stdoutFd: stdoutFd,
                    stderrFd: stderrFd
                )
            }
            return 0
        }

        public func processWaitPid(
            pid: Int32,
            pidfd: Int32,
            status: UnsafeMutablePointer<Int32>?,
            options: Int32
        ) -> Int32 {
            // Blocking poll like a real waitpid without WNOHANG: only the
            // lock is held per iteration, never across the sleep, so a second
            // task can finish the process concurrently.
            while true {
                enum Poll {
                    case pending
                    case done(Int32)
                    case missing
                }
                let poll: Poll = processLock.withLock { _ in
                    guard let entry = processes[pid] else { return .missing }
                    if !entry.isExited {
                        if (options & 1) != 0 { return .done(0) }  // WNOHANG
                        return .pending
                    }
                    if let status {
                        if entry.terminationSignal != 0 {
                            status.pointee = entry.terminationSignal & 0x7F
                        } else {
                            status.pointee = (entry.exitStatus & 0xFF) << 8
                        }
                    }
                    processes.removeValue(forKey: pid)
                    return .done(pid)
                }
                switch poll {
                case .missing:
                    lastErrno = 10  // ECHILD
                    return -1
                case .done(let code):
                    lastErrno = 0
                    return code
                case .pending:
                    hostWaitNanos(1_000_000)
                }
            }
        }

        /// Completes a held process with the given exit status. Returns false
        /// when the pid is unknown or already exited.
        @discardableResult
        public func finishProcess(pid: Int32, exitStatus: Int32 = 0) -> Bool {
            processLock.withLock { _ in
                guard var entry = processes[pid], !entry.isExited else { return false }
                entry.isExited = true
                entry.exitStatus = exitStatus
                processes[pid] = entry
                return true
            }
        }

        public func processKill(
            pid: Int32,
            pidfd: Int32,
            sig: Int32,
            flags: Int32
        ) -> Int32 {
            processLock.withLock { _ in
                guard var entry = processes[pid] else {
                    lastErrno = 3  // ESRCH
                    return -1
                }
                if sig == 0 {
                    if entry.isExited {
                        lastErrno = 3  // ESRCH
                        return -1
                    }
                    lastErrno = 0
                    return 0
                }
                // NOTE: stricter than Unix — a real kill() on an unreaped
                // zombie succeeds without changing waitpid status, but here
                // any signal overwrites the recorded exit (even on an
                // already-exited entry). Sync teardown relies on this: the
                // isPotentiallyStillAlive guard never signals dead children,
                // preserving their true status (see terminateReapsExited —
                // without the guard the status clobbers to signaled).
                entry.terminationSignal = sig
                if sig == 9 || !trappedSignals.contains(sig) {
                    entry.isExited = true
                }
                processes[pid] = entry
                lastErrno = 0
                return 0
            }
        }

        // MARK: - Backend Generation

        public func makeBackend() -> IO.Backend {
            let ctx = Unmanaged.passUnretained(self).toOpaque()
            var backend = IO.Backend(
                open: vOpen,
                close: vClose,
                read: vRead,
                write: vWrite,
                pread: vPRead,
                pwrite: vPWrite,
                seek: vSeek,
                sync: vSync,
                pipe: vPipe,
                flock: vFlock,
                stat: vStat,
                truncate: vTruncate,
                duplicate: vDuplicate,
                isNonBlocking: vIsNonBlocking,
                setNonBlocking: vSetNonBlocking,
                writev: vWritev,
                readv: vReadv,
                openat: vOpenAt,
                unlink: vUnlink,
                mkdir: vMkdir,
                rmdir: vRmdir,
                listDir: vListDir,
                getcwd: vGetcwd,
                realpath: vRealpath,
                terminalWidth: vTerminalWidth,
                isTerminal: vIsTerminal,
                rename: vRename,
                getErrno: vGetErrno,
                socket: vSocket,
                socketpair: vSocketPair,
                bind: vBind,
                listen: vListen,
                accept: vAccept,
                connect: vConnect,
                shutdown: vShutdown,
                getsockname: vGetSockName,
                getpeername: vGetPeerName,
                setsockopt: vSetSockOpt,
                getsockopt: vGetSockOpt,
                send: vSend,
                reactorCreate: vReactorCreate,
                reactorCtl: vReactorCtl,
                reactorPoll: vReactorPoll,
                processSpawn: vProcessSpawn,
                processWaitPid: vProcessWaitPid,
                processKill: vProcessKill,
                processPeekExited: vProcessPeekExited,
                platform: platform == .darwin ? .darwin : .linux,
                context: ctx
            )
            backend.owner = self
            return backend
        }
    }

    // MARK: - Global C Hook Forwarders

    private func vSelf(_ ctx: UnsafeMutableRawPointer?) -> VirtualIO {
        Unmanaged<VirtualIO>.fromOpaque(ctx!).takeUnretainedValue()
    }

    private func vOpen(ctx: UnsafeMutableRawPointer?, path: UnsafePointer<CChar>?, flags: Int32, mode: UInt32) -> Int32
    {
        guard let path else { return -1 }
        return vSelf(ctx).open(path: String(cString: path), flags: flags, mode: mode)
    }

    private func vOpenAt(
        ctx: UnsafeMutableRawPointer?, dirfd: Int32, path: UnsafePointer<CChar>?, flags: Int32, mode: UInt32
    ) -> Int32 {
        guard let path else { return -1 }
        return vSelf(ctx).openat(dirfd: dirfd, path: String(cString: path), flags: flags, mode: mode)
    }

    private func vClose(ctx: UnsafeMutableRawPointer?, fd: Int32) -> Int32 {
        vSelf(ctx).close(fd: fd)
    }

    private func vRead(ctx: UnsafeMutableRawPointer?, fd: Int32, buf: UnsafeMutableRawPointer?, count: Int) -> Int {
        vSelf(ctx).read(fd: fd, buf: buf, count: count)
    }

    private func vWrite(ctx: UnsafeMutableRawPointer?, fd: Int32, buf: UnsafeRawPointer?, count: Int) -> Int {
        vSelf(ctx).write(fd: fd, buf: buf, count: count)
    }

    private func vSend(
        ctx: UnsafeMutableRawPointer?, fd: Int32, buf: UnsafeRawPointer?, count: Int, flags: Int32
    ) -> Int {
        // Virtual fds have no real signals: flags (e.g. MSG_NOSIGNAL) are
        // accepted and ignored; EPIPE semantics come from write itself.
        _ = flags
        return vSelf(ctx).write(fd: fd, buf: buf, count: count)
    }

    private func vPRead(
        ctx: UnsafeMutableRawPointer?, fd: Int32, buf: UnsafeMutableRawPointer?, count: Int, offset: Int64
    ) -> Int {
        vSelf(ctx).pread(fd: fd, buf: buf, count: count, offset: offset)
    }

    private func vPWrite(ctx: UnsafeMutableRawPointer?, fd: Int32, buf: UnsafeRawPointer?, count: Int, offset: Int64)
        -> Int
    {
        vSelf(ctx).pwrite(fd: fd, buf: buf, count: count, offset: offset)
    }

    private func vSeek(ctx: UnsafeMutableRawPointer?, fd: Int32, offset: Int64, whence: Int32) -> Int64 {
        vSelf(ctx).seek(fd: fd, offset: offset, whence: whence)
    }

    private func vSync(ctx: UnsafeMutableRawPointer?, fd: Int32) -> Int32 {
        vSelf(ctx).sync(fd: fd)
    }

    private func vPipe(ctx: UnsafeMutableRawPointer?, fds: UnsafeMutablePointer<Int32>?, flags: Int32) -> Int32 {
        vSelf(ctx).pipe(fds: fds, flags: flags)
    }

    private func vFlock(ctx: UnsafeMutableRawPointer?, fd: Int32, op: Int32) -> Int32 {
        vSelf(ctx).flock(fd: fd, op: op)
    }

    private func vStat(
        ctx: UnsafeMutableRawPointer?,
        fd: Int32,
        size: UnsafeMutablePointer<UInt64>?,
        mode: UnsafeMutablePointer<UInt32>?,
        mtime: UnsafeMutablePointer<Int64>?
    ) -> Int32 {
        vSelf(ctx).stat(fd: fd, size: size, mode: mode, mtime: mtime)
    }

    private func vTruncate(ctx: UnsafeMutableRawPointer?, fd: Int32, length: Int64) -> Int32 {
        vSelf(ctx).truncate(fd: fd, length: length)
    }

    private func vDuplicate(ctx: UnsafeMutableRawPointer?, fd: Int32) -> Int32 {
        vSelf(ctx).duplicate(fd: fd)
    }

    private func vIsNonBlocking(ctx: UnsafeMutableRawPointer?, fd: Int32) -> Int32 {
        vSelf(ctx).isNonBlocking(fd: fd)
    }

    private func vSetNonBlocking(ctx: UnsafeMutableRawPointer?, fd: Int32, enable: Int32) -> Int32 {
        vSelf(ctx).setNonBlocking(fd: fd, enable: enable)
    }

    private func vWritev(ctx: UnsafeMutableRawPointer?, fd: Int32, iovs: UnsafeRawPointer?, count: Int32) -> Int {
        vSelf(ctx).writev(fd: fd, iovs: iovs, count: count)
    }

    private func vReadv(ctx: UnsafeMutableRawPointer?, fd: Int32, iovs: UnsafeMutableRawPointer?, count: Int32) -> Int {
        vSelf(ctx).readv(fd: fd, iovs: iovs, count: count)
    }

    private func vGetErrno(ctx: UnsafeMutableRawPointer?) -> Int32 {
        vSelf(ctx).lastErrno
    }

    private func vUnlink(ctx: UnsafeMutableRawPointer?, path: UnsafePointer<CChar>?) -> Int32 {
        guard let path else { return -1 }
        return vSelf(ctx).unlink(path: String(cString: path))
    }

    private func vRename(ctx: UnsafeMutableRawPointer?, oldPath: UnsafePointer<CChar>?, newPath: UnsafePointer<CChar>?)
        -> Int32
    {
        guard let oldPath, let newPath else { return -1 }
        return vSelf(ctx).rename(oldPath: String(cString: oldPath), newPath: String(cString: newPath))
    }

    private func vMkdir(ctx: UnsafeMutableRawPointer?, path: UnsafePointer<CChar>?, mode: UInt32) -> Int32 {
        guard let path else { return -1 }
        return vSelf(ctx).mkdir(path: String(cString: path), permissions: mode)
    }

    private func vRmdir(ctx: UnsafeMutableRawPointer?, path: UnsafePointer<CChar>?) -> Int32 {
        guard let path else { return -1 }
        return vSelf(ctx).rmdir(path: String(cString: path))
    }

    private func vListDir(
        ctx: UnsafeMutableRawPointer?,
        path: UnsafePointer<CChar>?,
        visitCtx: UnsafeMutableRawPointer?,
        visit: ListDirVisit?
    ) -> Int32 {
        guard let path, let visit else { return -1 }
        return vSelf(ctx).listdir(path: String(cString: path), visitCtx: visitCtx, visit: visit)
    }

    private func vTerminalWidth(ctx: UnsafeMutableRawPointer?) -> Int32 {
        Int32(clamping: vSelf(ctx).terminalColumns)
    }

    private func vIsTerminal(ctx: UnsafeMutableRawPointer?, fd: Int32) -> Int32 {
        vSelf(ctx).terminalFds.contains(fd) ? 1 : 0
    }

    private func vGetcwd(ctx: UnsafeMutableRawPointer?, buf: UnsafeMutableRawPointer?, count: Int) -> Int32 {
        vSelf(ctx).getcwd(buf: buf, count: count)
    }

    private func vRealpath(
        ctx: UnsafeMutableRawPointer?,
        path: UnsafePointer<CChar>?,
        buf: UnsafeMutableRawPointer?,
        count: Int
    ) -> Int32 {
        guard let path else { return -1 }
        return vSelf(ctx).realpath(path: String(cString: path), buf: buf, count: count)
    }

    private func vSocket(
        ctx: UnsafeMutableRawPointer?, domain: Int32, type: Int32, protocol: Int32, nonblocking: Int32, cloexec: Int32
    ) -> Int32 {
        vSelf(ctx).socket(
            domain: domain, type: type, protocolNumber: `protocol`, nonblocking: nonblocking, cloexec: cloexec)
    }

    private func vSocketPair(
        ctx: UnsafeMutableRawPointer?, domain: Int32, type: Int32, protocol: Int32, nonblocking: Int32, cloexec: Int32,
        fds: UnsafeMutablePointer<Int32>?
    ) -> Int32 {
        vSelf(ctx).socketpair(
            domain: domain, type: type, protocolNumber: `protocol`, nonblocking: nonblocking, cloexec: cloexec, fds: fds
        )
    }

    private func vBind(ctx: UnsafeMutableRawPointer?, fd: Int32, addr: UnsafeRawPointer?, addrlen: UInt32) -> Int32 {
        vSelf(ctx).bind(fd: fd, addr: addr, addrlen: addrlen)
    }

    private func vListen(ctx: UnsafeMutableRawPointer?, fd: Int32, backlog: Int32) -> Int32 {
        vSelf(ctx).listen(fd: fd, backlog: backlog)
    }

    private func vAccept(
        ctx: UnsafeMutableRawPointer?, fd: Int32, addr: UnsafeMutableRawPointer?,
        addrlen: UnsafeMutablePointer<UInt32>?,
        nonblocking: Int32, cloexec: Int32
    ) -> Int32 {
        vSelf(ctx).accept(fd: fd, addr: addr, addrlen: addrlen, nonblocking: nonblocking, cloexec: cloexec)
    }

    private func vConnect(ctx: UnsafeMutableRawPointer?, fd: Int32, addr: UnsafeRawPointer?, addrlen: UInt32) -> Int32 {
        vSelf(ctx).connect(fd: fd, addr: addr, addrlen: addrlen)
    }

    private func vShutdown(ctx: UnsafeMutableRawPointer?, fd: Int32, how: Int32) -> Int32 {
        vSelf(ctx).shutdown(fd: fd, how: how)
    }

    private func vGetSockName(
        ctx: UnsafeMutableRawPointer?, fd: Int32, addr: UnsafeMutableRawPointer?, addrlen: UnsafeMutablePointer<UInt32>?
    ) -> Int32 {
        vSelf(ctx).getsockname(fd: fd, addr: addr, addrlen: addrlen)
    }

    private func vGetPeerName(
        ctx: UnsafeMutableRawPointer?, fd: Int32, addr: UnsafeMutableRawPointer?, addrlen: UnsafeMutablePointer<UInt32>?
    ) -> Int32 {
        vSelf(ctx).getpeername(fd: fd, addr: addr, addrlen: addrlen)
    }

    private func vSetSockOpt(
        ctx: UnsafeMutableRawPointer?, fd: Int32, level: Int32, optname: Int32, optval: UnsafeRawPointer?,
        optlen: UInt32
    ) -> Int32 {
        vSelf(ctx).setsockopt(fd: fd, level: level, optname: optname, optval: optval, optlen: optlen)
    }

    private func vGetSockOpt(
        ctx: UnsafeMutableRawPointer?, fd: Int32, level: Int32, optname: Int32, optval: UnsafeMutableRawPointer?,
        optlen: UnsafeMutablePointer<UInt32>?
    ) -> Int32 {
        vSelf(ctx).getsockopt(fd: fd, level: level, optname: optname, optval: optval, optlen: optlen)
    }

    private func vReactorCreate(ctx: UnsafeMutableRawPointer?, cloexec: Int32) -> Int32 {
        vSelf(ctx).reactorCreate(cloexec: cloexec)
    }

    private func vReactorCtl(
        ctx: UnsafeMutableRawPointer?, reactorFd: Int32, op: Int32, targetFd: Int32, interests: UInt32, token: UInt64
    ) -> Int32 {
        vSelf(ctx).reactorCtl(reactorFd: reactorFd, op: op, targetFd: targetFd, interests: interests, token: token)
    }

    private func vReactorPoll(
        ctx: UnsafeMutableRawPointer?, reactorFd: Int32, events: UnsafeMutableRawPointer?, maxEvents: Int32,
        timeoutNanos: Int64
    ) -> Int32 {
        vSelf(ctx).reactorPoll(reactorFd: reactorFd, events: events, maxEvents: maxEvents, timeoutNanos: timeoutNanos)
    }

    private func vProcessSpawn(
        ctx: UnsafeMutableRawPointer?,
        outPid: UnsafeMutablePointer<Int32>?,
        outPidFd: UnsafeMutablePointer<Int32>?,
        path: UnsafePointer<CChar>,
        argv: UnsafePointer<UnsafePointer<CChar>?>,
        envp: UnsafePointer<UnsafePointer<CChar>?>?,
        actions: UnsafeRawPointer?
    ) -> Int32 {
        vSelf(ctx).processSpawn(
            path: String(cString: path),
            argv: argv,
            envp: envp,
            actions: actions,
            outPid: outPid,
            outPidFd: outPidFd
        )
    }

    private func vProcessWaitPid(
        ctx: UnsafeMutableRawPointer?,
        pid: Int32,
        pidfd: Int32,
        status: UnsafeMutablePointer<Int32>?,
        options: Int32
    ) -> Int32 {
        vSelf(ctx).processWaitPid(pid: pid, pidfd: pidfd, status: status, options: options)
    }

    private func vProcessKill(
        ctx: UnsafeMutableRawPointer?,
        pid: Int32,
        pidfd: Int32,
        sig: Int32,
        flags: Int32
    ) -> Int32 {
        vSelf(ctx).processKill(pid: pid, pidfd: pidfd, sig: sig, flags: flags)
    }

    private func vProcessPeekExited(
        ctx: UnsafeMutableRawPointer?,
        pid: Int32
    ) -> Int32 {
        vSelf(ctx).processKill(pid: pid, pidfd: -1, sig: 0, flags: 0) != 0 ? 1 : 0
    }

    // MARK: - Composable MockBackend

    /// A lightweight, composable mock backend enabling single-hook or multi-hook overrides with Swift closures.
    ///
    /// Wraps any base `IO.Backend` (defaults to `.host`) and intercepts only the closures
    /// provided, delegating all unconfigured operations directly to the base backend.
    public final class MockBackend: @unchecked Sendable {
        public enum FallbackMode: Sendable, Equatable {
            case delegateToBase
            case strictPanic
        }

        public var base: IO.Backend
        public var fallbackMode: FallbackMode
        public var lastErrno: Int32 = 0

        public var onOpen: ((String, Int32, UInt32) -> Int32)?
        public var onOpenat: ((Int32, String, Int32, UInt32) -> Int32)?
        public var onClose: ((Int32) -> Int32)?
        public var onRead: ((Int32, UnsafeMutableRawPointer?, Int) -> Int)?
        public var onWrite: ((Int32, UnsafeRawPointer?, Int) -> Int)?
        public var onSend: ((Int32, UnsafeRawPointer?, Int, Int32) -> Int)?
        public var onPread: ((Int32, UnsafeMutableRawPointer?, Int, Int64) -> Int)?
        public var onPwrite: ((Int32, UnsafeRawPointer?, Int, Int64) -> Int)?
        public var onSeek: ((Int32, Int64, Int32) -> Int64)?
        public var onSync: ((Int32) -> Int32)?
        public var onPipe: ((UnsafeMutablePointer<Int32>?, Int32) -> Int32)?
        public var onFlock: ((Int32, Int32) -> Int32)?
        public var onStat:
            (
                (Int32, UnsafeMutablePointer<UInt64>?, UnsafeMutablePointer<UInt32>?, UnsafeMutablePointer<Int64>?) ->
                    Int32
            )?
        public var onTruncate: ((Int32, Int64) -> Int32)?
        public var onDuplicate: ((Int32) -> Int32)?
        public var onIsNonBlocking: ((Int32) -> Int32)?
        public var onSetNonBlocking: ((Int32, Int32) -> Int32)?
        public var onWritev: ((Int32, UnsafeRawPointer?, Int32) -> Int)?
        public var onReadv: ((Int32, UnsafeMutableRawPointer?, Int32) -> Int)?
        public var onUnlink: ((String) -> Int32)?
        public var onMkdir: ((String, UInt32) -> Int32)?
        public var onRmdir: ((String) -> Int32)?
        public var onListDir: ((String) -> [String]?)?
        public var onGetcwd: (() -> String?)?
        public var onRealpath: ((String) -> String?)?
        public var onTerminalWidth: (() -> Int)?
        public var onIsTerminal: ((Int32) -> Bool)?
        public var onRename: ((String, String) -> Int32)?
        public var onSocket: ((Int32, Int32, Int32, Int32, Int32) -> Int32)?
        public var onSocketpair: ((Int32, Int32, Int32, Int32, Int32, UnsafeMutablePointer<Int32>?) -> Int32)?
        public var onBind: ((Int32, UnsafeRawPointer?, UInt32) -> Int32)?
        public var onListen: ((Int32, Int32) -> Int32)?
        public var onAccept: ((Int32, UnsafeMutableRawPointer?, UnsafeMutablePointer<UInt32>?, Int32, Int32) -> Int32)?
        public var onConnect: ((Int32, UnsafeRawPointer?, UInt32) -> Int32)?
        public var onShutdown: ((Int32, Int32) -> Int32)?
        public var onGetsockname: ((Int32, UnsafeMutableRawPointer?, UnsafeMutablePointer<UInt32>?) -> Int32)?
        public var onGetpeername: ((Int32, UnsafeMutableRawPointer?, UnsafeMutablePointer<UInt32>?) -> Int32)?
        public var onSetsockopt: ((Int32, Int32, Int32, UnsafeRawPointer?, UInt32) -> Int32)?
        public var onGetsockopt:
            ((Int32, Int32, Int32, UnsafeMutableRawPointer?, UnsafeMutablePointer<UInt32>?) -> Int32)?
        public var onReactorCreate: ((Int32) -> Int32)?
        public var onReactorCtl: ((Int32, Int32, Int32, UInt32, UInt64) -> Int32)?
        public var onReactorPoll: ((Int32, UnsafeMutableRawPointer?, Int32, Int64) -> Int32)?
        public var onProcessSpawn:
            (
                (
                    UnsafeMutablePointer<Int32>?, UnsafeMutablePointer<Int32>?, String,
                    UnsafePointer<UnsafePointer<CChar>?>, UnsafePointer<UnsafePointer<CChar>?>?, UnsafeRawPointer?
                ) -> Int32
            )?
        public var onProcessWaitPid: ((Int32, Int32, UnsafeMutablePointer<Int32>?, Int32) -> Int32)?
        public var onProcessKill: ((Int32, Int32, Int32, Int32) -> Int32)?
        public var onProcessPeekExited: ((Int32) -> Bool)?

        public init(base: IO.Backend = .host, fallbackMode: FallbackMode = .delegateToBase) {
            self.base = base
            self.fallbackMode = fallbackMode
        }

        public static func strict() -> MockBackend {
            MockBackend(fallbackMode: .strictPanic)
        }

        public func makeBackend() -> IO.Backend {
            let ctx = Unmanaged.passUnretained(self).toOpaque()
            // Every hook is installed unconditionally so the shared context always
            // addresses this MockBackend. Selectively inheriting base hooks would
            // pair a stateful base implementation (e.g. VirtualIO's vPipe, which
            // casts context to VirtualIO*) with this mock's context — a soundness
            // hole that segfaults (see ProcessFaultTests.testMockOverVirtualIODispatch).
            // Unset hooks fall back to `base` (or panic in strict mode) inside the
            // forwarders themselves.
            var backend = base.overriding(
                open: mbOpen,
                close: mbClose,
                read: mbRead,
                write: mbWrite,
                pread: mbPread,
                pwrite: mbPwrite,
                seek: mbSeek,
                sync: mbSync,
                pipe: mbPipe,
                flock: mbFlock,
                stat: mbStat,
                truncate: mbTruncate,
                duplicate: mbDuplicate,
                isNonBlocking: mbIsNonBlocking,
                setNonBlocking: mbSetNonBlocking,
                writev: mbWritev,
                readv: mbReadv,
                openat: mbOpenat,
                unlink: mbUnlink,
                mkdir: mbMkdir,
                rmdir: mbRmdir,
                listDir: mbListDir,
                getcwd: mbGetcwd,
                realpath: mbRealpath,
                terminalWidth: mbTerminalWidth,
                isTerminal: mbIsTerminal,
                rename: mbRename,
                getErrno: mbGetErrno,
                socket: mbSocket,
                socketpair: mbSocketpair,
                bind: mbBind,
                listen: mbListen,
                accept: mbAccept,
                connect: mbConnect,
                shutdown: mbShutdown,
                getsockname: mbGetsockname,
                getpeername: mbGetpeername,
                setsockopt: mbSetsockopt,
                getsockopt: mbGetSockOpt,
                send: mbSend,
                reactorCreate: mbReactorCreate,
                reactorCtl: mbReactorCtl,
                reactorPoll: mbReactorPoll,
                processSpawn: mbProcessSpawn,
                processWaitPid: mbProcessWaitPid,
                processKill: mbProcessKill,
                processPeekExited: mbProcessPeekExited,
                context: ctx
            )
            backend.owner = self
            return backend
        }
    }

    extension IO {
        public typealias Virtual = Core.VirtualIO
        public typealias VirtualIO = Core.VirtualIO
        public typealias VirtualBackend = Core.VirtualIO
        public typealias MockBackend = Core.MockBackend
    }

    private func mbSelf(_ ctx: UnsafeMutableRawPointer?) -> MockBackend {
        Unmanaged<MockBackend>.fromOpaque(ctx!).takeUnretainedValue()
    }

    private func mbOpen(ctx: UnsafeMutableRawPointer?, path: UnsafePointer<CChar>?, flags: Int32, mode: UInt32) -> Int32
    {
        let mb = mbSelf(ctx)
        if let onOpen = mb.onOpen {
            guard let path else { return -1 }
            return onOpen(String(cString: path), flags, mode)
        }
        if mb.fallbackMode == .strictPanic {
            panic("MockBackend: invoked unsupported I/O hook 'open' in strict mode")
        }
        return mb.base.open(path, flags, mode)
    }

    private func mbOpenat(
        ctx: UnsafeMutableRawPointer?, dirfd: Int32, path: UnsafePointer<CChar>?, flags: Int32, mode: UInt32
    ) -> Int32 {
        let mb = mbSelf(ctx)
        if let onOpenat = mb.onOpenat {
            guard let path else { return -1 }
            return onOpenat(dirfd, String(cString: path), flags, mode)
        }
        if mb.fallbackMode == .strictPanic {
            panic("MockBackend: invoked unsupported I/O hook 'openat' in strict mode")
        }
        return mb.base.openat(dirfd, path, flags, mode)
    }

    private func mbClose(ctx: UnsafeMutableRawPointer?, fd: Int32) -> Int32 {
        let mb = mbSelf(ctx)
        if let onClose = mb.onClose {
            return onClose(fd)
        }
        if mb.fallbackMode == .strictPanic {
            panic("MockBackend: invoked unsupported I/O hook 'close' in strict mode")
        }
        return mb.base.close(fd)
    }

    private func mbRead(ctx: UnsafeMutableRawPointer?, fd: Int32, buf: UnsafeMutableRawPointer?, count: Int) -> Int {
        let mb = mbSelf(ctx)
        if let onRead = mb.onRead {
            return onRead(fd, buf, count)
        }
        if mb.fallbackMode == .strictPanic {
            panic("MockBackend: invoked unsupported I/O hook 'read' in strict mode")
        }
        return mb.base.read(fd, buf, count)
    }

    private func mbWrite(ctx: UnsafeMutableRawPointer?, fd: Int32, buf: UnsafeRawPointer?, count: Int) -> Int {
        let mb = mbSelf(ctx)
        if let onWrite = mb.onWrite {
            return onWrite(fd, buf, count)
        }
        if mb.fallbackMode == .strictPanic {
            panic("MockBackend: invoked unsupported I/O hook 'write' in strict mode")
        }
        return mb.base.write(fd, buf, count)
    }

    private func mbSend(
        ctx: UnsafeMutableRawPointer?, fd: Int32, buf: UnsafeRawPointer?, count: Int, flags: Int32
    ) -> Int {
        let mb = mbSelf(ctx)
        if let onSend = mb.onSend {
            return onSend(fd, buf, count, flags)
        }
        // Fallback drops flags (documented): mocks that care intercept onSend.
        return mb.base.write(fd, buf, count)
    }

    private func mbPread(
        ctx: UnsafeMutableRawPointer?, fd: Int32, buf: UnsafeMutableRawPointer?, count: Int, offset: Int64
    ) -> Int {
        let mb = mbSelf(ctx)
        if let onPread = mb.onPread {
            return onPread(fd, buf, count, offset)
        }
        if mb.fallbackMode == .strictPanic {
            panic("MockBackend: invoked unsupported I/O hook 'pread' in strict mode")
        }
        return mb.base.pread(fd, buf, count, offset)
    }

    private func mbPwrite(
        ctx: UnsafeMutableRawPointer?, fd: Int32, buf: UnsafeRawPointer?, count: Int, offset: Int64
    ) -> Int {
        let mb = mbSelf(ctx)
        if let onPwrite = mb.onPwrite {
            return onPwrite(fd, buf, count, offset)
        }
        if mb.fallbackMode == .strictPanic {
            panic("MockBackend: invoked unsupported I/O hook 'pwrite' in strict mode")
        }
        return mb.base.pwrite(fd, buf, count, offset)
    }

    private func mbSeek(ctx: UnsafeMutableRawPointer?, fd: Int32, offset: Int64, whence: Int32) -> Int64 {
        let mb = mbSelf(ctx)
        if let onSeek = mb.onSeek {
            return onSeek(fd, offset, whence)
        }
        if mb.fallbackMode == .strictPanic {
            panic("MockBackend: invoked unsupported I/O hook 'seek' in strict mode")
        }
        return mb.base.seek(fd, offset, whence)
    }

    private func mbSync(ctx: UnsafeMutableRawPointer?, fd: Int32) -> Int32 {
        let mb = mbSelf(ctx)
        if let onSync = mb.onSync {
            return onSync(fd)
        }
        if mb.fallbackMode == .strictPanic {
            panic("MockBackend: invoked unsupported I/O hook 'sync' in strict mode")
        }
        return mb.base.sync(fd)
    }

    private func mbPipe(ctx: UnsafeMutableRawPointer?, fds: UnsafeMutablePointer<Int32>?, flags: Int32) -> Int32 {
        let mb = mbSelf(ctx)
        if let onPipe = mb.onPipe {
            return onPipe(fds, flags)
        }
        if mb.fallbackMode == .strictPanic {
            panic("MockBackend: invoked unsupported I/O hook 'pipe' in strict mode")
        }
        return mb.base.pipe(fds, flags)
    }

    private func mbFlock(ctx: UnsafeMutableRawPointer?, fd: Int32, op: Int32) -> Int32 {
        let mb = mbSelf(ctx)
        if let onFlock = mb.onFlock {
            return onFlock(fd, op)
        }
        if mb.fallbackMode == .strictPanic {
            panic("MockBackend: invoked unsupported I/O hook 'flock' in strict mode")
        }
        return mb.base.flock(fd, op)
    }

    private func mbStat(
        ctx: UnsafeMutableRawPointer?,
        fd: Int32,
        size: UnsafeMutablePointer<UInt64>?,
        mode: UnsafeMutablePointer<UInt32>?,
        mtime: UnsafeMutablePointer<Int64>?
    ) -> Int32 {
        let mb = mbSelf(ctx)
        if let onStat = mb.onStat {
            return onStat(fd, size, mode, mtime)
        }
        if mb.fallbackMode == .strictPanic {
            panic("MockBackend: invoked unsupported I/O hook 'stat' in strict mode")
        }
        return mb.base.stat(fd, size, mode, mtime)
    }

    private func mbTruncate(ctx: UnsafeMutableRawPointer?, fd: Int32, length: Int64) -> Int32 {
        let mb = mbSelf(ctx)
        if let onTruncate = mb.onTruncate {
            return onTruncate(fd, length)
        }
        if mb.fallbackMode == .strictPanic {
            panic("MockBackend: invoked unsupported I/O hook 'truncate' in strict mode")
        }
        return mb.base.truncate(fd, length)
    }

    private func mbDuplicate(ctx: UnsafeMutableRawPointer?, fd: Int32) -> Int32 {
        let mb = mbSelf(ctx)
        if let onDuplicate = mb.onDuplicate {
            return onDuplicate(fd)
        }
        if mb.fallbackMode == .strictPanic {
            panic("MockBackend: invoked unsupported I/O hook 'duplicate' in strict mode")
        }
        return mb.base.duplicate(fd)
    }

    private func mbIsNonBlocking(ctx: UnsafeMutableRawPointer?, fd: Int32) -> Int32 {
        let mb = mbSelf(ctx)
        if let onIsNonBlocking = mb.onIsNonBlocking {
            return onIsNonBlocking(fd)
        }
        if mb.fallbackMode == .strictPanic {
            panic("MockBackend: invoked unsupported I/O hook 'isNonBlocking' in strict mode")
        }
        return mb.base.isNonBlocking(fd)
    }

    private func mbSetNonBlocking(ctx: UnsafeMutableRawPointer?, fd: Int32, enable: Int32) -> Int32 {
        let mb = mbSelf(ctx)
        if let onSetNonBlocking = mb.onSetNonBlocking {
            return onSetNonBlocking(fd, enable)
        }
        if mb.fallbackMode == .strictPanic {
            panic("MockBackend: invoked unsupported I/O hook 'setNonBlocking' in strict mode")
        }
        return mb.base.setNonBlocking(fd, enable)
    }

    private func mbWritev(ctx: UnsafeMutableRawPointer?, fd: Int32, iovs: UnsafeRawPointer?, count: Int32) -> Int {
        let mb = mbSelf(ctx)
        if let onWritev = mb.onWritev {
            return onWritev(fd, iovs, count)
        }
        if mb.fallbackMode == .strictPanic {
            panic("MockBackend: invoked unsupported I/O hook 'writev' in strict mode")
        }
        return mb.base.writev(fd, iovs, count)
    }

    private func mbReadv(ctx: UnsafeMutableRawPointer?, fd: Int32, iovs: UnsafeMutableRawPointer?, count: Int32) -> Int
    {
        let mb = mbSelf(ctx)
        if let onReadv = mb.onReadv {
            return onReadv(fd, iovs, count)
        }
        if mb.fallbackMode == .strictPanic {
            panic("MockBackend: invoked unsupported I/O hook 'readv' in strict mode")
        }
        return mb.base.readv(fd, iovs, count)
    }

    private func mbUnlink(ctx: UnsafeMutableRawPointer?, path: UnsafePointer<CChar>?) -> Int32 {
        let mb = mbSelf(ctx)
        if let onUnlink = mb.onUnlink {
            guard let path else { return -1 }
            return onUnlink(String(cString: path))
        }
        if mb.fallbackMode == .strictPanic {
            panic("MockBackend: invoked unsupported I/O hook 'unlink' in strict mode")
        }
        return mb.base.unlink(path)
    }

    private func mbMkdir(ctx: UnsafeMutableRawPointer?, path: UnsafePointer<CChar>?, mode: UInt32) -> Int32 {
        let mb = mbSelf(ctx)
        if let onMkdir = mb.onMkdir {
            guard let path else { return -1 }
            return onMkdir(String(cString: path), mode)
        }
        if mb.fallbackMode == .strictPanic {
            panic("MockBackend: invoked unsupported I/O hook 'mkdir' in strict mode")
        }
        return mb.base.mkdir(path, mode)
    }

    private func mbRmdir(ctx: UnsafeMutableRawPointer?, path: UnsafePointer<CChar>?) -> Int32 {
        let mb = mbSelf(ctx)
        if let onRmdir = mb.onRmdir {
            guard let path else { return -1 }
            return onRmdir(String(cString: path))
        }
        if mb.fallbackMode == .strictPanic {
            panic("MockBackend: invoked unsupported I/O hook 'rmdir' in strict mode")
        }
        return mb.base.rmdir(path)
    }

    private func mbListDir(
        ctx: UnsafeMutableRawPointer?,
        path: UnsafePointer<CChar>?,
        visitCtx: UnsafeMutableRawPointer?,
        visit: ListDirVisit?
    ) -> Int32 {
        let mb = mbSelf(ctx)
        if let onListDir = mb.onListDir {
            guard let path, let visit, let names = onListDir(String(cString: path)) else { return -1 }
            for name in names {
                name.withCString { visit(visitCtx, $0) }
            }
            return 0
        }
        if mb.fallbackMode == .strictPanic {
            panic("MockBackend: invoked unsupported I/O hook 'listdir' in strict mode")
        }
        return mb.base.listdir(path, visitCtx, visit)
    }

    private func mbTerminalWidth(ctx: UnsafeMutableRawPointer?) -> Int32 {
        let mb = mbSelf(ctx)
        if let onTerminalWidth = mb.onTerminalWidth { return Int32(clamping: onTerminalWidth()) }
        if mb.fallbackMode == .strictPanic {
            panic("MockBackend: invoked unsupported I/O hook 'terminalWidth' in strict mode")
        }
        return mb.base.terminalWidth()
    }

    private func mbIsTerminal(ctx: UnsafeMutableRawPointer?, fd: Int32) -> Int32 {
        let mb = mbSelf(ctx)
        if let onIsTerminal = mb.onIsTerminal { return onIsTerminal(fd) ? 1 : 0 }
        if mb.fallbackMode == .strictPanic {
            panic("MockBackend: invoked unsupported I/O hook 'isTerminal' in strict mode")
        }
        return mb.base.isTerminal(fd)
    }

    private func mbGetcwd(ctx: UnsafeMutableRawPointer?, buf: UnsafeMutableRawPointer?, count: Int) -> Int32 {
        let mb = mbSelf(ctx)
        if let onGetcwd = mb.onGetcwd {
            guard let buf, let dir = onGetcwd(), dir.utf8.count + 1 <= count else { return -1 }
            dir.withCString { src in
                buf.assumingMemoryBound(to: CChar.self).update(from: src, count: dir.utf8.count + 1)
            }
            return 0
        }
        if mb.fallbackMode == .strictPanic {
            panic("MockBackend: invoked unsupported I/O hook 'getcwd' in strict mode")
        }
        return mb.base.getcwd(buf, count)
    }

    private func mbRealpath(
        ctx: UnsafeMutableRawPointer?,
        path: UnsafePointer<CChar>?,
        buf: UnsafeMutableRawPointer?,
        count: Int
    ) -> Int32 {
        let mb = mbSelf(ctx)
        if let onRealpath = mb.onRealpath {
            guard let path, let buf, let resolved = onRealpath(String(cString: path)) else { return -1 }
            guard resolved.utf8.count + 1 <= count else { return -1 }
            resolved.withCString { src in
                buf.assumingMemoryBound(to: CChar.self).update(from: src, count: resolved.utf8.count + 1)
            }
            return 0
        }
        if mb.fallbackMode == .strictPanic {
            panic("MockBackend: invoked unsupported I/O hook 'realpath' in strict mode")
        }
        return mb.base.realpath(path, buf, count)
    }

    private func mbRename(
        ctx: UnsafeMutableRawPointer?, oldPath: UnsafePointer<CChar>?, newPath: UnsafePointer<CChar>?
    ) -> Int32 {
        let mb = mbSelf(ctx)
        if let onRename = mb.onRename {
            guard let oldPath, let newPath else { return -1 }
            return onRename(String(cString: oldPath), String(cString: newPath))
        }
        if mb.fallbackMode == .strictPanic {
            panic("MockBackend: invoked unsupported I/O hook 'rename' in strict mode")
        }
        return mb.base.rename(oldPath, newPath)
    }

    private func mbGetErrno(ctx: UnsafeMutableRawPointer?) -> Int32 {
        let mb = mbSelf(ctx)
        if mb.lastErrno != 0 {
            return mb.lastErrno
        }
        return mb.base.getErrno()
    }

    private func mbSocket(
        ctx: UnsafeMutableRawPointer?, domain: Int32, type: Int32, protocolNumber: Int32, nonblocking: Int32,
        cloexec: Int32
    ) -> Int32 {
        let mb = mbSelf(ctx)
        if let onSocket = mb.onSocket {
            return onSocket(domain, type, protocolNumber, nonblocking, cloexec)
        }
        if mb.fallbackMode == .strictPanic {
            panic("MockBackend: invoked unsupported I/O hook 'socket' in strict mode")
        }
        return mb.base.socket(domain, type, protocolNumber, nonblocking, cloexec)
    }

    private func mbSocketpair(
        ctx: UnsafeMutableRawPointer?, domain: Int32, type: Int32, protocolNumber: Int32, nonblocking: Int32,
        cloexec: Int32, fds: UnsafeMutablePointer<Int32>?
    ) -> Int32 {
        let mb = mbSelf(ctx)
        if let onSocketpair = mb.onSocketpair {
            return onSocketpair(domain, type, protocolNumber, nonblocking, cloexec, fds)
        }
        if mb.fallbackMode == .strictPanic {
            panic("MockBackend: invoked unsupported I/O hook 'socketpair' in strict mode")
        }
        return mb.base.socketpair(domain, type, protocolNumber, nonblocking, cloexec, fds)
    }

    private func mbBind(ctx: UnsafeMutableRawPointer?, fd: Int32, addr: UnsafeRawPointer?, addrlen: UInt32) -> Int32 {
        let mb = mbSelf(ctx)
        if let onBind = mb.onBind {
            return onBind(fd, addr, addrlen)
        }
        if mb.fallbackMode == .strictPanic {
            panic("MockBackend: invoked unsupported I/O hook 'bind' in strict mode")
        }
        return mb.base.bind(fd, addr, addrlen)
    }

    private func mbListen(ctx: UnsafeMutableRawPointer?, fd: Int32, backlog: Int32) -> Int32 {
        let mb = mbSelf(ctx)
        if let onListen = mb.onListen {
            return onListen(fd, backlog)
        }
        if mb.fallbackMode == .strictPanic {
            panic("MockBackend: invoked unsupported I/O hook 'listen' in strict mode")
        }
        return mb.base.listen(fd, backlog)
    }

    private func mbAccept(
        ctx: UnsafeMutableRawPointer?, fd: Int32, addr: UnsafeMutableRawPointer?,
        addrlen: UnsafeMutablePointer<UInt32>?, nonblocking: Int32, cloexec: Int32
    ) -> Int32 {
        let mb = mbSelf(ctx)
        if let onAccept = mb.onAccept {
            return onAccept(fd, addr, addrlen, nonblocking, cloexec)
        }
        if mb.fallbackMode == .strictPanic {
            panic("MockBackend: invoked unsupported I/O hook 'accept' in strict mode")
        }
        return mb.base.accept(fd, addr, addrlen, nonblocking, cloexec)
    }

    private func mbConnect(ctx: UnsafeMutableRawPointer?, fd: Int32, addr: UnsafeRawPointer?, addrlen: UInt32) -> Int32
    {
        let mb = mbSelf(ctx)
        if let onConnect = mb.onConnect {
            return onConnect(fd, addr, addrlen)
        }
        if mb.fallbackMode == .strictPanic {
            panic("MockBackend: invoked unsupported I/O hook 'connect' in strict mode")
        }
        return mb.base.connect(fd, addr, addrlen)
    }

    private func mbShutdown(ctx: UnsafeMutableRawPointer?, fd: Int32, how: Int32) -> Int32 {
        let mb = mbSelf(ctx)
        if let onShutdown = mb.onShutdown {
            return onShutdown(fd, how)
        }
        if mb.fallbackMode == .strictPanic {
            panic("MockBackend: invoked unsupported I/O hook 'shutdown' in strict mode")
        }
        return mb.base.shutdown(fd, how)
    }

    private func mbGetsockname(
        ctx: UnsafeMutableRawPointer?, fd: Int32, addr: UnsafeMutableRawPointer?,
        addrlen: UnsafeMutablePointer<UInt32>?
    ) -> Int32 {
        let mb = mbSelf(ctx)
        if let onGetsockname = mb.onGetsockname {
            return onGetsockname(fd, addr, addrlen)
        }
        if mb.fallbackMode == .strictPanic {
            panic("MockBackend: invoked unsupported I/O hook 'getsockname' in strict mode")
        }
        return mb.base.getsockname(fd, addr, addrlen)
    }

    private func mbGetpeername(
        ctx: UnsafeMutableRawPointer?, fd: Int32, addr: UnsafeMutableRawPointer?,
        addrlen: UnsafeMutablePointer<UInt32>?
    ) -> Int32 {
        let mb = mbSelf(ctx)
        if let onGetpeername = mb.onGetpeername {
            return onGetpeername(fd, addr, addrlen)
        }
        if mb.fallbackMode == .strictPanic {
            panic("MockBackend: invoked unsupported I/O hook 'getpeername' in strict mode")
        }
        return mb.base.getpeername(fd, addr, addrlen)
    }

    private func mbSetsockopt(
        ctx: UnsafeMutableRawPointer?, fd: Int32, level: Int32, optname: Int32, optval: UnsafeRawPointer?,
        optlen: UInt32
    ) -> Int32 {
        let mb = mbSelf(ctx)
        if let onSetsockopt = mb.onSetsockopt {
            return onSetsockopt(fd, level, optname, optval, optlen)
        }
        if mb.fallbackMode == .strictPanic {
            panic("MockBackend: invoked unsupported I/O hook 'setsockopt' in strict mode")
        }
        return mb.base.setsockopt(fd, level, optname, optval, optlen)
    }

    private func mbGetSockOpt(
        ctx: UnsafeMutableRawPointer?, fd: Int32, level: Int32, optname: Int32, optval: UnsafeMutableRawPointer?,
        optlen: UnsafeMutablePointer<UInt32>?
    ) -> Int32 {
        let mb = mbSelf(ctx)
        if let onGetsockopt = mb.onGetsockopt {
            return onGetsockopt(fd, level, optname, optval, optlen)
        }
        if mb.fallbackMode == .strictPanic {
            panic("MockBackend: invoked unsupported I/O hook 'getsockopt' in strict mode")
        }
        return mb.base.getsockopt(fd, level, optname, optval, optlen)
    }

    private func mbReactorCreate(ctx: UnsafeMutableRawPointer?, cloexec: Int32) -> Int32 {
        let mb = mbSelf(ctx)
        if let onReactorCreate = mb.onReactorCreate {
            return onReactorCreate(cloexec)
        }
        if mb.fallbackMode == .strictPanic {
            panic("MockBackend: invoked unsupported I/O hook 'reactorCreate' in strict mode")
        }
        return mb.base.reactorCreate(cloexec)
    }

    private func mbReactorCtl(
        ctx: UnsafeMutableRawPointer?, reactorFd: Int32, op: Int32, targetFd: Int32, interests: UInt32, token: UInt64
    ) -> Int32 {
        let mb = mbSelf(ctx)
        if let onReactorCtl = mb.onReactorCtl {
            return onReactorCtl(reactorFd, op, targetFd, interests, token)
        }
        if mb.fallbackMode == .strictPanic {
            panic("MockBackend: invoked unsupported I/O hook 'reactorCtl' in strict mode")
        }
        return mb.base.reactorCtl(reactorFd, op, targetFd, interests, token)
    }

    private func mbReactorPoll(
        ctx: UnsafeMutableRawPointer?, reactorFd: Int32, events: UnsafeMutableRawPointer?, maxEvents: Int32,
        timeoutNanos: Int64
    ) -> Int32 {
        let mb = mbSelf(ctx)
        if let onReactorPoll = mb.onReactorPoll {
            return onReactorPoll(reactorFd, events, maxEvents, timeoutNanos)
        }
        if mb.fallbackMode == .strictPanic {
            panic("MockBackend: invoked unsupported I/O hook 'reactorPoll' in strict mode")
        }
        return mb.base.reactorPoll(reactorFd, events, maxEvents, timeoutNanos)
    }

    private func mbProcessSpawn(
        ctx: UnsafeMutableRawPointer?,
        outPid: UnsafeMutablePointer<Int32>?,
        outPidFd: UnsafeMutablePointer<Int32>?,
        path: UnsafePointer<CChar>,
        argv: UnsafePointer<UnsafePointer<CChar>?>,
        envp: UnsafePointer<UnsafePointer<CChar>?>?,
        actions: UnsafeRawPointer?
    ) -> Int32 {
        let mb = mbSelf(ctx)
        let pathStr = String(cString: path)
        if let onProcessSpawn = mb.onProcessSpawn {
            return onProcessSpawn(outPid, outPidFd, pathStr, argv, envp, actions)
        }
        if mb.fallbackMode == .strictPanic {
            panic("MockBackend: invoked unsupported I/O hook 'processSpawn' in strict mode")
        }
        return mb.base.processSpawn(
            outPid: outPid,
            outPidFd: outPidFd,
            path: path,
            argv: argv,
            envp: envp,
            actions: actions
        )
    }

    private func mbProcessWaitPid(
        ctx: UnsafeMutableRawPointer?,
        pid: Int32,
        pidfd: Int32,
        status: UnsafeMutablePointer<Int32>?,
        options: Int32
    ) -> Int32 {
        let mb = mbSelf(ctx)
        if let onProcessWaitPid = mb.onProcessWaitPid {
            return onProcessWaitPid(pid, pidfd, status, options)
        }
        if mb.fallbackMode == .strictPanic {
            panic("MockBackend: invoked unsupported I/O hook 'processWaitPid' in strict mode")
        }
        return mb.base.processWaitPid(pid, pidfd, status, options)
    }

    private func mbProcessKill(
        ctx: UnsafeMutableRawPointer?,
        pid: Int32,
        pidfd: Int32,
        sig: Int32,
        flags: Int32
    ) -> Int32 {
        let mb = mbSelf(ctx)
        if let onProcessKill = mb.onProcessKill {
            return onProcessKill(pid, pidfd, sig, flags)
        }
        if mb.fallbackMode == .strictPanic {
            panic("MockBackend: invoked unsupported I/O hook 'processKill' in strict mode")
        }
        return mb.base.processKill(pid, pidfd, sig, flags)
    }

    private func mbProcessPeekExited(
        ctx: UnsafeMutableRawPointer?,
        pid: Int32
    ) -> Int32 {
        let mb = mbSelf(ctx)
        if let onPeek = mb.onProcessPeekExited {
            return onPeek(pid) ? 1 : 0
        }
        if mb.fallbackMode == .strictPanic {
            panic("MockBackend: invoked unsupported I/O hook 'processPeekExited' in strict mode")
        }
        return mb.base.processPeekExited(pid) ? 1 : 0
    }

    // MARK: - Virtual Serial Port & Character Stream Simulation

    extension VirtualIO {
        /// In-memory bidirectional serial/UART stream for simulating embedded peripheral communications.
        public final class VirtualSerialPort: @unchecked Sendable {
            public let name: String
            public let baudRate: UInt32
            public let rxCapacity: Int
            public let txCapacity: Int
            public var capacity: Int { rxCapacity }
            public var platform: IO.Platform
            public var eofOnEmpty: Bool

            private let lock = Mutex<State>(State())

            private struct State {
                var rxQueue: [UInt8] = []
                var txQueue: [UInt8] = []
                var isClosed: Bool = false
                var hasRxOverrun: Bool = false
            }

            public init(
                name: String = "uart0",
                baudRate: UInt32 = 115_200,
                capacity: Int = 4_096,
                rxCapacity: Int? = nil,
                txCapacity: Int? = nil,
                platform: IO.Platform = .current,
                eofOnEmpty: Bool = false
            ) {
                self.name = name
                self.baudRate = baudRate
                self.rxCapacity = rxCapacity ?? capacity
                self.txCapacity = txCapacity ?? max(capacity, 65_536)
                self.platform = platform
                self.eofOnEmpty = eofOnEmpty
            }

            /// Injects bytes into the RX queue (simulating incoming data from external hardware).
            ///
            /// If injected bytes exceed available capacity, sets `hasRxOverrun` to `true`
            /// and discards excess bytes, matching physical UART FIFO hardware overflow behavior.
            public func injectRx(_ bytes: [UInt8]) {
                lock.withLock { state in
                    let space = max(0, rxCapacity - state.rxQueue.count)
                    if bytes.count > space {
                        state.hasRxOverrun = true
                    }
                    let count = min(bytes.count, space)
                    state.rxQueue.append(contentsOf: bytes.prefix(count))
                }
            }

            /// Injects a UTF-8 string into the RX queue.
            public func injectRx(_ string: String) {
                injectRx(Array(string.utf8))
            }

            /// Whether an RX FIFO overrun condition has occurred.
            public var hasRxOverrun: Bool {
                lock.withLock { $0.hasRxOverrun }
            }

            /// Clears the RX FIFO overrun flag (analogous to writing to UARTECR on RP2040 PL011).
            public func clearRxOverrun() {
                lock.withLock { state in
                    state.hasRxOverrun = false
                }
            }

            /// Reads received bytes from the TX queue (data transmitted by firmware).
            @diagnose(ReturnTypeImplicitCopy, as: ignored, reason: "Test-double state snapshot; not a hot path")
            public func drainTx() -> [UInt8] {
                lock.withLock { state in
                    let bytes = state.txQueue
                    state.txQueue.removeAll(keepingCapacity: true)
                    return bytes
                }
            }

            /// Drains transmitted bytes as a UTF-8 string.
            public func drainTxString() -> String {
                String(decoding: drainTx(), as: UTF8.self)
            }

            /// Inspects transmitted bytes without removing them from the TX queue.
            @diagnose(ReturnTypeImplicitCopy, as: ignored, reason: "Test-double state snapshot; not a hot path")
            public func peekTx() -> [UInt8] {
                lock.withLock { $0.txQueue }
            }

            /// Inspects transmitted bytes as a UTF-8 string without removing them from the TX queue.
            public func peekTxString() -> String {
                String(decoding: peekTx(), as: UTF8.self)
            }

            /// Number of bytes currently pending in the RX FIFO.
            public var availableRxBytes: Int {
                lock.withLock { $0.rxQueue.count }
            }

            /// Number of bytes currently pending in the TX FIFO.
            public var availableTxBytes: Int {
                lock.withLock { $0.txQueue.count }
            }

            /// Clears all internal queues and resets flags.
            public func reset() {
                lock.withLock { state in
                    state.rxQueue.removeAll(keepingCapacity: true)
                    state.txQueue.removeAll(keepingCapacity: true)
                    state.isClosed = false
                    state.hasRxOverrun = false
                }
            }

            /// Closes the serial port.
            public func close() {
                lock.withLock { $0.isClosed = true }
            }

            public func read(into buf: UnsafeMutablePointer<UInt8>, count: Int) -> Int {
                lock.withLock { state in
                    guard !state.isClosed else { return 0 }
                    if state.rxQueue.isEmpty {
                        return eofOnEmpty ? 0 : -1  // 0 = EOF, -1 = wouldBlock
                    }
                    let toRead = min(count, state.rxQueue.count)
                    for i in 0..<toRead {
                        buf[i] = state.rxQueue.removeFirst()
                    }
                    return toRead
                }
            }

            public func write(from buf: UnsafePointer<UInt8>, count: Int) -> Int {
                lock.withLock { state in
                    guard !state.isClosed else { return -1 }
                    let space = max(0, txCapacity - state.txQueue.count)
                    let toWrite = min(count, space)
                    guard toWrite > 0 else { return -1 }  // wouldBlock
                    for i in 0..<toWrite {
                        state.txQueue.append(buf[i])
                    }
                    return toWrite
                }
            }

            public func writev(from iov: UnsafeRawPointer?, count: Int32) -> Int {
                guard let iov, count > 0 else { return 0 }
                let vecs = iov.assumingMemoryBound(to: IOVec.self)
                var total = 0
                for i in 0..<Int(count) {
                    let v = vecs[i]
                    guard let base = v.base, v.len > 0 else { continue }
                    let ptr = base.assumingMemoryBound(to: UInt8.self)
                    let w = write(from: ptr, count: v.len)
                    if w < 0 { return total > 0 ? total : w }
                    total += w
                }
                return total
            }

            public func readv(into iov: UnsafeMutableRawPointer?, count: Int32) -> Int {
                guard let iov, count > 0 else { return 0 }
                let vecs = iov.assumingMemoryBound(to: IOVec.self)
                var total = 0
                for i in 0..<Int(count) {
                    let v = vecs[i]
                    guard let base = v.base, v.len > 0 else { continue }
                    let ptr = base.assumingMemoryBound(to: UInt8.self)
                    let r = read(into: ptr, count: v.len)
                    if r <= 0 { return total > 0 ? total : r }
                    total += r
                }
                return total
            }

            /// Creates a standalone `IO.Backend` routing I/O through this virtual serial port.
            public func makeBackend(platform: IO.Platform = .current) -> IO.Backend {
                let ctx = Unmanaged.passUnretained(self).toOpaque()
                var backend = IO.Backend(
                    open: { _, _, _, _ in 0 },
                    close: { ctx, _ in
                        guard let ctx else { return 0 }
                        let port = Unmanaged<VirtualSerialPort>.fromOpaque(ctx).takeUnretainedValue()
                        port.close()
                        return 0
                    },
                    read: { ctx, fd, buf, count in
                        guard let ctx, let buf, count > 0 else { return 0 }
                        guard fd == 0 else { return -1 }
                        let port = Unmanaged<VirtualSerialPort>.fromOpaque(ctx).takeUnretainedValue()
                        let ptr = buf.assumingMemoryBound(to: UInt8.self)
                        return port.read(into: ptr, count: count)
                    },
                    write: { ctx, fd, buf, count in
                        guard let ctx, let buf, count > 0 else { return 0 }
                        guard fd == 1 || fd == 2 else { return -1 }
                        let port = Unmanaged<VirtualSerialPort>.fromOpaque(ctx).takeUnretainedValue()
                        let ptr = buf.assumingMemoryBound(to: UInt8.self)
                        return port.write(from: ptr, count: count)
                    },
                    pread: { _, _, _, _, _ in -1 },
                    pwrite: { _, _, _, _, _ in -1 },
                    seek: { _, _, _, _ in -1 },
                    sync: { _, _ in 0 },
                    pipe: { _, _, _ in -1 },
                    flock: { _, _, _ in 0 },
                    stat: { _, _, _, _, _ in 0 },
                    truncate: { _, _, _ in -1 },
                    duplicate: { _, fd in fd },
                    isNonBlocking: { _, _ in 1 },
                    setNonBlocking: { _, _, _ in 0 },
                    writev: { ctx, fd, iovs, count in
                        guard let ctx, iovs != nil, count > 0 else { return 0 }
                        guard fd == 1 || fd == 2 else { return -1 }
                        let port = Unmanaged<VirtualSerialPort>.fromOpaque(ctx).takeUnretainedValue()
                        return port.writev(from: iovs, count: count)
                    },
                    readv: { ctx, fd, iovs, count in
                        guard let ctx, iovs != nil, count > 0 else { return 0 }
                        guard fd == 0 else { return -1 }
                        let port = Unmanaged<VirtualSerialPort>.fromOpaque(ctx).takeUnretainedValue()
                        return port.readv(into: iovs, count: count)
                    },
                    openat: { _, _, _, _, _ in -1 },
                    unlink: { _, _ in -1 },
                    rename: { _, _, _ in -1 },
                    getErrno: { ctx in
                        guard let ctx else { return 35 }
                        let port = Unmanaged<VirtualSerialPort>.fromOpaque(ctx).takeUnretainedValue()
                        return port.platform == .darwin ? 35 : 11
                    },
                    socket: { _, _, _, _, _, _ in -1 },
                    socketpair: { _, _, _, _, _, _, _ in -1 },
                    bind: { _, _, _, _ in -1 },
                    listen: { _, _, _ in -1 },
                    accept: { _, _, _, _, _, _ in -1 },
                    connect: { _, _, _, _ in -1 },
                    shutdown: { _, _, _ in 0 },
                    getsockname: { _, _, _, _ in -1 },
                    getpeername: { _, _, _, _ in -1 },
                    setsockopt: { _, _, _, _, _, _ in -1 },
                    getsockopt: { _, _, _, _, _, _ in -1 },
                    send: { _, _, _, _, _ in -1 },
                    reactorCreate: { _, _ in -1 },
                    reactorCtl: { _, _, _, _, _, _ in -1 },
                    reactorPoll: { _, _, _, _, _ in 0 },
                    platform: platform,
                    context: ctx
                )
                backend.owner = self
                return backend
            }
        }
    }
#endif
