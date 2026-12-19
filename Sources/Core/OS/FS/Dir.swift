#if FS
    // Sources/Core/OS/DirDescriptor.swift

    import CoreCxx

    extension FS {
        /// An owning, non-copyable directory file descriptor.
        ///
        /// Wraps a directory handle opened with `O_RDONLY | O_DIRECTORY | O_CLOEXEC`.
        /// Provides directory-relative operations via `openat(2)` to eliminate TOCTOU
        /// race conditions and directory traversal vulnerabilities.
        public struct Dir: ~Copyable {
            public private(set) var rawFd: Int32

            public init(raw: Int32) {
                self.rawFd = raw
            }

            /// Opens a directory at the specified path.
            public static func open(
                path: PathSpan,
                flags: Flags = [.readOnly, .directory, .closeOnExec]
            ) throws(IO.Error) -> Self {
                var dirFlags = flags
                dirFlags.insert([.readOnly, .directory, .closeOnExec])
                let fd = try File.open(path: path, flags: dirFlags, permissions: .defaultDirectory)
                return Self(raw: fd.release())
            }

            #if !Embedded
                /// Opens a directory at the specified string path.
                @inlinable
                public static func open(
                    _ path: String,
                    flags: Flags = [.readOnly, .directory, .closeOnExec]
                ) throws(IO.Error) -> Self {
                    var dirFlags = flags
                    dirFlags.insert([.readOnly, .directory, .closeOnExec])
                    let fd = try File.open(path: path, flags: dirFlags, permissions: .defaultDirectory)
                    return Self(raw: fd.release())
                }
            #endif

            /// Opens a file relative to this directory descriptor using `openat`.
            public borrowing func openFile(
                path: PathSpan,
                flags: Flags,
                permissions: Permissions = .defaultFile
            ) throws(IO.Error) -> File {
                let raw = path.withCString { cPath in
                    File.backend.openFile(at: rawFd, cPath, flags: flags, permissions.rawValue)
                }
                if raw < 0 {
                    throw File.backend.lastError()
                }
                return File(raw: raw)
            }

            #if !Embedded
                /// Opens a file relative to this directory descriptor using `openat`.
                public borrowing func openFile(
                    _ path: String,
                    flags: Flags,
                    permissions: Permissions = .defaultFile
                ) throws(IO.Error) -> File {
                    let raw = path.withCString { cPath in
                        File.backend.openFile(
                            at: rawFd, cPath, flags: flags, permissions.rawValue)
                    }
                    if raw < 0 {
                        throw File.backend.lastError()
                    }
                    return File(raw: raw)
                }
            #endif

            /// Opens a subdirectory relative to this directory descriptor using `openat`.
            public borrowing func openDir(
                path: PathSpan,
                flags: Flags = [.readOnly, .directory, .closeOnExec]
            ) throws(IO.Error) -> Self {
                var dirFlags = flags
                dirFlags.insert([.readOnly, .directory, .closeOnExec])
                let file = try openFile(path: path, flags: dirFlags, permissions: .defaultDirectory)
                return Self(raw: file.release())
            }

            #if !Embedded
                /// Opens a subdirectory relative to this directory descriptor using `openat`.
                @inlinable
                public borrowing func openDir(
                    _ path: String,
                    flags: Flags = [.readOnly, .directory, .closeOnExec]
                ) throws(IO.Error) -> Self {
                    var dirFlags = flags
                    dirFlags.insert([.readOnly, .directory, .closeOnExec])
                    let file = try openFile(path, flags: dirFlags, permissions: .defaultDirectory)
                    return Self(raw: file.release())
                }
            #endif

            /// Reads an entire file relative to this directory into an Arena buffer.
            public borrowing func read(
                path: PathSpan,
                into arena: inout Arena
            ) throws(IO.Error) -> UnsafeBufferPointer<UInt8> {
                let file = try openFile(path: path, flags: .readOnly)
                return try file.readAll(into: &arena)
            }

            /// Reads an entire file relative to this directory into a `List<UInt8>`.
            public borrowing func read(
                path: PathSpan,
                into list: inout List<UInt8>
            ) throws(IO.Error) -> Int {
                let file = try openFile(path: path, flags: .readOnly)
                return try file.readAll(into: &list)
            }

            /// Writes all bytes into a file relative to this directory, creating or truncating it.
            public borrowing func write(
                path: PathSpan,
                bytes: ByteSpan
            ) throws(IO.Error) {
                let file = try openFile(path: path, flags: [.writeOnly, .create, .truncate])
                try file.writeAll(from: bytes)
            }

            #if !Embedded
                /// Reads an entire file relative to this directory as a UTF-8 `String`.
                public borrowing func read(_ path: String) throws(IO.Error) -> String {
                    let file = try openFile(path, flags: .readOnly)
                    return try file.readString()
                }

                /// Writes a UTF-8 string into a file relative to this directory, creating or truncating it.
                public borrowing func write(_ path: String, string: String) throws(IO.Error) {
                    let file = try openFile(path, flags: [.writeOnly, .create, .truncate])
                    try file.writeAll(from: string)
                }

                /// Writes raw bytes into a file relative to this directory, creating or truncating it.
                public borrowing func write(_ path: String, bytes: [UInt8]) throws(IO.Error) {
                    let file = try openFile(path, flags: [.writeOnly, .create, .truncate])
                    try file.writeAll(from: bytes)
                }
            #endif

            /// Closes the directory file descriptor immediately.
            public consuming func close() throws(IO.Error) {
                let fd = rawFd
                rawFd = -1
                if fd >= 0 {
                    if File.backend.close(fd) != 0 {
                        throw File.backend.lastError()
                    }
                }
            }

            /// Releases ownership of the raw descriptor without closing it.
            public consuming func release() -> Int32 {
                let fd = rawFd
                rawFd = -1
                return fd
            }

            deinit {
                if rawFd >= 0 {
                    _ = File.backend.close(rawFd)
                }
            }
        }
    }

    extension FS.Dir {
        /// A pull-based cursor over the child names of a directory.
        ///
        /// The pull counterpart of `FS.forEachDirectoryEntry`: the caller
        /// drives the loop, so a name can be inspected, copied or skipped
        /// without a Swift closure crossing the C backend boundary - and
        /// without the per-call heap closure context that crossing forces.
        /// The backend owns the scan state; this cursor owns the backend
        /// cursor and releases it on `close()` or deinit.
        ///
        /// Names are borrowed from an inline buffer owned by the cursor: a
        /// returned `StringSpan` is valid only until the next `next()` or
        /// `close()`. The lifetime dependence on `&self` makes the compiler
        /// reject any use that overlaps the next pull.
        ///
        /// ```swift
        /// var entries = try FS.Dir.Iterator(path: path)
        /// while let name = try entries.next() {
        ///     // name is valid here only
        /// }
        /// ```
        public struct Iterator: ~Copyable {
            internal var hooks: _ListDirHooks

            internal var cursor: UnsafeMutableRawPointer?

            /// Inline name buffer: 255 bytes plus the NUL terminator,
            /// matching POSIX `NAME_MAX`. A backend name that does not fit
            /// is an error, never a truncation.
            internal var name: InlineString<256>

            /// Opens a scan over the children of `path`.
            public init(path: PathSpan) throws(IO.Error) {
                let backend = FS.File.backend
                let hooks = _ListDirHooks(
                    next: backend.listDirNextHook,
                    close: backend.listDirCloseHook,
                    getErrno: backend.getErrnoHook,
                    context: backend.context,
                    platform: backend.platform,
                    owner: backend.owner
                )
                var cursor: UnsafeMutableRawPointer?
                path.withCString { cPath in
                    cursor = backend.listDirOpenHook(backend.context, cPath)
                }
                guard let cursor else { throw hooks.error() }
                self.hooks = hooks
                self.cursor = cursor
                self.name = InlineString()
            }

            /// The next child name, or nil at end of directory.
            @_lifetime(&self)
            public mutating func next() throws(IO.Error) -> StringSpan? {
                guard let cursor else { return nil }
                var rc: Int32 = -1
                let capacity = name.totalStorageBytes
                name.withMutableCString { cName in
                    rc = hooks.next(hooks.context, cursor, cName, capacity)
                }
                switch rc {
                case 1: return name.asStringSpan()
                case 0: return nil
                default: throw hooks.error()
                }
            }

            /// Closes the scan immediately, surfacing a backend close error.
            /// The cursor is also released on deinit; `close` just makes the
            /// outcome observable.
            public consuming func close() throws(IO.Error) {
                let cursor = self.cursor
                self.cursor = nil
                if let cursor {
                    let rc = hooks.close(hooks.context, cursor)
                    if rc != 0 { throw hooks.error() }
                }
            }

            deinit {
                if let cursor {
                    _ = hooks.close(hooks.context, cursor)
                }
            }
        }
    }

    /// Backend hooks captured when a directory scan is opened, so `next` and
    /// `close` keep addressing the backend that owns the cursor even if the
    /// ambient backend changes underneath. `owner` keeps that backend (and
    /// with it the cursor's storage) alive for the cursor's lifetime.
    @diagnose(
        ExistentialType, as: ignored,
        reason: "Type-erased owner handle retained so a cursor cannot outlive its backend")
    internal struct _ListDirHooks {
        var next: ListDirNextHook
        var close: ListDirCloseHook
        var getErrno: GetErrnoHook
        var context: UnsafeMutableRawPointer?

        var platform: IO.Platform

        var owner: AnyObject?

        func error() -> IO.Error {
            IO.Error.fromErrno(getErrno(context), platform: platform)
        }
    }
#endif
