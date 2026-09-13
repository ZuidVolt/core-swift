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

/// Portable vector descriptor matching POSIX `struct iovec` memory layout (16 bytes on 64-bit platforms).
@usableFromInline
@frozen
internal struct IOVec: BitwiseCopyable, @unchecked Sendable {
    @usableFromInline var base: UnsafeMutableRawPointer?
    @usableFromInline var len: Int

    @inlinable
    init(base: UnsafeMutableRawPointer?, len: Int) {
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
        public var platform: Platform
        public var context: UnsafeMutableRawPointer?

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
            #else
                self.openatHook = openat ?? unconfiguredOpenAt
                self.unlinkHook = unlink ?? unconfiguredUnlink
                self.renameHook = rename ?? unconfiguredRename
                self.getErrnoHook = getErrno ?? unconfiguredGetErrno
            #endif
            self.platform = platform
            self.context = context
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
#endif
