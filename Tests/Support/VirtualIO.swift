// Tests/Support/VirtualIO.swift
//
// In-memory Virtual IO Backend simulating Darwin and Linux kernel I/O behaviors.
// Enables testing cross-platform descriptor logic, error recovery, partial I/O,
// and property-based test cases without real filesystem I/O strain or platform compilation dependencies.

@testable import Core

final class VirtualIO: @unchecked Sendable {
    enum SimulatedPlatform: Sendable, Equatable {
        case darwin
        case linux
    }

    final class VirtualFile: @unchecked Sendable {
        var data: [UInt8]
        var permissions: FS.Permissions
        var mtimeNanos: Int64
        var isLocked: Bool
        var lockOp: CInt
        var isPipe: Bool
        var pipeBuffer: [UInt8]
        var isWriteClosed: Bool

        init(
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
        }
    }

    struct DescriptorEntry: @unchecked Sendable {
        var file: VirtualFile
        var offset: Int64
        var isReadAllowed: Bool
        var isWriteAllowed: Bool
        var isAppend: Bool
        var isNonBlocking: Bool
        var isPipeReadEnd: Bool
        var isPipeWriteEnd: Bool
        var path: String?
        var isDirectory: Bool

        init(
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

    let platform: SimulatedPlatform
    var lastErrno: Int32 = 0
    var files: [String: VirtualFile] = [:]
    var descriptors: [CInt: DescriptorEntry] = [:]
    private var nextFd: CInt = 100

    // Fault injection & instrumentation hooks
    var faultNextReadErrno: Int32?
    var faultNextWriteErrno: Int32?
    var maxChunkSize: Int?
    var readCount: Int = 0
    var writeCount: Int = 0

    init(platform: SimulatedPlatform = .darwin) {
        self.platform = platform
    }

    static func darwin() -> VirtualIO {
        VirtualIO(platform: .darwin)
    }

    static func linux() -> VirtualIO {
        VirtualIO(platform: .linux)
    }

    var wouldBlockErrno: Int32 {
        platform == .darwin ? 35 : 11
    }

    var connectionResetErrno: Int32 {
        platform == .darwin ? 54 : 104
    }

    var timedOutErrno: Int32 {
        platform == .darwin ? 60 : 110
    }

    // MARK: - POSIX Implementation

    func open(path: String, flags: CInt, mode: UInt32) -> CInt {
        lastErrno = 0
        let isReadWrite = (flags & 2) != 0
        let isWriteOnly = (flags & 1) != 0
        let isReadOnly = !isReadWrite && !isWriteOnly

        let isCreate = (flags & 0x0200) != 0 || (flags & 0o100) != 0 || (flags & 64) != 0
        let isExcl = (flags & 0x0800) != 0 || (flags & 0o200) != 0 || (flags & 128) != 0
        let isTrunc = (flags & 0x0400) != 0 || (flags & 0o1000) != 0 || (flags & 512) != 0
        let isAppend = (flags & 0x0008) != 0 || (flags & 0o2000) != 0 || (flags & 1024) != 0
        let isNonBlock = (flags & 0x0004) != 0 || (flags & 0o4000) != 0 || (flags & 2048) != 0

        let isDirectory =
            (flags & 0x0010_0000) != 0 || (flags & 0x0020_0000) != 0 || (flags & 0o020_0000) != 0
            || (flags & 65536) != 0

        if isDirectory {
            let file = files[path] ?? VirtualFile(permissions: FS.Permissions(rawValue: mode))
            files[path] = file
            let fd = nextFd
            nextFd += 1
            descriptors[fd] = DescriptorEntry(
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
            )
            return fd
        }

        if let existing = files[path] {
            if isCreate && isExcl {
                lastErrno = 17 // EEXIST
                return -1
            }
            if isTrunc && (isWriteOnly || isReadWrite) {
                existing.data.removeAll(keepingCapacity: true)
                existing.mtimeNanos += 1_000_000
            }
            let fd = nextFd
            nextFd += 1
            descriptors[fd] = DescriptorEntry(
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
            )
            return fd
        } else {
            if !isCreate {
                lastErrno = 2 // ENOENT
                return -1
            }
            let newFile = VirtualFile(permissions: FS.Permissions(rawValue: mode))
            files[path] = newFile
            let fd = nextFd
            nextFd += 1
            descriptors[fd] = DescriptorEntry(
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
            )
            return fd
        }
    }

    func openat(dirfd: CInt, path: String, flags: CInt, mode: UInt32) -> CInt {
        lastErrno = 0
        if path.hasPrefix("/") {
            return open(path: path, flags: flags, mode: mode)
        }
        guard let dirEntry = descriptors[dirfd] else {
            lastErrno = 9 // EBADF
            return -1
        }
        guard dirEntry.isDirectory else {
            lastErrno = 20 // ENOTDIR
            return -1
        }
        let basePath = dirEntry.path ?? ""
        let resolved = basePath.hasSuffix("/") ? "\(basePath)\(path)" : "\(basePath)/\(path)"
        return open(path: resolved, flags: flags, mode: mode)
    }

    func close(fd: CInt) -> CInt {
        guard let entry = descriptors.removeValue(forKey: fd) else {
            lastErrno = 9 // EBADF
            return -1
        }
        if entry.isPipeWriteEnd {
            entry.file.isWriteClosed = true
        }
        return 0
    }

    func read(fd: CInt, buf: UnsafeMutableRawPointer?, count: Int) -> Int {
        readCount += 1
        if let fault = faultNextReadErrno {
            faultNextReadErrno = nil
            lastErrno = fault
            return -1
        }
        guard let entry = descriptors[fd], let buf, count >= 0 else {
            lastErrno = 9 // EBADF
            return -1
        }
        guard entry.isReadAllowed else {
            lastErrno = 9 // EBADF
            return -1
        }

        let maxToRead = maxChunkSize.map { min(count, $0) } ?? count

        if entry.file.isPipe {
            if entry.file.pipeBuffer.isEmpty {
                if entry.file.isWriteClosed {
                    return 0 // EOF on pipe
                }
                if entry.isNonBlocking {
                    lastErrno = wouldBlockErrno
                    return -1
                }
                return 0
            }
            let available = min(entry.file.pipeBuffer.count, maxToRead)
            entry.file.pipeBuffer.withUnsafeBytes { raw in
                buf.copyMemory(from: raw.baseAddress!, byteCount: available)
            }
            entry.file.pipeBuffer.removeFirst(available)
            return available
        } else {
            let fileData = entry.file.data
            let offset = Int(entry.offset)
            if offset >= fileData.count {
                return 0 // EOF
            }
            let available = min(fileData.count - offset, maxToRead)
            fileData.withUnsafeBytes { raw in
                buf.copyMemory(from: raw.baseAddress! + offset, byteCount: available)
            }
            descriptors[fd]?.offset += Int64(available)
            return available
        }
    }

    func write(fd: CInt, buf: UnsafeRawPointer?, count: Int) -> Int {
        writeCount += 1
        if let fault = faultNextWriteErrno {
            faultNextWriteErrno = nil
            lastErrno = fault
            return -1
        }
        guard let entry = descriptors[fd], let buf, count >= 0 else {
            lastErrno = 9 // EBADF
            return -1
        }
        guard entry.isWriteAllowed else {
            lastErrno = 9 // EBADF
            return -1
        }

        let maxToWrite = maxChunkSize.map { min(count, $0) } ?? count

        if entry.file.isPipe {
            let typedBuf = buf.assumingMemoryBound(to: UInt8.self)
            for i in 0..<maxToWrite {
                entry.file.pipeBuffer.append(typedBuf[i])
            }
            return maxToWrite
        } else {
            let typedBuf = buf.assumingMemoryBound(to: UInt8.self)
            var offset = Int(entry.offset)
            if entry.isAppend {
                offset = entry.file.data.count
            }

            let requiredCapacity = offset + maxToWrite
            if entry.file.data.count < requiredCapacity {
                entry.file.data.append(contentsOf: repeatElement(0, count: requiredCapacity - entry.file.data.count))
            }
            for i in 0..<maxToWrite {
                entry.file.data[offset + i] = typedBuf[i]
            }
            descriptors[fd]?.offset = Int64(offset + maxToWrite)
            entry.file.mtimeNanos += 1_000_000
            return maxToWrite
        }
    }

    func pread(fd: CInt, buf: UnsafeMutableRawPointer?, count: Int, offset: Int64) -> Int {
        guard let entry = descriptors[fd], let buf, count >= 0, offset >= 0 else {
            lastErrno = 9 // EBADF
            return -1
        }
        guard !entry.file.isPipe else {
            lastErrno = 29 // ESPIPE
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

    func pwrite(fd: CInt, buf: UnsafeRawPointer?, count: Int, offset: Int64) -> Int {
        guard let entry = descriptors[fd], let buf, count >= 0, offset >= 0 else {
            lastErrno = 9 // EBADF
            return -1
        }
        guard !entry.file.isPipe else {
            lastErrno = 29 // ESPIPE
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

    func seek(fd: CInt, offset: Int64, whence: CInt) -> Int64 {
        guard let entry = descriptors[fd] else {
            lastErrno = 9 // EBADF
            return -1
        }
        if entry.file.isPipe {
            lastErrno = 29 // ESPIPE
            return -1
        }
        var newOffset: Int64 = 0
        switch whence {
        case 0 /* SEEK_SET */:
            newOffset = offset
        case 1 /* SEEK_CUR */:
            newOffset = entry.offset + offset
        case 2 /* SEEK_END */:
            newOffset = Int64(entry.file.data.count) + offset
        default:
            lastErrno = 22 // EINVAL
            return -1
        }
        if newOffset < 0 {
            lastErrno = 22 // EINVAL
            return -1
        }
        descriptors[fd]?.offset = newOffset
        return newOffset
    }

    func sync(fd: CInt) -> CInt {
        guard descriptors[fd] != nil else {
            lastErrno = 9
            return -1
        }
        return 0
    }

    func pipe(fds: UnsafeMutablePointer<CInt>?, flags: CInt) -> CInt {
        guard let fds else {
            lastErrno = 14 // EFAULT
            return -1
        }
        let pipeFile = VirtualFile(isPipe: true)
        let readFd = nextFd
        let writeFd = nextFd + 1
        nextFd += 2

        let isNonBlock = (flags & 2) != 0
        descriptors[readFd] = DescriptorEntry(
            file: pipeFile,
            offset: 0,
            isReadAllowed: true,
            isWriteAllowed: false,
            isAppend: false,
            isNonBlocking: isNonBlock,
            isPipeReadEnd: true,
            isPipeWriteEnd: false
        )
        descriptors[writeFd] = DescriptorEntry(
            file: pipeFile,
            offset: 0,
            isReadAllowed: false,
            isWriteAllowed: true,
            isAppend: false,
            isNonBlocking: isNonBlock,
            isPipeReadEnd: false,
            isPipeWriteEnd: true
        )
        fds[0] = readFd
        fds[1] = writeFd
        return 0
    }

    func flock(fd: CInt, op: CInt) -> CInt {
        guard let entry = descriptors[fd] else {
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

    func stat(
        fd: CInt,
        size: UnsafeMutablePointer<UInt64>?,
        mode: UnsafeMutablePointer<UInt32>?,
        mtime: UnsafeMutablePointer<Int64>?
    ) -> CInt {
        guard let entry = descriptors[fd] else {
            lastErrno = 9
            return -1
        }
        size?.pointee = UInt64(entry.file.data.count)
        var stMode: UInt32 = entry.file.permissions.rawValue
        if entry.file.isPipe {
            stMode |= 0o010000 // S_IFIFO
        } else {
            stMode |= 0o100000 // S_IFREG
        }
        mode?.pointee = stMode
        mtime?.pointee = entry.file.mtimeNanos
        return 0
    }

    func truncate(fd: CInt, length: Int64) -> CInt {
        guard let entry = descriptors[fd], length >= 0 else {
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

    func duplicate(fd: CInt) -> CInt {
        guard let entry = descriptors[fd] else {
            lastErrno = 9
            return -1
        }
        let newFd = nextFd
        nextFd += 1
        descriptors[newFd] = entry
        return newFd
    }

    func isNonBlocking(fd: CInt) -> CInt {
        guard let entry = descriptors[fd] else {
            lastErrno = 9
            return -1
        }
        return entry.isNonBlocking ? 1 : 0
    }

    func setNonBlocking(fd: CInt, enable: CInt) -> CInt {
        guard descriptors[fd] != nil else {
            lastErrno = 9
            return -1
        }
        descriptors[fd]?.isNonBlocking = (enable != 0)
        return 0
    }

    func writev(fd: CInt, iovs: UnsafeRawPointer?, count: CInt) -> Int {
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

    func readv(fd: CInt, iovs: UnsafeMutableRawPointer?, count: CInt) -> Int {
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

    func unlink(path: String) -> CInt {
        guard files.removeValue(forKey: path) != nil else {
            lastErrno = 2 // ENOENT
            return -1
        }
        return 0
    }

    func rename(oldPath: String, newPath: String) -> CInt {
        guard let file = files.removeValue(forKey: oldPath) else {
            lastErrno = 2 // ENOENT
            return -1
        }
        files[newPath] = file
        return 0
    }

    // MARK: - Backend Generation

    func makeBackend() -> IO.Backend {
        let ctx = Unmanaged.passUnretained(self).toOpaque()
        return IO.Backend(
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
            rename: vRename,
            getErrno: vGetErrno,
            platform: platform == .darwin ? .darwin : .linux,
            context: ctx
        )
    }
}

// MARK: - Global C Hook Forwarders

private func vSelf(_ ctx: UnsafeMutableRawPointer?) -> VirtualIO {
    Unmanaged<VirtualIO>.fromOpaque(ctx!).takeUnretainedValue()
}

private func vOpen(ctx: UnsafeMutableRawPointer?, path: UnsafePointer<CChar>?, flags: CInt, mode: UInt32) -> CInt {
    guard let path else { return -1 }
    return vSelf(ctx).open(path: String(cString: path), flags: flags, mode: mode)
}

private func vOpenAt(ctx: UnsafeMutableRawPointer?, dirfd: CInt, path: UnsafePointer<CChar>?, flags: CInt, mode: UInt32) -> CInt {
    guard let path else { return -1 }
    return vSelf(ctx).openat(dirfd: dirfd, path: String(cString: path), flags: flags, mode: mode)
}

private func vClose(ctx: UnsafeMutableRawPointer?, fd: CInt) -> CInt {
    vSelf(ctx).close(fd: fd)
}

private func vRead(ctx: UnsafeMutableRawPointer?, fd: CInt, buf: UnsafeMutableRawPointer?, count: Int) -> Int {
    vSelf(ctx).read(fd: fd, buf: buf, count: count)
}

private func vWrite(ctx: UnsafeMutableRawPointer?, fd: CInt, buf: UnsafeRawPointer?, count: Int) -> Int {
    vSelf(ctx).write(fd: fd, buf: buf, count: count)
}

private func vPRead(ctx: UnsafeMutableRawPointer?, fd: CInt, buf: UnsafeMutableRawPointer?, count: Int, offset: Int64) -> Int {
    vSelf(ctx).pread(fd: fd, buf: buf, count: count, offset: offset)
}

private func vPWrite(ctx: UnsafeMutableRawPointer?, fd: CInt, buf: UnsafeRawPointer?, count: Int, offset: Int64) -> Int {
    vSelf(ctx).pwrite(fd: fd, buf: buf, count: count, offset: offset)
}

private func vSeek(ctx: UnsafeMutableRawPointer?, fd: CInt, offset: Int64, whence: CInt) -> Int64 {
    vSelf(ctx).seek(fd: fd, offset: offset, whence: whence)
}

private func vSync(ctx: UnsafeMutableRawPointer?, fd: CInt) -> CInt {
    vSelf(ctx).sync(fd: fd)
}

private func vPipe(ctx: UnsafeMutableRawPointer?, fds: UnsafeMutablePointer<CInt>?, flags: CInt) -> CInt {
    vSelf(ctx).pipe(fds: fds, flags: flags)
}

private func vFlock(ctx: UnsafeMutableRawPointer?, fd: CInt, op: CInt) -> CInt {
    vSelf(ctx).flock(fd: fd, op: op)
}

private func vStat(
    ctx: UnsafeMutableRawPointer?,
    fd: CInt,
    size: UnsafeMutablePointer<UInt64>?,
    mode: UnsafeMutablePointer<UInt32>?,
    mtime: UnsafeMutablePointer<Int64>?
) -> CInt {
    vSelf(ctx).stat(fd: fd, size: size, mode: mode, mtime: mtime)
}

private func vTruncate(ctx: UnsafeMutableRawPointer?, fd: CInt, length: Int64) -> CInt {
    vSelf(ctx).truncate(fd: fd, length: length)
}

private func vDuplicate(ctx: UnsafeMutableRawPointer?, fd: CInt) -> CInt {
    vSelf(ctx).duplicate(fd: fd)
}

private func vIsNonBlocking(ctx: UnsafeMutableRawPointer?, fd: CInt) -> CInt {
    vSelf(ctx).isNonBlocking(fd: fd)
}

private func vSetNonBlocking(ctx: UnsafeMutableRawPointer?, fd: CInt, enable: CInt) -> CInt {
    vSelf(ctx).setNonBlocking(fd: fd, enable: enable)
}

private func vWritev(ctx: UnsafeMutableRawPointer?, fd: CInt, iovs: UnsafeRawPointer?, count: CInt) -> Int {
    vSelf(ctx).writev(fd: fd, iovs: iovs, count: count)
}

private func vReadv(ctx: UnsafeMutableRawPointer?, fd: CInt, iovs: UnsafeMutableRawPointer?, count: CInt) -> Int {
    vSelf(ctx).readv(fd: fd, iovs: iovs, count: count)
}

private func vGetErrno(ctx: UnsafeMutableRawPointer?) -> Int32 {
    vSelf(ctx).lastErrno
}

private func vUnlink(ctx: UnsafeMutableRawPointer?, path: UnsafePointer<CChar>?) -> CInt {
    guard let path else { return -1 }
    return vSelf(ctx).unlink(path: String(cString: path))
}

private func vRename(ctx: UnsafeMutableRawPointer?, oldPath: UnsafePointer<CChar>?, newPath: UnsafePointer<CChar>?) -> CInt {
    guard let oldPath, let newPath else { return -1 }
    return vSelf(ctx).rename(oldPath: String(cString: oldPath), newPath: String(cString: newPath))
}
