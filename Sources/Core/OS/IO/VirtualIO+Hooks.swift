#if VirtualIO
    // Sources/Core/OS/IO/VirtualIO+Hooks.swift

    #if !Embedded
        import CoreCxx
        import Synchronization

        // MARK: - Global C Hook Forwarders

        internal func vSelf(_ ctx: UnsafeMutableRawPointer?) -> VirtualIO {
            Unmanaged<VirtualIO>.fromOpaque(ctx!).takeUnretainedValue()
        }

        internal func vOpen(ctx: UnsafeMutableRawPointer?, path: UnsafePointer<CChar>?, flags: Int32, mode: UInt32)
            -> Int32 {
            guard let path else { return -1 }
            return vSelf(ctx).open(path: String(cString: path), flags: flags, mode: mode)
        }

        internal func vOpenAt(
            ctx: UnsafeMutableRawPointer?, dirfd: Int32, path: UnsafePointer<CChar>?, flags: Int32, mode: UInt32
        ) -> Int32 {
            guard let path else { return -1 }
            return vSelf(ctx).openat(dirfd: dirfd, path: String(cString: path), flags: flags, mode: mode)
        }

        internal func vClose(ctx: UnsafeMutableRawPointer?, fd: Int32) -> Int32 {
            vSelf(ctx).close(fd: fd)
        }

        internal func vRead(ctx: UnsafeMutableRawPointer?, fd: Int32, buf: UnsafeMutableRawPointer?, count: Int) -> Int {
            vSelf(ctx).read(fd: fd, buf: buf, count: count)
        }

        internal func vWrite(ctx: UnsafeMutableRawPointer?, fd: Int32, buf: UnsafeRawPointer?, count: Int) -> Int {
            vSelf(ctx).write(fd: fd, buf: buf, count: count)
        }

        internal func vSend(
            ctx: UnsafeMutableRawPointer?, fd: Int32, buf: UnsafeRawPointer?, count: Int, flags: Int32
        ) -> Int {
            // Virtual fds have no real signals: flags (e.g. MSG_NOSIGNAL) are
            // accepted and ignored; EPIPE semantics come from write itself.
            _ = flags
            return vSelf(ctx).write(fd: fd, buf: buf, count: count)
        }

        internal func vSendTo(
            ctx: UnsafeMutableRawPointer?,
            fd: Int32,
            buf: UnsafeRawPointer?,
            count: Int,
            flags: Int32,
            addr: UnsafeRawPointer?,
            addrLen: UInt32
        ) -> Int {
            vSelf(ctx).sendTo(fd: fd, buf: buf, count: count, flags: flags, addr: addr, addrLen: addrLen)
        }

        internal func vRecvFrom(
            ctx: UnsafeMutableRawPointer?,
            fd: Int32,
            buf: UnsafeMutableRawPointer?,
            count: Int,
            flags: Int32,
            addr: UnsafeMutableRawPointer?,
            addrLen: UnsafeMutablePointer<UInt32>?
        ) -> Int {
            vSelf(ctx).recvFrom(fd: fd, buf: buf, count: count, flags: flags, addr: addr, addrLen: addrLen)
        }

        internal func vPRead(
            ctx: UnsafeMutableRawPointer?, fd: Int32, buf: UnsafeMutableRawPointer?, count: Int, offset: Int64
        ) -> Int {
            vSelf(ctx).pread(fd: fd, buf: buf, count: count, offset: offset)
        }

        internal func vPWrite(
            ctx: UnsafeMutableRawPointer?, fd: Int32, buf: UnsafeRawPointer?, count: Int, offset: Int64
        )
            -> Int {
            vSelf(ctx).pwrite(fd: fd, buf: buf, count: count, offset: offset)
        }

        internal func vSeek(ctx: UnsafeMutableRawPointer?, fd: Int32, offset: Int64, whence: Int32) -> Int64 {
            vSelf(ctx).seek(fd: fd, offset: offset, whence: whence)
        }

        internal func vSync(ctx: UnsafeMutableRawPointer?, fd: Int32) -> Int32 {
            vSelf(ctx).sync(fd: fd)
        }

        internal func vPipe(ctx: UnsafeMutableRawPointer?, fds: UnsafeMutablePointer<Int32>?, flags: Int32) -> Int32 {
            vSelf(ctx).pipe(fds: fds, flags: flags)
        }

        internal func vFlock(ctx: UnsafeMutableRawPointer?, fd: Int32, op: Int32) -> Int32 {
            vSelf(ctx).flock(fd: fd, op: op)
        }

        internal func vStat(
            ctx: UnsafeMutableRawPointer?,
            fd: Int32,
            size: UnsafeMutablePointer<UInt64>?,
            mode: UnsafeMutablePointer<UInt32>?,
            mtime: UnsafeMutablePointer<Int64>?,
            device: UnsafeMutablePointer<UInt64>?
        ) -> Int32 {
            vSelf(ctx).stat(fd: fd, size: size, mode: mode, mtime: mtime, device: device)
        }

        internal func vAccess(
            ctx: UnsafeMutableRawPointer?,
            path: UnsafePointer<CChar>?,
            mode: Int32
        ) -> Int32 {
            vSelf(ctx).access(path: path, mode: mode)
        }

        internal func vVolumeInfo(
            ctx: UnsafeMutableRawPointer?,
            path: UnsafePointer<CChar>?,
            outTotal: UnsafeMutablePointer<UInt64>?,
            outFree: UnsafeMutablePointer<UInt64>?,
            outAvailable: UnsafeMutablePointer<UInt64>?,
            outBlockSize: UnsafeMutablePointer<UInt64>?
        ) -> Int32 {
            _ = ctx
            guard path != nil else { return -1 }
            outTotal?.pointee = UInt64.max
            outFree?.pointee = UInt64.max
            outAvailable?.pointee = UInt64.max
            outBlockSize?.pointee = 4_096
            return 0
        }

        internal func vPoll(
            ctx: UnsafeMutableRawPointer?,
            fd: Int32,
            interestRaw: UInt32,
            timeoutMs: Int32,
            outFlags: UnsafeMutablePointer<UInt32>?
        ) -> Int32 {
            _ = ctx
            _ = fd
            _ = timeoutMs
            outFlags?.pointee = interestRaw & 3
            return interestRaw & 3 != 0 ? 1 : 0
        }

        internal func vPreallocate(
            ctx: UnsafeMutableRawPointer?,
            fd: Int32,
            bytes: UInt64
        ) -> Int32 {
            vSelf(ctx).preallocate(fd: fd, bytes: bytes)
        }

        internal func vLstat(
            ctx: UnsafeMutableRawPointer?,
            path: UnsafePointer<CChar>?,
            size: UnsafeMutablePointer<UInt64>?,
            mode: UnsafeMutablePointer<UInt32>?,
            mtime: UnsafeMutablePointer<Int64>?,
            device: UnsafeMutablePointer<UInt64>?
        ) -> Int32 {
            guard let path else { return -1 }
            return vSelf(ctx).lstat(path: String(cString: path), size: size, mode: mode, mtime: mtime, device: device)
        }

        internal func vSymlink(
            ctx: UnsafeMutableRawPointer?,
            target: UnsafePointer<CChar>?,
            linkPath: UnsafePointer<CChar>?
        ) -> Int32 {
            guard let target, let linkPath else { return -1 }
            return vSelf(ctx).symlink(target: String(cString: target), linkPath: String(cString: linkPath))
        }

        internal func vReadlink(
            ctx: UnsafeMutableRawPointer?,
            path: UnsafePointer<CChar>?,
            buf: UnsafeMutablePointer<CChar>?,
            capacity: Int
        ) -> Int {
            guard let path else { return -1 }
            return vSelf(ctx).readlink(path: String(cString: path), buf: buf, capacity: capacity)
        }

        internal func vCloneFile(
            ctx: UnsafeMutableRawPointer?,
            src: UnsafePointer<CChar>?,
            dst: UnsafePointer<CChar>?
        ) -> Int32 {
            guard let src, let dst else { return -1 }
            return vSelf(ctx).cloneFile(src: String(cString: src), dst: String(cString: dst))
        }

        internal func vChmod(
            ctx: UnsafeMutableRawPointer?,
            path: UnsafePointer<CChar>?,
            mode: UInt32
        ) -> Int32 {
            guard let path else { return -1 }
            return vSelf(ctx).chmod(path: String(cString: path), mode: mode)
        }

        internal func vFchmod(
            ctx: UnsafeMutableRawPointer?,
            fd: Int32,
            mode: UInt32
        ) -> Int32 {
            vSelf(ctx).fchmod(fd: fd, mode: mode)
        }

        internal func vHardLink(
            ctx: UnsafeMutableRawPointer?,
            target: UnsafePointer<CChar>?,
            linkPath: UnsafePointer<CChar>?
        ) -> Int32 {
            guard let target, let linkPath else { return -1 }
            return vSelf(ctx).hardLink(target: String(cString: target), linkPath: String(cString: linkPath))
        }

        internal func vUtimens(
            ctx: UnsafeMutableRawPointer?,
            path: UnsafePointer<CChar>?,
            mtimeNanos: Int64
        ) -> Int32 {
            guard let path else { return -1 }
            return vSelf(ctx).utimens(path: String(cString: path), mtimeNanos: mtimeNanos)
        }

        internal func vChdir(
            ctx: UnsafeMutableRawPointer?,
            path: UnsafePointer<CChar>?
        ) -> Int32 {
            guard let path else { return -1 }
            return vSelf(ctx).chdir(path: String(cString: path))
        }

        internal func vTruncate(ctx: UnsafeMutableRawPointer?, fd: Int32, length: Int64) -> Int32 {
            vSelf(ctx).truncate(fd: fd, length: length)
        }

        internal func vDuplicate(ctx: UnsafeMutableRawPointer?, fd: Int32) -> Int32 {
            vSelf(ctx).duplicate(fd: fd)
        }

        internal func vIsNonBlocking(ctx: UnsafeMutableRawPointer?, fd: Int32) -> Int32 {
            vSelf(ctx).isNonBlocking(fd: fd)
        }

        internal func vSetNonBlocking(ctx: UnsafeMutableRawPointer?, fd: Int32, enable: Int32) -> Int32 {
            vSelf(ctx).setNonBlocking(fd: fd, enable: enable)
        }

        internal func vWritev(ctx: UnsafeMutableRawPointer?, fd: Int32, iovs: UnsafeRawPointer?, count: Int32) -> Int {
            vSelf(ctx).writev(fd: fd, iovs: iovs, count: count)
        }

        internal func vReadv(ctx: UnsafeMutableRawPointer?, fd: Int32, iovs: UnsafeMutableRawPointer?, count: Int32)
            -> Int {
            vSelf(ctx).readv(fd: fd, iovs: iovs, count: count)
        }

        internal func vGetErrno(ctx: UnsafeMutableRawPointer?) -> Int32 {
            vSelf(ctx).lastErrno
        }

        internal func vUnlink(ctx: UnsafeMutableRawPointer?, path: UnsafePointer<CChar>?) -> Int32 {
            guard let path else { return -1 }
            return vSelf(ctx).unlink(path: String(cString: path))
        }

        internal func vRename(
            ctx: UnsafeMutableRawPointer?, oldPath: UnsafePointer<CChar>?, newPath: UnsafePointer<CChar>?
        )
            -> Int32 {
            guard let oldPath, let newPath else { return -1 }
            return vSelf(ctx).rename(oldPath: String(cString: oldPath), newPath: String(cString: newPath))
        }

        internal func vMkdir(ctx: UnsafeMutableRawPointer?, path: UnsafePointer<CChar>?, mode: UInt32) -> Int32 {
            guard let path else { return -1 }
            return vSelf(ctx).mkdir(path: String(cString: path), permissions: mode)
        }

        internal func vRmdir(ctx: UnsafeMutableRawPointer?, path: UnsafePointer<CChar>?) -> Int32 {
            guard let path else { return -1 }
            return vSelf(ctx).rmdir(path: String(cString: path))
        }

        internal func vListDirOpen(
            ctx: UnsafeMutableRawPointer?,
            path: UnsafePointer<CChar>?
        ) -> UnsafeMutableRawPointer? {
            guard let path else { return nil }
            return vSelf(ctx).listdirOpen(path: String(cString: path))
        }

        internal func vListDirNext(
            ctx: UnsafeMutableRawPointer?,
            cursor: UnsafeMutableRawPointer?,
            name: UnsafeMutablePointer<CChar>?,
            capacity: Int
        ) -> Int32 {
            vSelf(ctx).listdirNext(cursor: cursor, buffer: name, capacity: capacity)
        }

        internal func vListDirClose(
            ctx: UnsafeMutableRawPointer?,
            cursor: UnsafeMutableRawPointer?
        ) -> Int32 {
            vSelf(ctx).listdirClose(cursor: cursor)
        }

        internal func vTerminalWidth(ctx: UnsafeMutableRawPointer?) -> Int32 {
            Int32(clamping: vSelf(ctx).terminalColumns)
        }

        internal func vIsTerminal(ctx: UnsafeMutableRawPointer?, fd: Int32) -> Int32 {
            vSelf(ctx).terminalFds.contains(fd) ? 1 : 0
        }

        internal func vGetcwd(ctx: UnsafeMutableRawPointer?, buf: UnsafeMutableRawPointer?, count: Int) -> Int32 {
            vSelf(ctx).getcwd(buf: buf, count: count)
        }

        internal func vRealpath(
            ctx: UnsafeMutableRawPointer?,
            path: UnsafePointer<CChar>?,
            buf: UnsafeMutableRawPointer?,
            count: Int
        ) -> Int32 {
            guard let path else { return -1 }
            return vSelf(ctx).realpath(path: String(cString: path), buf: buf, count: count)
        }

        internal func vSocket(
            ctx: UnsafeMutableRawPointer?, domain: Int32, type: Int32, protocol: Int32, nonblocking: Int32,
            cloexec: Int32
        ) -> Int32 {
            vSelf(ctx).socket(
                domain: domain, type: type, protocolNumber: `protocol`, nonblocking: nonblocking, cloexec: cloexec)
        }

        internal func vSocketPair(
            ctx: UnsafeMutableRawPointer?, domain: Int32, type: Int32, protocol: Int32, nonblocking: Int32,
            cloexec: Int32,
            fds: UnsafeMutablePointer<Int32>?
        ) -> Int32 {
            vSelf(ctx).socketpair(
                domain: domain, type: type, protocolNumber: `protocol`, nonblocking: nonblocking, cloexec: cloexec,
                fds: fds
            )
        }

        internal func vBind(ctx: UnsafeMutableRawPointer?, fd: Int32, addr: UnsafeRawPointer?, addrlen: UInt32) -> Int32 {
            vSelf(ctx).bind(fd: fd, addr: addr, addrlen: addrlen)
        }

        internal func vListen(ctx: UnsafeMutableRawPointer?, fd: Int32, backlog: Int32) -> Int32 {
            vSelf(ctx).listen(fd: fd, backlog: backlog)
        }

        internal func vAccept(
            ctx: UnsafeMutableRawPointer?, fd: Int32, addr: UnsafeMutableRawPointer?,
            addrlen: UnsafeMutablePointer<UInt32>?,
            nonblocking: Int32, cloexec: Int32
        ) -> Int32 {
            vSelf(ctx).accept(fd: fd, addr: addr, addrlen: addrlen, nonblocking: nonblocking, cloexec: cloexec)
        }

        internal func vConnect(ctx: UnsafeMutableRawPointer?, fd: Int32, addr: UnsafeRawPointer?, addrlen: UInt32)
            -> Int32 {
            vSelf(ctx).connect(fd: fd, addr: addr, addrlen: addrlen)
        }

        internal func vShutdown(ctx: UnsafeMutableRawPointer?, fd: Int32, how: Int32) -> Int32 {
            vSelf(ctx).shutdown(fd: fd, how: how)
        }

        internal func vGetSockName(
            ctx: UnsafeMutableRawPointer?, fd: Int32, addr: UnsafeMutableRawPointer?,
            addrlen: UnsafeMutablePointer<UInt32>?
        ) -> Int32 {
            vSelf(ctx).getsockname(fd: fd, addr: addr, addrlen: addrlen)
        }

        internal func vGetPeerName(
            ctx: UnsafeMutableRawPointer?, fd: Int32, addr: UnsafeMutableRawPointer?,
            addrlen: UnsafeMutablePointer<UInt32>?
        ) -> Int32 {
            vSelf(ctx).getpeername(fd: fd, addr: addr, addrlen: addrlen)
        }

        internal func vSetSockOpt(
            ctx: UnsafeMutableRawPointer?, fd: Int32, level: Int32, optname: Int32, optval: UnsafeRawPointer?,
            optlen: UInt32
        ) -> Int32 {
            vSelf(ctx).setsockopt(fd: fd, level: level, optname: optname, optval: optval, optlen: optlen)
        }

        internal func vGetSockOpt(
            ctx: UnsafeMutableRawPointer?, fd: Int32, level: Int32, optname: Int32, optval: UnsafeMutableRawPointer?,
            optlen: UnsafeMutablePointer<UInt32>?
        ) -> Int32 {
            vSelf(ctx).getsockopt(fd: fd, level: level, optname: optname, optval: optval, optlen: optlen)
        }

        internal func vReactorCreate(ctx: UnsafeMutableRawPointer?, cloexec: Int32) -> Int32 {
            vSelf(ctx).reactorCreate(cloexec: cloexec)
        }

        internal func vReactorCtl(
            ctx: UnsafeMutableRawPointer?, reactorFd: Int32, op: Int32, targetFd: Int32, interests: UInt32,
            token: UInt64
        ) -> Int32 {
            vSelf(ctx).reactorCtl(reactorFd: reactorFd, op: op, targetFd: targetFd, interests: interests, token: token)
        }

        internal func vReactorPoll(
            ctx: UnsafeMutableRawPointer?, reactorFd: Int32, events: UnsafeMutableRawPointer?, maxEvents: Int32,
            timeoutNanos: Int64
        ) -> Int32 {
            vSelf(ctx).reactorPoll(
                reactorFd: reactorFd, events: events, maxEvents: maxEvents, timeoutNanos: timeoutNanos)
        }

        internal func vProcessSpawn(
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

        internal func vProcessWaitPid(
            ctx: UnsafeMutableRawPointer?,
            pid: Int32,
            pidfd: Int32,
            status: UnsafeMutablePointer<Int32>?,
            options: Int32
        ) -> Int32 {
            vSelf(ctx).processWaitPid(pid: pid, pidfd: pidfd, status: status, options: options)
        }

        internal func vProcessKill(
            ctx: UnsafeMutableRawPointer?,
            pid: Int32,
            pidfd: Int32,
            sig: Int32,
            flags: Int32
        ) -> Int32 {
            vSelf(ctx).processKill(pid: pid, pidfd: pidfd, sig: sig, flags: flags)
        }

        internal func vProcessPeekExited(
            ctx: UnsafeMutableRawPointer?,
            pid: Int32
        ) -> Int32 {
            vSelf(ctx).processKill(pid: pid, pidfd: -1, sig: 0, flags: 0) != 0 ? 1 : 0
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
                        stat: { _, _, _, _, _, _ in 0 },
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

#endif
