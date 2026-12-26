#if FS
    // Sources/Core/OS/FS.swift
    //
    // Reading order: the `FS` facade with its always-available span-first API
    // first (file I/O, probes, directory and path operations, the zero-heap
    // directory visitor), then the compile-time-gated groups at the end.
    //
    // Two predicates are in play; they are not equivalent and must not be
    // merged:
    //
    // - `CORE_HAS_HOST_OS || !Embedded` ("host OS or full stdlib") guards the
    //   `PathSpan` spelling of `listDirectory`, which must materialize owned
    //   `String` names.
    // - `!Embedded` ("full stdlib") guards the heap-backed `String`
    //   conveniences. A freestanding target can link the full stdlib without
    //   having a host OS.

    #if !Embedded
        import CoreCxx
        import Synchronization
    #endif

    /// The `FS` namespace: the filesystem facade over the concrete entities
    /// and the backend-routed syscalls.
    ///
    /// Direct analog to Rust's `std::fs` and Odin's `core:os`. The entities
    /// live in sibling files: `File`/`BorrowedFile` (descriptor handles),
    /// `Dir`, `Metadata`, `Flags` (`Options`, `Permissions`) and `Lock`.
    ///
    /// Every operation routes through the ambient backend (`File.backend`),
    /// so the same call hits the host kernel or a `VirtualIO` installed with
    /// `File.withBackend { ... }`. Paths are span-first (`PathSpan`): the
    /// NUL-terminated C string a syscall needs is staged on the stack, and
    /// heap-backed `String` spellings only appear in the hosted section at
    /// the bottom.
    public enum FS {
        // MARK: - Span-First API (always available)

        /// Opens or creates a file at `path`.
        ///
        /// Returns an owning `File`: the descriptor is closed when the handle
        /// goes out of scope. The path's C string is stack-staged for the
        /// duration of the call only.
        public static func open(
            path: PathSpan,
            flags: Flags = .readOnly,
            permissions: Permissions = .defaultFile
        ) throws(IO.Error) -> File {
            try File.open(path: path, flags: flags, permissions: permissions)
        }

        /// Opens or creates a file at `path` using fluent `Options`.
        public static func open(
            path: PathSpan,
            options: Options
        ) throws(IO.Error) -> File {
            try File.open(path: path, options: options)
        }

        /// Reads the entire contents of the file at `path` into `arena`.
        ///
        /// The returned buffer is borrowed from `arena` (valid until the arena
        /// is reset or destroyed); the owning file handle is closed before
        /// returning.
        public static func read(
            from path: PathSpan,
            into arena: inout Arena
        ) throws(IO.Error) -> UnsafeBufferPointer<UInt8> {
            let file = try File.open(path: path, flags: .readOnly)
            return try file.readAll(into: &arena)
        }

        /// Appends the entire contents of the file at `path` to `list`,
        /// returning the number of bytes appended.
        public static func read(
            from path: PathSpan,
            into list: inout List<UInt8>
        ) throws(IO.Error) -> Int {
            let file = try File.open(path: path, flags: .readOnly)
            return try file.readAll(into: &list)
        }

        /// Reads the entire contents of the file at `path` into a fresh
        /// `List<UInt8>` allocated with `allocator`.
        public static func read(
            from path: PathSpan,
            allocator: Allocator = .default
        ) throws(IO.Error) -> List<UInt8> {
            try File.read(from: path, allocator: allocator)
        }

        /// Writes raw `bytes` to the file at `path`, creating or truncating it
        /// at open time.
        ///
        /// The `File` returned by `File.create` owns the descriptor and closes
        /// it on return, including when the write throws.
        public static func write(
            to path: PathSpan,
            bytes: ByteSpan,
            permissions: Permissions = .defaultFile
        ) throws(IO.Error) {
            let fd = try File.create(path: path, permissions: permissions)
            try fd.writeAll(from: bytes)
        }

        /// Writes `contents` to the file at `path`, creating or truncating it
        /// at open time.
        public static func write(
            to path: PathSpan,
            contents: borrowing List<UInt8>,
            permissions: Permissions = .defaultFile
        ) throws(IO.Error) {
            try File.write(to: path, contents: contents, permissions: permissions)
        }

        /// Writes the UTF-8 bytes of `contents` to the file at `path`, creating
        /// or truncating it at open time.
        public static func write(
            to path: PathSpan,
            contents: StringSpan,
            permissions: Permissions = .defaultFile
        ) throws(IO.Error) {
            try File.write(to: path, contents: contents, permissions: permissions)
        }

        /// Copies `src` to `dst`, truncating or creating the destination.
        ///
        /// Chunked 64 KiB streaming loop (same chunk discipline as reads):
        /// constant memory regardless of file size, correct on pipes and
        /// growing files where fstat-sized bulk reads lie. No permission or
        /// ownership preservation; same-file detection is lexical only
        /// (aliases via hardlinks/symlinks still truncate — resolve first when
        /// the inputs are untrusted).
        ///
        /// Both descriptors are owned locals and close on return. Errors are
        /// caught inside the temporary-allocation closure and rethrown from
        /// the typed `IO.Error` signature: an untyped closure boundary would
        /// erase the error into an `any Error` heap box (see the comments at
        /// the loop).
        public static func copy(from src: PathSpan, to dst: PathSpan) throws(IO.Error) {
            guard src != dst else { throw IO.Error.invalidArgument }
            let reader = try File.open(path: src, flags: .readOnly)
            let writer = try File.create(path: dst)
            #if os(Linux) && !Embedded
                // Kernel-space zero-copy fast path on Linux/Musl when on the real host
                // backend; falls through to the chunked read/write loop on EXDEV, ENOSYS,
                // EINVAL, EOPNOTSUPP, or non-regular files.
                let backend = File.backend
                if backend.context == nil,
                    unsafeBitCast(backend.openHook, to: UnsafeRawPointer.self)
                        == unsafeBitCast(hostOpen as OpenHook, to: UnsafeRawPointer.self) {
                    var copiedAll = false
                    while true {
                        let copied = core_host_copy_file_range(reader.rawFd, writer.rawFd, 1 << 24)
                        if copied == 0 {
                            copiedAll = true
                            break
                        }
                        if copied < 0 {
                            let err = backend.lastError()
                            if err == .interrupted { continue }
                            break
                        }
                    }
                    if copiedAll { return }
                }
            #endif
            // The chunk loop catches inside the temporary-allocation closure:
            // a throwing closure argument would erase IO.Error into an
            // `any Error` box at the closure boundary (one heap box per throw
            // edge). Returning the error keeps the closure non-throwing and
            // the box out of the SIL.
            let failure: IO.Error? = withUnsafeTemporaryAllocation(
                of: UInt8.self, capacity: BorrowedFile.readChunkBytes
            ) { buf -> IO.Error? in
                guard let base = buf.baseAddress else { return nil }
                let raw = UnsafeMutableRawBufferPointer(start: base, count: buf.count)
                // Typed do/catch: an untyped catch erases IO.Error into an
                // `any Error` box at the error edge; `do throws(IO.Error)`
                // keeps the error indirect value concrete and box-free.
                do throws(IO.Error) {
                    while true {
                        let n = try reader.read(into: raw)
                        if n == 0 { break }
                        try writer.writeAll(from: UnsafeRawBufferPointer(start: base, count: n))
                    }
                    return nil
                } catch {
                    return error
                }
            }
            if let failure { throw failure }
        }

        /// Deletes the file at `path` (`unlink(2)`; directories need
        /// `removeDirectory`).
        public static func remove(at path: PathSpan) throws(IO.Error) {
            let res = path.withCString { cPath in
                File.backend.unlink(cPath)
            }
            if res != 0 {
                throw File.backend.lastError()
            }
        }

        /// Atomically renames or moves a file from `oldPath` to `newPath`
        /// (`rename(2)`; on POSIX an existing destination is replaced).
        ///
        /// Both paths are stack-staged around the single backend call.
        public static func rename(
            from oldPath: PathSpan,
            to newPath: PathSpan
        ) throws(IO.Error) {
            let res = oldPath.withCString { cOld in
                newPath.withCString { cNew in
                    File.backend.rename(cOld, cNew)
                }
            }
            if res != 0 {
                throw File.backend.lastError()
            }
        }

        /// Whether anything exists at `path` (file, directory, or otherwise).
        ///
        /// Backend-routed open probe: sees VirtualIO files inside
        /// `File.withBackend` legs, where raw `stat` sees nothing. False on ANY
        /// failure (fail-closed toward redoing the work); use `metadata(at:)`
        /// when the reason matters. The probe's descriptor is closed
        /// immediately.
        public static func exists(at path: PathSpan) -> Bool {
            (try? File.open(path: path, flags: .readOnly)) != nil
        }

        /// Whether `path` exists and is executable under the process's
        /// effective credentials
        /// (`faccessat(AT_FDCWD, path, X_OK, AT_EACCESS) == 0`).
        ///
        /// Backend-routed and hermetic; false on any failure. Matches
        /// POSIX/Foundation semantics (searchable directories with `+x` return
        /// `true`; check `metadata(at:).isFile` if regular files only are
        /// required).
        public static func isExecutable(at path: PathSpan) -> Bool {
            let res = path.withCString { cPath in
                File.backend.access(cPath, 1)  // X_OK
            }
            return res == 0
        }

        /// Whether `path` exists and is writable under effective credentials
        /// (`faccessat(AT_FDCWD, path, W_OK, AT_EACCESS) == 0`).
        public static func isWritable(at path: PathSpan) -> Bool {
            let res = path.withCString { cPath in
                File.backend.access(cPath, 2)  // W_OK
            }
            return res == 0
        }

        /// Metadata for the file at `path`, via open + fstat (follows symlinks).
        ///
        /// Backend-routed and hermetic (same visibility as `exists`); the
        /// probe descriptor is closed before returning.
        public static func metadata(at path: PathSpan) throws(IO.Error) -> Metadata {
            try File.open(path: path, flags: .readOnly).metadata()
        }

        /// Metadata for the filesystem entry at `path` WITHOUT following symlinks (`lstat(2)`).
        public static func symlinkMetadata(at path: PathSpan) throws(IO.Error) -> Metadata {
            var size: UInt64 = 0
            var mode: UInt32 = 0
            var mtime: Int64 = 0
            var device: UInt64 = 0
            let res = path.withCString { cPath in
                File.backend.lstat(cPath, &size, &mode, &mtime, &device)
            }
            if res != 0 {
                throw File.backend.lastError()
            }
            return Metadata(
                size: Int64(bitPattern: size),
                fileType: FileType(mode: mode),
                permissions: Permissions(rawValue: mode & 0o7777),
                modifiedNanos: mtime,
                device: device
            )
        }

        /// Creates a symbolic link at `linkPath` pointing to `target` (`symlink(2)`).
        public static func symlink(at linkPath: PathSpan, to target: PathSpan) throws(IO.Error) {
            let res = target.withCString { cTarget in
                linkPath.withCString { cLink in
                    File.backend.symlink(cTarget, cLink)
                }
            }
            if res != 0 {
                throw File.backend.lastError()
            }
        }

        /// Clones `src` to `dst` using copy-on-write when the filesystem supports it
        /// (APFS `clonefile(2)` on macOS, `FICLONE` on Linux/Musl), falling back to
        /// `FS.copy(from:to:)` when CoW is unavailable on the underlying volume.
        ///
        /// Fails with `.alreadyExists` if `dst` already exists, matching `clonefile(2)`.
        public static func clone(from src: PathSpan, to dst: PathSpan) throws(IO.Error) {
            let res = src.withCString { cSrc in
                dst.withCString { cDst in
                    File.backend.cloneFile(cSrc, cDst)
                }
            }
            if res == 0 { return }
            let err = File.backend.lastError()
            switch err {
            case .notFound, .alreadyExists, .permissionDenied:
                throw err
            default:
                try copy(from: src, to: dst)
            }
        }

        /// Updates POSIX permissions on the filesystem entry at `path` (`chmod(2)`).
        public static func setPermissions(at path: PathSpan, _ permissions: Permissions) throws(IO.Error) {
            let res = path.withCString { cPath in
                File.backend.chmod(cPath, permissions.rawValue)
            }
            if res != 0 {
                throw File.backend.lastError()
            }
        }

        /// Sets the last modification timestamp (`mtime`) of `path` (`utimensat(2)`).
        public static func setModificationTime(at path: PathSpan, _ time: UnixMoment) throws(IO.Error) {
            let res = path.withCString { cPath in
                File.backend.utimens(cPath, time.epochNanos)
            }
            if res != 0 {
                throw File.backend.lastError()
            }
        }

        /// Creates a hard link at `linkPath` referencing the same inode as `target` (`link(2)`).
        public static func hardLink(at linkPath: PathSpan, to target: PathSpan) throws(IO.Error) {
            let res = target.withCString { cTarget in
                linkPath.withCString { cLink in
                    File.backend.hardLink(cTarget, cLink)
                }
            }
            if res != 0 {
                throw File.backend.lastError()
            }
        }

        /// Changes the process's current working directory to `path` (`chdir(2)`).
        public static func changeDirectory(to path: PathSpan) throws(IO.Error) {
            let res = path.withCString { cPath in
                File.backend.chdir(cPath)
            }
            if res != 0 {
                throw File.backend.lastError()
            }
        }

        /// Opens the directory at `path` read-only and calls `fsync` to flush
        /// directory-entry mutations (renames, symlink swaps, unlinks) to storage.
        public static func syncDirectory(at path: PathSpan) throws(IO.Error) {
            let dir = try File.open(path: path, flags: .readOnly)
            try dir.sync()
        }

        /// Capacity and block-size snapshot for the filesystem volume
        /// containing a path.
        public struct VolumeInfo: Sendable, BitwiseCopyable, Equatable, Hashable {
            /// Total size of the volume in bytes.
            public let totalBytes: UInt64
            /// Bytes not in use, including blocks reserved for privileged
            /// processes.
            public let freeBytes: UInt64
            /// Bytes an unprivileged process may still allocate.
            public let availableBytes: UInt64
            /// Preferred I/O block size in bytes.
            public let blockSize: UInt64

            @inlinable
            public init(totalBytes: UInt64, freeBytes: UInt64, availableBytes: UInt64, blockSize: UInt64) {
                self.totalBytes = totalBytes
                self.freeBytes = freeBytes
                self.availableBytes = availableBytes
                self.blockSize = blockSize
            }
        }

        /// Volume capacity and block size for the filesystem containing `path`
        /// (`statfs` on Darwin for 64-bit block counts; `statvfs` on
        /// Linux/Musl).
        ///
        /// The four out-parameters are stack locals filled by the backend; a
        /// nonzero return is mapped to `IO.Error`.
        public static func volumeInfo(at path: PathSpan) throws(IO.Error) -> VolumeInfo {
            var total: UInt64 = 0
            var free: UInt64 = 0
            var available: UInt64 = 0
            var blockSize: UInt64 = 0
            let res = path.withCString { cPath in
                File.backend.volumeInfo(cPath, &total, &free, &available, &blockSize)
            }
            if res != 0 {
                throw File.backend.lastError()
            }
            return VolumeInfo(totalBytes: total, freeBytes: free, availableBytes: available, blockSize: blockSize)
        }

        /// Creates the directory at `path` (no parents: like `mkdir(2)`, a
        /// missing parent fails with `notFound` instead of being created —
        /// compose `makeDirs` semantics at the call site if you need them).
        public static func makeDirectory(at path: PathSpan, permissions: Permissions = .defaultDirectory)
            throws(IO.Error) {
            let res = path.withCString { cPath in
                File.backend.mkdir(cPath, permissions.rawValue)
            }
            if res != 0 {
                throw File.backend.lastError()
            }
        }

        /// Removes the empty directory at `path` (like `rmdir(2)`; non-empty
        /// fails instead of recursing — compose removal at the call site).
        public static func removeDirectory(at path: PathSpan) throws(IO.Error) {
            let res = path.withCString { cPath in
                File.backend.rmdir(cPath)
            }
            if res != 0 {
                throw File.backend.lastError()
            }
        }

        /// Calls `body` for each child name of the directory at `path`
        /// (unsorted, without `.`/`..`).
        ///
        /// The `StringSpan` name is borrowed: its bytes point into the
        /// backend's directory-entry storage and are valid only inside the
        /// callback. Copy it (`span.toString()` or your own buffer) if it must
        /// outlive the call.
        ///
        /// Zero allocation: forwards to `Dir.Iterator`, whose backend cursor
        /// lives on the stack frame and whose names are borrowed from an
        /// inline buffer - no Swift closure crosses the C hook boundary.
        /// Throws the backend's `IO.Error` if the directory cannot be opened
        /// or read.
        public static func forEachDirectoryEntry(
            at path: PathSpan,
            _ body: (StringSpan) -> Void
        ) throws(IO.Error) {
            var entries = try Dir.Iterator(path: path)
            while let name = try entries.next() {
                body(name)
            }
        }

        /// The process working directory as an absolute path.
        ///
        /// Backend-routed (a virtual leg reports its `currentDirectory`,
        /// default `/`). 4 KiB stack buffer; absurd lengths surface `ERANGE` as
        /// `other(34)` instead of truncating. The `String` is only formed on
        /// success.
        public static func currentDirectory() throws(IO.Error) -> String {
            var rc: Int32 = -1
            var result = ""
            withUnsafeTemporaryAllocation(of: CChar.self, capacity: 4_096) { buf in
                guard let base = buf.baseAddress else { return }
                rc = File.backend.getcwd(UnsafeMutableRawPointer(base), buf.count)
                if rc == 0 {
                    result = String(cString: base)
                }
            }
            guard rc == 0 else { throw File.backend.lastError() }
            return result
        }

        /// Canonical absolute path: symlinks resolved, `.`/`..` collapsed.
        ///
        /// Backend-routed (virtual legs normalize lexically and require the
        /// target to exist, like host). 4 KiB stack buffer, same contract as
        /// `currentDirectory`.
        public static func realpath(_ path: PathSpan) throws(IO.Error) -> String {
            var rc: Int32 = -1
            var result = ""
            path.withCString { cPath in
                withUnsafeTemporaryAllocation(of: CChar.self, capacity: 4_096) { buf in
                    guard let base = buf.baseAddress else { return }
                    rc = File.backend.realpath(cPath, UnsafeMutableRawPointer(base), buf.count)
                    if rc == 0 {
                        result = String(cString: base)
                    }
                }
            }
            guard rc == 0 else { throw File.backend.lastError() }
            return result
        }

        // MARK: - Host OS or full stdlib (`CORE_HAS_HOST_OS || !Embedded`)
        //
        // `[String]` needs owned Swift strings. A freestanding build without a
        // host OS can link the full stdlib and still form them; an Embedded
        // build without a host OS cannot.

        #if CORE_HAS_HOST_OS || !Embedded
            /// Child names of the directory at `path`, unsorted, without
            /// `.`/`..`.
            ///
            /// Backend-routed host `readdir` and virtual prefix scan agree on
            /// shape (names only — types come from per-entry `stat`, which
            /// keeps DT_UNKNOWN filesystems correct by construction). Each name
            /// is copied out of the borrowed callback span.
            @diagnose(ReturnTypeImplicitCopy, as: ignored, reason: "Cold-path scripting API returning owned bytes")
            public static func listDirectory(at path: PathSpan) throws(IO.Error) -> [String] {
                var names: [String] = []
                try forEachDirectoryEntry(at: path) { span in
                    names.append(span.toString())
                }
                return names
            }
        #endif

        // MARK: - Full stdlib (`!Embedded`): hosted `String` conveniences
        //
        // Heap-backed spellings of the span-first API above. Same backend
        // routing and semantics; `String` paths stage a NUL-terminated C string
        // for the syscall just like `PathSpan.withCString`. Grouped here so the
        // span-first surface reads without interruption.

        #if !Embedded
            /// Opens a file at the specified hosted String path.
            public static func open(
                _ path: String,
                flags: Flags = .readOnly,
                permissions: Permissions = .defaultFile
            ) throws(IO.Error) -> File {
                try File.open(path: path, flags: flags, permissions: permissions)
            }

            /// Opens a file at the specified hosted String path.
            public static func open(
                path: String,
                flags: Flags = .readOnly,
                permissions: Permissions = .defaultFile
            ) throws(IO.Error) -> File {
                try File.open(path: path, flags: flags, permissions: permissions)
            }

            /// Opens a file at the specified hosted String path using fluent `Options`.
            public static func open(
                _ path: String,
                options: Options
            ) throws(IO.Error) -> File {
                try File.open(path: path, options: options)
            }

            /// Opens a file at the specified hosted String path using fluent `Options`.
            public static func open(
                path: String,
                options: Options
            ) throws(IO.Error) -> File {
                try File.open(path: path, options: options)
            }

            /// Reads the entire contents of a file at `path` into a byte array.
            @diagnose(ReturnTypeImplicitCopy, as: ignored, reason: "Cold-path scripting API returning owned bytes")
            public static func read(from path: String) throws(IO.Error) -> [UInt8] {
                try File.read(from: path)
            }

            /// Reads the entire contents of a file at `path` into a UTF-8 String.
            public static func readString(from path: String) throws(IO.Error) -> String {
                try File.readString(from: path)
            }

            /// Writes raw bytes to the file at `path`, creating or truncating it
            /// at open time.
            public static func write(
                to path: String,
                bytes: ByteSpan,
                permissions: Permissions = .defaultFile
            ) throws(IO.Error) {
                let fd = try File.create(path: path, permissions: permissions)
                try fd.writeAll(from: bytes)
            }

            /// Writes a UTF-8 string to the file at `path`, creating or truncating
            /// it at open time.
            public static func write(
                to path: String,
                contents: String,
                permissions: Permissions = .defaultFile
            ) throws(IO.Error) {
                try File.write(to: path, contents: contents, permissions: permissions)
            }

            /// Writes bytes to the file at `path`, creating or truncating it at
            /// open time.
            public static func write(
                to path: String,
                contents: [UInt8],
                permissions: Permissions = .defaultFile
            ) throws(IO.Error) {
                try File.write(to: path, contents: contents, permissions: permissions)
            }

            /// Copies `src` to `dst` (see the `PathSpan` spelling for semantics).
            public static func copy(from src: String, to dst: String) throws(IO.Error) {
                do {
                    try src.withStringSpan { s in
                        try dst.withStringSpan { d in
                            try copy(from: PathSpan(s), to: PathSpan(d))
                        }
                    }
                } catch let err as IO.Error {
                    throw err
                } catch {
                    throw IO.Error.invalidArgument
                }
            }

            /// Deletes the file at `path`.
            public static func remove(at path: String) throws(IO.Error) {
                let res = path.withCString { cPath in
                    File.backend.unlink(cPath)
                }
                if res != 0 {
                    throw File.backend.lastError()
                }
            }

            /// Atomically renames or moves a file from `oldPath` to `newPath`.
            public static func rename(from oldPath: String, to newPath: String) throws(IO.Error) {
                let res = oldPath.withCString { cOld in
                    newPath.withCString { cNew in
                        File.backend.rename(cOld, cNew)
                    }
                }
                if res != 0 {
                    throw File.backend.lastError()
                }
            }

            /// Whether anything exists at `path`. Backend-routed open probe
            /// (see the `PathSpan` spelling); false on any failure.
            public static func exists(at path: String) -> Bool {
                (try? File.open(path: path, flags: .readOnly)) != nil
            }

            /// Whether `path` exists and is executable under effective credentials.
            public static func isExecutable(at path: String) -> Bool {
                path.withStringSpan { isExecutable(at: PathSpan($0)) }
            }

            /// Whether `path` exists and is writable under effective credentials.
            public static func isWritable(at path: String) -> Bool {
                path.withStringSpan { isWritable(at: PathSpan($0)) }
            }

            /// Metadata for the file at `path`, via open + fstat (follows symlinks).
            public static func metadata(at path: String) throws(IO.Error) -> Metadata {
                try File.open(path: path, flags: .readOnly).metadata()
            }

            /// Metadata for `path` without following symlinks (`lstat(2)`).
            public static func symlinkMetadata(at path: String) throws(IO.Error) -> Metadata {
                let result: Result<Metadata, IO.Error> = path.withStringSpan { span in
                    Result { () throws(IO.Error) -> Metadata in
                        try symlinkMetadata(at: PathSpan(span))
                    }
                }
                return try result.get()
            }

            /// Creates a symbolic link at `linkPath` pointing to `target` (`symlink(2)`).
            public static func symlink(at linkPath: String, to target: String) throws(IO.Error) {
                let res = target.withCString { cTarget in
                    linkPath.withCString { cLink in
                        File.backend.symlink(cTarget, cLink)
                    }
                }
                if res != 0 {
                    throw File.backend.lastError()
                }
            }

            /// Reads the target path of the symbolic link at `path` (`readlink(2)`).
            public static func readlink(at path: String) throws(IO.Error) -> String {
                var count: Int = -1
                var result = ""
                path.withCString { cPath in
                    withUnsafeTemporaryAllocation(of: CChar.self, capacity: 4_096) { buf in
                        guard let base = buf.baseAddress else { return }
                        count = File.backend.readlink(cPath, base, buf.count - 1)
                        if count >= 0 {
                            base[count] = 0
                            result = String(cString: base)
                        }
                    }
                }
                guard count >= 0 else { throw File.backend.lastError() }
                return result
            }

            private static let symlinkSwapNonce = Atomic<UInt64>(0)

            /// Atomically creates or replaces the symbolic link at `linkPath` to point
            /// to `target`: stages a unique sibling temp symlink and renames it over
            /// `linkPath` (`symlink(2)` + `rename(2)`), so readers never observe a
            /// missing link.
            public static func atomicSymlinkSwap(at linkPath: String, to target: String) throws(IO.Error) {
                let nonce = symlinkSwapNonce.wrappingAdd(1, ordering: .relaxed).newValue
                let tmpLink = "\(linkPath).swap.\(nonce)"
                _ = tmpLink.withCString { File.backend.unlink($0) }
                try symlink(at: tmpLink, to: target)
                do {
                    try rename(from: tmpLink, to: linkPath)
                } catch {
                    _ = tmpLink.withCString { File.backend.unlink($0) }
                    throw error
                }
            }

            /// Clones `src` to `dst` using copy-on-write when supported (APFS `clonefile`
            /// on macOS, `FICLONE` on Linux/Musl), falling back to `FS.copy`.
            public static func clone(from src: String, to dst: String) throws(IO.Error) {
                let res = src.withCString { cSrc in
                    dst.withCString { cDst in
                        File.backend.cloneFile(cSrc, cDst)
                    }
                }
                if res == 0 { return }
                let err = File.backend.lastError()
                switch err {
                case .notFound, .alreadyExists, .permissionDenied:
                    throw err
                default:
                    try copy(from: src, to: dst)
                }
            }

            /// Volume capacity and block size for the filesystem containing `path`.
            public static func volumeInfo(at path: String) throws(IO.Error) -> VolumeInfo {
                let result: Result<VolumeInfo, IO.Error> = path.withStringSpan { span in
                    Result { () throws(IO.Error) -> VolumeInfo in
                        try volumeInfo(at: PathSpan(span))
                    }
                }
                return try result.get()
            }

            /// Creates the directory at `path` (see the `PathSpan` spelling).
            public static func makeDirectory(at path: String, permissions: Permissions = .defaultDirectory)
                throws(IO.Error) {
                let res = path.withCString { cPath in
                    File.backend.mkdir(cPath, permissions.rawValue)
                }
                if res != 0 {
                    throw File.backend.lastError()
                }
            }

            /// Removes the empty directory at `path` (see the `PathSpan` spelling).
            public static func removeDirectory(at path: String) throws(IO.Error) {
                let res = path.withCString { cPath in
                    File.backend.rmdir(cPath)
                }
                if res != 0 {
                    throw File.backend.lastError()
                }
            }

            /// Child names of the directory at `path`, unsorted, without `.`/`..`
            /// (see the `PathSpan` spelling for shape and backend behavior).
            @diagnose(ReturnTypeImplicitCopy, as: ignored, reason: "Cold-path scripting API returning owned bytes")
            public static func listDirectory(at path: String) throws(IO.Error) -> [String] {
                var names: [String] = []
                var failure: IO.Error?
                // withPathSpan is a rethrows bridge, so typed throws cannot
                // propagate through it; capture and rethrow IO.Error here.
                path.withPathSpan { span in
                    do {
                        names = try listDirectory(at: span)
                    } catch let error as IO.Error {
                        failure = error
                    } catch {
                        failure = .other(0)
                    }
                }
                if let failure { throw failure }
                return names
            }

            /// Canonical absolute path for `path` (see the `PathSpan` spelling).
            public static func realpath(_ path: String) throws(IO.Error) -> String {
                var rc: Int32 = -1
                var result = ""
                path.withCString { cPath in
                    withUnsafeTemporaryAllocation(of: CChar.self, capacity: 4_096) { buf in
                        guard let base = buf.baseAddress else { return }
                        rc = File.backend.realpath(cPath, UnsafeMutableRawPointer(base), buf.count)
                        if rc == 0 {
                            result = String(cString: base)
                        }
                    }
                }
                guard rc == 0 else { throw File.backend.lastError() }
                return result
            }

            /// Atomically replaces the file at `path` with `contents`: writes to
            /// a `.tmp` sibling, syncs, renames over the destination (readers
            /// never see a torn file).
            ///
            /// A stale temp from a killed run is removed first. Sync covers
            /// file-content crashes; directory-entry durability (dir fsync
            /// after rename) is explicitly out of scope. Owned paths only: the
            /// temp name needs heap storage, and atomic writes are cold-path
            /// state persistence. The temp descriptor is closed at scope exit,
            /// after the rename.
            public static func writeAtomically(to path: String, contents: String) throws(IO.Error) {
                let tmp = path + ".tmp"
                if exists(at: tmp) { try remove(at: tmp) }
                let f = try File.create(path: tmp)
                try f.writeAll(from: contents)
                try f.sync()
                try rename(from: tmp, to: path)
            }

            /// Updates POSIX permissions on `path` (`chmod(2)`).
            public static func setPermissions(at path: String, _ permissions: Permissions) throws(IO.Error) {
                let res = path.withCString { cPath in
                    File.backend.chmod(cPath, permissions.rawValue)
                }
                if res != 0 {
                    throw File.backend.lastError()
                }
            }

            /// Sets the last modification timestamp (`mtime`) of `path` (`utimensat(2)`).
            public static func setModificationTime(at path: String, _ time: UnixMoment) throws(IO.Error) {
                let res = path.withCString { cPath in
                    File.backend.utimens(cPath, time.epochNanos)
                }
                if res != 0 {
                    throw File.backend.lastError()
                }
            }

            /// Creates a hard link at `linkPath` referencing the same inode as `target` (`link(2)`).
            public static func hardLink(at linkPath: String, to target: String) throws(IO.Error) {
                let res = target.withCString { cTarget in
                    linkPath.withCString { cLink in
                        File.backend.hardLink(cTarget, cLink)
                    }
                }
                if res != 0 {
                    throw File.backend.lastError()
                }
            }

            /// Changes the process's current working directory to `path` (`chdir(2)`).
            public static func changeDirectory(to path: String) throws(IO.Error) {
                let res = path.withCString { cPath in
                    File.backend.chdir(cPath)
                }
                if res != 0 {
                    throw File.backend.lastError()
                }
            }

            /// Flushes directory-entry mutations for `path` to storage (`open` + `fsync`).
            public static func syncDirectory(at path: String) throws(IO.Error) {
                let dir = try File.open(path: path, flags: .readOnly)
                try dir.sync()
            }

            /// Recursively creates `path` and any missing parent directories (`mkdir -p`).
            /// Succeeds idempotently if `path` already exists as a directory; fails with
            /// `.notADirectory` if an existing component is not a directory.
            public static func makeDirectories(at path: String, permissions: Permissions = .defaultDirectory)
                throws(IO.Error) {
                var normalized = path
                while normalized.count > 1, normalized.hasSuffix("/") { normalized.removeLast() }
                guard !normalized.isEmpty else { throw .invalidArgument }
                if normalized == "/" { return }

                let isAbsolute = normalized.hasPrefix("/")
                var current = isAbsolute ? "" : ""
                let parts = normalized.split(separator: "/", omittingEmptySubsequences: true)
                for part in parts {
                    if current.isEmpty {
                        current = isAbsolute ? "/\(part)" : String(part)
                    } else {
                        current += "/\(part)"
                    }
                    do {
                        try makeDirectory(at: current, permissions: permissions)
                    } catch {
                        if error == .alreadyExists {
                            if let meta = try? metadata(at: current), meta.isDirectory {
                                continue
                            }
                            throw .notADirectory
                        }
                        throw error
                    }
                }
            }

            /// Recursively removes `path` and all of its descendants (`rm -rf`).
            ///
            /// Uses `symlinkMetadata` (`lstat`) so symbolic links are unlinked directly
            /// and NEVER traversed into external target directories. No-op if `path` does
            /// not exist.
            public static func removeTree(at path: String) throws(IO.Error) {
                let meta: Metadata
                do {
                    meta = try symlinkMetadata(at: path)
                } catch {
                    if error == .notFound { return }
                    throw error
                }
                if meta.isDirectory, !meta.isSymlink {
                    let children = try listDirectory(at: path)
                    let base = path.hasSuffix("/") ? path : path + "/"
                    for child in children {
                        try removeTree(at: base + child)
                    }
                    try removeDirectory(at: path)
                } else {
                    try remove(at: path)
                }
            }

            /// Move-only handle for an exclusively created temporary file (`O_CREAT | O_EXCL`).
            public struct TemporaryFile: ~Copyable {
                public let path: String
                public var file: FS.File

                public init(path: String, file: consuming FS.File) {
                    self.path = path
                    self.file = file
                }
            }

            /// Returns the system temporary directory (`TMPDIR` if set, else `"/tmp"`),
            /// without a trailing slash.
            public static func tempDirectory() -> String {
                #if Process
                    if let env = getenvValue("TMPDIR"), !env.isEmpty {
                        var dir = env
                        while dir.count > 1, dir.hasSuffix("/") { dir.removeLast() }
                        return dir
                    }
                #endif
                return "/tmp"
            }

            private static func randomHexSuffix() -> String {
                var bytes = InlineArray<8, UInt8>(repeating: 0)
                withUnsafeMutableBytes(of: &bytes) { raw in
                    let buf = raw.bindMemory(to: UInt8.self)
                    var span = MutableByteSpan(MutableSpan(_unsafeElements: buf))
                    try? Entropy.fill(&span)
                }
                var out = InlineArray<16, UInt8>(repeating: 0)
                withUnsafeBytes(of: bytes) { srcRaw in
                    withUnsafeMutableBytes(of: &out) { dstRaw in
                        let src = ByteSpan(Span(_unsafeElements: srcRaw.bindMemory(to: UInt8.self)))
                        var dst = MutableByteSpan(MutableSpan(_unsafeElements: dstRaw.bindMemory(to: UInt8.self)))
                        _ = Hex.encode(src, into: &dst)
                    }
                }
                return withUnsafeBytes(of: out) { raw in
                    String(decoding: raw, as: UTF8.self)
                }
            }

            /// Creates a uniquely named temporary directory (`0o700` by default) inside
            /// `directory` (defaults to `FS.tempDirectory()`). Hermetic in `VirtualIO`.
            public static func makeTemporaryDirectory(
                prefix: String = "core-tmp-",
                in directory: String? = nil,
                permissions: Permissions = Permissions(rawValue: 0o700)
            ) throws(IO.Error) -> String {
                var parent = directory ?? tempDirectory()
                while parent.count > 1, parent.hasSuffix("/") { parent.removeLast() }
                for _ in 0..<32 {
                    let candidate = "\(parent)/\(prefix)\(randomHexSuffix())"
                    do {
                        try makeDirectory(at: candidate, permissions: permissions)
                        return candidate
                    } catch {
                        if error == .alreadyExists { continue }
                        throw error
                    }
                }
                throw .alreadyExists
            }

            /// Creates a uniquely named temporary directory, executes `body(dirPath)`,
            /// and removes the entire directory tree on scope exit.
            @diagnose(
                UntypedThrows, as: ignored,
                reason: "Temp dir creation throws IO.Error in addition to body errors; cannot unify into one typed throws"
            )
            public static func withTemporaryDirectory<R>(
                prefix: String = "core-tmp-",
                in directory: String? = nil,
                permissions: Permissions = Permissions(rawValue: 0o700),
                _ body: (String) throws -> R
            ) throws -> R {
                let dir = try makeTemporaryDirectory(prefix: prefix, in: directory, permissions: permissions)
                defer { try? removeTree(at: dir) }
                return try body(dir)
            }

            /// Exclusively creates a uniquely named temporary file (`O_CREAT | O_EXCL`,
            /// `0o600` by default) inside `directory` (defaults to `FS.tempDirectory()`).
            public static func makeTemporaryFile(
                prefix: String = "core-tmp-",
                in directory: String? = nil,
                permissions: Permissions = Permissions(rawValue: 0o600)
            ) throws(IO.Error) -> TemporaryFile {
                var parent = directory ?? tempDirectory()
                while parent.count > 1, parent.hasSuffix("/") { parent.removeLast() }
                for _ in 0..<32 {
                    let candidate = "\(parent)/\(prefix)\(randomHexSuffix())"
                    do {
                        let file = try File.open(
                            path: candidate,
                            flags: [.readWrite, .create, .exclusive],
                            permissions: permissions
                        )
                        return TemporaryFile(path: candidate, file: file)
                    } catch {
                        if error == .alreadyExists { continue }
                        throw error
                    }
                }
                throw .alreadyExists
            }
        #endif
    }

#endif
