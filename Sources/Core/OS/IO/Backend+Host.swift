// Sources/Core/OS/IO/Backend+Host.swift

import CoreCxx

#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#elseif canImport(Musl)
    import Musl
#endif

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
        -> Int {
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
    internal func hostSendTo(
        _ context: UnsafeMutableRawPointer?,
        fd: Int32,
        buf: UnsafeRawPointer?,
        count: Int,
        flags: Int32,
        addr: UnsafeRawPointer?,
        addrLen: UInt32
    ) -> Int {
        guard let buf else { return -1 }
        let sockAddr = addr?.assumingMemoryBound(to: sockaddr.self)
        #if canImport(Darwin)
            return Darwin.sendto(fd, buf, count, flags, sockAddr, socklen_t(addrLen))
        #elseif canImport(Glibc)
            return Glibc.sendto(fd, buf, count, flags, sockAddr, socklen_t(addrLen))
        #elseif canImport(Musl)
            return Musl.sendto(fd, buf, count, flags, sockAddr, socklen_t(addrLen))
        #endif
    }

    @usableFromInline
    internal func hostRecvFrom(
        _ context: UnsafeMutableRawPointer?,
        fd: Int32,
        buf: UnsafeMutableRawPointer?,
        count: Int,
        flags: Int32,
        addr: UnsafeMutableRawPointer?,
        addrLen: UnsafeMutablePointer<UInt32>?
    ) -> Int {
        guard let buf else { return -1 }
        let sockAddr = addr?.assumingMemoryBound(to: sockaddr.self)
        var slen: socklen_t = addrLen.map { socklen_t($0.pointee) } ?? 0
        let rc: Int = withUnsafeMutablePointer(to: &slen) { slenPtr in
            let lenArg: UnsafeMutablePointer<socklen_t>? = addrLen != nil ? slenPtr : nil
            #if canImport(Darwin)
                return Darwin.recvfrom(fd, buf, count, flags, sockAddr, lenArg)
            #elseif canImport(Glibc)
                return Glibc.recvfrom(fd, buf, count, flags, sockAddr, lenArg)
            #elseif canImport(Musl)
                return Musl.recvfrom(fd, buf, count, flags, sockAddr, lenArg)
            #endif
        }
        addrLen?.pointee = UInt32(slen)
        return rc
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
        -> Int32 {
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
        -> Int {
        Int(core_writev(fd, iovs, count))
    }

    @usableFromInline
    internal func hostReadv(
        _ context: UnsafeMutableRawPointer?, fd: Int32, iovs: UnsafeMutableRawPointer?, count: Int32
    )
        -> Int {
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

    @usableFromInline
    internal func hostSetErrno(_ value: Int32) {
        #if hasFeature(Embedded)
            core_host_errno_set(value)
        #elseif canImport(Darwin)
            Darwin.errno = value
        #elseif canImport(Glibc)
            Glibc.errno = value
        #elseif canImport(Musl)
            core_host_errno_set(value)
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

    /// Opens a host directory scan (`opendir`); the returned cursor is the
    /// `DIR*` owned by the caller until `hostListDirClose`.
    @usableFromInline
    internal func hostListDirOpen(
        _: UnsafeMutableRawPointer?,
        _ cPath: UnsafePointer<CChar>?
    ) -> UnsafeMutableRawPointer? {
        guard let cPath else { return nil }
        #if canImport(Darwin)
            guard let dir = Darwin.opendir(cPath) else { return nil }
            return UnsafeMutableRawPointer(dir)
        #elseif canImport(Glibc)
            guard let dir = Glibc.opendir(cPath) else { return nil }
            return UnsafeMutableRawPointer(dir)
        #elseif canImport(Musl)
            guard let dir = Musl.opendir(cPath) else { return nil }
            return UnsafeMutableRawPointer(dir)
        #else
            return nil
        #endif
    }

    /// Copies one `d_name` into `name` (NUL-terminated, bounded by
    /// `capacity`). Returns 0 for "." / ".." (keep scanning), 1 when a name
    /// was written, or -1 when it does not fit (errno is ENAMETOOLONG; a
    /// truncated name would silently alias a different entry).
    @usableFromInline
    internal func hostCopyDirEntryName(
        _ entry: UnsafePointer<CChar>,
        _ name: UnsafeMutablePointer<CChar>,
        _ capacity: Int
    ) -> Int32 {
        var length = 0
        while entry[length] != 0 { length += 1 }
        if entry[0] == 0x2E, length == 1 || (length == 2 && entry[1] == 0x2E) { return 0 }
        guard length < capacity else {
            #if canImport(Darwin) || canImport(Glibc) || canImport(Musl)
                hostSetErrno(ENAMETOOLONG)
            #endif
            return -1
        }
        for i in 0...length { name[i] = entry[i] }
        return 1
    }

    /// Reads one host directory entry into `name`. The entry name is copied
    /// out of `d_name` before returning: the `readdir` buffer is reused by the
    /// next call, so nothing may point into it.
    @usableFromInline
    internal func hostListDirNext(
        _: UnsafeMutableRawPointer?,
        _ cursor: UnsafeMutableRawPointer?,
        _ name: UnsafeMutablePointer<CChar>?,
        _ capacity: Int
    ) -> Int32 {
        guard let cursor, let name, capacity > 0 else { return -1 }
        #if canImport(Darwin)
            let dir = cursor.assumingMemoryBound(to: DIR.self)
            hostZeroErrno()
            while let ent = Darwin.readdir(dir) {
                let result = withUnsafeBytes(of: ent.pointee.d_name) { raw -> Int32 in
                    guard let entry = raw.baseAddress?.assumingMemoryBound(to: CChar.self) else { return 0 }
                    return hostCopyDirEntryName(entry, name, capacity)
                }
                if result != 0 { return result }
            }
            return hostErrno() == 0 ? 0 : -1
        #elseif canImport(Glibc)
            let dir = cursor.assumingMemoryBound(to: DIR.self)
            hostZeroErrno()
            while let ent = Glibc.readdir(dir) {
                let result = withUnsafeBytes(of: ent.pointee.d_name) { raw -> Int32 in
                    guard let entry = raw.baseAddress?.assumingMemoryBound(to: CChar.self) else { return 0 }
                    return hostCopyDirEntryName(entry, name, capacity)
                }
                if result != 0 { return result }
            }
            return hostErrno() == 0 ? 0 : -1
        #elseif canImport(Musl)
            let dir = OpaquePointer(cursor)
            hostZeroErrno()
            while let ent = Musl.readdir(dir) {
                let result = withUnsafeBytes(of: ent.pointee.d_name) { raw -> Int32 in
                    guard let entry = raw.baseAddress?.assumingMemoryBound(to: CChar.self) else { return 0 }
                    return hostCopyDirEntryName(entry, name, capacity)
                }
                if result != 0 { return result }
            }
            return hostErrno() == 0 ? 0 : -1
        #else
            return -1
        #endif
    }

    /// Closes a host directory scan (`closedir`).
    @usableFromInline
    internal func hostListDirClose(
        _: UnsafeMutableRawPointer?,
        _ cursor: UnsafeMutableRawPointer?
    ) -> Int32 {
        guard let cursor else { return -1 }
        #if canImport(Darwin)
            return Darwin.closedir(cursor.assumingMemoryBound(to: DIR.self))
        #elseif canImport(Glibc)
            return Glibc.closedir(cursor.assumingMemoryBound(to: DIR.self))
        #elseif canImport(Musl)
            return Musl.closedir(OpaquePointer(cursor))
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

    @usableFromInline
    internal func hostLstat(
        _ context: UnsafeMutableRawPointer?,
        path: UnsafePointer<CChar>?,
        outSize: UnsafeMutablePointer<UInt64>?,
        outMode: UnsafeMutablePointer<UInt32>?,
        outMTimeNanos: UnsafeMutablePointer<Int64>?,
        outDevice: UnsafeMutablePointer<UInt64>?
    ) -> Int32 {
        guard let path else { return -1 }
        #if canImport(Darwin)
            var st = Darwin.stat()
            if Darwin.lstat(path, &st) != 0 { return -1 }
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
            if Glibc.lstat(path, &st) != 0 { return -1 }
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
            if Musl.lstat(path, &st) != 0 { return -1 }
            outSize?.pointee = UInt64(st.st_size)
            outMode?.pointee = UInt32(st.st_mode)
            let sec = Int64(st.st_mtim.tv_sec)
            let nsec = Int64(st.st_mtim.tv_nsec)
            let (scaled, mulOverflow) = sec.multipliedReportingOverflow(by: 1_000_000_000)
            let (stamped, addOverflow) = scaled.addingReportingOverflow(nsec)
            outMTimeNanos?.pointee = (mulOverflow || addOverflow) ? (sec < 0 ? .min : .max) : stamped
            outDevice?.pointee = UInt64(st.st_dev)
            return 0
        #else
            return -1
        #endif
    }

    @usableFromInline
    internal func hostSymlink(
        _ context: UnsafeMutableRawPointer?,
        target: UnsafePointer<CChar>?,
        linkPath: UnsafePointer<CChar>?
    ) -> Int32 {
        guard let target, let linkPath else { return -1 }
        #if canImport(Darwin)
            return Darwin.symlink(target, linkPath)
        #elseif canImport(Glibc)
            return Glibc.symlink(target, linkPath)
        #elseif canImport(Musl)
            return Musl.symlink(target, linkPath)
        #else
            return -1
        #endif
    }

    @usableFromInline
    internal func hostReadlink(
        _ context: UnsafeMutableRawPointer?,
        path: UnsafePointer<CChar>?,
        buf: UnsafeMutablePointer<CChar>?,
        capacity: Int
    ) -> Int {
        guard let path, let buf, capacity > 0 else { return -1 }
        #if canImport(Darwin)
            return Darwin.readlink(path, buf, capacity)
        #elseif canImport(Glibc)
            return Glibc.readlink(path, buf, capacity)
        #elseif canImport(Musl)
            return Musl.readlink(path, buf, capacity)
        #else
            return -1
        #endif
    }

    @usableFromInline
    internal func hostCloneFile(
        _ context: UnsafeMutableRawPointer?,
        src: UnsafePointer<CChar>?,
        dst: UnsafePointer<CChar>?
    ) -> Int32 {
        guard let src, let dst else { return -1 }
        return core_host_clone_file(src, dst)
    }

    @usableFromInline
    internal func hostChmod(
        _ context: UnsafeMutableRawPointer?,
        path: UnsafePointer<CChar>?,
        mode: UInt32
    ) -> Int32 {
        guard let path else { return -1 }
        #if canImport(Darwin)
            return Darwin.chmod(path, mode_t(mode))
        #elseif canImport(Glibc)
            return Glibc.chmod(path, mode_t(mode))
        #elseif canImport(Musl)
            return Musl.chmod(path, mode_t(mode))
        #else
            return -1
        #endif
    }

    @usableFromInline
    internal func hostFchmod(
        _ context: UnsafeMutableRawPointer?,
        fd: Int32,
        mode: UInt32
    ) -> Int32 {
        #if canImport(Darwin)
            return Darwin.fchmod(fd, mode_t(mode))
        #elseif canImport(Glibc)
            return Glibc.fchmod(fd, mode_t(mode))
        #elseif canImport(Musl)
            return Musl.fchmod(fd, mode_t(mode))
        #else
            return -1
        #endif
    }

    @usableFromInline
    internal func hostHardLink(
        _ context: UnsafeMutableRawPointer?,
        target: UnsafePointer<CChar>?,
        linkPath: UnsafePointer<CChar>?
    ) -> Int32 {
        guard let target, let linkPath else { return -1 }
        #if canImport(Darwin)
            return Darwin.link(target, linkPath)
        #elseif canImport(Glibc)
            return Glibc.link(target, linkPath)
        #elseif canImport(Musl)
            return Musl.link(target, linkPath)
        #else
            return -1
        #endif
    }

    @usableFromInline
    internal func hostUtimens(
        _ context: UnsafeMutableRawPointer?,
        path: UnsafePointer<CChar>?,
        mtimeNanos: Int64
    ) -> Int32 {
        guard let path else { return -1 }
        var sec = mtimeNanos / 1_000_000_000
        var nsec = mtimeNanos % 1_000_000_000
        if nsec < 0 {
            nsec += 1_000_000_000
            sec -= 1
        }
        #if canImport(Darwin)
            var times = (
                Darwin.timespec(tv_sec: 0, tv_nsec: Int(UTIME_OMIT)),
                Darwin.timespec(tv_sec: Int(sec), tv_nsec: Int(nsec))
            )
            return withUnsafePointer(to: &times) { ptr in
                ptr.withMemoryRebound(to: Darwin.timespec.self, capacity: 2) { ts in
                    Darwin.utimensat(AT_FDCWD, path, ts, 0)
                }
            }
        #elseif canImport(Glibc)
            var times = (
                Glibc.timespec(tv_sec: 0, tv_nsec: Int(UTIME_OMIT)),
                Glibc.timespec(tv_sec: Int(sec), tv_nsec: Int(nsec))
            )
            return withUnsafePointer(to: &times) { ptr in
                ptr.withMemoryRebound(to: Glibc.timespec.self, capacity: 2) { ts in
                    Glibc.utimensat(AT_FDCWD, path, ts, 0)
                }
            }
        #elseif canImport(Musl)
            var times = (
                Musl.timespec(tv_sec: 0, tv_nsec: Int(UTIME_OMIT)),
                Musl.timespec(tv_sec: Int(sec), tv_nsec: Int(nsec))
            )
            return withUnsafePointer(to: &times) { ptr in
                ptr.withMemoryRebound(to: Musl.timespec.self, capacity: 2) { ts in
                    Musl.utimensat(AT_FDCWD, path, ts, 0)
                }
            }
        #else
            return -1
        #endif
    }

    @usableFromInline
    internal func hostChdir(
        _ context: UnsafeMutableRawPointer?,
        path: UnsafePointer<CChar>?
    ) -> Int32 {
        guard let path else { return -1 }
        #if canImport(Darwin)
            return Darwin.chdir(path)
        #elseif canImport(Glibc)
            return Glibc.chdir(path)
        #elseif canImport(Musl)
            return Musl.chdir(path)
        #else
            return -1
        #endif
    }

#endif
