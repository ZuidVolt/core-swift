#if VirtualIO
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
                public var udpInbox: [(payload: [UInt8], fromAddr: [UInt8])] = []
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
            internal let errnoStorage = Atomic<Int32>(0)
            public var lastErrno: Int32 {
                get { errnoStorage.load(ordering: .relaxed) }
                set { errnoStorage.store(newValue, ordering: .relaxed) }
            }
            public var files: [String: VirtualFile] = [:]
            /// Symbolic links stored as `linkPath -> targetPath`.
            public var symlinks: [String: String] = [:]
            /// Number of successful `cloneFile` calls (observable by tests).
            public var cloneCount: Int = 0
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

            internal var nextFd: Int32 = 100
            public var networkConfig = VirtualNetworkConfig()
            public var networkStats = VirtualNetworkStats()
            internal var networkTraceHasher = SHA256.Hasher()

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
            internal var nextPid: Int32 = 2_000
            /// Guards `processes` and `nextPid` for hold-mode tests that finish
            /// processes from a second task while the first blocks in wait.
            internal let processLock: Mutex<Void> = Mutex(())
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

            internal func _openLocked(path: String, flags: Int32, mode: UInt32) -> Int32 {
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

                if isDirectory || (directories.contains(path) && isReadOnly) {
                    let file = files[path] ?? VirtualFile(permissions: FS.Permissions(rawValue: mode))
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

                if directories.contains(path) {
                    lastErrno = 21  // EISDIR
                    return -1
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
                    guard let resolved = resolveSymlinksLocked(path) else {
                        return -1
                    }
                    return _openLocked(path: resolved, flags: flags, mode: mode)
                }
            }

            private func resolveSymlinksLocked(_ path: String) -> String? {
                var current = path
                for _ in 0..<16 {
                    if let target = symlinks[current] {
                        if target.hasPrefix("/") {
                            current = target
                        } else if let slash = current.lastIndex(of: "/") {
                            let parent = slash == current.startIndex ? "" : String(current[..<slash])
                            current = "\(parent)/\(target)"
                        } else {
                            current = target
                        }
                        continue
                    }
                    // Also check if a parent prefix of `current` is a symlink (e.g. `current/app`).
                    var expanded = false
                    for (linkPath, target) in symlinks {
                        let prefix = linkPath.hasSuffix("/") ? linkPath : linkPath + "/"
                        if current.hasPrefix(prefix) {
                            let suffix = String(current.dropFirst(linkPath.count))
                            if target.hasPrefix("/") {
                                current = target + suffix
                            } else if let slash = linkPath.lastIndex(of: "/") {
                                let parent = slash == linkPath.startIndex ? "" : String(linkPath[..<slash])
                                current = "\(parent)/\(target)\(suffix)"
                            } else {
                                current = target + suffix
                            }
                            expanded = true
                            break
                        }
                    }
                    if !expanded {
                        return current
                    }
                }
                lastErrno = platform == .darwin ? 62 : 40  // ELOOP
                return nil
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
                                || (sock.peerFd != nil && (descriptors[sock.peerFd!]?.asSocket?.isClosed ?? true)) {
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
                mtime: UnsafeMutablePointer<Int64>?,
                device: UnsafeMutablePointer<UInt64>? = nil
            ) -> Int32 {
                stateLock.withLock { _ in
                    guard case .file(let entry)? = descriptors[fd] else {
                        lastErrno = 9
                        return -1
                    }
                    size?.pointee = UInt64(entry.file.data.count)
                    var stMode: UInt32 = entry.file.permissions.rawValue
                    if entry.isDirectory || (entry.path.map { directories.contains($0) } ?? false) {
                        stMode |= 0o040000  // S_IFDIR
                    } else if entry.file.isPipe {
                        stMode |= 0o010000  // S_IFIFO
                    } else {
                        stMode |= 0o100000  // S_IFREG
                    }
                    mode?.pointee = stMode
                    mtime?.pointee = entry.file.mtimeNanos
                    device?.pointee = 0
                    return 0
                }
            }

            public func access(path: UnsafePointer<CChar>?, mode: Int32) -> Int32 {
                guard let path else {
                    lastErrno = 22
                    return -1
                }
                let norm = String(cString: path)
                return stateLock.withLock { _ in
                    if let file = files[norm] {
                        if mode == 0 || (mode & 1 != 0 && (file.permissions.rawValue & 0o111) != 0)
                            || (mode & 1 == 0) {
                            return 0
                        }
                        lastErrno = 13
                        return -1
                    }
                    if directories.contains(norm) {
                        return 0
                    }
                    lastErrno = 2
                    return -1
                }
            }

            public func preallocate(fd: Int32, bytes: UInt64) -> Int32 {
                stateLock.withLock { _ in
                    guard case .file(let entry)? = descriptors[fd] else {
                        lastErrno = 9
                        return -1
                    }
                    if entry.file.isPipe {
                        lastErrno = 22
                        return -1
                    }
                    let target = Int(min(bytes, UInt64(Int.max)))
                    if target > entry.file.data.count {
                        entry.file.data.append(contentsOf: repeatElement(0, count: target - entry.file.data.count))
                    }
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
                    if symlinks.removeValue(forKey: path) != nil {
                        return 0
                    }
                    guard files.removeValue(forKey: path) != nil else {
                        lastErrno = 2  // ENOENT
                        return -1
                    }
                    return 0
                }
            }

            public func rename(oldPath: String, newPath: String) -> Int32 {
                stateLock.withLock { _ in
                    if let target = symlinks.removeValue(forKey: oldPath) {
                        files.removeValue(forKey: newPath)
                        symlinks[newPath] = target
                        return 0
                    }
                    guard let file = files.removeValue(forKey: oldPath) else {
                        lastErrno = 2  // ENOENT
                        return -1
                    }
                    symlinks.removeValue(forKey: newPath)
                    files[newPath] = file
                    return 0
                }
            }

            public func lstat(
                path: String,
                size: UnsafeMutablePointer<UInt64>?,
                mode: UnsafeMutablePointer<UInt32>?,
                mtime: UnsafeMutablePointer<Int64>?,
                device: UnsafeMutablePointer<UInt64>?
            ) -> Int32 {
                stateLock.withLock { _ in
                    if let target = symlinks[path] {
                        size?.pointee = UInt64(target.utf8.count)
                        mode?.pointee = 0o120777  // S_IFLNK | 0777
                        mtime?.pointee = 1_700_000_000_000_000_000
                        device?.pointee = 0
                        return 0
                    }
                    if directories.contains(path) {
                        let perms = files[path]?.permissions.rawValue ?? 0o755
                        size?.pointee = 0
                        mode?.pointee = 0o040000 | perms
                        mtime?.pointee = files[path]?.mtimeNanos ?? 1_700_000_000_000_000_000
                        device?.pointee = 0
                        return 0
                    }
                    if let file = files[path] {
                        size?.pointee = UInt64(file.data.count)
                        mode?.pointee = 0o100000 | file.permissions.rawValue
                        mtime?.pointee = file.mtimeNanos
                        device?.pointee = 0
                        return 0
                    }
                    lastErrno = 2  // ENOENT
                    return -1
                }
            }

            public func symlink(target: String, linkPath: String) -> Int32 {
                stateLock.withLock { _ in
                    if files[linkPath] != nil || directories.contains(linkPath) || symlinks[linkPath] != nil {
                        lastErrno = 17  // EEXIST
                        return -1
                    }
                    symlinks[linkPath] = target
                    return 0
                }
            }

            public func readlink(path: String, buf: UnsafeMutablePointer<CChar>?, capacity: Int) -> Int {
                stateLock.withLock { _ in
                    guard let buf, capacity > 0 else {
                        lastErrno = 22  // EINVAL
                        return -1
                    }
                    guard let target = symlinks[path] else {
                        if files[path] != nil || directories.contains(path) {
                            lastErrno = 22  // EINVAL (not a symlink)
                        } else {
                            lastErrno = 2  // ENOENT
                        }
                        return -1
                    }
                    let utf8 = Array(target.utf8)
                    let count = min(utf8.count, capacity)
                    for i in 0..<count {
                        buf[i] = CChar(bitPattern: utf8[i])
                    }
                    return count
                }
            }

            public func cloneFile(src: String, dst: String) -> Int32 {
                stateLock.withLock { _ in
                    if files[dst] != nil || directories.contains(dst) || symlinks[dst] != nil {
                        lastErrno = 17  // EEXIST
                        return -1
                    }
                    if let target = symlinks[src] {
                        symlinks[dst] = target
                        cloneCount += 1
                        return 0
                    }
                    if directories.contains(src) {
                        directories.insert(dst)
                        if let dirFile = files[src] {
                            files[dst] = VirtualFile(
                                data: dirFile.data,
                                permissions: dirFile.permissions,
                                mtimeNanos: dirFile.mtimeNanos
                            )
                        }
                        let prefix = src.hasSuffix("/") ? src : src + "/"
                        let dstPrefix = dst.hasSuffix("/") ? dst : dst + "/"
                        for (k, v) in files where k.hasPrefix(prefix) {
                            let rel = String(k.dropFirst(prefix.count))
                            files[dstPrefix + rel] = VirtualFile(
                                data: v.data,
                                permissions: v.permissions,
                                mtimeNanos: v.mtimeNanos
                            )
                        }
                        for d in directories where d.hasPrefix(prefix) {
                            let rel = String(d.dropFirst(prefix.count))
                            directories.insert(dstPrefix + rel)
                        }
                        for (k, v) in symlinks where k.hasPrefix(prefix) {
                            let rel = String(k.dropFirst(prefix.count))
                            symlinks[dstPrefix + rel] = v
                        }
                        cloneCount += 1
                        return 0
                    }
                    guard let srcFile = files[src] else {
                        lastErrno = 2  // ENOENT
                        return -1
                    }
                    files[dst] = VirtualFile(
                        data: srcFile.data,
                        permissions: srcFile.permissions,
                        mtimeNanos: srcFile.mtimeNanos
                    )
                    cloneCount += 1
                    return 0
                }
            }

            public func chmod(path: String, mode: UInt32) -> Int32 {
                stateLock.withLock { _ in
                    guard let resolved = resolveSymlinksLocked(path) else { return -1 }
                    if let file = files[resolved] {
                        file.permissions = FS.Permissions(rawValue: mode & 0o7777)
                        return 0
                    }
                    if directories.contains(resolved) {
                        files[resolved] = VirtualFile(permissions: FS.Permissions(rawValue: mode & 0o7777))
                        return 0
                    }
                    lastErrno = 2  // ENOENT
                    return -1
                }
            }

            public func fchmod(fd: Int32, mode: UInt32) -> Int32 {
                stateLock.withLock { _ in
                    guard case .file(let entry)? = descriptors[fd] else {
                        lastErrno = 9  // EBADF
                        return -1
                    }
                    entry.file.permissions = FS.Permissions(rawValue: mode & 0o7777)
                    return 0
                }
            }

            public func hardLink(target: String, linkPath: String) -> Int32 {
                stateLock.withLock { _ in
                    if files[linkPath] != nil || directories.contains(linkPath) || symlinks[linkPath] != nil {
                        lastErrno = 17  // EEXIST
                        return -1
                    }
                    if directories.contains(target) {
                        lastErrno = 1  // EPERM (hard-linking directories disallowed)
                        return -1
                    }
                    guard let srcFile = files[target] else {
                        lastErrno = 2  // ENOENT
                        return -1
                    }
                    // Reference sharing mirrors true POSIX inode hard links.
                    files[linkPath] = srcFile
                    return 0
                }
            }

            public func utimens(path: String, mtimeNanos: Int64) -> Int32 {
                stateLock.withLock { _ in
                    guard let resolved = resolveSymlinksLocked(path) else { return -1 }
                    if let file = files[resolved] {
                        file.mtimeNanos = mtimeNanos
                        return 0
                    }
                    if directories.contains(resolved) {
                        let f = files[resolved] ?? VirtualFile(permissions: .defaultDirectory)
                        f.mtimeNanos = mtimeNanos
                        files[resolved] = f
                        return 0
                    }
                    lastErrno = 2  // ENOENT
                    return -1
                }
            }

            public func chdir(path: String) -> Int32 {
                stateLock.withLock { _ in
                    var p = path
                    if !p.hasPrefix("/") {
                        let base = currentDirectory == "/" ? "" : currentDirectory
                        p = "\(base)/\(p)"
                    }
                    while p.count > 1, p.hasSuffix("/") { p.removeLast() }
                    guard let resolved = resolveSymlinksLocked(p) else { return -1 }
                    var normalized = resolved
                    while normalized.count > 1, normalized.hasSuffix("/") { normalized.removeLast() }
                    if normalized == "/" || directories.contains(normalized) {
                        currentDirectory = normalized
                        return 0
                    }
                    let prefix = normalized + "/"
                    if files.keys.contains(where: { $0.hasPrefix(prefix) })
                        || directories.contains(where: { $0.hasPrefix(prefix) }) {
                        currentDirectory = normalized
                        return 0
                    }
                    if files[normalized] != nil {
                        lastErrno = 20  // ENOTDIR
                        return -1
                    }
                    lastErrno = 2  // ENOENT
                    return -1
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

            /// One open directory scan over the flat table. The table has no
            /// stable cursor, so the scan is materialized at open time and the
            /// pull hooks hand the names out in order. Test-only infrastructure:
            /// the host backend streams `readdir` without materializing.
            final class VirtualDirCursor {
                let names: [String]
                var index = 0
                init(_ names: [String]) { self.names = names }
            }

            /// Child names via prefix scan over the flat table (explicit dirs
            /// plus implied parents), deduplicated and unsorted, without
            /// `.`/`..` (there are none in the table). Missing paths (no entry,
            /// no children, not root) report ENOENT; files report ENOTDIR.
            /// `nil` on error with `lastErrno` set. Caller holds `stateLock`.
            private func scanDirectory(_ path: String) -> [String]? {
                var p = path
                while p.count > 1, p.hasSuffix("/") { p.removeLast() }
                if p.isEmpty {
                    lastErrno = 2  // ENOENT
                    return nil
                }
                if files[p] != nil, !directories.contains(p) {
                    lastErrno = 20  // ENOTDIR
                    return nil
                }
                let prefix = p == "/" ? "/" : p + "/"
                var names: [String] = []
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
                        names.append(name)
                    }
                }
                for key in files.keys { emit(key) }
                for dir in directories { emit(dir) }
                for link in symlinks.keys { emit(link) }
                guard found else {
                    lastErrno = 2  // ENOENT
                    return nil
                }
                return names
            }

            /// Opens a directory scan (see `scanDirectory`); the cursor owns
            /// the materialized names.
            public func listdirOpen(path: String) -> UnsafeMutableRawPointer? {
                let names: [String]? = stateLock.withLock { _ in scanDirectory(path) }
                guard let names else { return nil }
                return Unmanaged.passRetained(VirtualDirCursor(names)).toOpaque()
            }

            /// Writes the next materialized name into `buffer`.
            public func listdirNext(
                cursor: UnsafeMutableRawPointer?,
                buffer: UnsafeMutablePointer<CChar>?,
                capacity: Int
            ) -> Int32 {
                guard let cursor, let buffer, capacity > 0 else {
                    stateLock.withLock { _ in lastErrno = 22 }  // EINVAL
                    return -1
                }
                let scan = Unmanaged<VirtualDirCursor>.fromOpaque(cursor).takeUnretainedValue()
                guard scan.index < scan.names.count else { return 0 }
                let name = scan.names[scan.index]
                scan.index += 1
                let utf8 = name.utf8
                guard utf8.count < capacity else {
                    stateLock.withLock { _ in lastErrno = platform == .darwin ? 63 : 36 }  // ENAMETOOLONG
                    return -1
                }
                var i = 0
                for byte in utf8 {
                    buffer[i] = CChar(bitPattern: byte)
                    i += 1
                }
                buffer[i] = 0
                return 1
            }

            /// Releases a cursor from `listdirOpen`.
            public func listdirClose(cursor: UnsafeMutableRawPointer?) -> Int32 {
                guard let cursor else { return -1 }
                Unmanaged<VirtualDirCursor>.fromOpaque(cursor).release()
                return 0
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

            /// Staged standard input, consumed by the next spawns of `path`.
            ///
            /// Batch/redirect stdin only: handlers run synchronously at spawn and
            /// empty pipes read EOF, so truly interactive prompt-response sessions
            /// cannot be simulated — preload the fixed input instead. The fixture
            /// persists until replaced or cleared; reads after exhaustion see EOF
            /// via the normal empty-pipe rule.
            public var stagedStdin: [String: [UInt8]] = [:]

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
        }
    #endif

#endif
