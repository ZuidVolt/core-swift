#if FS
    import CoreCxx

    extension FS {
        /// A borrowed, non-owning view over an open operating system file descriptor.
        ///
        /// Conforms to `~Escapable`, ensuring at compile-time that this borrow cannot outlive
        /// the owning `FS.File`. Standard handles (`stdin`, `stdout`, `stderr`) are exposed
        /// as immortal `FS.BorrowedFile` instances and can never be closed.
        public struct BorrowedFile: ~Escapable, Copyable, BitwiseCopyable, Sendable {
            public let rawFd: Int32

            /// Scratch size for chunked read loops. 64 KiB keeps large-file
            /// drains at bulk-`read` throughput (measured equal to a single
            /// fstat-sized buffer) while staying small enough for stack
            /// temporaries on every thread that reads. Probed 2026-11; do not
            /// shrink without re-running the read benchmarks.
            @usableFromInline
            static let readChunkBytes = 64 * 1_024

            /// Borrows the file descriptor from an owning `File`.
            @inlinable
            @_lifetime(borrow owner)
            public init(_ owner: borrowing File) {
                self.rawFd = owner.rawFd
            }

            /// Creates an immortal borrowed descriptor (used for standard streams 0, 1, 2).
            @inlinable
            @_lifetime(immortal)
            public init(immortalRaw: Int32) {
                self.rawFd = immortalRaw
            }

            /// Reads up to `buffer.count` bytes into the provided mutable byte span.
            ///
            /// - Returns: The number of bytes read. Returns `0` strictly at End-Of-File.
            /// - Throws: `IO.Error.wouldBlock` if non-blocking and no data is currently ready.
            @inlinable
            public func read(into buffer: inout MutableByteSpan) throws(IO.Error) -> Int {
                try tryRead(into: &buffer).get()
            }

            /// Hot-path non-throwing read returning an `Result<Int, IO.Error>`.
            ///
            /// Avoids stack unwinding overhead in high-frequency event loop reactors.
            @inlinable
            public func tryRead(into buffer: inout MutableByteSpan) -> Result<Int, IO.Error> {
                guard !buffer.isEmpty else { return .success(0) }
                var result: Result<Int, IO.Error> = .success(0)
                buffer.withUnsafeMutableBufferPointer { ptr in
                    while true {
                        let n = File.backend.read(rawFd, ptr.baseAddress, ptr.count)
                        if n >= 0 {
                            result = .success(n)
                            return
                        }
                        let err = IO.Error.fromErrno()
                        if err == .interrupted { continue }
                        result = .failure(err)
                        return
                    }
                }
                return result
            }

            /// Writes the bytes from `buffer` to the descriptor.
            ///
            /// - Returns: The number of bytes actually written.
            @inlinable
            public func write(from buffer: ByteSpan) throws(IO.Error) -> Int {
                try tryWrite(from: buffer).get()
            }

            /// Writes all bytes from `buffer`, looping until the entire slice is transmitted.
            @inlinable
            public func writeAll(from buffer: ByteSpan) throws(IO.Error) {
                var offset = 0
                let total = buffer.count
                while offset < total {
                    let remaining = buffer[offset..<total]
                    let written = try write(from: remaining)
                    if written == 0 {
                        throw IO.Error.brokenPipe
                    }
                    offset += written
                }
            }

            /// Reads up to `buffer.count` bytes starting at `offset` without modifying the descriptor's file pointer.
            @inlinable
            public func pread(into buffer: inout MutableByteSpan, offset: Int64) throws(IO.Error) -> Int {
                try tryPRead(into: &buffer, offset: offset).get()
            }

            /// Writes bytes from `buffer` starting at `offset` without modifying the descriptor's file pointer.
            @inlinable
            public func pwrite(from buffer: ByteSpan, offset: Int64) throws(IO.Error) -> Int {
                try tryPWrite(from: buffer, offset: offset).get()
            }

            /// Repositions the file offset for subsequent sequential reads and writes.
            @inlinable
            public func seek(offset: Int64, whence: SeekOrigin = .start) throws(IO.Error) -> Int64 {
                let res = File.backend.seek(rawFd, offset, whence.posixWhence)
                if res < 0 {
                    throw IO.Error.fromErrno()
                }
                return res
            }

            /// The current byte offset within the file (`stream_position` in Rust, `offsetInFile` in Foundation).
            @inlinable
            public var position: Int64 {
                get throws(IO.Error) {
                    try seek(offset: 0, whence: .current)
                }
            }

            /// Repositions the file read/write offset to the beginning of the file (offset 0).
            ///
            /// Matches Rust `std::io::Seek::rewind` and Foundation's `fileHandle.seek(toOffset: 0)`.
            ///
            /// ### Example
            /// ```swift
            /// let fd = try FD.open(path: "log.txt", flags: [.readWrite, .create])
            /// try fd.writeAll(from: "Header\n")
            /// try fd.rewind()
            /// let header: String = try fd.readString()
            /// ```
            ///
            /// - Returns: The new file offset (guaranteed to be 0 on success).
            /// - Throws: `IO.Error.illegalSeek` if the descriptor points to a pipe, socket, or FIFO.
            @discardableResult
            @inlinable
            public func rewind() throws(IO.Error) -> Int64 {
                try seek(offset: 0, whence: .start)
            }

            /// Repositions the file read/write offset to the end of the file.
            ///
            /// Matches Foundation's `fileHandle.seekToEnd()` and Rust's `file.seek(SeekFrom::End(0))`.
            ///
            /// ### Example
            /// ```swift
            /// let fd = try FD.open(path: "app.log", flags: .readWrite)
            /// let endOffset = try fd.seekToEnd()
            /// try fd.writeAll(from: "New log entry\n")
            /// ```
            ///
            /// - Returns: The new file offset in bytes from the beginning of the file (equivalent to file size).
            /// - Throws: `IO.Error.illegalSeek` if the descriptor points to a pipe, socket, or FIFO.
            @discardableResult
            @inlinable
            public func seekToEnd() throws(IO.Error) -> Int64 {
                try seek(offset: 0, whence: .end)
            }

            /// Repositions the file read/write offset to a specific byte position from the beginning.
            ///
            /// Symmetrical parity alias for Apple Foundation's `fileHandle.seek(toOffset:)`.
            ///
            /// - Parameter offset: Absolute byte offset from the beginning of the file.
            /// - Returns: The new file offset.
            /// - Throws: `IO.Error.illegalSeek` if seeking is not supported on this descriptor.
            @discardableResult
            @inlinable
            public func seek(toOffset offset: Int64) throws(IO.Error) -> Int64 {
                try seek(offset: offset, whence: .start)
            }

            /// Synchronizes file data to persistent storage.
            @inlinable
            public func sync() throws(IO.Error) {
                if File.backend.sync(rawFd) != 0 {
                    throw IO.Error.fromErrno()
                }
            }

            /// Applies an advisory lock on the file.
            @inlinable
            @_lifetime(borrow self)
            public func lock(operation: LockOperation) throws(IO.Error) -> Lock {
                if File.backend.flock(rawFd, operation.rawValue) != 0 {
                    throw IO.Error.fromErrno()
                }
                return Lock(self)
            }

            /// Attempts to acquire an advisory file lock without blocking (`LOCK_NB`).
            /// Returns `nil` if the lock is already held (`.wouldBlock`), or throws on any other I/O error.
            @inlinable
            @_lifetime(borrow self)
            public func tryLock(operation: LockOperation) throws(IO.Error) -> Lock? {
                let op = operation.rawValue | LockOperation.nonBlocking.rawValue
                if File.backend.flock(rawFd, op) != 0 {
                    let err = IO.Error.fromErrno()
                    if err == .wouldBlock { return nil }
                    throw err
                }
                return Lock(self)
            }

            /// Executes `body` while holding an advisory file lock, automatically unlocking on scope exit.
            @inlinable
            @diagnose(
                UntypedThrows, as: ignored,
                reason: "Lock acquisition itself can fail; cannot unify lock errors with body errors")
            public func withLock<R>(operation: LockOperation, _ body: () throws -> R) throws -> R {
                var fileLock = try lock(operation: operation)
                defer { _ = try? fileLock.unlock() }
                return try body()
            }

            // MARK: - Hot-Path Non-Throwing Operations

            /// Hot-path non-throwing write returning a `Result<Int, IO.Error>`.
            ///
            /// Symmetrical counterpart to `tryRead` for event loops and async reactors.
            @inlinable
            public func tryWrite(from buffer: ByteSpan) -> Result<Int, IO.Error> {
                guard !buffer.isEmpty else { return .success(0) }
                var result: Result<Int, IO.Error> = .success(0)
                buffer.withUnsafeBufferPointer { ptr in
                    while true {
                        let n = File.backend.write(rawFd, ptr.baseAddress, ptr.count)
                        if n >= 0 {
                            result = .success(n)
                            return
                        }
                        let err = IO.Error.fromErrno()
                        if err == .interrupted { continue }
                        result = .failure(err)
                        return
                    }
                }
                return result
            }

            /// Hot-path non-throwing pread returning a `Result<Int, IO.Error>`.
            @inlinable
            public func tryPRead(into buffer: inout MutableByteSpan, offset: Int64) -> Result<Int, IO.Error> {
                guard !buffer.isEmpty else { return .success(0) }
                var result: Result<Int, IO.Error> = .success(0)
                buffer.withUnsafeMutableBufferPointer { ptr in
                    while true {
                        let n = File.backend.pread(rawFd, ptr.baseAddress, ptr.count, offset)
                        if n >= 0 {
                            result = .success(n)
                            return
                        }
                        let err = IO.Error.fromErrno()
                        if err == .interrupted { continue }
                        result = .failure(err)
                        return
                    }
                }
                return result
            }

            /// Hot-path non-throwing pwrite returning a `Result<Int, IO.Error>`.
            @inlinable
            public func tryPWrite(from buffer: ByteSpan, offset: Int64) -> Result<Int, IO.Error> {
                guard !buffer.isEmpty else { return .success(0) }
                var result: Result<Int, IO.Error> = .success(0)
                buffer.withUnsafeBufferPointer { ptr in
                    while true {
                        let n = File.backend.pwrite(rawFd, ptr.baseAddress, ptr.count, offset)
                        if n >= 0 {
                            result = .success(n)
                            return
                        }
                        let err = IO.Error.fromErrno()
                        if err == .interrupted { continue }
                        result = .failure(err)
                        return
                    }
                }
                return result
            }

            // MARK: - Guaranteed Exact & Chunked I/O

            /// Reads exact bytes until `buffer` is completely filled.
            ///
            /// - Throws: `IO.Error.unexpectedEOF` if EOF is encountered before filling.
            @inlinable
            public func readExact(into buffer: inout MutableByteSpan) throws(IO.Error) {
                var offset = 0
                let total = buffer.count
                var loopError: IO.Error?
                buffer.withUnsafeMutableBufferPointer { ptr in
                    guard let base = ptr.baseAddress else { return }
                    while offset < total {
                        var slice = MutableByteSpan(
                            MutableSpan(_unsafeStart: base + offset, count: total - offset))
                        do throws(IO.Error) {
                            let n = try read(into: &slice)
                            if n == 0 {
                                loopError = .unexpectedEOF
                                return
                            }
                            offset += n
                        } catch {
                            loopError = error
                            return
                        }
                    }
                }
                if let err = loopError {
                    throw err
                }
            }

            // MARK: - Kernel Metadata & Manipulation

            /// Queries kernel metadata for this descriptor (size, file type, permissions, mtime, device).
            @inlinable
            public func metadata() throws(IO.Error) -> Metadata {
                var size: UInt64 = 0
                var mode: UInt32 = 0
                var mtime: Int64 = 0
                var device: UInt64 = 0
                let res = File.backend.stat(rawFd, &size, &mode, &mtime, &device)
                if res != 0 {
                    throw IO.Error.fromErrno()
                }
                return Metadata(
                    size: Int64(size),
                    fileType: FileType(mode: mode),
                    permissions: Permissions(rawValue: mode & 0o777),
                    modifiedNanos: mtime,
                    device: device
                )
            }

            /// Truncates or extends the file to the specified size in bytes.
            @inlinable
            public func truncate(to size: Int64) throws(IO.Error) {
                if File.backend.truncate(rawFd, size) != 0 {
                    throw IO.Error.fromErrno()
                }
            }

            /// Ensures at least `bytes` of storage are allocated and the file size is at least `bytes`.
            /// Does not shrink a larger file. `bytes == 0` is a no-op.
            @inlinable
            public func preallocate(bytes: UInt64) throws(IO.Error) {
                guard bytes > 0 else { return }
                if File.backend.preallocate(rawFd, bytes) != 0 {
                    throw IO.Error.fromErrno()
                }
            }

            /// Duplicates this file descriptor with close-on-exec (`F_DUPFD_CLOEXEC`),
            /// returning a new owning `File` sharing the open file description and offset.
            @inlinable
            public func duplicate() throws(IO.Error) -> File {
                let newFd = File.backend.duplicate(rawFd)
                if newFd < 0 {
                    throw IO.Error.fromErrno()
                }
                return File(raw: newFd)
            }

            /// Whether non-blocking I/O (`O_NONBLOCK`) is enabled on this descriptor.
            @inlinable
            public var isNonBlocking: Bool {
                get throws(IO.Error) {
                    let res = File.backend.isNonBlocking(rawFd)
                    if res < 0 {
                        throw IO.Error.fromErrno()
                    }
                    return res != 0
                }
            }

            /// Enables or disables non-blocking I/O mode at runtime via `fcntl`.
            @inlinable
            public func setNonBlocking(_ enable: Bool) throws(IO.Error) {
                if File.backend.setNonBlocking(rawFd, enable ? 1 : 0) != 0 {
                    throw IO.Error.fromErrno()
                }
            }

            // MARK: - Direct Raw Buffer Pointer Overloads

            /// Reads up to `buffer.count` bytes directly into an `UnsafeMutableRawBufferPointer`.
            @inlinable
            public func read(into buffer: UnsafeMutableRawBufferPointer) throws(IO.Error) -> Int {
                guard let base = buffer.baseAddress, !buffer.isEmpty else { return 0 }
                var span = MutableByteSpan(
                    MutableSpan(_unsafeStart: base.assumingMemoryBound(to: UInt8.self), count: buffer.count))
                return try read(into: &span)
            }

            /// Reads exact bytes until `buffer` is completely filled.
            @inlinable
            public func readExact(into buffer: UnsafeMutableRawBufferPointer) throws(IO.Error) {
                guard let base = buffer.baseAddress, !buffer.isEmpty else { return }
                var span = MutableByteSpan(
                    MutableSpan(_unsafeStart: base.assumingMemoryBound(to: UInt8.self), count: buffer.count))
                try readExact(into: &span)
            }

            /// Writes bytes directly from an `UnsafeRawBufferPointer`.
            @inlinable
            public func write(from buffer: UnsafeRawBufferPointer) throws(IO.Error) -> Int {
                guard let base = buffer.baseAddress, !buffer.isEmpty else { return 0 }
                let span = ByteSpan(
                    Span(_unsafeStart: base.assumingMemoryBound(to: UInt8.self), count: buffer.count))
                return try write(from: span)
            }

            /// Writes all bytes directly from an `UnsafeRawBufferPointer`.
            @inlinable
            public func writeAll(from buffer: UnsafeRawBufferPointer) throws(IO.Error) {
                guard let base = buffer.baseAddress, !buffer.isEmpty else { return }
                let span = ByteSpan(
                    Span(_unsafeStart: base.assumingMemoryBound(to: UInt8.self), count: buffer.count))
                try writeAll(from: span)
            }

            // MARK: - List<UInt8> Overloads

            /// Reads up to `maxBytes` from this descriptor and appends them to `list`.
            @inlinable
            public func read(into list: inout List<UInt8>, maxBytes: Int) throws(IO.Error) -> Int {
                guard maxBytes > 0 else { return 0 }
                var result: Result<Int, IO.Error> = .success(0)
                let chunkSize = min(maxBytes, 4_096)
                withUnsafeTemporaryAllocation(of: UInt8.self, capacity: chunkSize) { chunkBuf in
                    var span = MutableByteSpan(MutableSpan(_unsafeElements: chunkBuf))
                    switch tryRead(into: &span) {
                    case .success(let n):
                        if n > 0 {
                            let appendSpan = Span(_unsafeStart: UnsafePointer(chunkBuf.baseAddress!), count: n)
                            list.append(contentsOf: appendSpan)
                        }
                        result = .success(n)
                    case .failure(let err):
                        result = .failure(err)
                    }
                }
                return try result.get()
            }

            /// Reads exact bytes until `count` bytes have been appended to `list`.
            @inlinable
            public func readExact(into list: inout List<UInt8>, count: Int) throws(IO.Error) {
                guard count > 0 else { return }
                list.reserveCapacity(list.count + count)
                var remaining = count
                var loopResult: Result<Void, IO.Error> = .success(())
                withUnsafeTemporaryAllocation(of: UInt8.self, capacity: Self.readChunkBytes) { chunkBuf in
                    while remaining > 0 {
                        let chunkSize = min(remaining, Self.readChunkBytes)
                        var span = MutableByteSpan(MutableSpan(_unsafeStart: chunkBuf.baseAddress!, count: chunkSize))
                        switch tryRead(into: &span) {
                        case .success(let n):
                            if n == 0 {
                                loopResult = .failure(.unexpectedEOF)
                                return
                            }
                            let appendSpan = Span(_unsafeStart: UnsafePointer(chunkBuf.baseAddress!), count: n)
                            list.append(contentsOf: appendSpan)
                            remaining -= n
                        case .failure(let err):
                            loopResult = .failure(err)
                            return
                        }
                    }
                }
                try loopResult.get()
            }

            /// Writes bytes directly from a `List<UInt8>`.
            @inlinable
            public func write(from list: borrowing List<UInt8>) throws(IO.Error) -> Int {
                var res: Result<Int, IO.Error> = .success(0)
                list.withSpan { span in
                    do throws(IO.Error) {
                        let n = try write(from: ByteSpan(span))
                        res = .success(n)
                    } catch {
                        res = .failure(error)
                    }
                }
                return try res.get()
            }

            /// Writes all bytes directly from a `List<UInt8>`.
            @inlinable
            public func writeAll(from list: borrowing List<UInt8>) throws(IO.Error) {
                var res: Result<Void, IO.Error> = .success(())
                list.withSpan { span in
                    do throws(IO.Error) {
                        try writeAll(from: ByteSpan(span))
                    } catch {
                        res = .failure(error)
                    }
                }
                try res.get()
            }

            /// Reads up to `maxBytes` at `offset` without moving the descriptor offset, appending to `list`.
            @inlinable
            public func pread(into list: inout List<UInt8>, maxBytes: Int, offset: Int64) throws(IO.Error) -> Int {
                guard maxBytes > 0 else { return 0 }
                var result: Result<Int, IO.Error> = .success(0)
                let chunkSize = min(maxBytes, 4_096)
                withUnsafeTemporaryAllocation(of: UInt8.self, capacity: chunkSize) { chunkBuf in
                    var span = MutableByteSpan(MutableSpan(_unsafeElements: chunkBuf))
                    do throws(IO.Error) {
                        let n = try pread(into: &span, offset: offset)
                        if n > 0 {
                            let appendSpan = Span(_unsafeStart: UnsafePointer(chunkBuf.baseAddress!), count: n)
                            list.append(contentsOf: appendSpan)
                        }
                        result = .success(n)
                    } catch {
                        result = .failure(error)
                    }
                }
                return try result.get()
            }

            /// Positional write of bytes from `list` at `offset` without moving the file offset.
            @inlinable
            public func pwrite(from list: borrowing List<UInt8>, offset: Int64) throws(IO.Error) -> Int {
                var res: Result<Int, IO.Error> = .success(0)
                list.withSpan { span in
                    do throws(IO.Error) {
                        let n = try pwrite(from: ByteSpan(span), offset: offset)
                        res = .success(n)
                    } catch {
                        res = .failure(error)
                    }
                }
                return try res.get()
            }

            // MARK: - StaticString Overloads

            /// Writes bytes directly from a `StaticString` (zero dynamic allocation).
            @inlinable
            public func write(from string: StaticString) throws(IO.Error) -> Int {
                guard string.utf8CodeUnitCount > 0 else { return 0 }
                let span = ByteSpan(Span(_unsafeStart: string.utf8Start, count: string.utf8CodeUnitCount))
                return try write(from: span)
            }

            /// Writes all bytes directly from a `StaticString` (zero dynamic allocation).
            @inlinable
            public func writeAll(from string: StaticString) throws(IO.Error) {
                guard string.utf8CodeUnitCount > 0 else { return }
                let span = ByteSpan(Span(_unsafeStart: string.utf8Start, count: string.utf8CodeUnitCount))
                try writeAll(from: span)
            }

            /// Positional write of bytes from a `StaticString` at `offset` without moving the file offset.
            @inlinable
            public func pwrite(from string: StaticString, offset: Int64) throws(IO.Error) -> Int {
                guard string.utf8CodeUnitCount > 0 else { return 0 }
                let span = ByteSpan(Span(_unsafeStart: string.utf8Start, count: string.utf8CodeUnitCount))
                return try pwrite(from: span, offset: offset)
            }

            // MARK: - StringSpan Overloads

            /// Writes UTF-8 bytes directly from a zero-copy `StringSpan`.
            @inlinable
            public func write(from span: StringSpan) throws(IO.Error) -> Int {
                guard !span.isEmpty else { return 0 }
                return try write(from: ByteSpan(span.asSpan()))
            }

            /// Writes all UTF-8 bytes from a zero-copy `StringSpan`.
            @inlinable
            public func writeAll(from span: StringSpan) throws(IO.Error) {
                guard !span.isEmpty else { return }
                try writeAll(from: ByteSpan(span.asSpan()))
            }

            /// Positional write of UTF-8 bytes from a zero-copy `StringSpan` at `offset` without moving the file offset.
            @inlinable
            public func pwrite(from span: StringSpan, offset: Int64) throws(IO.Error) -> Int {
                guard !span.isEmpty else { return 0 }
                return try pwrite(from: ByteSpan(span.asSpan()), offset: offset)
            }

            /// Reads the entire remaining file contents into an explicit linear `Arena`, borrowing as a validated UTF-8 `StringSpan`.
            ///
            /// Validates UTF-8 sequence compliance with SIMD acceleration before vending the span.
            ///
            /// - Throws: `IO.Error.invalidArgument` if the bytes are not valid UTF-8.
            @inlinable
            @diagnose(
                UntypedThrows, as: ignored,
                reason: "Throws its own IO errors in addition to the body's; cannot unify into one typed throws")
            public func readStringSpan<R>(into arena: inout Arena, _ body: (StringSpan) throws -> R) throws -> R {
                let buf = try readAll(into: &arena)
                let byteSpan = ByteSpan(Span(_unsafeElements: buf))
                guard let stringSpan = byteSpan.asStringSpan() else {
                    throw IO.Error.invalidArgument
                }
                return try body(stringSpan)
            }

            // MARK: - Slurping / Whole File Reading

            /// Reads all remaining bytes into an owned `List<UInt8>` using any procedural `Allocator`.
            ///
            /// If the file descriptor points to a regular file, the list is pre-allocated with the
            /// file size to avoid multiple reallocations.
            @inlinable
            public func readAll(allocator: Allocator = .default) throws(IO.Error) -> List<UInt8> {
                let initialCap: Int
                if let meta = try? metadata(), meta.isFile, meta.size > 0 {
                    initialCap = Int(meta.size)
                } else {
                    initialCap = 4_096
                }
                var list = List<UInt8>(capacity: initialCap, allocator: allocator)
                _ = try readAll(into: &list)
                return list
            }

            /// Reads all remaining bytes into an existing `List<UInt8>`.
            @inlinable
            public func readAll(into list: inout List<UInt8>) throws(IO.Error) -> Int {
                var total = 0
                var loopResult: Result<Void, IO.Error> = .success(())
                withUnsafeTemporaryAllocation(of: UInt8.self, capacity: Self.readChunkBytes) { chunkBuf in
                    while true {
                        var mutSpan = MutableByteSpan(MutableSpan(_unsafeElements: chunkBuf))
                        switch tryRead(into: &mutSpan) {
                        case .success(let n):
                            if n == 0 { return }
                            let span = Span(_unsafeElements: UnsafeBufferPointer(start: chunkBuf.baseAddress, count: n))
                            list.append(contentsOf: span)
                            let (advanced, overflow) = total.addingReportingOverflow(n)
                            guard !overflow else {
                                loopResult = .failure(.ioFailure)
                                return
                            }
                            total = advanced
                        case .failure(let err):
                            loopResult = .failure(err)
                            return
                        }
                    }
                }
                try loopResult.get()
                return total
            }

            /// Reads all remaining bytes into an explicit linear `Arena`.
            public func readAll(into arena: inout Arena) throws(IO.Error) -> UnsafeBufferPointer<UInt8> {
                if let meta = try? metadata(), meta.isFile, meta.size > 0 {
                    let fileSize = Int(meta.size)
                    guard let mem = arena.allocateRaw(bytes: fileSize, alignment: 1) else {
                        throw IO.Error.noSpace
                    }
                    var totalRead = 0
                    while totalRead < fileSize {
                        var remainingSlice = MutableByteSpan(
                            MutableSpan(
                                _unsafeStart: mem.assumingMemoryBound(to: UInt8.self).advanced(by: totalRead),
                                count: fileSize - totalRead))
                        let n = try read(into: &remainingSlice)
                        if n == 0 { break }
                        totalRead += n
                    }
                    let readPtr = UnsafePointer(mem.assumingMemoryBound(to: UInt8.self))
                    return UnsafeBufferPointer(start: readPtr, count: totalRead)
                }

                // Streaming fallback for pseudo-files (/proc, pipes) of unknown length
                var list = List<UInt8>()
                _ = try readAll(into: &list)
                guard !list.isEmpty else {
                    return UnsafeBufferPointer(start: nil, count: 0)
                }
                guard let mem = arena.allocateRaw(bytes: list.count, alignment: 1) else {
                    throw IO.Error.noSpace
                }
                list.withSpan { span in
                    span.withUnsafeBufferPointer { ptr in
                        if let src = ptr.baseAddress {
                            mem.copyMemory(from: src, byteCount: list.count)
                        }
                    }
                }
                let readPtr = UnsafePointer(mem.assumingMemoryBound(to: UInt8.self))
                return UnsafeBufferPointer(start: readPtr, count: list.count)
            }

            /// Reads all remaining bytes into an explicit linear `Arena`, borrowing as a zero-copy `ByteSpan`.
            @inlinable
            @diagnose(
                UntypedThrows, as: ignored,
                reason: "Throws its own IO errors in addition to the body's; cannot unify into one typed throws")
            public func readAll<R>(into arena: inout Arena, _ body: (ByteSpan) throws -> R) throws -> R {
                let buf = try readAll(into: &arena)
                return try body(ByteSpan(Span(_unsafeElements: buf)))
            }

            /// Reads remaining file contents into a bounded stack/inline buffer up to its capacity.
            @inlinable
            public func readAll<let Capacity: Int>(into buf: inout InlineByteBuffer<Capacity>) throws(IO.Error) -> Int {
                var total = 0
                var loopResult: Result<Void, IO.Error> = .success(())
                withUnsafeTemporaryAllocation(of: UInt8.self, capacity: 4_096) { chunkBuf in
                    while buf.count < Capacity {
                        let spaceLeft = min(Capacity - buf.count, 4_096)
                        var mutSpan = MutableByteSpan(
                            MutableSpan(_unsafeStart: chunkBuf.baseAddress!, count: spaceLeft))
                        switch tryRead(into: &mutSpan) {
                        case .success(let n):
                            if n == 0 { return }
                            let span = ByteSpan(Span(_unsafeStart: UnsafePointer(chunkBuf.baseAddress!), count: n))
                            buf.append(bytes: span)
                            total += n
                        case .failure(let err):
                            loopResult = .failure(err)
                            return
                        }
                    }
                }
                try loopResult.get()
                return total
            }

            // MARK: - Vectored I/O (readv / writev)

            @usableFromInline
            internal func _writev(_ iovecs: UnsafeBufferPointer<IOVec>) throws(IO.Error) -> Int {
                while true {
                    let n = File.backend.writev(rawFd, iovecs.baseAddress, Int32(iovecs.count))
                    if n >= 0 {
                        return n
                    }
                    let err = IO.Error.fromErrno()
                    if err == .interrupted { continue }
                    throw err
                }
            }

            @usableFromInline
            internal func _readv(_ iovecs: UnsafeMutableBufferPointer<IOVec>) throws(IO.Error) -> Int {
                while true {
                    let n = File.backend.readv(rawFd, iovecs.baseAddress, Int32(iovecs.count))
                    if n >= 0 {
                        return n
                    }
                    let err = IO.Error.fromErrno()
                    if err == .interrupted { continue }
                    throw err
                }
            }

            /// Vectored write of two byte spans using atomic kernel `writev(2)` via `IO.Backend`.
            public func writev(_ b1: ByteSpan, _ b2: ByteSpan) throws(IO.Error) -> Int {
                var res = 0
                var err: IO.Error?
                b1.withUnsafeBufferPointer { p1 in
                    b2.withUnsafeBufferPointer { p2 in
                        withUnsafeTemporaryAllocation(of: IOVec.self, capacity: 2) { iovs in
                            iovs[0] = IOVec(base: UnsafeMutableRawPointer(mutating: p1.baseAddress), len: p1.count)
                            iovs[1] = IOVec(base: UnsafeMutableRawPointer(mutating: p2.baseAddress), len: p2.count)
                            do throws(IO.Error) {
                                res = try _writev(UnsafeBufferPointer(iovs))
                            } catch {
                                err = error
                            }
                        }
                    }
                }
                if let err { throw err }
                return res
            }

            /// Vectored write of three byte spans using atomic kernel `writev(2)` via `IO.Backend`.
            public func writev(_ b1: ByteSpan, _ b2: ByteSpan, _ b3: ByteSpan) throws(IO.Error) -> Int {
                var res = 0
                var err: IO.Error?
                b1.withUnsafeBufferPointer { p1 in
                    b2.withUnsafeBufferPointer { p2 in
                        b3.withUnsafeBufferPointer { p3 in
                            withUnsafeTemporaryAllocation(of: IOVec.self, capacity: 3) { iovs in
                                iovs[0] = IOVec(base: UnsafeMutableRawPointer(mutating: p1.baseAddress), len: p1.count)
                                iovs[1] = IOVec(base: UnsafeMutableRawPointer(mutating: p2.baseAddress), len: p2.count)
                                iovs[2] = IOVec(base: UnsafeMutableRawPointer(mutating: p3.baseAddress), len: p3.count)
                                do throws(IO.Error) {
                                    res = try _writev(UnsafeBufferPointer(iovs))
                                } catch {
                                    err = error
                                }
                            }
                        }
                    }
                }
                if let err { throw err }
                return res
            }

            /// Vectored write of four byte spans using atomic kernel `writev(2)` via `IO.Backend`.
            public func writev(_ b1: ByteSpan, _ b2: ByteSpan, _ b3: ByteSpan, _ b4: ByteSpan) throws(IO.Error) -> Int {
                var res = 0
                var err: IO.Error?
                b1.withUnsafeBufferPointer { p1 in
                    b2.withUnsafeBufferPointer { p2 in
                        b3.withUnsafeBufferPointer { p3 in
                            b4.withUnsafeBufferPointer { p4 in
                                withUnsafeTemporaryAllocation(of: IOVec.self, capacity: 4) { iovs in
                                    iovs[0] = IOVec(
                                        base: UnsafeMutableRawPointer(mutating: p1.baseAddress), len: p1.count)
                                    iovs[1] = IOVec(
                                        base: UnsafeMutableRawPointer(mutating: p2.baseAddress), len: p2.count)
                                    iovs[2] = IOVec(
                                        base: UnsafeMutableRawPointer(mutating: p3.baseAddress), len: p3.count)
                                    iovs[3] = IOVec(
                                        base: UnsafeMutableRawPointer(mutating: p4.baseAddress), len: p4.count)
                                    do throws(IO.Error) {
                                        res = try _writev(UnsafeBufferPointer(iovs))
                                    } catch {
                                        err = error
                                    }
                                }
                            }
                        }
                    }
                }
                if let err { throw err }
                return res
            }

            /// Vectored read into two mutable byte spans using atomic kernel `readv(2)` via `IO.Backend`.
            public func readv(into b1: inout MutableByteSpan, _ b2: inout MutableByteSpan) throws(IO.Error) -> Int {
                var res = 0
                var err: IO.Error?
                b1.withUnsafeMutableBufferPointer { p1 in
                    b2.withUnsafeMutableBufferPointer { p2 in
                        withUnsafeTemporaryAllocation(of: IOVec.self, capacity: 2) { iovs in
                            iovs[0] = IOVec(base: p1.baseAddress.map { UnsafeMutableRawPointer($0) }, len: p1.count)
                            iovs[1] = IOVec(base: p2.baseAddress.map { UnsafeMutableRawPointer($0) }, len: p2.count)
                            do throws(IO.Error) {
                                res = try _readv(iovs)
                            } catch {
                                err = error
                            }
                        }
                    }
                }
                if let err { throw err }
                return res
            }

            /// Vectored read into three mutable byte spans using atomic kernel `readv(2)` via `IO.Backend`.
            public func readv(into b1: inout MutableByteSpan, _ b2: inout MutableByteSpan, _ b3: inout MutableByteSpan)
                throws(IO.Error) -> Int {
                var res = 0
                var err: IO.Error?
                b1.withUnsafeMutableBufferPointer { p1 in
                    b2.withUnsafeMutableBufferPointer { p2 in
                        b3.withUnsafeMutableBufferPointer { p3 in
                            withUnsafeTemporaryAllocation(of: IOVec.self, capacity: 3) { iovs in
                                iovs[0] = IOVec(base: p1.baseAddress.map { UnsafeMutableRawPointer($0) }, len: p1.count)
                                iovs[1] = IOVec(base: p2.baseAddress.map { UnsafeMutableRawPointer($0) }, len: p2.count)
                                iovs[2] = IOVec(base: p3.baseAddress.map { UnsafeMutableRawPointer($0) }, len: p3.count)
                                do throws(IO.Error) {
                                    res = try _readv(iovs)
                                } catch {
                                    err = error
                                }
                            }
                        }
                    }
                }
                if let err { throw err }
                return res
            }

            #if !Embedded
                // MARK: - Hosted Array, String & Outcome Conveniences

                /// Reads up to `array.count` bytes directly into an array.
                @inlinable
                public func read(into array: inout [UInt8]) throws(IO.Error) -> Int {
                    guard !array.isEmpty else { return 0 }
                    var result: Result<Int, IO.Error> = .success(0)
                    array.withUnsafeMutableBytes { rawBuf in
                        guard let base = rawBuf.baseAddress else { return }
                        var span = MutableByteSpan(
                            MutableSpan(
                                _unsafeStart: base.assumingMemoryBound(to: UInt8.self),
                                count: rawBuf.count))
                        do throws(IO.Error) {
                            let n = try read(into: &span)
                            result = .success(n)
                        } catch {
                            result = .failure(error)
                        }
                    }
                    return try result.get()
                }

                /// Reads exact bytes until `array` is completely filled.
                @inlinable
                public func readExact(into array: inout [UInt8]) throws(IO.Error) {
                    guard !array.isEmpty else { return }
                    var result: Result<Void, IO.Error> = .success(())
                    array.withUnsafeMutableBytes { rawBuf in
                        guard let base = rawBuf.baseAddress else { return }
                        var span = MutableByteSpan(
                            MutableSpan(
                                _unsafeStart: base.assumingMemoryBound(to: UInt8.self),
                                count: rawBuf.count))
                        do throws(IO.Error) {
                            try readExact(into: &span)
                        } catch {
                            result = .failure(error)
                        }
                    }
                    try result.get()
                }

                /// Writes bytes directly from an array.
                @inlinable
                public func write(from array: [UInt8]) throws(IO.Error) -> Int {
                    guard !array.isEmpty else { return 0 }
                    var result: Result<Int, IO.Error> = .success(0)
                    array.withUnsafeBytes { rawBuf in
                        guard let base = rawBuf.baseAddress else { return }
                        let span = ByteSpan(
                            Span(
                                _unsafeStart: base.assumingMemoryBound(to: UInt8.self),
                                count: rawBuf.count))
                        do throws(IO.Error) {
                            let n = try write(from: span)
                            result = .success(n)
                        } catch {
                            result = .failure(error)
                        }
                    }
                    return try result.get()
                }

                /// Writes all bytes directly from an array.
                @inlinable
                public func writeAll(from array: [UInt8]) throws(IO.Error) {
                    guard !array.isEmpty else { return }
                    var result: Result<Void, IO.Error> = .success(())
                    array.withUnsafeBytes { rawBuf in
                        guard let base = rawBuf.baseAddress else { return }
                        let span = ByteSpan(
                            Span(
                                _unsafeStart: base.assumingMemoryBound(to: UInt8.self),
                                count: rawBuf.count))
                        do throws(IO.Error) {
                            try writeAll(from: span)
                        } catch {
                            result = .failure(error)
                        }
                    }
                    try result.get()
                }

                /// Writes bytes directly from a hosted `String`.
                @inlinable
                public func write(from string: String) throws(IO.Error) -> Int {
                    guard !string.isEmpty else { return 0 }
                    var result: Result<Int, IO.Error> = .success(0)
                    var str = string
                    str.withUTF8 { utf8 in
                        guard let base = utf8.baseAddress, !utf8.isEmpty else { return }
                        let span = ByteSpan(Span(_unsafeStart: base, count: utf8.count))
                        do throws(IO.Error) {
                            let n = try write(from: span)
                            result = .success(n)
                        } catch {
                            result = .failure(error)
                        }
                    }
                    return try result.get()
                }

                /// Writes all bytes directly from a hosted `String`.
                @inlinable
                public func writeAll(from string: String) throws(IO.Error) {
                    guard !string.isEmpty else { return }
                    var result: Result<Void, IO.Error> = .success(())
                    var str = string
                    str.withUTF8 { utf8 in
                        guard let base = utf8.baseAddress, !utf8.isEmpty else { return }
                        let span = ByteSpan(Span(_unsafeStart: base, count: utf8.count))
                        do throws(IO.Error) {
                            try writeAll(from: span)
                        } catch {
                            result = .failure(error)
                        }
                    }
                    try result.get()
                }

                /// Reads up to `array.count` bytes at `offset` directly into an array without modifying the file offset.
                @inlinable
                public func pread(into array: inout [UInt8], offset: Int64) throws(IO.Error) -> Int {
                    guard !array.isEmpty else { return 0 }
                    var result: Result<Int, IO.Error> = .success(0)
                    array.withUnsafeMutableBytes { rawBuf in
                        guard let base = rawBuf.baseAddress else { return }
                        var span = MutableByteSpan(
                            MutableSpan(
                                _unsafeStart: base.assumingMemoryBound(to: UInt8.self),
                                count: rawBuf.count))
                        do throws(IO.Error) {
                            let n = try pread(into: &span, offset: offset)
                            result = .success(n)
                        } catch {
                            result = .failure(error)
                        }
                    }
                    return try result.get()
                }

                /// Writes bytes directly from an array at `offset` without modifying the file offset.
                @inlinable
                public func pwrite(from array: [UInt8], offset: Int64) throws(IO.Error) -> Int {
                    guard !array.isEmpty else { return 0 }
                    var result: Result<Int, IO.Error> = .success(0)
                    array.withUnsafeBytes { rawBuf in
                        guard let base = rawBuf.baseAddress else { return }
                        let span = ByteSpan(
                            Span(
                                _unsafeStart: base.assumingMemoryBound(to: UInt8.self),
                                count: rawBuf.count))
                        do throws(IO.Error) {
                            let n = try pwrite(from: span, offset: offset)
                            result = .success(n)
                        } catch {
                            result = .failure(error)
                        }
                    }
                    return try result.get()
                }

                /// Writes bytes directly from a hosted `String` at `offset` without modifying the file offset.
                @inlinable
                public func pwrite(from string: String, offset: Int64) throws(IO.Error) -> Int {
                    guard !string.isEmpty else { return 0 }
                    var result: Result<Int, IO.Error> = .success(0)
                    var str = string
                    str.withUTF8 { utf8 in
                        guard let base = utf8.baseAddress, !utf8.isEmpty else { return }
                        let span = ByteSpan(Span(_unsafeStart: base, count: utf8.count))
                        do throws(IO.Error) {
                            let n = try pwrite(from: span, offset: offset)
                            result = .success(n)
                        } catch {
                            result = .failure(error)
                        }
                    }
                    return try result.get()
                }

                /// Reads all remaining bytes directly into a Swift standard `[UInt8]` array.
                @inlinable
                @diagnose(ReturnTypeImplicitCopy, as: ignored, reason: "Cold-path scripting API returning owned bytes")
                public func readAll() throws(IO.Error) -> [UInt8] {
                    var result = [UInt8]()
                    if let meta = try? metadata(), meta.isFile, meta.size > 0 {
                        result.reserveCapacity(Int(meta.size))
                    }
                    var chunk = [UInt8](repeating: 0, count: Self.readChunkBytes)
                    while true {
                        let n = try read(into: &chunk)
                        if n == 0 { break }
                        result.append(contentsOf: chunk[0..<n])
                    }
                    return result
                }

                /// Reads the entire remaining contents of this file descriptor as a UTF-8 `String`.
                @inlinable
                public func readString() throws(IO.Error) -> String {
                    let bytes = try readAll()
                    return String(decoding: bytes, as: UTF8.self)
                }

                /// Vectored write of an arbitrary list of raw buffer pointers using atomic kernel `writev(2)` via `IO.Backend`.
                /// Matches Rust's `std::io::Write::write_vectored`.
                public func writev(_ buffers: [UnsafeRawBufferPointer]) throws(IO.Error) -> Int {
                    guard !buffers.isEmpty else { return 0 }
                    var result = 0
                    var err: IO.Error?
                    withUnsafeTemporaryAllocation(of: IOVec.self, capacity: buffers.count) { iovBuf in
                        for i in 0..<buffers.count {
                            iovBuf[i] = IOVec(
                                base: UnsafeMutableRawPointer(mutating: buffers[i].baseAddress),
                                len: buffers[i].count
                            )
                        }
                        do throws(IO.Error) {
                            result = try _writev(UnsafeBufferPointer(iovBuf))
                        } catch {
                            err = error
                        }
                    }
                    if let err { throw err }
                    return result
                }

                // MARK: - Fault-Tolerant Outcome Variants

                /// Reads into `buffer`, returning an `Outcome` containing bytes read alongside any fault.
                @inlinable
                public func readOutcome(into buffer: inout MutableByteSpan) -> Outcome<Int, IO.Error> {
                    switch tryRead(into: &buffer) {
                    case .success(let n):
                        return Outcome.pure(n)
                    case .failure(let err):
                        return Outcome(value: 0, faults: [err])
                    }
                }

                /// Reads exact bytes into `buffer`, returning an `Outcome` containing partial bytes read
                /// alongside any fatal error (e.g. `.unexpectedEOF`, `.wouldBlock`), preserving partial data.
                @inlinable
                public func readExactOutcome(into buffer: inout MutableByteSpan) -> Outcome<Int, IO.Error> {
                    var offset = 0
                    let total = buffer.count
                    var encounteredFault: IO.Error?
                    buffer.withUnsafeMutableBufferPointer { ptr in
                        guard let base = ptr.baseAddress else { return }
                        while offset < total {
                            var slice = MutableByteSpan(
                                MutableSpan(_unsafeStart: base + offset, count: total - offset))
                            switch tryRead(into: &slice) {
                            case .success(let n):
                                if n == 0 {
                                    encounteredFault = .unexpectedEOF
                                    return
                                }
                                offset += n
                            case .failure(let err):
                                encounteredFault = err
                                return
                            }
                        }
                    }
                    if let fault = encounteredFault {
                        return Outcome(value: offset, faults: [fault])
                    }
                    return Outcome.pure(offset)
                }

                /// Reads into `list`, returning an `Outcome` containing bytes read alongside any fault.
                @inlinable
                public func readOutcome(into list: inout List<UInt8>, maxBytes: Int) -> Outcome<Int, IO.Error> {
                    guard maxBytes > 0 else { return Outcome.pure(0) }
                    var totalRead = 0
                    var fault: IO.Error?
                    withUnsafeTemporaryAllocation(of: UInt8.self, capacity: min(maxBytes, 4_096)) { chunkBuf in
                        var span = MutableByteSpan(MutableSpan(_unsafeElements: chunkBuf))
                        switch tryRead(into: &span) {
                        case .success(let n):
                            if n > 0 {
                                let appendSpan = Span(_unsafeStart: UnsafePointer(chunkBuf.baseAddress!), count: n)
                                list.append(contentsOf: appendSpan)
                                totalRead = n
                            }
                        case .failure(let err):
                            fault = err
                        }
                    }
                    if let fault {
                        return Outcome(value: totalRead, faults: [fault])
                    }
                    return Outcome.pure(totalRead)
                }

                /// Reads exact bytes into `list`, returning an `Outcome` containing partial bytes read
                /// alongside any fatal error (e.g. `.unexpectedEOF`, `.wouldBlock`), preserving partial data in `list`.
                @inlinable
                public func readExactOutcome(into list: inout List<UInt8>, count: Int) -> Outcome<Int, IO.Error> {
                    guard count > 0 else { return Outcome.pure(0) }
                    list.reserveCapacity(list.count + count)
                    var remaining = count
                    var totalRead = 0
                    var fault: IO.Error?
                    withUnsafeTemporaryAllocation(of: UInt8.self, capacity: Self.readChunkBytes) { chunkBuf in
                        while remaining > 0 {
                            let chunkSize = min(remaining, Self.readChunkBytes)
                            var span = MutableByteSpan(
                                MutableSpan(_unsafeStart: chunkBuf.baseAddress!, count: chunkSize))
                            switch tryRead(into: &span) {
                            case .success(let n):
                                if n == 0 {
                                    fault = .unexpectedEOF
                                    return
                                }
                                let appendSpan = Span(_unsafeStart: UnsafePointer(chunkBuf.baseAddress!), count: n)
                                list.append(contentsOf: appendSpan)
                                totalRead += n
                                remaining -= n
                            case .failure(let err):
                                fault = err
                                return
                            }
                        }
                    }
                    if let fault {
                        return Outcome(value: totalRead, faults: [fault])
                    }
                    return Outcome.pure(totalRead)
                }

                /// Reads into `array`, returning an `Outcome` containing bytes read alongside any fault.
                @inlinable
                public func readOutcome(into array: inout [UInt8]) -> Outcome<Int, IO.Error> {
                    guard !array.isEmpty else { return Outcome.pure(0) }
                    var nRead = 0
                    var fault: IO.Error?
                    array.withUnsafeMutableBytes { rawBuf in
                        guard let base = rawBuf.baseAddress else { return }
                        var span = MutableByteSpan(
                            MutableSpan(_unsafeStart: base.assumingMemoryBound(to: UInt8.self), count: rawBuf.count))
                        switch tryRead(into: &span) {
                        case .success(let n):
                            nRead = n
                        case .failure(let err):
                            fault = err
                        }
                    }
                    if let fault {
                        return Outcome(value: nRead, faults: [fault])
                    }
                    return Outcome.pure(nRead)
                }

                /// Reads exact bytes into `array`, returning an `Outcome` containing partial bytes read
                /// alongside any fatal error.
                @inlinable
                public func readExactOutcome(into array: inout [UInt8]) -> Outcome<Int, IO.Error> {
                    guard !array.isEmpty else { return Outcome.pure(0) }
                    var totalRead = 0
                    var fault: IO.Error?
                    array.withUnsafeMutableBytes { rawBuf in
                        guard let base = rawBuf.baseAddress else { return }
                        var offset = 0
                        let total = rawBuf.count
                        while offset < total {
                            var slice = MutableByteSpan(
                                MutableSpan(
                                    _unsafeStart: base.assumingMemoryBound(to: UInt8.self) + offset,
                                    count: total - offset))
                            switch tryRead(into: &slice) {
                            case .success(let n):
                                if n == 0 {
                                    fault = .unexpectedEOF
                                    totalRead = offset
                                    return
                                }
                                offset += n
                            case .failure(let err):
                                fault = err
                                totalRead = offset
                                return
                            }
                        }
                        totalRead = offset
                    }
                    if let fault {
                        return Outcome(value: totalRead, faults: [fault])
                    }
                    return Outcome.pure(totalRead)
                }
            #endif
        }
    }
#endif
