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
public typealias SendToHook =
    @convention(c) (UnsafeMutableRawPointer?, Int32, UnsafeRawPointer?, Int, Int32, UnsafeRawPointer?, UInt32) -> Int
public typealias RecvFromHook =
    @convention(c) (
        UnsafeMutableRawPointer?, Int32, UnsafeMutableRawPointer?, Int, Int32, UnsafeMutableRawPointer?,
        UnsafeMutablePointer<UInt32>?
    ) -> Int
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
/// Opens a directory scan for a NUL-terminated path and returns an opaque
/// cursor, or `nil` on failure (errno describes why).
///
/// The cursor is owned by the caller and must be released with
/// `ListDirCloseHook`. The path string is only borrowed for the call: a
/// backend that needs it later must copy it into the cursor.
public typealias ListDirOpenHook =
    @convention(c) (
        UnsafeMutableRawPointer?, UnsafePointer<CChar>?
    ) -> UnsafeMutableRawPointer?

/// Writes the next child name into `name` as a NUL-terminated string (at most
/// `capacity` bytes including the terminator) and returns 1, returns 0 at end
/// of directory, or -1 on error.
///
/// A name that does not fit is an error, never a truncation. The name buffer
/// belongs to the caller and stays valid after the call; a backend must not
/// keep a pointer into it.
public typealias ListDirNextHook =
    @convention(c) (
        UnsafeMutableRawPointer?, UnsafeMutableRawPointer?, UnsafeMutablePointer<CChar>?, Int
    ) -> Int32

/// Releases a cursor from `ListDirOpenHook`. Returns 0 on success.
public typealias ListDirCloseHook =
    @convention(c) (
        UnsafeMutableRawPointer?, UnsafeMutableRawPointer?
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
public typealias LstatHook =
    @convention(c) (
        UnsafeMutableRawPointer?,
        UnsafePointer<CChar>?,
        UnsafeMutablePointer<UInt64>?,
        UnsafeMutablePointer<UInt32>?,
        UnsafeMutablePointer<Int64>?,
        UnsafeMutablePointer<UInt64>?
    ) -> Int32
public typealias SymlinkHook =
    @convention(c) (
        UnsafeMutableRawPointer?,
        UnsafePointer<CChar>?,
        UnsafePointer<CChar>?
    ) -> Int32
public typealias ReadlinkHook =
    @convention(c) (
        UnsafeMutableRawPointer?,
        UnsafePointer<CChar>?,
        UnsafeMutablePointer<CChar>?,
        Int
    ) -> Int
public typealias CloneFileHook =
    @convention(c) (
        UnsafeMutableRawPointer?,
        UnsafePointer<CChar>?,
        UnsafePointer<CChar>?
    ) -> Int32
public typealias ChmodHook =
    @convention(c) (
        UnsafeMutableRawPointer?,
        UnsafePointer<CChar>?,
        UInt32
    ) -> Int32
public typealias FchmodHook =
    @convention(c) (
        UnsafeMutableRawPointer?,
        Int32,
        UInt32
    ) -> Int32
public typealias HardLinkHook =
    @convention(c) (
        UnsafeMutableRawPointer?,
        UnsafePointer<CChar>?,
        UnsafePointer<CChar>?
    ) -> Int32
public typealias UtimensHook =
    @convention(c) (
        UnsafeMutableRawPointer?,
        UnsafePointer<CChar>?,
        Int64
    ) -> Int32
public typealias ChdirHook =
    @convention(c) (
        UnsafeMutableRawPointer?,
        UnsafePointer<CChar>?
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
        // Essential OS (always available, including bare-metal MCUs)
        public var closeHook: CloseHook
        public var readHook: ReadHook
        public var writeHook: WriteHook
        public var isNonBlockingHook: IsNonBlockingHook
        public var setNonBlockingHook: SetNonBlockingHook
        public var getErrnoHook: GetErrnoHook

        #if FS
            public var openHook: OpenHook
            public var openatHook: OpenAtHook
            public var preadHook: PReadHook
            public var pwriteHook: PWriteHook
            public var seekHook: SeekHook
            public var syncHook: SyncHook
            public var flockHook: LockHook
            public var statHook: StatHook
            public var truncateHook: TruncateHook
            public var writevHook: WritevHook
            public var readvHook: ReadvHook
            public var unlinkHook: UnlinkHook
            public var mkdirHook: MkdirHook
            public var rmdirHook: RmdirHook
            public var listDirOpenHook: ListDirOpenHook
            public var listDirNextHook: ListDirNextHook
            public var listDirCloseHook: ListDirCloseHook
            public var getcwdHook: GetcwdHook
            public var realpathHook: RealpathHook
            public var renameHook: RenameHook
            public var accessHook: AccessHook
            public var volumeInfoHook: VolumeInfoHook
            public var preallocateHook: PreallocateHook
            public var lstatHook: LstatHook
            public var symlinkHook: SymlinkHook
            public var readlinkHook: ReadlinkHook
            public var cloneFileHook: CloneFileHook
            public var chmodHook: ChmodHook
            public var fchmodHook: FchmodHook
            public var hardLinkHook: HardLinkHook
            public var utimensHook: UtimensHook
            public var chdirHook: ChdirHook
        #endif

        #if FS || AsyncIO
            public var pipeHook: PipeHook
        #endif

        #if FS || Net
            public var duplicateHook: DuplicateHook
            public var pollHook: PollHook
        #endif

        #if Terminal || VirtualIO
            public var terminalWidthHook: TerminalWidthHook
            public var isTerminalHook: IsTerminalHook
        #endif

        #if Net
            public var sendHook: SendHook
            public var sendToHook: SendToHook
            public var recvFromHook: RecvFromHook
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
        #endif

        #if AsyncIO
            public var reactorCreateHook: ReactorCreateHook
            public var reactorCtlHook: ReactorCtlHook
            public var reactorPollHook: ReactorPollHook
        #endif

        #if Process
            public var processSpawnHook: ProcessSpawnHook
            public var processWaitPidHook: ProcessWaitPidHook
            public var processKillHook: ProcessKillHook
            public var processPeekExitedHook: ProcessPeekExitedHook
        #endif
        public var platform: Platform
        /// Overrides the C-library/socket ABI derived from `platform`.
        ///
        /// `nil` (the default) keeps the historical mapping where `platform`
        /// alone selects `sockaddr` layout, errno numbering, address-family
        /// numbers, and socket-option numbers. Set this when the C library and
        /// network stack do not match the operating system name - ESP32
        /// firmware runs picolibc + lwIP, whose `sockaddr` layout is BSD but
        /// whose errno numbers are neither Darwin's nor Linux's.
        ///
        /// One optional byte is the whole cost: the alternative of adding a
        /// case to `Platform` would be a source-breaking change to every
        /// exhaustive switch over it and would still conflate OS identity with
        /// libc ABI.
        public var socketABI: IO.SocketABI?
        public var context: UnsafeMutableRawPointer?

        /// The effective socket ABI: `socketABI` when set, otherwise derived
        /// from `platform` (historical behavior).
        public var resolvedSocketABI: IO.SocketABI {
            socketABI ?? platform.socketABI
        }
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
                close: hostClose,
                read: hostRead,
                write: hostWrite,
                isNonBlocking: hostIsNonBlocking,
                setNonBlocking: hostSetNonBlocking,
                getErrno: hostGetErrno
            )
        #else
            /// The default process-wide I/O backend. Starts unconfigured on embedded firmware.
            public static nonisolated(unsafe) var defaultBackend = IO.Backend(
                close: unconfiguredClose,
                read: unconfiguredRead,
                write: unconfiguredWrite,
                isNonBlocking: unconfiguredIsNonBlocking,
                setNonBlocking: unconfiguredSetNonBlocking,
                getErrno: unconfiguredGetErrno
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
                -> R {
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

        /// Minimal Essential OS initializer (available on all trait configurations, including bare-metal MCUs).
        /// Any enabled higher-level trait hooks default to host POSIX syscalls (hosted) or unconfigured traps (embedded).
        public init(
            close: CloseHook,
            read: ReadHook,
            write: WriteHook,
            isNonBlocking: IsNonBlockingHook,
            setNonBlocking: SetNonBlockingHook,
            getErrno: GetErrnoHook? = nil,
            platform: Platform = .current,
            context: UnsafeMutableRawPointer? = nil
        ) {
            self.closeHook = close
            self.readHook = read
            self.writeHook = write
            self.isNonBlockingHook = isNonBlocking
            self.setNonBlockingHook = setNonBlocking
            #if CORE_HAS_HOST_OS || (!CORE_FREESTANDING && !hasFeature(Embedded) && !Embedded && (canImport(Darwin) || (os(Linux) && (canImport(Glibc) || canImport(Musl)))))
                self.getErrnoHook = getErrno ?? hostGetErrno
                #if FS
                    self.openHook = hostOpen
                    self.openatHook = hostOpenAt
                    self.preadHook = hostPRead
                    self.pwriteHook = hostPWrite
                    self.seekHook = hostSeek
                    self.syncHook = hostSync
                    self.flockHook = hostLock
                    self.statHook = hostStat
                    self.truncateHook = hostTruncate
                    self.writevHook = hostWritev
                    self.readvHook = hostReadv
                    self.unlinkHook = hostUnlink
                    self.mkdirHook = hostMkdir
                    self.rmdirHook = hostRmdir
                    self.listDirOpenHook = hostListDirOpen
                    self.listDirNextHook = hostListDirNext
                    self.listDirCloseHook = hostListDirClose
                    self.getcwdHook = hostGetcwd
                    self.realpathHook = hostRealpath
                    self.renameHook = hostRename
                    self.accessHook = hostAccess
                    self.volumeInfoHook = hostVolumeInfo
                    self.preallocateHook = hostPreallocate
                    self.lstatHook = hostLstat
                    self.symlinkHook = hostSymlink
                    self.readlinkHook = hostReadlink
                    self.cloneFileHook = hostCloneFile
                    self.chmodHook = hostChmod
                    self.fchmodHook = hostFchmod
                    self.hardLinkHook = hostHardLink
                    self.utimensHook = hostUtimens
                    self.chdirHook = hostChdir
                #endif
                #if FS || AsyncIO
                    self.pipeHook = hostPipe
                #endif
                #if FS || Net
                    self.duplicateHook = hostDuplicate
                    self.pollHook = hostPoll
                #endif
                #if Terminal || VirtualIO
                    self.terminalWidthHook = hostTerminalWidth
                    self.isTerminalHook = hostIsTerminal
                #endif
                #if Net
                    self.sendHook = hostSend
                    self.sendToHook = hostSendTo
                    self.recvFromHook = hostRecvFrom
                    self.socketHook = hostSocket
                    self.socketPairHook = hostSocketPair
                    self.bindHook = hostBind
                    self.listenHook = hostListen
                    self.acceptHook = hostAccept
                    self.connectHook = hostConnect
                    self.shutdownHook = hostShutdown
                    self.getSockNameHook = hostGetSockName
                    self.getPeerNameHook = hostGetPeerName
                    self.setSockOptHook = hostSetSockOpt
                    self.getSockOptHook = hostGetSockOpt
                #endif
                #if AsyncIO
                    self.reactorCreateHook = hostReactorCreate
                    self.reactorCtlHook = hostReactorCtl
                    self.reactorPollHook = hostReactorPoll
                #endif
                #if Process
                    self.processSpawnHook = hostProcessSpawn
                    self.processWaitPidHook = hostProcessWaitPid
                    self.processKillHook = hostProcessKill
                    self.processPeekExitedHook = hostProcessPeekExited
                #endif
            #else
                self.getErrnoHook = getErrno ?? unconfiguredGetErrno
                #if FS
                    self.openHook = unconfiguredOpen
                    self.openatHook = unconfiguredOpenAt
                    self.preadHook = unconfiguredPRead
                    self.pwriteHook = unconfiguredPWrite
                    self.seekHook = unconfiguredSeek
                    self.syncHook = unconfiguredSync
                    self.flockHook = unconfiguredLock
                    self.statHook = unconfiguredStat
                    self.truncateHook = unconfiguredTruncate
                    self.writevHook = unconfiguredWritev
                    self.readvHook = unconfiguredReadv
                    self.unlinkHook = unconfiguredUnlink
                    self.mkdirHook = unconfiguredMkdir
                    self.rmdirHook = unconfiguredRmdir
                    self.listDirOpenHook = unconfiguredListDirOpen
                    self.listDirNextHook = unconfiguredListDirNext
                    self.listDirCloseHook = unconfiguredListDirClose
                    self.getcwdHook = unconfiguredGetcwd
                    self.realpathHook = unconfiguredRealpath
                    self.renameHook = unconfiguredRename
                    self.accessHook = unconfiguredAccess
                    self.volumeInfoHook = unconfiguredVolumeInfo
                    self.preallocateHook = unconfiguredPreallocate
                    self.lstatHook = unconfiguredLstat
                    self.symlinkHook = unconfiguredSymlink
                    self.readlinkHook = unconfiguredReadlink
                    self.cloneFileHook = unconfiguredCloneFile
                    self.chmodHook = unconfiguredChmod
                    self.fchmodHook = unconfiguredFchmod
                    self.hardLinkHook = unconfiguredHardLink
                    self.utimensHook = unconfiguredUtimens
                    self.chdirHook = unconfiguredChdir
                #endif
                #if FS || AsyncIO
                    self.pipeHook = unconfiguredPipe
                #endif
                #if FS || Net
                    self.duplicateHook = unconfiguredDuplicate
                    self.pollHook = unconfiguredPoll
                #endif
                #if Terminal || VirtualIO
                    self.terminalWidthHook = unconfiguredTerminalWidth
                    self.isTerminalHook = unconfiguredIsTerminal
                #endif
                #if Net
                    self.sendHook = unconfiguredSend
                    self.sendToHook = unconfiguredSendTo
                    self.recvFromHook = unconfiguredRecvFrom
                    self.socketHook = unconfiguredSocket
                    self.socketPairHook = unconfiguredSocketPair
                    self.bindHook = unconfiguredBind
                    self.listenHook = unconfiguredListen
                    self.acceptHook = unconfiguredAccept
                    self.connectHook = unconfiguredConnect
                    self.shutdownHook = unconfiguredShutdown
                    self.getSockNameHook = unconfiguredGetSockName
                    self.getPeerNameHook = unconfiguredGetPeerName
                    self.setSockOptHook = unconfiguredSetSockOpt
                    self.getSockOptHook = unconfiguredGetSockOpt
                #endif
                #if AsyncIO
                    self.reactorCreateHook = unconfiguredReactorCreate
                    self.reactorCtlHook = unconfiguredReactorCtl
                    self.reactorPollHook = unconfiguredReactorPoll
                #endif
                #if Process
                    self.processSpawnHook = unconfiguredProcessSpawn
                    self.processWaitPidHook = unconfiguredProcessWaitPid
                    self.processKillHook = unconfiguredProcessKill
                    self.processPeekExitedHook = unconfiguredProcessPeekExited
                #endif
            #endif
            self.platform = platform
            self.context = context
        }

        #if FS && AsyncIO && Net && Process && (Terminal || VirtualIO)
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
                listDirOpen: ListDirOpenHook? = nil,
                listDirNext: ListDirNextHook? = nil,
                listDirClose: ListDirCloseHook? = nil,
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
                lstat: LstatHook? = nil,
                symlink: SymlinkHook? = nil,
                readlink: ReadlinkHook? = nil,
                cloneFile: CloneFileHook? = nil,
                chmod: ChmodHook? = nil,
                fchmod: FchmodHook? = nil,
                hardLink: HardLinkHook? = nil,
                utimens: UtimensHook? = nil,
                chdir: ChdirHook? = nil,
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
                    self.listDirOpenHook = listDirOpen ?? hostListDirOpen
                    self.listDirNextHook = listDirNext ?? hostListDirNext
                    self.listDirCloseHook = listDirClose ?? hostListDirClose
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
                    self.sendToHook = hostSendTo
                    self.recvFromHook = hostRecvFrom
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
                    self.lstatHook = lstat ?? hostLstat
                    self.symlinkHook = symlink ?? hostSymlink
                    self.readlinkHook = readlink ?? hostReadlink
                    self.cloneFileHook = cloneFile ?? hostCloneFile
                    self.chmodHook = chmod ?? hostChmod
                    self.fchmodHook = fchmod ?? hostFchmod
                    self.hardLinkHook = hardLink ?? hostHardLink
                    self.utimensHook = utimens ?? hostUtimens
                    self.chdirHook = chdir ?? hostChdir
                #else
                    self.openatHook = openat ?? unconfiguredOpenAt
                    self.unlinkHook = unlink ?? unconfiguredUnlink
                    self.mkdirHook = mkdir ?? unconfiguredMkdir
                    self.rmdirHook = rmdir ?? unconfiguredRmdir
                    self.listDirOpenHook = listDirOpen ?? unconfiguredListDirOpen
                    self.listDirNextHook = listDirNext ?? unconfiguredListDirNext
                    self.listDirCloseHook = listDirClose ?? unconfiguredListDirClose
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
                    self.sendToHook = unconfiguredSendTo
                    self.recvFromHook = unconfiguredRecvFrom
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
                    self.lstatHook = lstat ?? unconfiguredLstat
                    self.symlinkHook = symlink ?? unconfiguredSymlink
                    self.readlinkHook = readlink ?? unconfiguredReadlink
                    self.cloneFileHook = cloneFile ?? unconfiguredCloneFile
                    self.chmodHook = chmod ?? unconfiguredChmod
                    self.fchmodHook = fchmod ?? unconfiguredFchmod
                    self.hardLinkHook = hardLink ?? unconfiguredHardLink
                    self.utimensHook = utimens ?? unconfiguredUtimens
                    self.chdirHook = chdir ?? unconfiguredChdir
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
                listDirOpen: ListDirOpenHook? = nil,
                listDirNext: ListDirNextHook? = nil,
                listDirClose: ListDirCloseHook? = nil,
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
                lstat: LstatHook? = nil,
                symlink: SymlinkHook? = nil,
                readlink: ReadlinkHook? = nil,
                cloneFile: CloneFileHook? = nil,
                chmod: ChmodHook? = nil,
                fchmod: FchmodHook? = nil,
                hardLink: HardLinkHook? = nil,
                utimens: UtimensHook? = nil,
                chdir: ChdirHook? = nil,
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
                if let listDirOpen { copy.listDirOpenHook = listDirOpen }
                if let listDirNext { copy.listDirNextHook = listDirNext }
                if let listDirClose { copy.listDirCloseHook = listDirClose }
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
                if let lstat { copy.lstatHook = lstat }
                if let symlink { copy.symlinkHook = symlink }
                if let readlink { copy.readlinkHook = readlink }
                if let cloneFile { copy.cloneFileHook = cloneFile }
                if let chmod { copy.chmodHook = chmod }
                if let fchmod { copy.fchmodHook = fchmod }
                if let hardLink { copy.hardLinkHook = hardLink }
                if let utimens { copy.utimensHook = utimens }
                if let chdir { copy.chdirHook = chdir }
                if let platform { copy.platform = platform }
                if let context { copy.context = context }
                return copy
            }
        #else
            /// Returns a new Essential OS backend derived from this backend, with the specified C hooks overridden.
            public func overriding(
                close: CloseHook? = nil,
                read: ReadHook? = nil,
                write: WriteHook? = nil,
                isNonBlocking: IsNonBlockingHook? = nil,
                setNonBlocking: SetNonBlockingHook? = nil,
                getErrno: GetErrnoHook? = nil,
                platform: Platform? = nil,
                context: UnsafeMutableRawPointer? = nil
            ) -> Self {
                var copy = self
                if let close { copy.closeHook = close }
                if let read { copy.readHook = read }
                if let write { copy.writeHook = write }
                if let isNonBlocking { copy.isNonBlockingHook = isNonBlocking }
                if let setNonBlocking { copy.setNonBlockingHook = setNonBlocking }
                if let getErrno { copy.getErrnoHook = getErrno }
                if let platform { copy.platform = platform }
                if let context { copy.context = context }
                return copy
            }
        #endif

        // MARK: - Inlinable Forwarding Helpers (Essential OS)

        public func close(_ fd: Int32) -> Int32 {
            closeHook(context, fd)
        }

        public func read(_ fd: Int32, _ buf: UnsafeMutableRawPointer?, _ count: Int) -> Int {
            readHook(context, fd, buf, count)
        }

        public func write(_ fd: Int32, _ buf: UnsafeRawPointer?, _ count: Int) -> Int {
            writeHook(context, fd, buf, count)
        }

        public func isNonBlocking(_ fd: Int32) -> Int32 {
            isNonBlockingHook(context, fd)
        }

        public func setNonBlocking(_ fd: Int32, _ enable: Int32) -> Int32 {
            setNonBlockingHook(context, fd, enable)
        }

        public func getErrno() -> Int32 {
            getErrnoHook(context)
        }

        #if FS
            public func open(_ path: UnsafePointer<CChar>?, _ flags: Int32, _ mode: UInt32) -> Int32 {
                openHook(context, path, flags, mode)
            }

            public func openat(_ dirfd: Int32, _ path: UnsafePointer<CChar>?, _ flags: Int32, _ mode: UInt32) -> Int32 {
                openatHook(context, dirfd, path, flags, mode)
            }

            public func openFile(
                _ path: UnsafePointer<CChar>?, flags: FS.Flags, _ mode: UInt32
            ) -> Int32 {
                open(path, flags.posixFlags(for: platform), mode)
            }

            public func openFile(
                at dirfd: Int32, _ path: UnsafePointer<CChar>?, flags: FS.Flags, _ mode: UInt32
            ) -> Int32 {
                openat(dirfd, path, flags.posixFlags(for: platform), mode)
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

            public func listdirOpen(_ path: UnsafePointer<CChar>?) -> UnsafeMutableRawPointer? {
                listDirOpenHook(context, path)
            }

            public func listdirNext(
                _ cursor: UnsafeMutableRawPointer?,
                _ name: UnsafeMutablePointer<CChar>?,
                _ capacity: Int
            ) -> Int32 {
                listDirNextHook(context, cursor, name, capacity)
            }

            public func listdirClose(_ cursor: UnsafeMutableRawPointer?) -> Int32 {
                listDirCloseHook(context, cursor)
            }

            public func getcwd(_ buf: UnsafeMutableRawPointer?, _ count: Int) -> Int32 {
                getcwdHook(context, buf, count)
            }

            public func realpath(_ path: UnsafePointer<CChar>?, _ buf: UnsafeMutableRawPointer?, _ count: Int) -> Int32 {
                realpathHook(context, path, buf, count)
            }

            public func rename(_ oldPath: UnsafePointer<CChar>?, _ newPath: UnsafePointer<CChar>?) -> Int32 {
                renameHook(context, oldPath, newPath)
            }

            public func access(_ path: UnsafePointer<CChar>?, _ mode: Int32) -> Int32 {
                accessHook(context, path, mode)
            }

            public func volumeInfo(
                _ path: UnsafePointer<CChar>?,
                _ outTotal: UnsafeMutablePointer<UInt64>?,
                _ outAvailable: UnsafeMutablePointer<UInt64>?,
                _ outFree: UnsafeMutablePointer<UInt64>?,
                _ outBlockSize: UnsafeMutablePointer<UInt64>?
            ) -> Int32 {
                volumeInfoHook(context, path, outTotal, outAvailable, outFree, outBlockSize)
            }

            public func preallocate(_ fd: Int32, _ bytes: UInt64) -> Int32 {
                preallocateHook(context, fd, bytes)
            }

            public func lstat(
                _ path: UnsafePointer<CChar>?,
                _ outSize: UnsafeMutablePointer<UInt64>?,
                _ outMode: UnsafeMutablePointer<UInt32>?,
                _ outMTimeNanos: UnsafeMutablePointer<Int64>?,
                _ outDevice: UnsafeMutablePointer<UInt64>?
            ) -> Int32 {
                lstatHook(context, path, outSize, outMode, outMTimeNanos, outDevice)
            }

            public func symlink(_ target: UnsafePointer<CChar>?, _ linkPath: UnsafePointer<CChar>?) -> Int32 {
                symlinkHook(context, target, linkPath)
            }

            public func readlink(_ path: UnsafePointer<CChar>?, _ buf: UnsafeMutablePointer<CChar>?, _ capacity: Int)
                -> Int {
                readlinkHook(context, path, buf, capacity)
            }

            public func cloneFile(_ src: UnsafePointer<CChar>?, _ dst: UnsafePointer<CChar>?) -> Int32 {
                cloneFileHook(context, src, dst)
            }

            public func chmod(_ path: UnsafePointer<CChar>?, _ mode: UInt32) -> Int32 {
                chmodHook(context, path, mode)
            }

            public func fchmod(_ fd: Int32, _ mode: UInt32) -> Int32 {
                fchmodHook(context, fd, mode)
            }

            public func hardLink(_ target: UnsafePointer<CChar>?, _ linkPath: UnsafePointer<CChar>?) -> Int32 {
                hardLinkHook(context, target, linkPath)
            }

            public func utimens(_ path: UnsafePointer<CChar>?, _ mtimeNanos: Int64) -> Int32 {
                utimensHook(context, path, mtimeNanos)
            }

            public func chdir(_ path: UnsafePointer<CChar>?) -> Int32 {
                chdirHook(context, path)
            }
        #endif

        #if FS || AsyncIO
            public func pipe(_ fds: UnsafeMutablePointer<Int32>?, _ flags: Int32) -> Int32 {
                pipeHook(context, fds, flags)
            }
        #endif

        #if FS || Net
            public func duplicate(_ fd: Int32) -> Int32 {
                duplicateHook(context, fd)
            }

            public func poll(
                _ fd: Int32,
                _ events: UInt32,
                _ timeoutMs: Int32,
                _ outRevents: UnsafeMutablePointer<UInt32>?
            ) -> Int32 {
                pollHook(context, fd, events, timeoutMs, outRevents)
            }
        #endif

        #if Terminal || VirtualIO
            public func terminalWidth() -> Int32 {
                terminalWidthHook(context)
            }

            public func isTerminal(_ fd: Int32) -> Int32 {
                isTerminalHook(context, fd)
            }
        #endif

        #if Net
            public func send(_ fd: Int32, _ buf: UnsafeRawPointer?, _ count: Int, _ flags: Int32) -> Int {
                sendHook(context, fd, buf, count, flags)
            }

            public func sendTo(
                _ fd: Int32, _ buf: UnsafeRawPointer?, _ count: Int, _ flags: Int32, _ addr: UnsafeRawPointer?,
                _ addrLen: UInt32
            ) -> Int {
                sendToHook(context, fd, buf, count, flags, addr, addrLen)
            }

            public func recvFrom(
                _ fd: Int32, _ buf: UnsafeMutableRawPointer?, _ count: Int, _ flags: Int32,
                _ addr: UnsafeMutableRawPointer?, _ addrLen: UnsafeMutablePointer<UInt32>?
            ) -> Int {
                recvFromHook(context, fd, buf, count, flags, addr, addrLen)
            }

            public func socket(
                _ domain: Int32, _ type: Int32, _ protocol: Int32, _ nonblocking: Int32, _ cloexec: Int32
            )
                -> Int32 {
                socketHook(context, domain, type, `protocol`, nonblocking, cloexec)
            }

            public func socketpair(
                _ domain: Int32, _ type: Int32, _ protocol: Int32, _ nonblocking: Int32, _ cloexec: Int32,
                _ outFds: UnsafeMutablePointer<Int32>?
            ) -> Int32 {
                socketPairHook(context, domain, type, `protocol`, nonblocking, cloexec, outFds)
            }

            public func bind(_ fd: Int32, _ addr: UnsafeRawPointer?, _ addrlen: UInt32) -> Int32 {
                bindHook(context, fd, addr, addrlen)
            }

            public func listen(_ fd: Int32, _ backlog: Int32) -> Int32 {
                listenHook(context, fd, backlog)
            }

            public func accept(
                _ fd: Int32, _ outAddr: UnsafeMutableRawPointer?, _ inOutAddrLen: UnsafeMutablePointer<UInt32>?,
                _ nonblocking: Int32, _ cloexec: Int32
            ) -> Int32 {
                acceptHook(context, fd, outAddr, inOutAddrLen, nonblocking, cloexec)
            }

            public func connect(_ fd: Int32, _ addr: UnsafeRawPointer?, _ addrlen: UInt32) -> Int32 {
                connectHook(context, fd, addr, addrlen)
            }

            public func shutdown(_ fd: Int32, _ how: Int32) -> Int32 {
                shutdownHook(context, fd, how)
            }

            public func getsockname(
                _ fd: Int32, _ addr: UnsafeMutableRawPointer?, _ addrlen: UnsafeMutablePointer<UInt32>?
            )
                -> Int32 {
                getSockNameHook(context, fd, addr, addrlen)
            }

            public func getpeername(
                _ fd: Int32, _ addr: UnsafeMutableRawPointer?, _ addrlen: UnsafeMutablePointer<UInt32>?
            )
                -> Int32 {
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
        #endif

        #if AsyncIO
            public func reactorCreate(_ cloexec: Int32) -> Int32 {
                reactorCreateHook(context, cloexec)
            }

            public func reactorCtl(
                _ reactorFd: Int32, _ op: Int32, _ targetFd: Int32, _ interests: UInt32, _ token: UInt64
            )
                -> Int32 {
                reactorCtlHook(context, reactorFd, op, targetFd, interests, token)
            }

            public func reactorPoll(
                _ reactorFd: Int32, _ events: UnsafeMutableRawPointer?, _ maxEvents: Int32, _ timeoutNanos: Int64
            ) -> Int32 {
                reactorPollHook(context, reactorFd, events, maxEvents, timeoutNanos)
            }
        #endif

        #if Process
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
        #endif

        /// Returns a copy of this backend modified by `configure`.
        ///
        /// Prefer this over `overriding(...)` when wiring embedded or partial-trait
        /// backends, since it only touches the hook slots present in the active
        /// trait configuration.
        @inlinable
        public func with<E: Swift.Error>(
            _ configure: (inout IO.Backend) throws(E) -> Void
        ) throws(E) -> IO.Backend {
            var copy = self
            try configure(&copy)
            return copy
        }

        public func lastError() -> IO.Error {
            let code = getErrno()
            return IO.Error.fromErrno(code, abi: resolvedSocketABI)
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
