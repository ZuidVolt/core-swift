#if VirtualIO
    // Sources/Core/OS/IO/MockBackend.swift

    #if !Embedded
        import CoreCxx
        import Synchronization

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
                    (
                        Int32, UnsafeMutablePointer<UInt64>?, UnsafeMutablePointer<UInt32>?,
                        UnsafeMutablePointer<Int64>?,
                        UnsafeMutablePointer<UInt64>?
                    ) -> Int32
                )?
            public var onAccess: ((UnsafePointer<CChar>?, Int32) -> Int32)?
            public var onVolumeInfo:
                (
                    (
                        UnsafePointer<CChar>?, UnsafeMutablePointer<UInt64>?, UnsafeMutablePointer<UInt64>?,
                        UnsafeMutablePointer<UInt64>?, UnsafeMutablePointer<UInt64>?
                    ) -> Int32
                )?
            public var onPoll: ((Int32, UInt32, Int32, UnsafeMutablePointer<UInt32>?) -> Int32)?
            public var onPreallocate: ((Int32, UInt64) -> Int32)?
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
            public var onAccept:
                ((Int32, UnsafeMutableRawPointer?, UnsafeMutablePointer<UInt32>?, Int32, Int32) -> Int32)?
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
                    listDirOpen: mbListDirOpen,
                    listDirNext: mbListDirNext,
                    listDirClose: mbListDirClose,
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
                    access: mbAccess,
                    volumeInfo: mbVolumeInfo,
                    poll: mbPoll,
                    preallocate: mbPreallocate,
                    lstat: mbLstat,
                    symlink: mbSymlink,
                    readlink: mbReadlink,
                    cloneFile: mbCloneFile,
                    chmod: mbChmod,
                    fchmod: mbFchmod,
                    hardLink: mbHardLink,
                    utimens: mbUtimens,
                    chdir: mbChdir,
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

        private func mbOpen(ctx: UnsafeMutableRawPointer?, path: UnsafePointer<CChar>?, flags: Int32, mode: UInt32)
            -> Int32 {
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
            mtime: UnsafeMutablePointer<Int64>?,
            device: UnsafeMutablePointer<UInt64>?
        ) -> Int32 {
            let mb = mbSelf(ctx)
            if let onStat = mb.onStat {
                return onStat(fd, size, mode, mtime, device)
            }
            if mb.fallbackMode == .strictPanic {
                panic("MockBackend: invoked unsupported I/O hook 'stat' in strict mode")
            }
            return mb.base.stat(fd, size, mode, mtime, device)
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

        private func mbReadv(ctx: UnsafeMutableRawPointer?, fd: Int32, iovs: UnsafeMutableRawPointer?, count: Int32)
            -> Int {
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

        /// Cursor for a mock directory scan: either a materialized
        /// `onListDir` snapshot or a passthrough handle owned by the base
        /// backend.
        private final class MockDirCursor {
            let names: [String]?
            let baseCursor: UnsafeMutableRawPointer?
            var index = 0
            init(names: [String]) {
                self.names = names
                self.baseCursor = nil
            }
            init(base: UnsafeMutableRawPointer?) {
                self.names = nil
                self.baseCursor = base
            }
        }

        private func mbListDirOpen(
            ctx: UnsafeMutableRawPointer?,
            path: UnsafePointer<CChar>?
        ) -> UnsafeMutableRawPointer? {
            let mb = mbSelf(ctx)
            if let onListDir = mb.onListDir {
                guard let path, let names = onListDir(String(cString: path)) else { return nil }
                return Unmanaged.passRetained(MockDirCursor(names: names)).toOpaque()
            }
            if mb.fallbackMode == .strictPanic {
                panic("MockBackend: invoked unsupported I/O hook 'listdir' in strict mode")
            }
            guard let cursor = mb.base.listdirOpen(path) else { return nil }
            return Unmanaged.passRetained(MockDirCursor(base: cursor)).toOpaque()
        }

        private func mbListDirNext(
            ctx: UnsafeMutableRawPointer?,
            cursor: UnsafeMutableRawPointer?,
            name: UnsafeMutablePointer<CChar>?,
            capacity: Int
        ) -> Int32 {
            let mb = mbSelf(ctx)
            guard let cursor else { return -1 }
            let box = Unmanaged<MockDirCursor>.fromOpaque(cursor).takeUnretainedValue()
            if let names = box.names {
                guard let name, capacity > 0, box.index < names.count else {
                    return box.index < names.count ? -1 : 0
                }
                let utf8 = names[box.index].utf8
                box.index += 1
                guard utf8.count < capacity else { return -1 }
                var i = 0
                for byte in utf8 {
                    name[i] = CChar(bitPattern: byte)
                    i += 1
                }
                name[i] = 0
                return 1
            }
            return mb.base.listdirNext(box.baseCursor, name, capacity)
        }

        private func mbListDirClose(
            ctx: UnsafeMutableRawPointer?,
            cursor: UnsafeMutableRawPointer?
        ) -> Int32 {
            let mb = mbSelf(ctx)
            guard let cursor else { return -1 }
            let box = Unmanaged<MockDirCursor>.fromOpaque(cursor).takeRetainedValue()
            if let baseCursor = box.baseCursor {
                return mb.base.listdirClose(baseCursor)
            }
            return 0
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

        private func mbConnect(ctx: UnsafeMutableRawPointer?, fd: Int32, addr: UnsafeRawPointer?, addrlen: UInt32)
            -> Int32 {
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
            ctx: UnsafeMutableRawPointer?, reactorFd: Int32, op: Int32, targetFd: Int32, interests: UInt32,
            token: UInt64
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

        private func mbAccess(
            ctx: UnsafeMutableRawPointer?,
            path: UnsafePointer<CChar>?,
            mode: Int32
        ) -> Int32 {
            let mb = mbSelf(ctx)
            if let onAccess = mb.onAccess {
                return onAccess(path, mode)
            }
            if mb.fallbackMode == .strictPanic {
                panic("MockBackend: invoked unsupported I/O hook 'access' in strict mode")
            }
            return mb.base.access(path, mode)
        }

        private func mbVolumeInfo(
            ctx: UnsafeMutableRawPointer?,
            path: UnsafePointer<CChar>?,
            outTotal: UnsafeMutablePointer<UInt64>?,
            outFree: UnsafeMutablePointer<UInt64>?,
            outAvailable: UnsafeMutablePointer<UInt64>?,
            outBlockSize: UnsafeMutablePointer<UInt64>?
        ) -> Int32 {
            let mb = mbSelf(ctx)
            if let onVolumeInfo = mb.onVolumeInfo {
                return onVolumeInfo(path, outTotal, outFree, outAvailable, outBlockSize)
            }
            if mb.fallbackMode == .strictPanic {
                panic("MockBackend: invoked unsupported I/O hook 'volumeInfo' in strict mode")
            }
            return mb.base.volumeInfo(path, outTotal, outFree, outAvailable, outBlockSize)
        }

        private func mbPoll(
            ctx: UnsafeMutableRawPointer?,
            fd: Int32,
            interestRaw: UInt32,
            timeoutMs: Int32,
            outFlags: UnsafeMutablePointer<UInt32>?
        ) -> Int32 {
            let mb = mbSelf(ctx)
            if let onPoll = mb.onPoll {
                return onPoll(fd, interestRaw, timeoutMs, outFlags)
            }
            if mb.fallbackMode == .strictPanic {
                panic("MockBackend: invoked unsupported I/O hook 'poll' in strict mode")
            }
            return mb.base.poll(fd, interestRaw, timeoutMs, outFlags)
        }

        private func mbPreallocate(
            ctx: UnsafeMutableRawPointer?,
            fd: Int32,
            bytes: UInt64
        ) -> Int32 {
            let mb = mbSelf(ctx)
            if let onPreallocate = mb.onPreallocate {
                return onPreallocate(fd, bytes)
            }
            if mb.fallbackMode == .strictPanic {
                panic("MockBackend: invoked unsupported I/O hook 'preallocate' in strict mode")
            }
            return mb.base.preallocate(fd, bytes)
        }

        private func mbLstat(
            ctx: UnsafeMutableRawPointer?,
            path: UnsafePointer<CChar>?,
            outSize: UnsafeMutablePointer<UInt64>?,
            outMode: UnsafeMutablePointer<UInt32>?,
            outMTimeNanos: UnsafeMutablePointer<Int64>?,
            outDevice: UnsafeMutablePointer<UInt64>?
        ) -> Int32 {
            let mb = mbSelf(ctx)
            if mb.fallbackMode == .strictPanic {
                panic("MockBackend: invoked unsupported I/O hook 'lstat' in strict mode")
            }
            return mb.base.lstat(path, outSize, outMode, outMTimeNanos, outDevice)
        }

        private func mbSymlink(
            ctx: UnsafeMutableRawPointer?,
            target: UnsafePointer<CChar>?,
            linkPath: UnsafePointer<CChar>?
        ) -> Int32 {
            let mb = mbSelf(ctx)
            if mb.fallbackMode == .strictPanic {
                panic("MockBackend: invoked unsupported I/O hook 'symlink' in strict mode")
            }
            return mb.base.symlink(target, linkPath)
        }

        private func mbReadlink(
            ctx: UnsafeMutableRawPointer?,
            path: UnsafePointer<CChar>?,
            buf: UnsafeMutablePointer<CChar>?,
            capacity: Int
        ) -> Int {
            let mb = mbSelf(ctx)
            if mb.fallbackMode == .strictPanic {
                panic("MockBackend: invoked unsupported I/O hook 'readlink' in strict mode")
            }
            return mb.base.readlink(path, buf, capacity)
        }

        private func mbCloneFile(
            ctx: UnsafeMutableRawPointer?,
            src: UnsafePointer<CChar>?,
            dst: UnsafePointer<CChar>?
        ) -> Int32 {
            let mb = mbSelf(ctx)
            if mb.fallbackMode == .strictPanic {
                panic("MockBackend: invoked unsupported I/O hook 'cloneFile' in strict mode")
            }
            return mb.base.cloneFile(src, dst)
        }

        private func mbChmod(
            ctx: UnsafeMutableRawPointer?,
            path: UnsafePointer<CChar>?,
            mode: UInt32
        ) -> Int32 {
            let mb = mbSelf(ctx)
            if mb.fallbackMode == .strictPanic {
                panic("MockBackend: invoked unsupported I/O hook 'chmod' in strict mode")
            }
            return mb.base.chmod(path, mode)
        }

        private func mbFchmod(
            ctx: UnsafeMutableRawPointer?,
            fd: Int32,
            mode: UInt32
        ) -> Int32 {
            let mb = mbSelf(ctx)
            if mb.fallbackMode == .strictPanic {
                panic("MockBackend: invoked unsupported I/O hook 'fchmod' in strict mode")
            }
            return mb.base.fchmod(fd, mode)
        }

        private func mbHardLink(
            ctx: UnsafeMutableRawPointer?,
            target: UnsafePointer<CChar>?,
            linkPath: UnsafePointer<CChar>?
        ) -> Int32 {
            let mb = mbSelf(ctx)
            if mb.fallbackMode == .strictPanic {
                panic("MockBackend: invoked unsupported I/O hook 'hardLink' in strict mode")
            }
            return mb.base.hardLink(target, linkPath)
        }

        private func mbUtimens(
            ctx: UnsafeMutableRawPointer?,
            path: UnsafePointer<CChar>?,
            mtimeNanos: Int64
        ) -> Int32 {
            let mb = mbSelf(ctx)
            if mb.fallbackMode == .strictPanic {
                panic("MockBackend: invoked unsupported I/O hook 'utimens' in strict mode")
            }
            return mb.base.utimens(path, mtimeNanos)
        }

        private func mbChdir(
            ctx: UnsafeMutableRawPointer?,
            path: UnsafePointer<CChar>?
        ) -> Int32 {
            let mb = mbSelf(ctx)
            if mb.fallbackMode == .strictPanic {
                panic("MockBackend: invoked unsupported I/O hook 'chdir' in strict mode")
            }
            return mb.base.chdir(path)
        }

    #endif

#endif
