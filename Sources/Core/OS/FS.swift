#if FS
    // Sources/Core/OS/FS.swift

    /// The `FS` namespace encapsulates filesystem entities, paths, directory handles,
    /// open options, permissions, and atomic metadata operations.
    ///
    /// Direct analog to Rust's `std::fs` and Odin's `core:os`.
    public enum FS {
        // MARK: - Freestanding One-Shot Helpers

        /// Opens or creates a file at the specified path.
        public static func open(
            path: PathSpan,
            flags: Flags = .readOnly,
            permissions: Permissions = .defaultFile
        ) throws(IO.Error) -> File {
            try File.open(path: path, flags: flags, permissions: permissions)
        }

        /// Opens or creates a file using fluent `FS.Options`.
        public static func open(
            path: PathSpan,
            options: Options
        ) throws(IO.Error) -> File {
            try File.open(path: path, options: options)
        }

        /// Reads the entire contents of a file at `path` into an arena allocator buffer.
        public static func read(
            from path: PathSpan,
            into arena: inout Arena
        ) throws(IO.Error) -> UnsafeBufferPointer<UInt8> {
            let file = try File.open(path: path, flags: .readOnly)
            return try file.readAll(into: &arena)
        }

        /// Reads the entire contents of a file at `path` into a `List<UInt8>`.
        public static func read(
            from path: PathSpan,
            into list: inout List<UInt8>
        ) throws(IO.Error) -> Int {
            let file = try File.open(path: path, flags: .readOnly)
            return try file.readAll(into: &list)
        }

        /// Reads the entire contents of a file at `path` into a `List<UInt8>`.
        public static func read(
            from path: PathSpan,
            allocator: Allocator = .default
        ) throws(IO.Error) -> List<UInt8> {
            try File.read(from: path, allocator: allocator)
        }

        /// Writes raw `bytes` to the file at `path`, creating or truncating it atomically.
        public static func write(
            to path: PathSpan,
            bytes: ByteSpan,
            permissions: Permissions = .defaultFile
        ) throws(IO.Error) {
            let fd = try File.create(path: path, permissions: permissions)
            try fd.writeAll(from: bytes)
        }

        /// Writes `contents` to the file at `path`, creating or truncating it atomically.
        public static func write(
            to path: PathSpan,
            contents: borrowing List<UInt8>,
            permissions: Permissions = .defaultFile
        ) throws(IO.Error) {
            try File.write(to: path, contents: contents, permissions: permissions)
        }

        /// Writes `contents` string span to the file at `path`, creating or truncating it atomically.
        public static func write(
            to path: PathSpan,
            contents: StringSpan,
            permissions: Permissions = .defaultFile
        ) throws(IO.Error) {
            try File.write(to: path, contents: contents, permissions: permissions)
        }

        /// Deletes the file at `path`.
        public static func remove(at path: PathSpan) throws(IO.Error) {
            let res = path.withCString { cPath in
                File.backend.unlink(cPath)
            }
            if res != 0 {
                throw File.backend.lastError()
            }
        }

        /// Capacity and block-size snapshot for the filesystem volume containing a path.
        public struct VolumeInfo: Sendable, BitwiseCopyable, Equatable, Hashable {
            public let totalBytes: UInt64
            public let freeBytes: UInt64
            public let availableBytes: UInt64
            public let blockSize: UInt64

            @inlinable
            public init(totalBytes: UInt64, freeBytes: UInt64, availableBytes: UInt64, blockSize: UInt64) {
                self.totalBytes = totalBytes
                self.freeBytes = freeBytes
                self.availableBytes = availableBytes
                self.blockSize = blockSize
            }
        }

        /// Whether anything exists at `path` (file, directory, or otherwise).
        /// Backend-routed open probe: sees VirtualIO files inside `withBackend`
        /// legs, where raw `stat` sees nothing. False on ANY failure
        /// (fail-closed toward redoing the work); use `metadata(at:)` when the
        /// reason matters.
        public static func exists(at path: PathSpan) -> Bool {
            (try? File.open(path: path, flags: .readOnly)) != nil
        }

        /// Whether `path` exists and is executable under the process's effective credentials
        /// (`faccessat(AT_FDCWD, path, X_OK, AT_EACCESS) == 0`). Backend-routed and hermetic;
        /// false on any failure. Matches POSIX/Foundation semantics (searchable directories
        /// with `+x` return `true`; check `metadata(at:).isFile` if regular files only are required).
        public static func isExecutable(at path: PathSpan) -> Bool {
            let res = path.withCString { cPath in
                File.backend.access(cPath, 1)  // X_OK
            }
            return res == 0
        }

        /// Metadata for the file at `path`, via open + fstat. Backend-routed and
        /// hermetic (same visibility as `exists`).
        public static func metadata(at path: PathSpan) throws(IO.Error) -> Metadata {
            try File.open(path: path, flags: .readOnly).metadata()
        }

        /// Volume capacity and block size for the filesystem containing `path`
        /// (`statfs` on Darwin for 64-bit block counts; `statvfs` on Linux/Musl).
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

        /// Copies `src` to `dst`, truncating or creating the destination.
        /// Chunked 64 KiB streaming loop (same chunk discipline as reads):
        /// constant memory regardless of file size, correct on pipes and growing
        /// files where fstat-sized bulk reads lie. No permission or ownership
        /// preservation; same-file detection is lexical only (aliases via
        /// hardlinks/symlinks still truncate — resolve first when the inputs
        /// are untrusted).
        public static func copy(from src: PathSpan, to dst: PathSpan) throws(IO.Error) {
            guard src != dst else { throw IO.Error.invalidArgument }
            let reader = try File.open(path: src, flags: .readOnly)
            let writer = try File.create(path: dst)
            do {
                try withUnsafeTemporaryAllocation(of: UInt8.self, capacity: BorrowedFile.readChunkBytes) { buf in
                    guard let base = buf.baseAddress else { return }
                    let raw = UnsafeMutableRawBufferPointer(start: base, count: buf.count)
                    while true {
                        let n = try reader.read(into: raw)
                        if n == 0 { break }
                        try writer.writeAll(from: UnsafeRawBufferPointer(start: base, count: n))
                    }
                }
            } catch let err as IO.Error {
                throw err
            } catch {
                throw IO.Error.invalidArgument
            }
        }

        /// Creates the directory at `path` (no parents: like `mkdir(2)`, a
        /// missing parent fails with `notFound` instead of being created —
        /// compose `makeDirs` semantics at the call site if you need them).
        public static func makeDirectory(at path: PathSpan, permissions: Permissions = .defaultDirectory) throws(IO
            .Error)
        {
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
        /// (unsorted, without `.`/`..`). Names are borrowed for the duration of
        /// the callback only. Zero allocation: the visitor state lives in this
        /// stack frame and crosses the C hook boundary as an opaque pointer.
        public static func forEachDirectoryEntry(
            at path: PathSpan,
            _ body: (StringSpan) -> Void
        ) throws(IO.Error) {
            var rc: Int32 = -1
            withoutActuallyEscaping(body) { escapingBody in
                var state = _ListDirState(body: escapingBody)
                rc = withUnsafeMutablePointer(to: &state) { statePtr in
                    path.withCString { cPath in
                        File.backend.listdir(
                            cPath, UnsafeMutableRawPointer(statePtr), _forEachListDirEntry)
                    }
                }
            }
            if rc != 0 {
                throw File.backend.lastError()
            }
        }

        #if CORE_HAS_HOST_OS || !Embedded
            /// Child names of the directory at `path`, unsorted, without `.`/`..`.
            /// Backend-routed host `readdir` and virtual prefix scan agree on shape
            /// (names only — types come from per-entry `stat`, which keeps
            /// DT_UNKNOWN filesystems correct by construction).
            @diagnose(ReturnTypeImplicitCopy, as: ignored, reason: "Cold-path scripting API returning owned bytes")
            public static func listDirectory(at path: PathSpan) throws(IO.Error) -> [String] {
                let box = _ListDirBox()
                let rc: Int32 = withExtendedLifetime(box) {
                    path.withCString { cPath in
                        File.backend.listdir(cPath, Unmanaged.passUnretained(box).toOpaque(), _collectListDirEntry)
                    }
                }
                if rc != 0 {
                    throw File.backend.lastError()
                }
                return box.names
            }
        #endif

        /// The process working directory as an absolute path. Backend-routed
        /// (a virtual leg reports its `currentDirectory`, default `/`).
        /// 4 KiB stack buffer; absurd lengths surface `ERANGE` as `other(34)`
        /// instead of truncating.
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

        /// Atomically renames or moves a file from `oldPath` to `newPath`.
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

            /// Opens a file at the specified hosted String path using fluent `FS.Options`.
            public static func open(
                _ path: String,
                options: Options
            ) throws(IO.Error) -> File {
                try File.open(path: path, options: options)
            }

            /// Opens a file at the specified hosted String path using fluent `FS.Options`.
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

            /// Writes raw bytes to the file at `path`, creating or truncating it atomically.
            public static func write(
                to path: String,
                bytes: ByteSpan,
                permissions: Permissions = .defaultFile
            ) throws(IO.Error) {
                let fd = try File.create(path: path, permissions: permissions)
                try fd.writeAll(from: bytes)
            }

            /// Writes a UTF-8 string to the file at `path`, creating or truncating it atomically.
            public static func write(
                to path: String,
                contents: String,
                permissions: Permissions = .defaultFile
            ) throws(IO.Error) {
                try File.write(to: path, contents: contents, permissions: permissions)
            }

            /// Writes bytes to the file at `path`, creating or truncating it atomically.
            public static func write(
                to path: String,
                contents: [UInt8],
                permissions: Permissions = .defaultFile
            ) throws(IO.Error) {
                try File.write(to: path, contents: contents, permissions: permissions)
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

            /// Whether anything exists at `path`. Backend-routed open probe
            /// (see the `PathSpan` spelling); false on any failure.
            public static func exists(at path: String) -> Bool {
                (try? File.open(path: path, flags: .readOnly)) != nil
            }

            /// Whether `path` exists and is executable under effective credentials.
            public static func isExecutable(at path: String) -> Bool {
                path.withStringSpan { isExecutable(at: PathSpan($0)) }
            }

            /// Metadata for the file at `path`, via open + fstat.
            public static func metadata(at path: String) throws(IO.Error) -> Metadata {
                try File.open(path: path, flags: .readOnly).metadata()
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

            /// Atomically replaces the file at `path` with `contents`: writes to
            /// a `.tmp` sibling, syncs, renames over the destination (readers
            /// never see a torn file). A stale temp from a killed run is removed
            /// first. Sync covers file-content crashes; directory-entry
            /// durability (dir fsync after rename) is explicitly out of scope.
            /// Owned paths only: the temp name needs heap storage, and atomic
            /// writes are cold-path state persistence.
            public static func writeAtomically(to path: String, contents: String) throws(IO.Error) {
                let tmp = path + ".tmp"
                if exists(at: tmp) { try remove(at: tmp) }
                let f = try File.create(path: tmp)
                try f.writeAll(from: contents)
                try f.sync()
                try rename(from: tmp, to: path)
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

            /// Creates the directory at `path` (see the `PathSpan` spelling).
            public static func makeDirectory(at path: String, permissions: Permissions = .defaultDirectory) throws(IO
                .Error)
            {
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
                let box = _ListDirBox()
                var rc: Int32 = -1
                withExtendedLifetime(box) {
                    path.withCString { cPath in
                        rc = File.backend.listdir(cPath, Unmanaged.passUnretained(box).toOpaque(), _collectListDirEntry)
                    }
                }
                guard rc == 0 else { throw File.backend.lastError() }
                return box.names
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
        #endif
    }

    /// Visitor state for `forEachDirectoryEntry`: the caller's closure crosses
    /// the C hook boundary by address, valid only for the duration of the call.
    private struct _ListDirState {
        var body: (StringSpan) -> Void
    }

    /// C-convention entry visitor for the callback form. Non-capturing by
    /// construction; the caller's stack state crosses as an opaque pointer.
    private func _forEachListDirEntry(_ ctx: UnsafeMutableRawPointer?, _ name: UnsafePointer<CChar>?) {
        guard let ctx, let name else { return }
        let state = ctx.assumingMemoryBound(to: _ListDirState.self)
        let bytes = UnsafeRawPointer(name).assumingMemoryBound(to: UInt8.self)
        var length = 0
        while bytes[length] != 0 { length += 1 }
        let span = StringSpan(Span(_unsafeElements: UnsafeBufferPointer(start: bytes, count: length)))
        state.pointee.body(span)
    }

    #if CORE_HAS_HOST_OS || !Embedded
        /// Visitor-box for the `listDir` C callback: the hook boundary cannot vend
        /// Swift values, so names cross it as C strings into caller-owned storage.
        private final class _ListDirBox {
            var names: [String] = []
        }

        /// C-convention entry visitor. Non-capturing by construction; the caller's
        /// box crosses as an opaque context pointer.
        private func _collectListDirEntry(_ ctx: UnsafeMutableRawPointer?, _ name: UnsafePointer<CChar>?) {
            guard let ctx, let name else { return }
            Unmanaged<_ListDirBox>.fromOpaque(ctx).takeUnretainedValue().names.append(String(cString: name))
        }
    #endif
#endif
