// Sources/Core/OS/IOBackend.swift

import CoreCxx

#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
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
            #elseif canImport(Glibc)
                return .linux
            #else
                return .freestanding
            #endif
        }
    }
}

public typealias OpenHook = @convention(c) (UnsafeMutableRawPointer?, UnsafePointer<CChar>?, CInt, UInt32) -> CInt
public typealias OpenAtHook =
    @convention(c) (UnsafeMutableRawPointer?, CInt, UnsafePointer<CChar>?, CInt, UInt32) -> CInt
public typealias CloseHook = @convention(c) (UnsafeMutableRawPointer?, CInt) -> CInt
public typealias ReadHook = @convention(c) (UnsafeMutableRawPointer?, CInt, UnsafeMutableRawPointer?, Int) -> Int
public typealias WriteHook = @convention(c) (UnsafeMutableRawPointer?, CInt, UnsafeRawPointer?, Int) -> Int
public typealias PReadHook =
    @convention(c) (UnsafeMutableRawPointer?, CInt, UnsafeMutableRawPointer?, Int, Int64) -> Int
public typealias PWriteHook = @convention(c) (UnsafeMutableRawPointer?, CInt, UnsafeRawPointer?, Int, Int64) -> Int
public typealias SeekHook = @convention(c) (UnsafeMutableRawPointer?, CInt, Int64, CInt) -> Int64
public typealias SyncHook = @convention(c) (UnsafeMutableRawPointer?, CInt) -> CInt
public typealias PipeHook = @convention(c) (UnsafeMutableRawPointer?, UnsafeMutablePointer<CInt>?, CInt) -> CInt
public typealias LockHook = @convention(c) (UnsafeMutableRawPointer?, CInt, CInt) -> CInt
public typealias StatHook =
    @convention(c) (
        UnsafeMutableRawPointer?,
        CInt,
        UnsafeMutablePointer<UInt64>?,
        UnsafeMutablePointer<UInt32>?,
        UnsafeMutablePointer<Int64>?
    ) -> CInt
public typealias TruncateHook = @convention(c) (UnsafeMutableRawPointer?, CInt, Int64) -> CInt
public typealias DuplicateHook = @convention(c) (UnsafeMutableRawPointer?, CInt) -> CInt
public typealias IsNonBlockingHook = @convention(c) (UnsafeMutableRawPointer?, CInt) -> CInt
public typealias SetNonBlockingHook = @convention(c) (UnsafeMutableRawPointer?, CInt, CInt) -> CInt
public typealias WritevHook = @convention(c) (UnsafeMutableRawPointer?, CInt, UnsafeRawPointer?, CInt) -> Int
public typealias ReadvHook = @convention(c) (UnsafeMutableRawPointer?, CInt, UnsafeMutableRawPointer?, CInt) -> Int
public typealias UnlinkHook = @convention(c) (UnsafeMutableRawPointer?, UnsafePointer<CChar>?) -> CInt
public typealias RenameHook =
    @convention(c) (UnsafeMutableRawPointer?, UnsafePointer<CChar>?, UnsafePointer<CChar>?) -> CInt
public typealias GetErrnoHook = @convention(c) (UnsafeMutableRawPointer?) -> Int32
public typealias SocketHook = @convention(c) (UnsafeMutableRawPointer?, CInt, CInt, CInt, CInt, CInt) -> CInt
public typealias SocketPairHook =
    @convention(c) (UnsafeMutableRawPointer?, CInt, CInt, CInt, CInt, CInt, UnsafeMutablePointer<CInt>?) -> CInt
public typealias BindHook = @convention(c) (UnsafeMutableRawPointer?, CInt, UnsafeRawPointer?, UInt32) -> CInt
public typealias ListenHook = @convention(c) (UnsafeMutableRawPointer?, CInt, CInt) -> CInt
public typealias AcceptHook =
    @convention(c) (UnsafeMutableRawPointer?, CInt, UnsafeMutableRawPointer?, UnsafeMutablePointer<UInt32>?, CInt, CInt)
    -> CInt
public typealias ConnectHook = @convention(c) (UnsafeMutableRawPointer?, CInt, UnsafeRawPointer?, UInt32) -> CInt
public typealias ShutdownHook = @convention(c) (UnsafeMutableRawPointer?, CInt, CInt) -> CInt
public typealias GetSockNameHook =
    @convention(c) (UnsafeMutableRawPointer?, CInt, UnsafeMutableRawPointer?, UnsafeMutablePointer<UInt32>?) -> CInt
public typealias GetPeerNameHook =
    @convention(c) (UnsafeMutableRawPointer?, CInt, UnsafeMutableRawPointer?, UnsafeMutablePointer<UInt32>?) -> CInt
public typealias SetSockOptHook =
    @convention(c) (UnsafeMutableRawPointer?, CInt, CInt, CInt, UnsafeRawPointer?, UInt32) -> CInt
public typealias GetSockOptHook =
    @convention(c) (UnsafeMutableRawPointer?, CInt, CInt, CInt, UnsafeMutableRawPointer?, UnsafeMutablePointer<UInt32>?)
    -> CInt
public typealias ReactorCreateHook = @convention(c) (UnsafeMutableRawPointer?, CInt) -> CInt
public typealias ReactorCtlHook = @convention(c) (UnsafeMutableRawPointer?, CInt, CInt, CInt, UInt32, UInt64) -> CInt
public typealias ReactorPollHook =
    @convention(c) (UnsafeMutableRawPointer?, CInt, UnsafeMutableRawPointer?, CInt, Int64) -> CInt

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
        public var platform: Platform
        public var context: UnsafeMutableRawPointer?

        #if !Embedded
            public static var host: Self {
                FS.File.defaultBackend
            }
        #endif

        @inlinable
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
            reactorCreate: ReactorCreateHook? = nil,
            reactorCtl: ReactorCtlHook? = nil,
            reactorPoll: ReactorPollHook? = nil,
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
            #if !Embedded
                self.openatHook = openat ?? hostOpenAt
                self.unlinkHook = unlink ?? hostUnlink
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
                self.reactorCreateHook = reactorCreate ?? hostReactorCreate
                self.reactorCtlHook = reactorCtl ?? hostReactorCtl
                self.reactorPollHook = reactorPoll ?? hostReactorPoll
            #else
                self.openatHook = openat ?? unconfiguredOpenAt
                self.unlinkHook = unlink ?? unconfiguredUnlink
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
                self.reactorCreateHook = reactorCreate ?? unconfiguredReactorCreate
                self.reactorCtlHook = reactorCtl ?? unconfiguredReactorCtl
                self.reactorPollHook = reactorPoll ?? unconfiguredReactorPoll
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
            reactorCreate: ReactorCreateHook? = nil,
            reactorCtl: ReactorCtlHook? = nil,
            reactorPoll: ReactorPollHook? = nil,
            platform: Platform? = nil,
            context: UnsafeMutableRawPointer? = nil
        ) -> Self {
            var copy = self
            if let open { copy.openHook = open }
            if let close { copy.closeHook = close }
            if let read { copy.readHook = read }
            if let write { copy.writeHook = write }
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
            if let platform { copy.platform = platform }
            if let context { copy.context = context }
            return copy
        }

        // MARK: - Inlinable Forwarding Helpers

        @inlinable
        public func open(_ path: UnsafePointer<CChar>?, _ flags: CInt, _ mode: UInt32) -> CInt {
            openHook(context, path, flags, mode)
        }

        @inlinable
        public func openat(_ dirfd: CInt, _ path: UnsafePointer<CChar>?, _ flags: CInt, _ mode: UInt32) -> CInt {
            openatHook(context, dirfd, path, flags, mode)
        }

        @inlinable
        public func close(_ fd: CInt) -> CInt {
            closeHook(context, fd)
        }

        @inlinable
        public func read(_ fd: CInt, _ buf: UnsafeMutableRawPointer?, _ count: Int) -> Int {
            readHook(context, fd, buf, count)
        }

        @inlinable
        public func write(_ fd: CInt, _ buf: UnsafeRawPointer?, _ count: Int) -> Int {
            writeHook(context, fd, buf, count)
        }

        @inlinable
        public func pread(_ fd: CInt, _ buf: UnsafeMutableRawPointer?, _ count: Int, _ offset: Int64) -> Int {
            preadHook(context, fd, buf, count, offset)
        }

        @inlinable
        public func pwrite(_ fd: CInt, _ buf: UnsafeRawPointer?, _ count: Int, _ offset: Int64) -> Int {
            pwriteHook(context, fd, buf, count, offset)
        }

        @inlinable
        public func seek(_ fd: CInt, _ offset: Int64, _ whence: CInt) -> Int64 {
            seekHook(context, fd, offset, whence)
        }

        @inlinable
        public func sync(_ fd: CInt) -> CInt {
            syncHook(context, fd)
        }

        @inlinable
        public func pipe(_ fds: UnsafeMutablePointer<CInt>?, _ flags: CInt) -> CInt {
            pipeHook(context, fds, flags)
        }

        @inlinable
        public func flock(_ fd: CInt, _ operation: CInt) -> CInt {
            flockHook(context, fd, operation)
        }

        @inlinable
        public func stat(
            _ fd: CInt,
            _ size: UnsafeMutablePointer<UInt64>?,
            _ mode: UnsafeMutablePointer<UInt32>?,
            _ mtime: UnsafeMutablePointer<Int64>?
        ) -> CInt {
            statHook(context, fd, size, mode, mtime)
        }

        @inlinable
        public func truncate(_ fd: CInt, _ length: Int64) -> CInt {
            truncateHook(context, fd, length)
        }

        @inlinable
        public func duplicate(_ fd: CInt) -> CInt {
            duplicateHook(context, fd)
        }

        @inlinable
        public func isNonBlocking(_ fd: CInt) -> CInt {
            isNonBlockingHook(context, fd)
        }

        @inlinable
        public func setNonBlocking(_ fd: CInt, _ enable: CInt) -> CInt {
            setNonBlockingHook(context, fd, enable)
        }

        @inlinable
        public func writev(_ fd: CInt, _ iov: UnsafeRawPointer?, _ count: CInt) -> Int {
            writevHook(context, fd, iov, count)
        }

        @inlinable
        public func readv(_ fd: CInt, _ iov: UnsafeMutableRawPointer?, _ count: CInt) -> Int {
            readvHook(context, fd, iov, count)
        }

        @inlinable
        public func unlink(_ path: UnsafePointer<CChar>?) -> CInt {
            unlinkHook(context, path)
        }

        @inlinable
        public func rename(_ oldPath: UnsafePointer<CChar>?, _ newPath: UnsafePointer<CChar>?) -> CInt {
            renameHook(context, oldPath, newPath)
        }

        @inlinable
        public func getErrno() -> Int32 {
            getErrnoHook(context)
        }

        @inlinable
        public func socket(_ domain: CInt, _ type: CInt, _ protocol: CInt, _ nonblocking: CInt, _ cloexec: CInt) -> CInt {
            socketHook(context, domain, type, `protocol`, nonblocking, cloexec)
        }

        @inlinable
        public func socketpair(
            _ domain: CInt, _ type: CInt, _ protocol: CInt, _ nonblocking: CInt, _ cloexec: CInt,
            _ fds: UnsafeMutablePointer<CInt>?
        ) -> CInt {
            socketPairHook(context, domain, type, `protocol`, nonblocking, cloexec, fds)
        }

        @inlinable
        public func bind(_ fd: CInt, _ addr: UnsafeRawPointer?, _ addrlen: UInt32) -> CInt {
            bindHook(context, fd, addr, addrlen)
        }

        @inlinable
        public func listen(_ fd: CInt, _ backlog: CInt) -> CInt {
            listenHook(context, fd, backlog)
        }

        @inlinable
        public func accept(
            _ fd: CInt, _ addr: UnsafeMutableRawPointer?, _ addrlen: UnsafeMutablePointer<UInt32>?, _ nonblocking: CInt,
            _ cloexec: CInt
        ) -> CInt {
            acceptHook(context, fd, addr, addrlen, nonblocking, cloexec)
        }

        @inlinable
        public func connect(_ fd: CInt, _ addr: UnsafeRawPointer?, _ addrlen: UInt32) -> CInt {
            connectHook(context, fd, addr, addrlen)
        }

        @inlinable
        public func shutdown(_ fd: CInt, _ how: CInt) -> CInt {
            shutdownHook(context, fd, how)
        }

        @inlinable
        public func getsockname(_ fd: CInt, _ addr: UnsafeMutableRawPointer?, _ addrlen: UnsafeMutablePointer<UInt32>?)
            -> CInt {
            getSockNameHook(context, fd, addr, addrlen)
        }

        @inlinable
        public func getpeername(_ fd: CInt, _ addr: UnsafeMutableRawPointer?, _ addrlen: UnsafeMutablePointer<UInt32>?)
            -> CInt {
            getPeerNameHook(context, fd, addr, addrlen)
        }

        @inlinable
        public func setsockopt(
            _ fd: CInt, _ level: CInt, _ optname: CInt, _ optval: UnsafeRawPointer?, _ optlen: UInt32
        ) -> CInt {
            setSockOptHook(context, fd, level, optname, optval, optlen)
        }

        @inlinable
        public func getsockopt(
            _ fd: CInt, _ level: CInt, _ optname: CInt, _ optval: UnsafeMutableRawPointer?,
            _ optlen: UnsafeMutablePointer<UInt32>?
        ) -> CInt {
            getSockOptHook(context, fd, level, optname, optval, optlen)
        }

        @inlinable
        public func reactorCreate(_ cloexec: CInt) -> CInt {
            reactorCreateHook(context, cloexec)
        }

        @inlinable
        public func reactorCtl(_ reactorFd: CInt, _ op: CInt, _ targetFd: CInt, _ interests: UInt32, _ token: UInt64)
            -> CInt {
            reactorCtlHook(context, reactorFd, op, targetFd, interests, token)
        }

        @inlinable
        public func reactorPoll(
            _ reactorFd: CInt, _ events: UnsafeMutableRawPointer?, _ maxEvents: CInt, _ timeoutNanos: Int64
        ) -> CInt {
            reactorPollHook(context, reactorFd, events, maxEvents, timeoutNanos)
        }

        @inlinable
        public func lastError() -> IO.Error {
            let code = getErrno()
            return IO.Error.fromErrno(code, platform: platform)
        }
    }
}

#if !Embedded
    @usableFromInline
    internal func hostOpen(
        _ context: UnsafeMutableRawPointer?,
        path: UnsafePointer<CChar>?,
        flags: CInt,
        mode: UInt32
    ) -> CInt {
        guard let path else { return -1 }
        #if canImport(Darwin)
            return Darwin.open(path, flags, mode_t(mode))
        #elseif canImport(Glibc)
            return Glibc.open(path, flags, mode_t(mode))
        #endif
    }

    @usableFromInline
    internal func hostOpenAt(
        _ context: UnsafeMutableRawPointer?,
        dirfd: CInt,
        path: UnsafePointer<CChar>?,
        flags: CInt,
        mode: UInt32
    ) -> CInt {
        guard let path else { return -1 }
        return core_openat(dirfd, path, flags, mode)
    }

    @usableFromInline
    internal func hostClose(_ context: UnsafeMutableRawPointer?, fd: CInt) -> CInt {
        #if canImport(Darwin)
            return Darwin.close(fd)
        #elseif canImport(Glibc)
            return Glibc.close(fd)
        #endif
    }

    @usableFromInline
    internal func hostRead(_ context: UnsafeMutableRawPointer?, fd: CInt, buf: UnsafeMutableRawPointer?, count: Int)
        -> Int {
        guard let buf else { return -1 }
        #if canImport(Darwin)
            return Darwin.read(fd, buf, count)
        #elseif canImport(Glibc)
            return Glibc.read(fd, buf, count)
        #endif
    }

    @usableFromInline
    internal func hostWrite(_ context: UnsafeMutableRawPointer?, fd: CInt, buf: UnsafeRawPointer?, count: Int) -> Int {
        guard let buf else { return -1 }
        #if canImport(Darwin)
            return Darwin.write(fd, buf, count)
        #elseif canImport(Glibc)
            return Glibc.write(fd, buf, count)
        #endif
    }

    @usableFromInline
    internal func hostPRead(
        _ context: UnsafeMutableRawPointer?,
        fd: CInt,
        buf: UnsafeMutableRawPointer?,
        count: Int,
        offset: Int64
    ) -> Int {
        guard let buf else { return -1 }
        #if canImport(Darwin)
            return Darwin.pread(fd, buf, count, off_t(offset))
        #elseif canImport(Glibc)
            return Glibc.pread(fd, buf, count, off_t(offset))
        #endif
    }

    @usableFromInline
    internal func hostPWrite(
        _ context: UnsafeMutableRawPointer?,
        fd: CInt,
        buf: UnsafeRawPointer?,
        count: Int,
        offset: Int64
    ) -> Int {
        guard let buf else { return -1 }
        #if canImport(Darwin)
            return Darwin.pwrite(fd, buf, count, off_t(offset))
        #elseif canImport(Glibc)
            return Glibc.pwrite(fd, buf, count, off_t(offset))
        #endif
    }

    @usableFromInline
    internal func hostSeek(_ context: UnsafeMutableRawPointer?, fd: CInt, offset: Int64, whence: CInt) -> Int64 {
        #if canImport(Darwin)
            return Int64(Darwin.lseek(fd, off_t(offset), whence))
        #elseif canImport(Glibc)
            return Int64(Glibc.lseek(fd, off_t(offset), whence))
        #endif
    }

    @usableFromInline
    internal func hostSync(_ context: UnsafeMutableRawPointer?, fd: CInt) -> CInt {
        return core_fdatasync(fd)
    }

    @usableFromInline
    internal func hostPipe(_ context: UnsafeMutableRawPointer?, fds: UnsafeMutablePointer<CInt>?, flags: CInt) -> CInt {
        guard let fds else { return -1 }
        return core_pipe2(fds, flags)
    }

    @usableFromInline
    internal func hostLock(_ context: UnsafeMutableRawPointer?, fd: CInt, operation: CInt) -> CInt {
        return core_flock(fd, operation)
    }

    @usableFromInline
    internal func hostStat(
        _ context: UnsafeMutableRawPointer?,
        fd: CInt,
        outSize: UnsafeMutablePointer<UInt64>?,
        outMode: UnsafeMutablePointer<UInt32>?,
        outMTimeNanos: UnsafeMutablePointer<Int64>?
    ) -> CInt {
        #if canImport(Darwin)
            var st = Darwin.stat()
            if Darwin.fstat(fd, &st) != 0 { return -1 }
            outSize?.pointee = UInt64(st.st_size)
            outMode?.pointee = UInt32(st.st_mode)
            outMTimeNanos?.pointee =
                Int64(st.st_mtimespec.tv_sec) * 1_000_000_000 + Int64(st.st_mtimespec.tv_nsec)
            return 0
        #elseif canImport(Glibc)
            var st = Glibc.stat()
            if Glibc.fstat(fd, &st) != 0 { return -1 }
            outSize?.pointee = UInt64(st.st_size)
            outMode?.pointee = UInt32(st.st_mode)
            outMTimeNanos?.pointee =
                Int64(st.st_mtim.tv_sec) * 1_000_000_000 + Int64(st.st_mtim.tv_nsec)
            return 0
        #endif
    }

    @usableFromInline
    internal func hostTruncate(_ context: UnsafeMutableRawPointer?, fd: CInt, length: Int64) -> CInt {
        core_ftruncate(fd, length)
    }

    @usableFromInline
    internal func hostDuplicate(_ context: UnsafeMutableRawPointer?, fd: CInt) -> CInt {
        core_duplicate(fd)
    }

    @usableFromInline
    internal func hostIsNonBlocking(_ context: UnsafeMutableRawPointer?, fd: CInt) -> CInt {
        core_is_nonblocking(fd)
    }

    @usableFromInline
    internal func hostSetNonBlocking(_ context: UnsafeMutableRawPointer?, fd: CInt, enable: CInt) -> CInt {
        core_set_nonblocking(fd, enable)
    }

    @usableFromInline
    internal func hostWritev(_ context: UnsafeMutableRawPointer?, fd: CInt, iovs: UnsafeRawPointer?, count: CInt) -> Int {
        Int(core_writev(fd, iovs, count))
    }

    @usableFromInline
    internal func hostReadv(_ context: UnsafeMutableRawPointer?, fd: CInt, iovs: UnsafeMutableRawPointer?, count: CInt)
        -> Int {
        Int(core_readv(fd, iovs, count))
    }

    @usableFromInline
    internal func hostGetErrno(_ context: UnsafeMutableRawPointer?) -> Int32 {
        #if canImport(Darwin)
            return Darwin.errno
        #elseif canImport(Glibc)
            return Glibc.errno
        #else
            return 0
        #endif
    }

    @usableFromInline
    internal func hostUnlink(_ context: UnsafeMutableRawPointer?, path: UnsafePointer<CChar>?) -> CInt {
        guard let path else { return -1 }
        #if canImport(Darwin)
            return Darwin.unlink(path)
        #elseif canImport(Glibc)
            return Glibc.unlink(path)
        #else
            return -1
        #endif
    }

    @usableFromInline
    internal func hostRename(
        _ context: UnsafeMutableRawPointer?,
        oldPath: UnsafePointer<CChar>?,
        newPath: UnsafePointer<CChar>?
    ) -> CInt {
        guard let oldPath, let newPath else { return -1 }
        #if canImport(Darwin)
            return Darwin.rename(oldPath, newPath)
        #elseif canImport(Glibc)
            return Glibc.rename(oldPath, newPath)
        #else
            return -1
        #endif
    }

    @usableFromInline
    internal func hostSocket(
        _ context: UnsafeMutableRawPointer?,
        domain: CInt,
        type: CInt,
        protocol: CInt,
        nonblocking: CInt,
        cloexec: CInt
    ) -> CInt {
        core_socket(domain, type, `protocol`, nonblocking, cloexec)
    }

    @usableFromInline
    internal func hostSocketPair(
        _ context: UnsafeMutableRawPointer?,
        domain: CInt,
        type: CInt,
        protocol: CInt,
        nonblocking: CInt,
        cloexec: CInt,
        fds: UnsafeMutablePointer<CInt>?
    ) -> CInt {
        guard let fds else { return -1 }
        return core_socketpair(domain, type, `protocol`, nonblocking, cloexec, fds)
    }

    @usableFromInline
    internal func hostBind(
        _ context: UnsafeMutableRawPointer?,
        fd: CInt,
        addr: UnsafeRawPointer?,
        addrlen: UInt32
    ) -> CInt {
        guard let addr else { return -1 }
        return core_bind(fd, addr, addrlen)
    }

    @usableFromInline
    internal func hostListen(_ context: UnsafeMutableRawPointer?, fd: CInt, backlog: CInt) -> CInt {
        core_listen(fd, backlog)
    }

    @usableFromInline
    internal func hostAccept(
        _ context: UnsafeMutableRawPointer?,
        fd: CInt,
        addr: UnsafeMutableRawPointer?,
        addrlen: UnsafeMutablePointer<UInt32>?,
        nonblocking: CInt,
        cloexec: CInt
    ) -> CInt {
        core_accept(fd, addr, addrlen, nonblocking, cloexec)
    }

    @usableFromInline
    internal func hostConnect(
        _ context: UnsafeMutableRawPointer?,
        fd: CInt,
        addr: UnsafeRawPointer?,
        addrlen: UInt32
    ) -> CInt {
        guard let addr else { return -1 }
        return core_connect(fd, addr, addrlen)
    }

    @usableFromInline
    internal func hostShutdown(_ context: UnsafeMutableRawPointer?, fd: CInt, how: CInt) -> CInt {
        core_shutdown(fd, how)
    }

    @usableFromInline
    internal func hostGetSockName(
        _ context: UnsafeMutableRawPointer?,
        fd: CInt,
        addr: UnsafeMutableRawPointer?,
        addrlen: UnsafeMutablePointer<UInt32>?
    ) -> CInt {
        guard let addr, let addrlen else { return -1 }
        return core_getsockname(fd, addr, addrlen)
    }

    @usableFromInline
    internal func hostGetPeerName(
        _ context: UnsafeMutableRawPointer?,
        fd: CInt,
        addr: UnsafeMutableRawPointer?,
        addrlen: UnsafeMutablePointer<UInt32>?
    ) -> CInt {
        guard let addr, let addrlen else { return -1 }
        return core_getpeername(fd, addr, addrlen)
    }

    @usableFromInline
    internal func hostSetSockOpt(
        _ context: UnsafeMutableRawPointer?,
        fd: CInt,
        level: CInt,
        optname: CInt,
        optval: UnsafeRawPointer?,
        optlen: UInt32
    ) -> CInt {
        core_setsockopt(fd, level, optname, optval, optlen)
    }

    @usableFromInline
    internal func hostGetSockOpt(
        _ context: UnsafeMutableRawPointer?,
        fd: CInt,
        level: CInt,
        optname: CInt,
        optval: UnsafeMutableRawPointer?,
        optlen: UnsafeMutablePointer<UInt32>?
    ) -> CInt {
        core_getsockopt(fd, level, optname, optval, optlen)
    }

    @usableFromInline
    internal func hostReactorCreate(_ context: UnsafeMutableRawPointer?, cloexec: CInt) -> CInt {
        core_reactor_create(cloexec)
    }

    @usableFromInline
    internal func hostReactorCtl(
        _ context: UnsafeMutableRawPointer?,
        reactorFd: CInt,
        op: CInt,
        targetFd: CInt,
        interests: UInt32,
        token: UInt64
    ) -> CInt {
        core_reactor_ctl(reactorFd, op, targetFd, interests, token)
    }

    @usableFromInline
    internal func hostReactorPoll(
        _ context: UnsafeMutableRawPointer?,
        reactorFd: CInt,
        events: UnsafeMutableRawPointer?,
        maxEvents: CInt,
        timeoutNanos: Int64
    ) -> CInt {
        guard let events else { return -1 }
        return core_reactor_poll(
            reactorFd, events.assumingMemoryBound(to: core_reactor_event_t.self), maxEvents, timeoutNanos)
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
        _: UnsafeMutablePointer<Int64>?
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
        -> CInt {
        panic("IO.Backend unconfigured")
    }
    @usableFromInline
    internal func unconfiguredReactorPoll(
        _: UnsafeMutableRawPointer?, _: CInt, _: UnsafeMutableRawPointer?, _: CInt, _: Int64
    ) -> CInt {
        panic("IO.Backend unconfigured")
    }
#endif
