// Sources/Core/OS/IOBackend.swift

import CoreCxx

#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#elseif canImport(Musl)
    import Musl
#endif

extension IO {
    /// Platform semantics for virtual and host IO backends.
    public enum Platform: Sendable, BitwiseCopyable, Equatable, Hashable {
        case darwin
        case linux
        case freestanding

        public static var current: Self {
            #if canImport(Darwin)
                return .darwin
            #elseif canImport(Glibc) || canImport(Musl)
                return .linux
            #else
                return .freestanding
            #endif
        }
    }
}

public typealias OpenHook = @convention(c) (UnsafeMutableRawPointer?, UnsafePointer<CChar>?, Int32, UInt32) -> Int32
public typealias OpenAtHook =
    @convention(c) (UnsafeMutableRawPointer?, Int32, UnsafePointer<CChar>?, Int32, UInt32) -> Int32
public typealias CloseHook = @convention(c) (UnsafeMutableRawPointer?, Int32) -> Int32
public typealias ReadHook = @convention(c) (UnsafeMutableRawPointer?, Int32, UnsafeMutableRawPointer?, Int) -> Int
public typealias WriteHook = @convention(c) (UnsafeMutableRawPointer?, Int32, UnsafeRawPointer?, Int) -> Int
public typealias SendHook =
    @convention(c) (UnsafeMutableRawPointer?, Int32, UnsafeRawPointer?, Int, Int32) -> Int
public typealias PReadHook =
    @convention(c) (UnsafeMutableRawPointer?, Int32, UnsafeMutableRawPointer?, Int, Int64) -> Int
public typealias PWriteHook = @convention(c) (UnsafeMutableRawPointer?, Int32, UnsafeRawPointer?, Int, Int64) -> Int
public typealias SeekHook = @convention(c) (UnsafeMutableRawPointer?, Int32, Int64, Int32) -> Int64
public typealias SyncHook = @convention(c) (UnsafeMutableRawPointer?, Int32) -> Int32
public typealias PipeHook = @convention(c) (UnsafeMutableRawPointer?, UnsafeMutablePointer<Int32>?, Int32) -> Int32
public typealias LockHook = @convention(c) (UnsafeMutableRawPointer?, Int32, Int32) -> Int32
public typealias StatHook =
    @convention(c) (
        UnsafeMutableRawPointer?,
        Int32,
        UnsafeMutablePointer<UInt64>?,
        UnsafeMutablePointer<UInt32>?,
        UnsafeMutablePointer<Int64>?,
        UnsafeMutablePointer<UInt64>?
    ) -> Int32
public typealias TruncateHook = @convention(c) (UnsafeMutableRawPointer?, Int32, Int64) -> Int32
public typealias DuplicateHook = @convention(c) (UnsafeMutableRawPointer?, Int32) -> Int32
public typealias IsNonBlockingHook = @convention(c) (UnsafeMutableRawPointer?, Int32) -> Int32
public typealias SetNonBlockingHook = @convention(c) (UnsafeMutableRawPointer?, Int32, Int32) -> Int32
public typealias WritevHook = @convention(c) (UnsafeMutableRawPointer?, Int32, UnsafeRawPointer?, Int32) -> Int
public typealias ReadvHook = @convention(c) (UnsafeMutableRawPointer?, Int32, UnsafeMutableRawPointer?, Int32) -> Int
public typealias UnlinkHook = @convention(c) (UnsafeMutableRawPointer?, UnsafePointer<CChar>?) -> Int32
public typealias MkdirHook = @convention(c) (UnsafeMutableRawPointer?, UnsafePointer<CChar>?, UInt32) -> Int32
public typealias RmdirHook = @convention(c) (UnsafeMutableRawPointer?, UnsafePointer<CChar>?) -> Int32
public typealias ListDirVisit = @convention(c) (UnsafeMutableRawPointer?, UnsafePointer<CChar>?) -> Void
public typealias ListDirHook =
    @convention(c) (
        UnsafeMutableRawPointer?, UnsafePointer<CChar>?, UnsafeMutableRawPointer?, ListDirVisit?
    ) -> Int32
public typealias GetcwdHook = @convention(c) (UnsafeMutableRawPointer?, UnsafeMutableRawPointer?, Int) -> Int32
public typealias RealpathHook =
    @convention(c) (
        UnsafeMutableRawPointer?, UnsafePointer<CChar>?, UnsafeMutableRawPointer?, Int
    ) -> Int32
public typealias TerminalWidthHook = @convention(c) (UnsafeMutableRawPointer?) -> Int32
public typealias IsTerminalHook = @convention(c) (UnsafeMutableRawPointer?, Int32) -> Int32
public typealias RenameHook =
    @convention(c) (UnsafeMutableRawPointer?, UnsafePointer<CChar>?, UnsafePointer<CChar>?) -> Int32
public typealias GetErrnoHook = @convention(c) (UnsafeMutableRawPointer?) -> Int32
public typealias SocketHook = @convention(c) (UnsafeMutableRawPointer?, Int32, Int32, Int32, Int32, Int32) -> Int32
public typealias SocketPairHook =
    @convention(c) (UnsafeMutableRawPointer?, Int32, Int32, Int32, Int32, Int32, UnsafeMutablePointer<Int32>?) -> Int32
public typealias BindHook = @convention(c) (UnsafeMutableRawPointer?, Int32, UnsafeRawPointer?, UInt32) -> Int32
public typealias ListenHook = @convention(c) (UnsafeMutableRawPointer?, Int32, Int32) -> Int32
public typealias AcceptHook =
    @convention(c) (
        UnsafeMutableRawPointer?, Int32, UnsafeMutableRawPointer?, UnsafeMutablePointer<UInt32>?, Int32, Int32
    )
    -> Int32
public typealias ConnectHook = @convention(c) (UnsafeMutableRawPointer?, Int32, UnsafeRawPointer?, UInt32) -> Int32
public typealias ShutdownHook = @convention(c) (UnsafeMutableRawPointer?, Int32, Int32) -> Int32
public typealias GetSockNameHook =
    @convention(c) (UnsafeMutableRawPointer?, Int32, UnsafeMutableRawPointer?, UnsafeMutablePointer<UInt32>?) -> Int32
public typealias GetPeerNameHook =
    @convention(c) (UnsafeMutableRawPointer?, Int32, UnsafeMutableRawPointer?, UnsafeMutablePointer<UInt32>?) -> Int32
public typealias SetSockOptHook =
    @convention(c) (UnsafeMutableRawPointer?, Int32, Int32, Int32, UnsafeRawPointer?, UInt32) -> Int32
public typealias GetSockOptHook =
    @convention(c) (
        UnsafeMutableRawPointer?, Int32, Int32, Int32, UnsafeMutableRawPointer?, UnsafeMutablePointer<UInt32>?
    )
    -> Int32
public typealias ReactorCreateHook = @convention(c) (UnsafeMutableRawPointer?, Int32) -> Int32
public typealias ReactorCtlHook =
    @convention(c) (UnsafeMutableRawPointer?, Int32, Int32, Int32, UInt32, UInt64) -> Int32
public typealias ReactorPollHook =
    @convention(c) (UnsafeMutableRawPointer?, Int32, UnsafeMutableRawPointer?, Int32, Int64) -> Int32
public typealias ProcessSpawnHook =
    @convention(c) (
        UnsafeMutableRawPointer?,
        UnsafeMutablePointer<Int32>?,
        UnsafeMutablePointer<Int32>?,
        UnsafePointer<CChar>,
        UnsafePointer<UnsafePointer<CChar>?>,
        UnsafePointer<UnsafePointer<CChar>?>?,
        UnsafeRawPointer?
    ) -> Int32
public typealias ProcessWaitPidHook =
    @convention(c) (
        UnsafeMutableRawPointer?,
        Int32,
        Int32,
        UnsafeMutablePointer<Int32>?,
        Int32
    ) -> Int32
public typealias ProcessKillHook =
    @convention(c) (
        UnsafeMutableRawPointer?,
        Int32,
        Int32,
        Int32,
        Int32
    ) -> Int32
public typealias ProcessPeekExitedHook =
    @convention(c) (
        UnsafeMutableRawPointer?,
        Int32
    ) -> Int32
public typealias AccessHook =
    @convention(c) (
        UnsafeMutableRawPointer?,
        UnsafePointer<CChar>?,
        Int32
    ) -> Int32
public typealias VolumeInfoHook =
    @convention(c) (
        UnsafeMutableRawPointer?,
        UnsafePointer<CChar>?,
        UnsafeMutablePointer<UInt64>?,
        UnsafeMutablePointer<UInt64>?,
        UnsafeMutablePointer<UInt64>?,
        UnsafeMutablePointer<UInt64>?
    ) -> Int32
public typealias PollHook =
    @convention(c) (
        UnsafeMutableRawPointer?,
        Int32,
        UInt32,
        Int32,
        UnsafeMutablePointer<UInt32>?
    ) -> Int32
public typealias PreallocateHook =
    @convention(c) (
        UnsafeMutableRawPointer?,
        Int32,
        UInt64
    ) -> Int32

/// Portable vector descriptor matching POSIX `struct iovec` memory layout (16 bytes on 64-bit platforms).
@usableFromInline
@frozen
package struct IOVec: BitwiseCopyable, @unchecked Sendable {
    @usableFromInline package var base: UnsafeMutableRawPointer?
    @usableFromInline package var len: Int

    @inlinable
    package init(base: UnsafeMutableRawPointer?, len: Int) {
        self.base = base
        self.len = len
    }
}

extension IO {
    /// The active I/O backend hook table for descriptor operations.
    ///
    /// Dual-mode design mirroring `ClockBackend`:
    /// - On hosted systems (`#if !Embedded`), defaults to direct POSIX kernel syscalls.
    /// - On bare-metal embedded targets, firmware installs hardware UART/SPI/flash hooks at boot.
    /// - In test environments, `FS.File.withBackend` allows deterministic mock I/O testing.
    public struct Backend: Copyable, @unchecked Sendable {
        public var openHook: OpenHook
        public var openatHook: OpenAtHook
        public var closeHook: CloseHook
        public var readHook: ReadHook
        public var writeHook: WriteHook
        public var sendHook: SendHook
        public var preadHook: PReadHook
        public var pwriteHook: PWriteHook
        public var seekHook: SeekHook
        public var syncHook: SyncHook
        public var pipeHook: PipeHook
        public var flockHook: LockHook
        public var statHook: StatHook
        public var truncateHook: TruncateHook
        public var duplicateHook: DuplicateHook
        public var isNonBlockingHook: IsNonBlockingHook
        public var setNonBlockingHook: SetNonBlockingHook
        public var writevHook: WritevHook
        public var readvHook: ReadvHook
        public var unlinkHook: UnlinkHook
        public var mkdirHook: MkdirHook
        public var rmdirHook: RmdirHook
        public var listDirHook: ListDirHook
        public var getcwdHook: GetcwdHook
        public var realpathHook: RealpathHook
        public var terminalWidthHook: TerminalWidthHook
        public var isTerminalHook: IsTerminalHook
        public var renameHook: RenameHook
        public var getErrnoHook: GetErrnoHook
        public var socketHook: SocketHook
        public var socketPairHook: SocketPairHook
        public var bindHook: BindHook
        public var listenHook: ListenHook
        public var acceptHook: AcceptHook
        public var connectHook: ConnectHook
        public var shutdownHook: ShutdownHook
        public var getSockNameHook: GetSockNameHook
        public var getPeerNameHook: GetPeerNameHook
        public var setSockOptHook: SetSockOptHook
        public var getSockOptHook: GetSockOptHook
        public var reactorCreateHook: ReactorCreateHook
        public var reactorCtlHook: ReactorCtlHook
        public var reactorPollHook: ReactorPollHook
        public var processSpawnHook: ProcessSpawnHook
        public var processWaitPidHook: ProcessWaitPidHook
        public var processKillHook: ProcessKillHook
        public var processPeekExitedHook: ProcessPeekExitedHook
        public var accessHook: AccessHook
        public var volumeInfoHook: VolumeInfoHook
        public var pollHook: PollHook
        public var preallocateHook: PreallocateHook
        public var platform: Platform
        public var context: UnsafeMutableRawPointer?
        /// Retains the hook owner (e.g. a `VirtualIO` or `MockBackend`), keeping
        /// the `context` pointer valid for as long as any copy of this backend
        /// — including copies held by reactor worker threads — is alive.
        /// `nil` for ownerless (host/unconfigured) backends: no ARC traffic.
        @diagnose(
            ExistentialType, as: ignored,
            reason: "Type-erased owner handle; must retain VirtualIO or MockBackend uniformly")
        public var owner: AnyObject?

        #if CORE_HAS_HOST_OS || (!CORE_FREESTANDING && !hasFeature(Embedded) && !Embedded && (canImport(Darwin) || (os(Linux) && (canImport(Glibc) || canImport(Musl)))))
            /// The default process-wide host POSIX I/O backend.
            public static nonisolated(unsafe) var defaultBackend = IO.Backend(
                open: hostOpen,
                close: hostClose,
                read: hostRead,
                write: hostWrite,
                pread: hostPRead,
                pwrite: hostPWrite,
                seek: hostSeek,
                sync: hostSync,
                pipe: hostPipe,
                flock: hostLock,
                stat: hostStat,
                truncate: hostTruncate,
                duplicate: hostDuplicate,
                isNonBlocking: hostIsNonBlocking,
                setNonBlocking: hostSetNonBlocking,
                writev: hostWritev,
                readv: hostReadv
            )
        #else
            /// The default process-wide I/O backend. Starts unconfigured on embedded firmware.
            public static nonisolated(unsafe) var defaultBackend = IO.Backend(
                open: unconfiguredOpen,
                close: unconfiguredClose,
                read: unconfiguredRead,
                write: unconfiguredWrite,
                pread: unconfiguredPRead,
                pwrite: unconfiguredPWrite,
                seek: unconfiguredSeek,
                sync: unconfiguredSync,
                pipe: unconfiguredPipe,
                flock: unconfiguredLock,
                stat: unconfiguredStat,
                truncate: unconfiguredTruncate,
                duplicate: unconfiguredDuplicate,
                isNonBlocking: unconfiguredIsNonBlocking,
                setNonBlocking: unconfiguredSetNonBlocking,
                writev: unconfiguredWritev,
                readv: unconfiguredReadv
            )
        #endif

        #if !Embedded
            /// Task-local scoped I/O backend for concurrency isolation.
            @TaskLocal
            public static var localBackend: IO.Backend?
        #endif

        /// The active I/O backend (Task-local override if active, else `defaultBackend`).
        public static var current: IO.Backend {
            get {
                #if !Embedded
                    if let local = localBackend {
                        return local
                    }
                #endif
                return defaultBackend
            }
            set {
                defaultBackend = newValue
            }
        }

        /// Temporarily installs a custom I/O backend for the duration of `body`.
        @inlinable
        public static func with<R, E: Swift.Error>(_ newBackend: IO.Backend, _ body: () throws(E) -> R) rethrows -> R {
            #if !Embedded
                return try $localBackend.withValue(newBackend) {
                    try body()
                }
            #else
                let previous = defaultBackend
                defaultBackend = newBackend
                defer { defaultBackend = previous }
                return try body()
            #endif
        }

        #if !Embedded
            /// Asynchronously installs a custom I/O backend for the duration of `body`.
            @inlinable
            public static func with<R, E: Swift.Error>(_ newBackend: IO.Backend, _ body: () async throws(E) -> R)
                async rethrows
                -> R
            {
                #if AsyncIO
                    let driver = try? IO.Reactor.Driver(backend: newBackend)
                    return try await $localBackend.withValue(newBackend) {
                        try await IO.Reactor.Driver.$current.withValue(driver) {
                            try await body()
                        }
                    }
                #else
                    return try await $localBackend.withValue(newBackend) {
                        try await body()
                    }
                #endif
            }
        #endif

        #if !Embedded
            public static var host: Self {
                defaultBackend
            }
        #endif

        public init(
            open: OpenHook,
            close: CloseHook,
            read: ReadHook,
            write: WriteHook,
            pread: PReadHook,
            pwrite: PWriteHook,
            seek: SeekHook,
            sync: SyncHook,
            pipe: PipeHook,
            flock: LockHook,
            stat: StatHook,
            truncate: TruncateHook,
            duplicate: DuplicateHook,
            isNonBlocking: IsNonBlockingHook,
            setNonBlocking: SetNonBlockingHook,
            writev: WritevHook,
            readv: ReadvHook,
            openat: OpenAtHook? = nil,
            unlink: UnlinkHook? = nil,
            mkdir: MkdirHook? = nil,
            rmdir: RmdirHook? = nil,
            listDir: ListDirHook? = nil,
            getcwd: GetcwdHook? = nil,
            realpath: RealpathHook? = nil,
            terminalWidth: TerminalWidthHook? = nil,
            isTerminal: IsTerminalHook? = nil,
            rename: RenameHook? = nil,
            getErrno: GetErrnoHook? = nil,
            socket: SocketHook? = nil,
            socketpair: SocketPairHook? = nil,
            bind: BindHook? = nil,
            listen: ListenHook? = nil,
            accept: AcceptHook? = nil,
            connect: ConnectHook? = nil,
            shutdown: ShutdownHook? = nil,
            getsockname: GetSockNameHook? = nil,
            getpeername: GetPeerNameHook? = nil,
            setsockopt: SetSockOptHook? = nil,
            getsockopt: GetSockOptHook? = nil,
            send: SendHook? = nil,
            reactorCreate: ReactorCreateHook? = nil,
            reactorCtl: ReactorCtlHook? = nil,
            reactorPoll: ReactorPollHook? = nil,
            processSpawn: ProcessSpawnHook? = nil,
            processWaitPid: ProcessWaitPidHook? = nil,
            processKill: ProcessKillHook? = nil,
            processPeekExited: ProcessPeekExitedHook? = nil,
            access: AccessHook? = nil,
            volumeInfo: VolumeInfoHook? = nil,
            poll: PollHook? = nil,
            preallocate: PreallocateHook? = nil,
            platform: Platform = .current,
            context: UnsafeMutableRawPointer? = nil
        ) {
            self.openHook = open
            self.closeHook = close
            self.readHook = read
            self.writeHook = write
            self.preadHook = pread
            self.pwriteHook = pwrite
            self.seekHook = seek
            self.syncHook = sync
            self.pipeHook = pipe
            self.flockHook = flock
            self.statHook = stat
            self.truncateHook = truncate
            self.duplicateHook = duplicate
            self.isNonBlockingHook = isNonBlocking
            self.setNonBlockingHook = setNonBlocking
            self.writevHook = writev
            self.readvHook = readv
            #if CORE_HAS_HOST_OS || (!CORE_FREESTANDING && !hasFeature(Embedded) && !Embedded && (canImport(Darwin) || (os(Linux) && (canImport(Glibc) || canImport(Musl)))))
                self.openatHook = openat ?? hostOpenAt
                self.unlinkHook = unlink ?? hostUnlink
                self.mkdirHook = mkdir ?? hostMkdir
                self.rmdirHook = rmdir ?? hostRmdir
                self.listDirHook = listDir ?? hostListDir
                self.getcwdHook = getcwd ?? hostGetcwd
                self.realpathHook = realpath ?? hostRealpath
                self.terminalWidthHook = terminalWidth ?? hostTerminalWidth
                self.isTerminalHook = isTerminal ?? hostIsTerminal
                self.renameHook = rename ?? hostRename
                self.getErrnoHook = getErrno ?? hostGetErrno
                self.socketHook = socket ?? hostSocket
                self.socketPairHook = socketpair ?? hostSocketPair
                self.bindHook = bind ?? hostBind
                self.listenHook = listen ?? hostListen
                self.acceptHook = accept ?? hostAccept
                self.connectHook = connect ?? hostConnect
                self.shutdownHook = shutdown ?? hostShutdown
                self.getSockNameHook = getsockname ?? hostGetSockName
                self.getPeerNameHook = getpeername ?? hostGetPeerName
                self.setSockOptHook = setsockopt ?? hostSetSockOpt
                self.getSockOptHook = getsockopt ?? hostGetSockOpt
                self.sendHook = send ?? hostSend
                self.reactorCreateHook = reactorCreate ?? hostReactorCreate
                self.reactorCtlHook = reactorCtl ?? hostReactorCtl
                self.reactorPollHook = reactorPoll ?? hostReactorPoll
                self.processSpawnHook = processSpawn ?? hostProcessSpawn
                self.processWaitPidHook = processWaitPid ?? hostProcessWaitPid
                self.processKillHook = processKill ?? hostProcessKill
                self.processPeekExitedHook = processPeekExited ?? hostProcessPeekExited
                self.accessHook = access ?? hostAccess
                self.volumeInfoHook = volumeInfo ?? hostVolumeInfo
                self.pollHook = poll ?? hostPoll
                self.preallocateHook = preallocate ?? hostPreallocate
            #else
                self.openatHook = openat ?? unconfiguredOpenAt
                self.unlinkHook = unlink ?? unconfiguredUnlink
                self.mkdirHook = mkdir ?? unconfiguredMkdir
                self.rmdirHook = rmdir ?? unconfiguredRmdir
                self.listDirHook = listDir ?? unconfiguredListDir
                self.getcwdHook = getcwd ?? unconfiguredGetcwd
                self.realpathHook = realpath ?? unconfiguredRealpath
                self.terminalWidthHook = terminalWidth ?? unconfiguredTerminalWidth
                self.isTerminalHook = isTerminal ?? unconfiguredIsTerminal
                self.renameHook = rename ?? unconfiguredRename
                self.getErrnoHook = getErrno ?? unconfiguredGetErrno
                self.socketHook = socket ?? unconfiguredSocket
                self.socketPairHook = socketpair ?? unconfiguredSocketPair
                self.bindHook = bind ?? unconfiguredBind
                self.listenHook = listen ?? unconfiguredListen
                self.acceptHook = accept ?? unconfiguredAccept
                self.connectHook = connect ?? unconfiguredConnect
                self.shutdownHook = shutdown ?? unconfiguredShutdown
                self.getSockNameHook = getsockname ?? unconfiguredGetSockName
                self.getPeerNameHook = getpeername ?? unconfiguredGetPeerName
                self.setSockOptHook = setsockopt ?? unconfiguredSetSockOpt
                self.getSockOptHook = getsockopt ?? unconfiguredGetSockOpt
                self.sendHook = send ?? unconfiguredSend
                self.reactorCreateHook = reactorCreate ?? unconfiguredReactorCreate
                self.reactorCtlHook = reactorCtl ?? unconfiguredReactorCtl
                self.reactorPollHook = reactorPoll ?? unconfiguredReactorPoll
                self.processSpawnHook = processSpawn ?? unconfiguredProcessSpawn
                self.processWaitPidHook = processWaitPid ?? unconfiguredProcessWaitPid
                self.processKillHook = processKill ?? unconfiguredProcessKill
                self.processPeekExitedHook = processPeekExited ?? unconfiguredProcessPeekExited
                self.accessHook = access ?? unconfiguredAccess
                self.volumeInfoHook = volumeInfo ?? unconfiguredVolumeInfo
                self.pollHook = poll ?? unconfiguredPoll
                self.preallocateHook = preallocate ?? unconfiguredPreallocate
            #endif
            self.platform = platform
            self.context = context
        }

        /// Returns a new backend derived from this backend, with the specified C hooks overridden.
        public func overriding(
            open: OpenHook? = nil,
            close: CloseHook? = nil,
            read: ReadHook? = nil,
            write: WriteHook? = nil,
            pread: PReadHook? = nil,
            pwrite: PWriteHook? = nil,
            seek: SeekHook? = nil,
            sync: SyncHook? = nil,
            pipe: PipeHook? = nil,
            flock: LockHook? = nil,
            stat: StatHook? = nil,
            truncate: TruncateHook? = nil,
            duplicate: DuplicateHook? = nil,
            isNonBlocking: IsNonBlockingHook? = nil,
            setNonBlocking: SetNonBlockingHook? = nil,
            writev: WritevHook? = nil,
            readv: ReadvHook? = nil,
            openat: OpenAtHook? = nil,
            unlink: UnlinkHook? = nil,
            mkdir: MkdirHook? = nil,
            rmdir: RmdirHook? = nil,
            listDir: ListDirHook? = nil,
            getcwd: GetcwdHook? = nil,
            realpath: RealpathHook? = nil,
            terminalWidth: TerminalWidthHook? = nil,
            isTerminal: IsTerminalHook? = nil,
            rename: RenameHook? = nil,
            getErrno: GetErrnoHook? = nil,
            socket: SocketHook? = nil,
            socketpair: SocketPairHook? = nil,
            bind: BindHook? = nil,
            listen: ListenHook? = nil,
            accept: AcceptHook? = nil,
            connect: ConnectHook? = nil,
            shutdown: ShutdownHook? = nil,
            getsockname: GetSockNameHook? = nil,
            getpeername: GetPeerNameHook? = nil,
            setsockopt: SetSockOptHook? = nil,
            getsockopt: GetSockOptHook? = nil,
            send: SendHook? = nil,
            reactorCreate: ReactorCreateHook? = nil,
            reactorCtl: ReactorCtlHook? = nil,
            reactorPoll: ReactorPollHook? = nil,
            processSpawn: ProcessSpawnHook? = nil,
            processWaitPid: ProcessWaitPidHook? = nil,
            processKill: ProcessKillHook? = nil,
            processPeekExited: ProcessPeekExitedHook? = nil,
            access: AccessHook? = nil,
            volumeInfo: VolumeInfoHook? = nil,
            poll: PollHook? = nil,
            preallocate: PreallocateHook? = nil,
            platform: Platform? = nil,
            context: UnsafeMutableRawPointer? = nil
        ) -> Self {
            var copy = self
            if let open { copy.openHook = open }
            if let close { copy.closeHook = close }
            if let read { copy.readHook = read }
            if let write { copy.writeHook = write }
            if let send { copy.sendHook = send }
            if let pread { copy.preadHook = pread }
            if let pwrite { copy.pwriteHook = pwrite }
            if let seek { copy.seekHook = seek }
            if let sync { copy.syncHook = sync }
            if let pipe { copy.pipeHook = pipe }
            if let flock { copy.flockHook = flock }
            if let stat { copy.statHook = stat }
            if let truncate { copy.truncateHook = truncate }
            if let duplicate { copy.duplicateHook = duplicate }
            if let isNonBlocking { copy.isNonBlockingHook = isNonBlocking }
            if let setNonBlocking { copy.setNonBlockingHook = setNonBlocking }
            if let writev { copy.writevHook = writev }
            if let readv { copy.readvHook = readv }
            if let openat { copy.openatHook = openat }
            if let unlink { copy.unlinkHook = unlink }
            if let mkdir { copy.mkdirHook = mkdir }
            if let rmdir { copy.rmdirHook = rmdir }
            if let listDir { copy.listDirHook = listDir }
            if let getcwd { copy.getcwdHook = getcwd }
            if let realpath { copy.realpathHook = realpath }
            if let terminalWidth { copy.terminalWidthHook = terminalWidth }
            if let isTerminal { copy.isTerminalHook = isTerminal }
            if let rename { copy.renameHook = rename }
            if let getErrno { copy.getErrnoHook = getErrno }
            if let socket { copy.socketHook = socket }
            if let socketpair { copy.socketPairHook = socketpair }
            if let bind { copy.bindHook = bind }
            if let listen { copy.listenHook = listen }
            if let accept { copy.acceptHook = accept }
            if let connect { copy.connectHook = connect }
            if let shutdown { copy.shutdownHook = shutdown }
            if let getsockname { copy.getSockNameHook = getsockname }
            if let getpeername { copy.getPeerNameHook = getpeername }
            if let setsockopt { copy.setSockOptHook = setsockopt }
            if let getsockopt { copy.getSockOptHook = getsockopt }
            if let reactorCreate { copy.reactorCreateHook = reactorCreate }
            if let reactorCtl { copy.reactorCtlHook = reactorCtl }
            if let reactorPoll { copy.reactorPollHook = reactorPoll }
            if let processSpawn { copy.processSpawnHook = processSpawn }
            if let processWaitPid { copy.processWaitPidHook = processWaitPid }
            if let processKill { copy.processKillHook = processKill }
            if let processPeekExited { copy.processPeekExitedHook = processPeekExited }
            if let access { copy.accessHook = access }
            if let volumeInfo { copy.volumeInfoHook = volumeInfo }
            if let poll { copy.pollHook = poll }
            if let preallocate { copy.preallocateHook = preallocate }
            if let platform { copy.platform = platform }
            if let context { copy.context = context }
            return copy
        }

        // MARK: - Inlinable Forwarding Helpers

        public func open(_ path: UnsafePointer<CChar>?, _ flags: Int32, _ mode: UInt32) -> Int32 {
            openHook(context, path, flags, mode)
        }

        public func openat(_ dirfd: Int32, _ path: UnsafePointer<CChar>?, _ flags: Int32, _ mode: UInt32) -> Int32 {
            openatHook(context, dirfd, path, flags, mode)
        }

        #if FS
            /// Opens a path with FS.Flags, translating to this backend's platform
            /// ABI. Prefer over passing raw flag integers: the translation cannot
            /// mismatch the backend the way host-encoded bits can.
            public func openFile(
                _ path: UnsafePointer<CChar>?, flags: FS.Flags, _ mode: UInt32
            ) -> Int32 {
                open(path, flags.posixFlags(for: platform), mode)
            }

            /// openat with FS.Flags translated for this backend's platform.
            public func openFile(
                at dirfd: Int32, _ path: UnsafePointer<CChar>?, flags: FS.Flags, _ mode: UInt32
            ) -> Int32 {
                openat(dirfd, path, flags.posixFlags(for: platform), mode)
            }
        #endif

        public func close(_ fd: Int32) -> Int32 {
            closeHook(context, fd)
        }

        public func read(_ fd: Int32, _ buf: UnsafeMutableRawPointer?, _ count: Int) -> Int {
            readHook(context, fd, buf, count)
        }

        public func write(_ fd: Int32, _ buf: UnsafeRawPointer?, _ count: Int) -> Int {
            writeHook(context, fd, buf, count)
        }

        /// `send(2)` with explicit flags (e.g. `MSG_NOSIGNAL` on Linux, so a
        /// write to a dead peer surfaces `EPIPE` instead of killing the
        /// process with `SIGPIPE`). `flags: 0` is `write(2)`.
        public func send(_ fd: Int32, _ buf: UnsafeRawPointer?, _ count: Int, _ flags: Int32) -> Int {
            sendHook(context, fd, buf, count, flags)
        }

        public func pread(_ fd: Int32, _ buf: UnsafeMutableRawPointer?, _ count: Int, _ offset: Int64) -> Int {
            preadHook(context, fd, buf, count, offset)
        }

        public func pwrite(_ fd: Int32, _ buf: UnsafeRawPointer?, _ count: Int, _ offset: Int64) -> Int {
            pwriteHook(context, fd, buf, count, offset)
        }

        public func seek(_ fd: Int32, _ offset: Int64, _ whence: Int32) -> Int64 {
            seekHook(context, fd, offset, whence)
        }

        public func sync(_ fd: Int32) -> Int32 {
            syncHook(context, fd)
        }

        public func pipe(_ fds: UnsafeMutablePointer<Int32>?, _ flags: Int32) -> Int32 {
            pipeHook(context, fds, flags)
        }

        public func flock(_ fd: Int32, _ operation: Int32) -> Int32 {
            flockHook(context, fd, operation)
        }

        public func stat(
            _ fd: Int32,
            _ size: UnsafeMutablePointer<UInt64>?,
            _ mode: UnsafeMutablePointer<UInt32>?,
            _ mtime: UnsafeMutablePointer<Int64>?,
            _ device: UnsafeMutablePointer<UInt64>? = nil
        ) -> Int32 {
            statHook(context, fd, size, mode, mtime, device)
        }

        public func truncate(_ fd: Int32, _ length: Int64) -> Int32 {
            truncateHook(context, fd, length)
        }

        public func duplicate(_ fd: Int32) -> Int32 {
            duplicateHook(context, fd)
        }

        public func isNonBlocking(_ fd: Int32) -> Int32 {
            isNonBlockingHook(context, fd)
        }

        public func setNonBlocking(_ fd: Int32, _ enable: Int32) -> Int32 {
            setNonBlockingHook(context, fd, enable)
        }

        public func writev(_ fd: Int32, _ iov: UnsafeRawPointer?, _ count: Int32) -> Int {
            writevHook(context, fd, iov, count)
        }

        public func readv(_ fd: Int32, _ iov: UnsafeMutableRawPointer?, _ count: Int32) -> Int {
            readvHook(context, fd, iov, count)
        }

        public func unlink(_ path: UnsafePointer<CChar>?) -> Int32 {
            unlinkHook(context, path)
        }

        public func mkdir(_ path: UnsafePointer<CChar>?, _ mode: UInt32) -> Int32 {
            mkdirHook(context, path, mode)
        }

        public func rmdir(_ path: UnsafePointer<CChar>?) -> Int32 {
            rmdirHook(context, path)
        }

        public func listdir(
            _ path: UnsafePointer<CChar>?,
            _ visitCtx: UnsafeMutableRawPointer?,
            _ visit: ListDirVisit?
        ) -> Int32 {
            listDirHook(context, path, visitCtx, visit)
        }

        public func getcwd(_ buf: UnsafeMutableRawPointer?, _ count: Int) -> Int32 {
            getcwdHook(context, buf, count)
        }

        public func terminalWidth() -> Int32 {
            terminalWidthHook(context)
        }

        public func isTerminal(_ fd: Int32) -> Int32 {
            isTerminalHook(context, fd)
        }

        public func realpath(_ path: UnsafePointer<CChar>?, _ buf: UnsafeMutableRawPointer?, _ count: Int) -> Int32 {
            realpathHook(context, path, buf, count)
        }

        public func rename(_ oldPath: UnsafePointer<CChar>?, _ newPath: UnsafePointer<CChar>?) -> Int32 {
            renameHook(context, oldPath, newPath)
        }

        public func getErrno() -> Int32 {
            getErrnoHook(context)
        }

        public func socket(_ domain: Int32, _ type: Int32, _ protocol: Int32, _ nonblocking: Int32, _ cloexec: Int32)
            -> Int32
        {
            socketHook(context, domain, type, `protocol`, nonblocking, cloexec)
        }

        public func socketpair(
            _ domain: Int32, _ type: Int32, _ protocol: Int32, _ nonblocking: Int32, _ cloexec: Int32,
            _ fds: UnsafeMutablePointer<Int32>?
        ) -> Int32 {
            socketPairHook(context, domain, type, `protocol`, nonblocking, cloexec, fds)
        }

        public func bind(_ fd: Int32, _ addr: UnsafeRawPointer?, _ addrlen: UInt32) -> Int32 {
            bindHook(context, fd, addr, addrlen)
        }

        public func listen(_ fd: Int32, _ backlog: Int32) -> Int32 {
            listenHook(context, fd, backlog)
        }

        public func accept(
            _ fd: Int32, _ addr: UnsafeMutableRawPointer?, _ addrlen: UnsafeMutablePointer<UInt32>?,
            _ nonblocking: Int32,
            _ cloexec: Int32
        ) -> Int32 {
            acceptHook(context, fd, addr, addrlen, nonblocking, cloexec)
        }

        public func connect(_ fd: Int32, _ addr: UnsafeRawPointer?, _ addrlen: UInt32) -> Int32 {
            connectHook(context, fd, addr, addrlen)
        }

        public func shutdown(_ fd: Int32, _ how: Int32) -> Int32 {
            shutdownHook(context, fd, how)
        }

        public func getsockname(_ fd: Int32, _ addr: UnsafeMutableRawPointer?, _ addrlen: UnsafeMutablePointer<UInt32>?)
            -> Int32
        {
            getSockNameHook(context, fd, addr, addrlen)
        }

        public func getpeername(_ fd: Int32, _ addr: UnsafeMutableRawPointer?, _ addrlen: UnsafeMutablePointer<UInt32>?)
            -> Int32
        {
            getPeerNameHook(context, fd, addr, addrlen)
        }

        public func setsockopt(
            _ fd: Int32, _ level: Int32, _ optname: Int32, _ optval: UnsafeRawPointer?, _ optlen: UInt32
        ) -> Int32 {
            setSockOptHook(context, fd, level, optname, optval, optlen)
        }

        public func getsockopt(
            _ fd: Int32, _ level: Int32, _ optname: Int32, _ optval: UnsafeMutableRawPointer?,
            _ optlen: UnsafeMutablePointer<UInt32>?
        ) -> Int32 {
            getSockOptHook(context, fd, level, optname, optval, optlen)
        }

        public func reactorCreate(_ cloexec: Int32) -> Int32 {
            reactorCreateHook(context, cloexec)
        }

        public func reactorCtl(_ reactorFd: Int32, _ op: Int32, _ targetFd: Int32, _ interests: UInt32, _ token: UInt64)
            -> Int32
        {
            reactorCtlHook(context, reactorFd, op, targetFd, interests, token)
        }

        public func reactorPoll(
            _ reactorFd: Int32, _ events: UnsafeMutableRawPointer?, _ maxEvents: Int32, _ timeoutNanos: Int64
        ) -> Int32 {
            reactorPollHook(context, reactorFd, events, maxEvents, timeoutNanos)
        }

        public func processSpawn(
            outPid: UnsafeMutablePointer<Int32>?,
            outPidFd: UnsafeMutablePointer<Int32>?,
            path: UnsafePointer<CChar>,
            argv: UnsafePointer<UnsafePointer<CChar>?>,
            envp: UnsafePointer<UnsafePointer<CChar>?>?,
            actions: UnsafeRawPointer?
        ) -> Int32 {
            processSpawnHook(context, outPid, outPidFd, path, argv, envp, actions)
        }

        public func processWaitPid(
            _ pid: Int32, _ pidfd: Int32, _ outStatus: UnsafeMutablePointer<Int32>?, _ options: Int32
        ) -> Int32 {
            processWaitPidHook(context, pid, pidfd, outStatus, options)
        }

        public func processKill(
            _ pid: Int32, _ pidfd: Int32, _ signal: Int32, _ toProcessGroup: Int32
        ) -> Int32 {
            processKillHook(context, pid, pidfd, signal, toProcessGroup)
        }

        public func processPeekExited(_ pid: Int32) -> Bool {
            processPeekExitedHook(context, pid) != 0
        }

        public func access(_ path: UnsafePointer<CChar>?, _ mode: Int32) -> Int32 {
            accessHook(context, path, mode)
        }

        public func volumeInfo(
            _ path: UnsafePointer<CChar>?,
            _ outTotal: UnsafeMutablePointer<UInt64>?,
            _ outFree: UnsafeMutablePointer<UInt64>?,
            _ outAvailable: UnsafeMutablePointer<UInt64>?,
            _ outBlockSize: UnsafeMutablePointer<UInt64>?
        ) -> Int32 {
            volumeInfoHook(context, path, outTotal, outFree, outAvailable, outBlockSize)
        }

        public func poll(
            _ fd: Int32,
            _ interestRaw: UInt32,
            _ timeoutMs: Int32,
            _ outFlags: UnsafeMutablePointer<UInt32>?
        ) -> Int32 {
            pollHook(context, fd, interestRaw, timeoutMs, outFlags)
        }

        public func preallocate(_ fd: Int32, _ bytes: UInt64) -> Int32 {
            preallocateHook(context, fd, bytes)
        }

        public func lastError() -> IO.Error {
            let code = getErrno()
            return IO.Error.fromErrno(code, platform: platform)
        }

        /// Whether this backend's descriptors are real host fds that the
        /// shared host reactor can wait on. Virtual and mock backends carry
        /// an `owner` and need poll-sleep instead: the host reactor cannot
        /// see virtual fds (registration may fail fast or, worse, collide
        /// with an unrelated host fd and hang).
        @inlinable
        internal var usesHostReactor: Bool { owner == nil }
    }
}

#if CORE_HAS_HOST_OS || (!CORE_FREESTANDING && !hasFeature(Embedded) && !Embedded && (canImport(Darwin) || (os(Linux) && (canImport(Glibc) || canImport(Musl)))))
    @usableFromInline
    internal func hostOpen(
        _ context: UnsafeMutableRawPointer?,
        path: UnsafePointer<CChar>?,
        flags: Int32,
        mode: UInt32
    ) -> Int32 {
        guard let path else { return -1 }
        #if hasFeature(Embedded)
            return core_host_open(path, flags, mode)
        #elseif canImport(Darwin)
            return Darwin.open(path, flags, mode_t(mode))
        #elseif canImport(Glibc)
            return Glibc.open(path, flags, mode_t(mode))
        #elseif canImport(Musl)
            return Musl.open(path, flags, mode_t(mode))
        #endif
    }

    @usableFromInline
    internal func hostOpenAt(
        _ context: UnsafeMutableRawPointer?,
        dirfd: Int32,
        path: UnsafePointer<CChar>?,
        flags: Int32,
        mode: UInt32
    ) -> Int32 {
        guard let path else { return -1 }
        return core_openat(dirfd, path, flags, mode)
    }

    @usableFromInline
    internal func hostClose(_ context: UnsafeMutableRawPointer?, fd: Int32) -> Int32 {
        #if canImport(Darwin)
            return Darwin.close(fd)
        #elseif canImport(Glibc)
            return Glibc.close(fd)
        #elseif canImport(Musl)
            return Musl.close(fd)
        #endif
    }

    @usableFromInline
    internal func hostRead(_ context: UnsafeMutableRawPointer?, fd: Int32, buf: UnsafeMutableRawPointer?, count: Int)
        -> Int
    {
        guard let buf else { return -1 }
        #if canImport(Darwin)
            return Darwin.read(fd, buf, count)
        #elseif canImport(Glibc)
            return Glibc.read(fd, buf, count)
        #elseif canImport(Musl)
            return Musl.read(fd, buf, count)
        #endif
    }

    @usableFromInline
    internal func hostWrite(_ context: UnsafeMutableRawPointer?, fd: Int32, buf: UnsafeRawPointer?, count: Int) -> Int {
        guard let buf else { return -1 }
        #if canImport(Darwin)
            return Darwin.write(fd, buf, count)
        #elseif canImport(Glibc)
            return Glibc.write(fd, buf, count)
        #elseif canImport(Musl)
            return Musl.write(fd, buf, count)
        #endif
    }

    @usableFromInline
    internal func hostSend(
        _ context: UnsafeMutableRawPointer?, fd: Int32, buf: UnsafeRawPointer?, count: Int, flags: Int32
    ) -> Int {
        guard let buf else { return -1 }
        #if canImport(Darwin)
            return Darwin.send(fd, buf, count, flags)
        #elseif canImport(Glibc)
            return Glibc.send(fd, buf, count, flags)
        #elseif canImport(Musl)
            return Musl.send(fd, buf, count, flags)
        #endif
    }

    @usableFromInline
    internal func hostPRead(
        _ context: UnsafeMutableRawPointer?,
        fd: Int32,
        buf: UnsafeMutableRawPointer?,
        count: Int,
        offset: Int64
    ) -> Int {
        guard let buf else { return -1 }
        #if canImport(Darwin)
            return Darwin.pread(fd, buf, count, off_t(offset))
        #elseif canImport(Glibc)
            return Glibc.pread(fd, buf, count, off_t(offset))
        #elseif canImport(Musl)
            return Musl.pread(fd, buf, count, off_t(offset))
        #endif
    }

    @usableFromInline
    internal func hostPWrite(
        _ context: UnsafeMutableRawPointer?,
        fd: Int32,
        buf: UnsafeRawPointer?,
        count: Int,
        offset: Int64
    ) -> Int {
        guard let buf else { return -1 }
        #if canImport(Darwin)
            return Darwin.pwrite(fd, buf, count, off_t(offset))
        #elseif canImport(Glibc)
            return Glibc.pwrite(fd, buf, count, off_t(offset))
        #elseif canImport(Musl)
            return Musl.pwrite(fd, buf, count, off_t(offset))
        #endif
    }

    @usableFromInline
    internal func hostSeek(_ context: UnsafeMutableRawPointer?, fd: Int32, offset: Int64, whence: Int32) -> Int64 {
        #if canImport(Darwin)
            return Int64(Darwin.lseek(fd, off_t(offset), whence))
        #elseif canImport(Glibc)
            return Int64(Glibc.lseek(fd, off_t(offset), whence))
        #elseif canImport(Musl)
            return Int64(Musl.lseek(fd, off_t(offset), whence))
        #endif
    }

    @usableFromInline
    internal func hostSync(_ context: UnsafeMutableRawPointer?, fd: Int32) -> Int32 {
        return core_fdatasync(fd)
    }

    @usableFromInline
    internal func hostPipe(_ context: UnsafeMutableRawPointer?, fds: UnsafeMutablePointer<Int32>?, flags: Int32)
        -> Int32
    {
        guard let fds else { return -1 }
        return core_pipe2(fds, flags)
    }

    @usableFromInline
    internal func hostLock(_ context: UnsafeMutableRawPointer?, fd: Int32, operation: Int32) -> Int32 {
        return core_flock(fd, operation)
    }

    @usableFromInline
    internal func hostStat(
        _ context: UnsafeMutableRawPointer?,
        fd: Int32,
        outSize: UnsafeMutablePointer<UInt64>?,
        outMode: UnsafeMutablePointer<UInt32>?,
        outMTimeNanos: UnsafeMutablePointer<Int64>?,
        outDevice: UnsafeMutablePointer<UInt64>?
    ) -> Int32 {
        #if canImport(Darwin)
            var st = Darwin.stat()
            if Darwin.fstat(fd, &st) != 0 { return -1 }
            outSize?.pointee = UInt64(st.st_size)
            outMode?.pointee = UInt32(st.st_mode)
            let sec = Int64(st.st_mtimespec.tv_sec)
            let nsec = Int64(st.st_mtimespec.tv_nsec)
            let (scaled, mulOverflow) = sec.multipliedReportingOverflow(by: 1_000_000_000)
            let (stamped, addOverflow) = scaled.addingReportingOverflow(nsec)
            outMTimeNanos?.pointee = (mulOverflow || addOverflow) ? (sec < 0 ? .min : .max) : stamped
            outDevice?.pointee = UInt64(bitPattern: Int64(st.st_dev))
            return 0
        #elseif canImport(Glibc)
            var st = Glibc.stat()
            if Glibc.fstat(fd, &st) != 0 { return -1 }
            outSize?.pointee = UInt64(st.st_size)
            outMode?.pointee = UInt32(st.st_mode)
            let sec = Int64(st.st_mtim.tv_sec)
            let nsec = Int64(st.st_mtim.tv_nsec)
            let (scaled, mulOverflow) = sec.multipliedReportingOverflow(by: 1_000_000_000)
            let (stamped, addOverflow) = scaled.addingReportingOverflow(nsec)
            outMTimeNanos?.pointee = (mulOverflow || addOverflow) ? (sec < 0 ? .min : .max) : stamped
            outDevice?.pointee = UInt64(st.st_dev)
            return 0
        #elseif canImport(Musl)
            var st = Musl.stat()
            if Musl.fstat(fd, &st) != 0 { return -1 }
            outSize?.pointee = UInt64(st.st_size)
            outMode?.pointee = UInt32(st.st_mode)
            let sec = Int64(st.st_mtim.tv_sec)
            let nsec = Int64(st.st_mtim.tv_nsec)
            let (scaled, mulOverflow) = sec.multipliedReportingOverflow(by: 1_000_000_000)
            let (stamped, addOverflow) = scaled.addingReportingOverflow(nsec)
            outMTimeNanos?.pointee = (mulOverflow || addOverflow) ? (sec < 0 ? .min : .max) : stamped
            outDevice?.pointee = UInt64(st.st_dev)
            return 0
        #endif
    }

    @usableFromInline
    internal func hostTruncate(_ context: UnsafeMutableRawPointer?, fd: Int32, length: Int64) -> Int32 {
        core_ftruncate(fd, i64(length))
    }

    @usableFromInline
    internal func hostDuplicate(_ context: UnsafeMutableRawPointer?, fd: Int32) -> Int32 {
        core_duplicate(fd)
    }

    @usableFromInline
    internal func hostIsNonBlocking(_ context: UnsafeMutableRawPointer?, fd: Int32) -> Int32 {
        core_is_nonblocking(fd)
    }

    @usableFromInline
    internal func hostSetNonBlocking(_ context: UnsafeMutableRawPointer?, fd: Int32, enable: Int32) -> Int32 {
        core_set_nonblocking(fd, enable)
    }

    @usableFromInline
    internal func hostWritev(_ context: UnsafeMutableRawPointer?, fd: Int32, iovs: UnsafeRawPointer?, count: Int32)
        -> Int
    {
        Int(core_writev(fd, iovs, count))
    }

    @usableFromInline
    internal func hostReadv(
        _ context: UnsafeMutableRawPointer?, fd: Int32, iovs: UnsafeMutableRawPointer?, count: Int32
    )
        -> Int
    {
        Int(core_readv(fd, iovs, count))
    }

    @usableFromInline
    internal func hostTerminalWidth(_: UnsafeMutableRawPointer?) -> Int32 {
        // No ioctl under Embedded (variadic C is unimportable, and the
        // TIOCGWINSZ macro is absent from the embedded overlays): report
        // unknown and let the caller fall back (COLUMNS, then default).
        // Same shape as hostGetErrno above.
        #if hasFeature(Embedded)
            return 0
        #elseif canImport(Darwin)
            var ws = winsize()
            // Explicit UInt: Glibc's ioctl takes an unsigned request while
            // TIOCGWINSZ imports as Int32 there (Darwin accepts either).
            guard ioctl(STDOUT_FILENO, UInt(TIOCGWINSZ), &ws) == 0, ws.ws_col > 0 else { return 0 }
            return Int32(ws.ws_col)
        #elseif canImport(Glibc) || canImport(Musl)
            var ws = winsize()
            // Explicit UInt: Glibc's ioctl takes an unsigned request while
            // TIOCGWINSZ imports as Int32 there (Darwin accepts either).
            // Musl matches the Glibc spelling exactly (verified by musl-probe).
            guard ioctl(STDOUT_FILENO, UInt(TIOCGWINSZ), &ws) == 0, ws.ws_col > 0 else { return 0 }
            return Int32(ws.ws_col)
        #else
            return 0
        #endif
    }

    @usableFromInline
    internal func hostIsTerminal(_: UnsafeMutableRawPointer?, _ fd: Int32) -> Int32 {
        #if canImport(Darwin)
            return Darwin.isatty(fd)
        #elseif canImport(Glibc)
            return Glibc.isatty(fd)
        #elseif canImport(Musl)
            return Musl.isatty(fd)
        #else
            return 0
        #endif
    }

    @usableFromInline
    internal func hostGetErrno(_ context: UnsafeMutableRawPointer?) -> Int32 {
        #if hasFeature(Embedded)
            return core_host_errno()
        #elseif canImport(Darwin)
            return Darwin.errno
        #elseif canImport(Glibc)
            return Glibc.errno
        #elseif canImport(Musl)
            // Same-world rule (see hostErrno docs): musl errno comes from
            // the C shim, not from any assumption about the Musl module.
            return core_host_errno()
        #else
            return 0
        #endif
    }

    @usableFromInline
    internal func hostZeroErrno() {
        #if hasFeature(Embedded)
            core_host_errno_set(0)
        #elseif canImport(Darwin)
            Darwin.errno = 0
        #elseif canImport(Glibc)
            Glibc.errno = 0
        #elseif canImport(Musl)
            core_host_errno_set(0)
        #endif
    }

    /// Host errno read, symmetric with `hostZeroErrno`. Deliberately NOT the
    /// `getErrno` hook: these run in host implementations where the errno
    /// was set by host syscalls, so the value must come from the same world
    /// that produced it — routing through the (possibly virtual) hook could
    /// mix worlds (zero host, read virtual).
    @usableFromInline
    internal func hostErrno() -> Int32 {
        #if hasFeature(Embedded)
            return core_host_errno()
        #elseif canImport(Darwin)
            return Darwin.errno
        #elseif canImport(Glibc)
            return Glibc.errno
        #elseif canImport(Musl)
            // Same-world rule (see hostErrno docs): musl errno comes from
            // the C shim, not from any assumption about the Musl module.
            return core_host_errno()
        #else
            return 0
        #endif
    }

    @usableFromInline
    internal func hostUnlink(_ context: UnsafeMutableRawPointer?, path: UnsafePointer<CChar>?) -> Int32 {
        guard let path else { return -1 }
        #if canImport(Darwin)
            return Darwin.unlink(path)
        #elseif canImport(Glibc)
            return Glibc.unlink(path)
        #elseif canImport(Musl)
            return Musl.unlink(path)
        #else
            return -1
        #endif
    }

    @usableFromInline
    internal func hostMkdir(_ context: UnsafeMutableRawPointer?, path: UnsafePointer<CChar>?, mode: UInt32) -> Int32 {
        guard let path else { return -1 }
        #if canImport(Darwin)
            return Darwin.mkdir(path, mode_t(mode))
        #elseif canImport(Glibc)
            return Glibc.mkdir(path, mode)
        #elseif canImport(Musl)
            return Musl.mkdir(path, mode)
        #else
            return -1
        #endif
    }

    @usableFromInline
    internal func hostRmdir(_ context: UnsafeMutableRawPointer?, path: UnsafePointer<CChar>?) -> Int32 {
        guard let path else { return -1 }
        #if canImport(Darwin)
            return Darwin.rmdir(path)
        #elseif canImport(Glibc)
            return Glibc.rmdir(path)
        #elseif canImport(Musl)
            return Musl.rmdir(path)
        #else
            return -1
        #endif
    }

    @usableFromInline
    internal func hostGetcwd(_: UnsafeMutableRawPointer?, buf: UnsafeMutableRawPointer?, count: Int) -> Int32 {
        guard let buf else { return -1 }
        #if canImport(Darwin)
            return Darwin.getcwd(buf.assumingMemoryBound(to: CChar.self), count) == nil ? -1 : 0
        #elseif canImport(Glibc)
            return Glibc.getcwd(buf.assumingMemoryBound(to: CChar.self), count) == nil ? -1 : 0
        #elseif canImport(Musl)
            return Musl.getcwd(buf.assumingMemoryBound(to: CChar.self), count) == nil ? -1 : 0
        #else
            return -1
        #endif
    }

    @usableFromInline
    internal func hostRealpath(
        _ context: UnsafeMutableRawPointer?,
        path: UnsafePointer<CChar>?,
        buf: UnsafeMutableRawPointer?,
        count: Int
    ) -> Int32 {
        guard let path, let buf else { return -1 }
        #if canImport(Darwin)
            return Darwin.realpath(path, buf.assumingMemoryBound(to: CChar.self)) == nil ? -1 : 0
        #elseif canImport(Glibc)
            return Glibc.realpath(path, buf.assumingMemoryBound(to: CChar.self)) == nil ? -1 : 0
        #elseif canImport(Musl)
            return Musl.realpath(path, buf.assumingMemoryBound(to: CChar.self)) == nil ? -1 : 0
        #else
            return -1
        #endif
    }

    @usableFromInline
    internal func hostListDir(
        _ context: UnsafeMutableRawPointer?,
        _ cPath: UnsafePointer<CChar>?,
        _ visitCtx: UnsafeMutableRawPointer?,
        _ visit: ListDirVisit?
    ) -> Int32 {
        guard let cPath, let visit else { return -1 }
        #if canImport(Darwin)
            guard let dir = Darwin.opendir(cPath) else { return -1 }
            defer { Darwin.closedir(dir) }
            hostZeroErrno()
            while let ent = Darwin.readdir(dir) {
                // NOTE: the name pointer must not escape this closure: it
                // borrows a copy of d_name that dies with the call. (An
                // earlier shape returned it outward and read garbage on
                // embedded, where the stack slot does not survive — caught
                // by the macosHost smoke, silent on hosted by luck.)
                withUnsafeBytes(of: ent.pointee.d_name) { raw in
                    guard let name = raw.baseAddress?.assumingMemoryBound(to: CChar.self) else { return }
                    if name[0] == 0x2E, name[1] == 0 { return }  // "."
                    if name[0] == 0x2E, name[1] == 0x2E, name[2] == 0 { return }  // ".."
                    visit(visitCtx, name)
                }
            }
            return hostErrno() == 0 ? 0 : -1
        #elseif canImport(Glibc)
            guard let dir = Glibc.opendir(cPath) else { return -1 }
            defer { Glibc.closedir(dir) }
            hostZeroErrno()
            while let ent = Glibc.readdir(dir) {
                // NOTE: see Darwin branch above — the name pointer must not
                // escape the withUnsafeBytes scope.
                withUnsafeBytes(of: ent.pointee.d_name) { raw in
                    guard let name = raw.baseAddress?.assumingMemoryBound(to: CChar.self) else { return }
                    if name[0] == 0x2E, name[1] == 0 { return }  // "."
                    if name[0] == 0x2E, name[1] == 0x2E, name[2] == 0 { return }  // ".."
                    visit(visitCtx, name)
                }
            }
            return hostErrno() == 0 ? 0 : -1
        #elseif canImport(Musl)
            guard let dir = Musl.opendir(cPath) else { return -1 }
            defer { Musl.closedir(dir) }
            hostZeroErrno()
            while let ent = Musl.readdir(dir) {
                // NOTE: see Darwin branch above — the name pointer must not
                // escape the withUnsafeBytes scope.
                withUnsafeBytes(of: ent.pointee.d_name) { raw in
                    guard let name = raw.baseAddress?.assumingMemoryBound(to: CChar.self) else { return }
                    if name[0] == 0x2E, name[1] == 0 { return }  // "."
                    if name[0] == 0x2E, name[1] == 0x2E, name[2] == 0 { return }  // ".."
                    visit(visitCtx, name)
                }
            }
            return hostErrno() == 0 ? 0 : -1
        #else
            return -1
        #endif
    }

    @usableFromInline
    internal func hostRename(
        _ context: UnsafeMutableRawPointer?,
        oldPath: UnsafePointer<CChar>?,
        newPath: UnsafePointer<CChar>?
    ) -> Int32 {
        guard let oldPath, let newPath else { return -1 }
        #if canImport(Darwin)
            return Darwin.rename(oldPath, newPath)
        #elseif canImport(Glibc)
            return Glibc.rename(oldPath, newPath)
        #elseif canImport(Musl)
            return Musl.rename(oldPath, newPath)
        #else
            return -1
        #endif
    }

    @usableFromInline
    internal func hostSocket(
        _ context: UnsafeMutableRawPointer?,
        domain: Int32,
        type: Int32,
        protocol: Int32,
        nonblocking: Int32,
        cloexec: Int32
    ) -> Int32 {
        core_socket(domain, type, `protocol`, nonblocking, cloexec)
    }

    @usableFromInline
    internal func hostSocketPair(
        _ context: UnsafeMutableRawPointer?,
        domain: Int32,
        type: Int32,
        protocol: Int32,
        nonblocking: Int32,
        cloexec: Int32,
        fds: UnsafeMutablePointer<Int32>?
    ) -> Int32 {
        guard let fds else { return -1 }
        return core_socketpair(domain, type, `protocol`, nonblocking, cloexec, fds)
    }

    @usableFromInline
    internal func hostBind(
        _ context: UnsafeMutableRawPointer?,
        fd: Int32,
        addr: UnsafeRawPointer?,
        addrlen: UInt32
    ) -> Int32 {
        guard let addr else { return -1 }
        return core_bind(fd, addr, addrlen)
    }

    @usableFromInline
    internal func hostListen(_ context: UnsafeMutableRawPointer?, fd: Int32, backlog: Int32) -> Int32 {
        core_listen(fd, backlog)
    }

    @usableFromInline
    internal func hostAccept(
        _ context: UnsafeMutableRawPointer?,
        fd: Int32,
        addr: UnsafeMutableRawPointer?,
        addrlen: UnsafeMutablePointer<UInt32>?,
        nonblocking: Int32,
        cloexec: Int32
    ) -> Int32 {
        core_accept(fd, addr, addrlen, nonblocking, cloexec)
    }

    @usableFromInline
    internal func hostConnect(
        _ context: UnsafeMutableRawPointer?,
        fd: Int32,
        addr: UnsafeRawPointer?,
        addrlen: UInt32
    ) -> Int32 {
        guard let addr else { return -1 }
        return core_connect(fd, addr, addrlen)
    }

    @usableFromInline
    internal func hostShutdown(_ context: UnsafeMutableRawPointer?, fd: Int32, how: Int32) -> Int32 {
        core_shutdown(fd, how)
    }

    @usableFromInline
    internal func hostGetSockName(
        _ context: UnsafeMutableRawPointer?,
        fd: Int32,
        addr: UnsafeMutableRawPointer?,
        addrlen: UnsafeMutablePointer<UInt32>?
    ) -> Int32 {
        guard let addr, let addrlen else { return -1 }
        return core_getsockname(fd, addr, addrlen)
    }

    @usableFromInline
    internal func hostGetPeerName(
        _ context: UnsafeMutableRawPointer?,
        fd: Int32,
        addr: UnsafeMutableRawPointer?,
        addrlen: UnsafeMutablePointer<UInt32>?
    ) -> Int32 {
        guard let addr, let addrlen else { return -1 }
        return core_getpeername(fd, addr, addrlen)
    }

    @usableFromInline
    internal func hostSetSockOpt(
        _ context: UnsafeMutableRawPointer?,
        fd: Int32,
        level: Int32,
        optname: Int32,
        optval: UnsafeRawPointer?,
        optlen: UInt32
    ) -> Int32 {
        core_setsockopt(fd, level, optname, optval, optlen)
    }

    @usableFromInline
    internal func hostGetSockOpt(
        _ context: UnsafeMutableRawPointer?,
        fd: Int32,
        level: Int32,
        optname: Int32,
        optval: UnsafeMutableRawPointer?,
        optlen: UnsafeMutablePointer<UInt32>?
    ) -> Int32 {
        core_getsockopt(fd, level, optname, optval, optlen)
    }

    @usableFromInline
    internal func hostReactorCreate(_ context: UnsafeMutableRawPointer?, cloexec: Int32) -> Int32 {
        core_reactor_create(cloexec)
    }

    @usableFromInline
    internal func hostReactorCtl(
        _ context: UnsafeMutableRawPointer?,
        reactorFd: Int32,
        op: Int32,
        targetFd: Int32,
        interests: UInt32,
        token: UInt64
    ) -> Int32 {
        core_reactor_ctl(reactorFd, op, targetFd, interests, u64(token))
    }

    @usableFromInline
    internal func hostReactorPoll(
        _ context: UnsafeMutableRawPointer?,
        reactorFd: Int32,
        events: UnsafeMutableRawPointer?,
        maxEvents: Int32,
        timeoutNanos: Int64
    ) -> Int32 {
        guard let events else { return -1 }
        return core_reactor_poll(
            reactorFd, events.assumingMemoryBound(to: core_reactor_event_t.self), maxEvents, i64(timeoutNanos))
    }

    @usableFromInline
    internal func hostProcessSpawn(
        _ context: UnsafeMutableRawPointer?,
        outPid: UnsafeMutablePointer<Int32>?,
        outPidFd: UnsafeMutablePointer<Int32>?,
        path: UnsafePointer<CChar>,
        argv: UnsafePointer<UnsafePointer<CChar>?>,
        envp: UnsafePointer<UnsafePointer<CChar>?>?,
        actions: UnsafeRawPointer?
    ) -> Int32 {
        guard let outPid, let outPidFd else { return 22 }
        let actionsPtr = actions?.assumingMemoryBound(to: core_spawn_file_actions_t.self)
        return core_spawn(
            outPid,
            outPidFd,
            path,
            argv,
            envp,
            actionsPtr
        )
    }

    @usableFromInline
    internal func hostProcessWaitPid(
        _ context: UnsafeMutableRawPointer?,
        pid: Int32,
        pidfd: Int32,
        outStatus: UnsafeMutablePointer<Int32>?,
        options: Int32
    ) -> Int32 {
        guard let outStatus else { return -1 }
        return core_waitpid(pid, pidfd, outStatus, options)
    }

    @usableFromInline
    internal func hostProcessKill(
        _ context: UnsafeMutableRawPointer?,
        pid: Int32,
        pidfd: Int32,
        signal: Int32,
        toProcessGroup: Int32
    ) -> Int32 {
        core_kill(pid, pidfd, signal, toProcessGroup)
    }

    @usableFromInline
    internal func hostProcessPeekExited(
        _ context: UnsafeMutableRawPointer?,
        pid: Int32
    ) -> Int32 {
        core_process_peek_exited(pid)
    }

    @usableFromInline
    internal func hostAccess(
        _ context: UnsafeMutableRawPointer?,
        path: UnsafePointer<CChar>?,
        mode: Int32
    ) -> Int32 {
        guard let path else { return -1 }
        #if canImport(Darwin)
            return Darwin.faccessat(AT_FDCWD, path, mode, AT_EACCESS)
        #elseif canImport(Glibc)
            return Glibc.faccessat(AT_FDCWD, path, mode, AT_EACCESS)
        #elseif canImport(Musl)
            return Musl.faccessat(AT_FDCWD, path, mode, AT_EACCESS)
        #else
            return -1
        #endif
    }

    @usableFromInline
    internal func hostVolumeInfo(
        _ context: UnsafeMutableRawPointer?,
        path: UnsafePointer<CChar>?,
        outTotal: UnsafeMutablePointer<UInt64>?,
        outFree: UnsafeMutablePointer<UInt64>?,
        outAvailable: UnsafeMutablePointer<UInt64>?,
        outBlockSize: UnsafeMutablePointer<UInt64>?
    ) -> Int32 {
        guard let path else { return -1 }
        #if canImport(Darwin)
            var fs = Darwin.statfs()
            guard statfs(path, &fs) == 0 else { return -1 }
            let blockSize = UInt64(fs.f_bsize)
            outTotal?.pointee = UInt64(fs.f_blocks) &* blockSize
            outFree?.pointee = UInt64(fs.f_bfree) &* blockSize
            outAvailable?.pointee = UInt64(fs.f_bavail) &* blockSize
            outBlockSize?.pointee = blockSize
            return 0
        #elseif canImport(Glibc)
            var vfs = Glibc.statvfs()
            guard statvfs(path, &vfs) == 0 else { return -1 }
            let blockSize = vfs.f_frsize != 0 ? UInt64(vfs.f_frsize) : UInt64(vfs.f_bsize)
            outTotal?.pointee = UInt64(vfs.f_blocks) &* blockSize
            outFree?.pointee = UInt64(vfs.f_bfree) &* blockSize
            outAvailable?.pointee = UInt64(vfs.f_bavail) &* blockSize
            outBlockSize?.pointee = blockSize
            return 0
        #elseif canImport(Musl)
            var vfs = Musl.statvfs()
            guard statvfs(path, &vfs) == 0 else { return -1 }
            let blockSize = vfs.f_frsize != 0 ? UInt64(vfs.f_frsize) : UInt64(vfs.f_bsize)
            outTotal?.pointee = UInt64(vfs.f_blocks) &* blockSize
            outFree?.pointee = UInt64(vfs.f_bfree) &* blockSize
            outAvailable?.pointee = UInt64(vfs.f_bavail) &* blockSize
            outBlockSize?.pointee = blockSize
            return 0
        #else
            return -1
        #endif
    }

    @usableFromInline
    internal func hostPoll(
        _ context: UnsafeMutableRawPointer?,
        fd: Int32,
        interestRaw: UInt32,
        timeoutMs: Int32,
        outFlags: UnsafeMutablePointer<UInt32>?
    ) -> Int32 {
        guard let outFlags else { return -1 }
        var events: Int16 = 0
        if interestRaw & 1 != 0 { events |= 0x0001 }  // POLLIN
        if interestRaw & 2 != 0 { events |= 0x0004 }  // POLLOUT
        #if canImport(Darwin)
            var pfd = Darwin.pollfd(fd: fd, events: events, revents: 0)
            var rc: Int32 = -1
            while true {
                rc = Darwin.poll(&pfd, 1, timeoutMs)
                if rc >= 0 || core_host_errno() != EINTR { break }
            }
            if rc < 0 { return -1 }
            let revents = pfd.revents
        #elseif canImport(Glibc)
            var pfd = Glibc.pollfd(fd: fd, events: events, revents: 0)
            var rc: Int32 = -1
            while true {
                rc = Glibc.poll(&pfd, 1, timeoutMs)
                if rc >= 0 || Glibc.errno != EINTR { break }
            }
            if rc < 0 { return -1 }
            let revents = pfd.revents
        #elseif canImport(Musl)
            var pfd = Musl.pollfd(fd: fd, events: events, revents: 0)
            var rc: Int32 = -1
            while true {
                rc = Musl.poll(&pfd, 1, timeoutMs)
                if rc >= 0 || core_host_errno() != 4 { break }
            }
            if rc < 0 { return -1 }
            let revents = pfd.revents
        #else
            return -1
        #endif
        var flags: UInt32 = 0
        if revents & 0x0001 != 0 { flags |= 1 }  // POLLIN  -> .readable
        if revents & 0x0004 != 0 { flags |= 2 }  // POLLOUT -> .writable
        if revents & 0x0010 != 0 { flags |= 4 }  // POLLHUP -> .hangup
        if revents & 0x0008 != 0 { flags |= 8 }  // POLLERR -> .error
        outFlags.pointee = flags
        return rc
    }

    #if canImport(Glibc) || canImport(Musl)
        @_silgen_name("fallocate")
        private func core_linux_fallocate(_ fd: Int32, _ mode: Int32, _ offset: Int64, _ len: Int64) -> Int32
    #endif

    @usableFromInline
    internal func hostPreallocate(
        _ context: UnsafeMutableRawPointer?,
        fd: Int32,
        bytes: UInt64
    ) -> Int32 {
        #if canImport(Darwin)
            var st = Darwin.stat()
            guard Darwin.fstat(fd, &st) == 0 else { return -1 }
            let currentAlloc = UInt64(max(0, Int64(st.st_blocks))) &* 512
            if bytes > currentAlloc {
                let delta = bytes - currentAlloc
                if core_host_preallocate_darwin(fd, delta) != 0 { return -1 }
            }
            if bytes > UInt64(max(0, st.st_size)) {
                if Darwin.ftruncate(fd, off_t(bytes)) != 0 { return -1 }
            }
            return 0
        #elseif canImport(Glibc) || canImport(Musl)
            return core_linux_fallocate(fd, 0, 0, Int64(bytes))
        #else
            return -1
        #endif
    }

#else
    @usableFromInline
    internal func unconfiguredOpen(
        _: UnsafeMutableRawPointer?,
        _: UnsafePointer<CChar>?,
        _: CInt,
        _: UInt32
    ) -> CInt {
        panic("IO.Backend unconfigured")
    }
    @usableFromInline
    internal func unconfiguredUnlink(_: UnsafeMutableRawPointer?, _: UnsafePointer<CChar>?) -> CInt {
        panic("IO.Backend unconfigured")
    }

    @usableFromInline
    internal func unconfiguredMkdir(_: UnsafeMutableRawPointer?, _: UnsafePointer<CChar>?, _: UInt32) -> CInt {
        panic("IO.Backend unconfigured")
    }

    @usableFromInline
    internal func unconfiguredRmdir(_: UnsafeMutableRawPointer?, _: UnsafePointer<CChar>?) -> CInt {
        panic("IO.Backend unconfigured")
    }

    @usableFromInline
    internal func unconfiguredListDir(
        _: UnsafeMutableRawPointer?,
        _: UnsafePointer<CChar>?,
        _: UnsafeMutableRawPointer?,
        _: ListDirVisit?
    ) -> CInt {
        panic("IO.Backend unconfigured")
    }

    @usableFromInline
    internal func unconfiguredGetcwd(_: UnsafeMutableRawPointer?, _: UnsafeMutableRawPointer?, _: Int) -> Int32 {
        panic("IO.Backend unconfigured")
    }

    @usableFromInline
    internal func unconfiguredTerminalWidth(_: UnsafeMutableRawPointer?) -> Int32 {
        panic("IO.Backend unconfigured")
    }

    @usableFromInline
    internal func unconfiguredIsTerminal(_: UnsafeMutableRawPointer?, _: Int32) -> Int32 {
        panic("IO.Backend unconfigured")
    }

    @usableFromInline
    internal func unconfiguredRealpath(
        _: UnsafeMutableRawPointer?,
        _: UnsafePointer<CChar>?,
        _: UnsafeMutableRawPointer?,
        _: Int
    ) -> Int32 {
        panic("IO.Backend unconfigured")
    }
    @usableFromInline
    internal func unconfiguredRename(
        _: UnsafeMutableRawPointer?,
        _: UnsafePointer<CChar>?,
        _: UnsafePointer<CChar>?
    ) -> CInt {
        panic("IO.Backend unconfigured")
    }
    @usableFromInline
    internal func unconfiguredOpenAt(
        _: UnsafeMutableRawPointer?,
        _: CInt,
        _: UnsafePointer<CChar>?,
        _: CInt,
        _: UInt32
    ) -> CInt {
        panic("IO.Backend unconfigured")
    }
    @usableFromInline
    internal func unconfiguredClose(_: UnsafeMutableRawPointer?, _: CInt) -> CInt {
        panic("IO.Backend unconfigured")
    }
    @usableFromInline
    internal func unconfiguredRead(
        _: UnsafeMutableRawPointer?,
        _: CInt,
        _: UnsafeMutableRawPointer?,
        _: Int
    ) -> Int {
        panic("IO.Backend unconfigured")
    }
    @usableFromInline
    internal func unconfiguredWrite(
        _: UnsafeMutableRawPointer?,
        _: CInt,
        _: UnsafeRawPointer?,
        _: Int
    ) -> Int {
        panic("IO.Backend unconfigured")
    }

    @usableFromInline
    internal func unconfiguredSend(
        _: UnsafeMutableRawPointer?,
        _: CInt,
        _: UnsafeRawPointer?,
        _: Int,
        _: Int32
    ) -> Int {
        panic("IO.Backend unconfigured")
    }
    @usableFromInline
    internal func unconfiguredPRead(
        _: UnsafeMutableRawPointer?,
        _: CInt,
        _: UnsafeMutableRawPointer?,
        _: Int,
        _: Int64
    ) -> Int {
        panic("IO.Backend unconfigured")
    }
    @usableFromInline
    internal func unconfiguredPWrite(
        _: UnsafeMutableRawPointer?,
        _: CInt,
        _: UnsafeRawPointer?,
        _: Int,
        _: Int64
    ) -> Int {
        panic("IO.Backend unconfigured")
    }
    @usableFromInline
    internal func unconfiguredSeek(
        _: UnsafeMutableRawPointer?,
        _: CInt,
        _: Int64,
        _: CInt
    ) -> Int64 {
        panic("IO.Backend unconfigured")
    }
    @usableFromInline
    internal func unconfiguredSync(_: UnsafeMutableRawPointer?, _: CInt) -> CInt {
        panic("IO.Backend unconfigured")
    }
    @usableFromInline
    internal func unconfiguredPipe(
        _: UnsafeMutableRawPointer?,
        _: UnsafeMutablePointer<CInt>?,
        _: CInt
    ) -> CInt {
        panic("IO.Backend unconfigured")
    }
    @usableFromInline
    internal func unconfiguredLock(_: UnsafeMutableRawPointer?, _: CInt, _: CInt) -> CInt {
        panic("IO.Backend unconfigured")
    }
    @usableFromInline
    internal func unconfiguredStat(
        _: UnsafeMutableRawPointer?,
        _: CInt,
        _: UnsafeMutablePointer<UInt64>?,
        _: UnsafeMutablePointer<UInt32>?,
        _: UnsafeMutablePointer<Int64>?,
        _: UnsafeMutablePointer<UInt64>?
    ) -> CInt {
        panic("IO.Backend unconfigured")
    }
    @usableFromInline
    internal func unconfiguredTruncate(_: UnsafeMutableRawPointer?, _: CInt, _: Int64) -> CInt {
        panic("IO.Backend unconfigured")
    }
    @usableFromInline
    internal func unconfiguredDuplicate(_: UnsafeMutableRawPointer?, _: CInt) -> CInt {
        panic("IO.Backend unconfigured")
    }
    @usableFromInline
    internal func unconfiguredIsNonBlocking(_: UnsafeMutableRawPointer?, _: CInt) -> CInt {
        panic("IO.Backend unconfigured")
    }
    @usableFromInline
    internal func unconfiguredSetNonBlocking(_: UnsafeMutableRawPointer?, _: CInt, _: CInt) -> CInt {
        panic("IO.Backend unconfigured")
    }
    @usableFromInline
    internal func unconfiguredWritev(_: UnsafeMutableRawPointer?, _: CInt, _: UnsafeRawPointer?, _: CInt) -> Int {
        panic("IO.Backend unconfigured")
    }
    @usableFromInline
    internal func unconfiguredReadv(_: UnsafeMutableRawPointer?, _: CInt, _: UnsafeMutableRawPointer?, _: CInt) -> Int {
        panic("IO.Backend unconfigured")
    }
    @usableFromInline
    internal func unconfiguredGetErrno(_: UnsafeMutableRawPointer?) -> Int32 {
        0
    }
    @usableFromInline
    internal func unconfiguredSocket(_: UnsafeMutableRawPointer?, _: CInt, _: CInt, _: CInt, _: CInt, _: CInt) -> CInt {
        panic("IO.Backend unconfigured")
    }
    @usableFromInline
    internal func unconfiguredSocketPair(
        _: UnsafeMutableRawPointer?, _: CInt, _: CInt, _: CInt, _: CInt, _: CInt, _: UnsafeMutablePointer<CInt>?
    ) -> CInt {
        panic("IO.Backend unconfigured")
    }
    @usableFromInline
    internal func unconfiguredBind(_: UnsafeMutableRawPointer?, _: CInt, _: UnsafeRawPointer?, _: UInt32) -> CInt {
        panic("IO.Backend unconfigured")
    }
    @usableFromInline
    internal func unconfiguredListen(_: UnsafeMutableRawPointer?, _: CInt, _: CInt) -> CInt {
        panic("IO.Backend unconfigured")
    }
    @usableFromInline
    internal func unconfiguredAccept(
        _: UnsafeMutableRawPointer?, _: CInt, _: UnsafeMutableRawPointer?, _: UnsafeMutablePointer<UInt32>?, _: CInt,
        _: CInt
    ) -> CInt {
        panic("IO.Backend unconfigured")
    }
    @usableFromInline
    internal func unconfiguredConnect(_: UnsafeMutableRawPointer?, _: CInt, _: UnsafeRawPointer?, _: UInt32) -> CInt {
        panic("IO.Backend unconfigured")
    }
    @usableFromInline
    internal func unconfiguredShutdown(_: UnsafeMutableRawPointer?, _: CInt, _: CInt) -> CInt {
        panic("IO.Backend unconfigured")
    }
    @usableFromInline
    internal func unconfiguredGetSockName(
        _: UnsafeMutableRawPointer?, _: CInt, _: UnsafeMutableRawPointer?, _: UnsafeMutablePointer<UInt32>?
    ) -> CInt {
        panic("IO.Backend unconfigured")
    }
    @usableFromInline
    internal func unconfiguredGetPeerName(
        _: UnsafeMutableRawPointer?, _: CInt, _: UnsafeMutableRawPointer?, _: UnsafeMutablePointer<UInt32>?
    ) -> CInt {
        panic("IO.Backend unconfigured")
    }
    @usableFromInline
    internal func unconfiguredSetSockOpt(
        _: UnsafeMutableRawPointer?, _: CInt, _: CInt, _: CInt, _: UnsafeRawPointer?, _: UInt32
    ) -> CInt {
        panic("IO.Backend unconfigured")
    }
    @usableFromInline
    internal func unconfiguredGetSockOpt(
        _: UnsafeMutableRawPointer?, _: CInt, _: CInt, _: CInt, _: UnsafeMutableRawPointer?,
        _: UnsafeMutablePointer<UInt32>?
    ) -> CInt {
        panic("IO.Backend unconfigured")
    }
    @usableFromInline
    internal func unconfiguredReactorCreate(_: UnsafeMutableRawPointer?, _: CInt) -> CInt {
        panic("IO.Backend unconfigured")
    }
    @usableFromInline
    internal func unconfiguredReactorCtl(_: UnsafeMutableRawPointer?, _: CInt, _: CInt, _: CInt, _: UInt32, _: UInt64)
        -> CInt
    {
        panic("IO.Backend unconfigured")
    }
    @usableFromInline
    internal func unconfiguredReactorPoll(
        _: UnsafeMutableRawPointer?, _: CInt, _: UnsafeMutableRawPointer?, _: CInt, _: Int64
    ) -> CInt {
        panic("IO.Backend unconfigured")
    }
    @usableFromInline
    internal func unconfiguredProcessSpawn(
        _: UnsafeMutableRawPointer?,
        _: UnsafeMutablePointer<CInt>?,
        _: UnsafeMutablePointer<CInt>?,
        _: UnsafePointer<CChar>,
        _: UnsafePointer<UnsafePointer<CChar>?>,
        _: UnsafePointer<UnsafePointer<CChar>?>?,
        _: UnsafeRawPointer?
    ) -> CInt {
        panic("IO.Backend unconfigured")
    }
    @usableFromInline
    internal func unconfiguredProcessWaitPid(
        _: UnsafeMutableRawPointer?,
        _: CInt,
        _: CInt,
        _: UnsafeMutablePointer<CInt>?,
        _: CInt
    ) -> CInt {
        panic("IO.Backend unconfigured")
    }
    @usableFromInline
    internal func unconfiguredProcessKill(
        _: UnsafeMutableRawPointer?,
        _: CInt,
        _: CInt,
        _: CInt,
        _: CInt
    ) -> CInt {
        panic("IO.Backend unconfigured")
    }
    @usableFromInline
    internal func unconfiguredProcessPeekExited(
        _: UnsafeMutableRawPointer?,
        _: CInt
    ) -> CInt {
        panic("IO.Backend unconfigured")
    }
    @usableFromInline
    internal func unconfiguredAccess(
        _: UnsafeMutableRawPointer?,
        _: UnsafePointer<CChar>?,
        _: CInt
    ) -> CInt {
        panic("IO.Backend unconfigured")
    }
    @usableFromInline
    internal func unconfiguredVolumeInfo(
        _: UnsafeMutableRawPointer?,
        _: UnsafePointer<CChar>?,
        _: UnsafeMutablePointer<UInt64>?,
        _: UnsafeMutablePointer<UInt64>?,
        _: UnsafeMutablePointer<UInt64>?,
        _: UnsafeMutablePointer<UInt64>?
    ) -> CInt {
        panic("IO.Backend unconfigured")
    }
    @usableFromInline
    internal func unconfiguredPoll(
        _: UnsafeMutableRawPointer?,
        _: CInt,
        _: UInt32,
        _: CInt,
        _: UnsafeMutablePointer<UInt32>?
    ) -> CInt {
        panic("IO.Backend unconfigured")
    }
    @usableFromInline
    internal func unconfiguredPreallocate(
        _: UnsafeMutableRawPointer?,
        _: CInt,
        _: UInt64
    ) -> CInt {
        panic("IO.Backend unconfigured")
    }
#endif
