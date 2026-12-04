// Sources/Core/IO/File.swift

import CoreCxx

extension FS {
    /// A unique, move-only handle owning an operating system file descriptor.
    ///
    /// Models Rust's `OwnedFd` / Odin's `os.File` handle. Automatically and deterministically
    /// calls `close(rawFd)` in `deinit` upon exiting scope unless ownership is explicitly
    /// relinquished via `release()`.
    ///
    /// Backend-scope invariant: a `File` stores only its descriptor number, so every
    /// operation on it — including `deinit` — resolves the backend ambiently (`localBackend`
    /// inside a `withBackend` scope, else `defaultBackend`). A `File` must therefore never
    /// outlive the backend scope that created it; otherwise cleanup (and any later use)
    /// silently targets the wrong backend. Tests asserting backend-side cleanup (e.g.
    /// VirtualIO descriptor accounting) must run inside `withBackend`.
    @frozen
    public struct File: ~Copyable {
        public typealias Borrowed = FS.BorrowedFile
        public internal(set) var rawFd: Int32

        #if CORE_HAS_HOST_OS || (!CORE_FREESTANDING && !hasFeature(Embedded) && !Embedded && (canImport(Darwin) || (os(Linux) && (canImport(Glibc) || canImport(Musl)))))
            /// The default process-wide host POSIX I/O backend.
            ///
            /// Set once at boot before spawning concurrent tasks (same contract
            /// as `Allocator.default`); the async `withBackend` scope, not this
            /// global, isolates per-task backends.
            public static nonisolated(unsafe) var defaultBackend = IO.Backend(
                open: hostOpen,
                close: hostClose,
                read: hostRead,
                write: hostWrite,
                pread: hostPRead,
                pwrite: hostPWrite,
                seek: hostSeek,
                sync: hostSync,
                pipe: hostPipe,
                flock: hostLock,
                stat: hostStat,
                truncate: hostTruncate,
                duplicate: hostDuplicate,
                isNonBlocking: hostIsNonBlocking,
                setNonBlocking: hostSetNonBlocking,
                writev: hostWritev,
                readv: hostReadv
            )
        #else
            /// The default process-wide I/O backend. Starts unconfigured on embedded firmware.
            public static nonisolated(unsafe) var defaultBackend = IO.Backend(
                open: unconfiguredOpen,
                close: unconfiguredClose,
                read: unconfiguredRead,
                write: unconfiguredWrite,
                pread: unconfiguredPRead,
                pwrite: unconfiguredPWrite,
                seek: unconfiguredSeek,
                sync: unconfiguredSync,
                pipe: unconfiguredPipe,
                flock: unconfiguredLock,
                stat: unconfiguredStat,
                truncate: unconfiguredTruncate,
                duplicate: unconfiguredDuplicate,
                isNonBlocking: unconfiguredIsNonBlocking,
                setNonBlocking: unconfiguredSetNonBlocking,
                writev: unconfiguredWritev,
                readv: unconfiguredReadv
            )
        #endif

        #if !Embedded
            /// Task-local scoped I/O backend for concurrency isolation.
            @TaskLocal
            public static var localBackend: IO.Backend?
        #endif

        /// The active I/O backend.
        ///
        /// When executing within a `withBackend` scope, returns the scoped Task-local
        /// backend. Otherwise, returns the process-wide `defaultBackend`.
        @inlinable
        public static var backend: IO.Backend {
            get {
                #if !Embedded
                    if let local = localBackend {
                        return local
                    }
                #endif
                return defaultBackend
            }
            set {
                defaultBackend = newValue
            }
        }

        /// Temporarily installs a custom I/O backend for the duration of `body`, restoring
        /// the previous backend on exit. Enables deterministic mock I/O testing without filesystem side-effects.
        ///
        /// This override is Task-local: concurrent tasks each receive their own isolated backend
        /// without data races or clobbering other concurrent threads/tasks.
        ///
        /// Scope discipline: because `FS.File` values resolve their backend ambiently, every
        /// `File` created inside `body` must also be consumed or dropped inside `body`. A `File`
        /// that escapes the scope will `deinit`-close against whatever backend is ambient at
        /// that point — silently the wrong one when mixing backends (e.g. VirtualIO under test).
        @inlinable
        public static func withBackend<R, E: Error>(_ newBackend: IO.Backend, _ body: () throws(E) -> R) rethrows -> R {
            #if !Embedded
                return try $localBackend.withValue(newBackend) {
                    try body()
                }
            #else
                let previous = defaultBackend
                defaultBackend = newBackend
                defer { defaultBackend = previous }
                return try body()
            #endif
        }

        #if !Embedded
            /// Asynchronously installs a custom I/O backend for the duration of `body`, restoring
            /// the previous backend on exit. Also installs a matching `IO.Reactor.Driver` bound to the backend
            /// for async socket/reactor operations.
            @inlinable
            public static func withBackend<R, E: Error>(_ newBackend: IO.Backend, _ body: () async throws(E) -> R) async rethrows
                -> R {
                let driver = try? IO.Reactor.Driver(backend: newBackend)
                return try await $localBackend.withValue(newBackend) {
                    try await IO.Reactor.Driver.$current.withValue(driver) {
                        try await body()
                    }
                }
            }
        #endif

        // MARK: - Standard Streams

        /// Standard input (descriptor 0), borrowed immortally. Cannot be closed or consumed.
        public static var standardInput: FS.BorrowedFile {
            FS.BorrowedFile(immortalRaw: 0)
        }

        /// Standard output (descriptor 1), borrowed immortally. Cannot be closed or consumed.
        public static var standardOutput: FS.BorrowedFile {
            FS.BorrowedFile(immortalRaw: 1)
        }

        /// Standard error (descriptor 2), borrowed immortally. Cannot be closed or consumed.
        public static var standardError: FS.BorrowedFile {
            FS.BorrowedFile(immortalRaw: 2)
        }

        // MARK: - Initializers

        /// Adopts an existing raw file descriptor with ownership.
        public init(raw: Int32) {
            self.rawFd = raw
        }

        /// Opens or creates a file at the specified path using `Flags`.
        public static func open(
            path: PathSpan,
            flags: Flags = .readOnly,
            permissions: Permissions = .defaultFile
        ) throws(IO.Error) -> Self {
            let fd = path.withCString { cPath in
                let backend = Self.backend
                return backend.openFile(cPath, flags: flags, permissions.rawValue)
            }
            if fd < 0 {
                throw IO.Error.fromErrno()
            }
            return Self(raw: fd)
        }

        /// Opens or creates a file at the specified path using fluent `Options`.
        @inlinable
        public static func open(
            path: PathSpan,
            options: Options
        ) throws(IO.Error) -> Self {
            try open(path: path, flags: options.flags, permissions: options.permissions)
        }

        /// Opens or creates a file at the specified zero-copy `StringSpan` path using `Flags`.
        @inlinable
        public static func open(
            path: StringSpan,
            flags: Flags = .readOnly,
            permissions: Permissions = .defaultFile
        ) throws(IO.Error) -> Self {
            try open(path: PathSpan(path), flags: flags, permissions: permissions)
        }

        /// Opens or creates a file at the specified zero-copy `StringSpan` path using fluent `Options`.
        @inlinable
        public static func open(
            path: StringSpan,
            options: Options
        ) throws(IO.Error) -> Self {
            try open(path: PathSpan(path), options: options)
        }

        /// Opens or creates a file using an inline, null-terminated `PathBuffer`.
        public static func open<let C: Int>(
            path: PathBuffer<C>,
            flags: Flags = .readOnly,
            permissions: Permissions = .defaultFile
        ) throws(IO.Error) -> Self {
            let fd = path.withCString { cPath in
                let backend = Self.backend
                return backend.openFile(cPath, flags: flags, permissions.rawValue)
            }
            if fd < 0 {
                throw IO.Error.fromErrno()
            }
            return Self(raw: fd)
        }

        /// Opens or creates a file using a compile-time static string literal.
        @inlinable
        public static func open(
            path: StaticString,
            flags: Flags = .readOnly,
            permissions: Permissions = .defaultFile
        ) throws(IO.Error) -> Self {
            try path.withPathSpan { (span: PathSpan) throws(IO.Error) -> Self in
                try open(path: span, flags: flags, permissions: permissions)
            }
        }

        /// Shorthand to create or truncate a file for read-write access.
        @inlinable
        public static func create(
            path: PathSpan,
            permissions: Permissions = .defaultFile
        ) throws(IO.Error) -> Self {
            try open(path: path, flags: [.readWrite, .create, .truncate], permissions: permissions)
        }

        /// Shorthand to create or truncate a file using a zero-copy `StringSpan` path.
        @inlinable
        public static func create(
            path: StringSpan,
            permissions: Permissions = .defaultFile
        ) throws(IO.Error) -> Self {
            try create(path: PathSpan(path), permissions: permissions)
        }

        /// Shorthand to create or truncate a file using a compile-time static string literal.
        @inlinable
        public static func create(
            path: StaticString,
            permissions: Permissions = .defaultFile
        ) throws(IO.Error) -> Self {
            try open(path: path, flags: [.readWrite, .create, .truncate], permissions: permissions)
        }

        #if !Embedded
            /// Opens or creates a file at the specified hosted String path.
            public static func open(
                path: String,
                flags: Flags = .readOnly,
                permissions: Permissions = .defaultFile
            ) throws(IO.Error) -> Self {
                let fd = path.withCString { cPath in
                    let backend = Self.backend
                    return backend.openFile(cPath, flags: flags, permissions.rawValue)
                }
                if fd < 0 {
                    throw IO.Error.fromErrno()
                }
                return Self(raw: fd)
            }

            /// Opens or creates a file at the specified hosted String path with fluent `Options`.
            @inlinable
            public static func open(
                path: String,
                options: Options
            ) throws(IO.Error) -> Self {
                try open(path: path, flags: options.flags, permissions: options.permissions)
            }

            /// Shorthand to create or truncate a file at a hosted String path.
            @inlinable
            public static func create(
                path: String,
                permissions: Permissions = .defaultFile
            ) throws(IO.Error) -> Self {
                try open(path: path, flags: [.readWrite, .create, .truncate], permissions: permissions)
            }

            /// Opens a file, executes `body`, and guarantees that the descriptor is closed
            /// upon scope exit regardless of whether errors were thrown.
            @inlinable
            @diagnose(UntypedThrows, as: ignored, reason: "Opens the file itself and can fail; not body-errors-only")
            public static func withOpen<R>(
                path: String,
                flags: Flags = .readOnly,
                permissions: Permissions = .defaultFile,
                _ body: (inout Self) throws -> R
            ) throws -> R {
                var fd = try open(path: path, flags: flags, permissions: permissions)
                return try body(&fd)
            }
        #endif

        /// Opens a file, executes `body`, and guarantees that the descriptor is closed
        /// upon scope exit regardless of whether errors were thrown.
        @inlinable
        @diagnose(UntypedThrows, as: ignored, reason: "Opens the file itself and can fail; not body-errors-only")
        public static func withOpen<R>(
            path: PathSpan,
            flags: Flags = .readOnly,
            permissions: Permissions = .defaultFile,
            _ body: (inout Self) throws -> R
        ) throws -> R {
            var fd = try open(path: path, flags: flags, permissions: permissions)
            return try body(&fd)
        }

        /// Opens a file using a zero-copy `StringSpan` path, executes `body`, and guarantees that the descriptor is closed
        /// upon scope exit regardless of whether errors were thrown.
        @inlinable
        @diagnose(UntypedThrows, as: ignored, reason: "Opens the file itself and can fail; not body-errors-only")
        public static func withOpen<R>(
            path: StringSpan,
            flags: Flags = .readOnly,
            permissions: Permissions = .defaultFile,
            _ body: (inout Self) throws -> R
        ) throws -> R {
            var fd = try open(path: PathSpan(path), flags: flags, permissions: permissions)
            return try body(&fd)
        }

        // MARK: - Static One-Shot Read / Write Shorthands

        /// Reads all bytes from the file at `path` into an owned `List<UInt8>` using `allocator`.
        @inlinable
        public static func read(
            from path: PathSpan,
            allocator: Allocator = .default
        ) throws(IO.Error) -> List<UInt8> {
            let fd = try open(path: path, flags: .readOnly)
            return try fd.readAll(allocator: allocator)
        }

        /// Reads all bytes from the file at `path` into an owned `List<UInt8>` using `allocator`.
        @inlinable
        public static func read(
            from path: StaticString,
            allocator: Allocator = .default
        ) throws(IO.Error) -> List<UInt8> {
            let fd = try open(path: path, flags: .readOnly)
            return try fd.readAll(allocator: allocator)
        }

        /// Reads all bytes from the file at `path` into an owned `List<UInt8>` using `allocator`.
        @inlinable
        public static func read(
            from path: StringSpan,
            allocator: Allocator = .default
        ) throws(IO.Error) -> List<UInt8> {
            try read(from: PathSpan(path), allocator: allocator)
        }

        /// Writes all `contents` to the file at `path`, creating or truncating it.
        @inlinable
        public static func write(
            to path: PathSpan,
            contents: borrowing List<UInt8>,
            permissions: Permissions = .defaultFile
        ) throws(IO.Error) {
            let fd = try create(path: path, permissions: permissions)
            try fd.writeAll(from: contents)
        }

        /// Writes UTF-8 `contents` to the file at `path`, creating or truncating it.
        @inlinable
        public static func write(
            to path: PathSpan,
            contents: StringSpan,
            permissions: Permissions = .defaultFile
        ) throws(IO.Error) {
            let fd = try create(path: path, permissions: permissions)
            try fd.writeAll(from: contents)
        }

        /// Writes all `contents` to the file at `path`, creating or truncating it.
        @inlinable
        public static func write(
            to path: StaticString,
            contents: StaticString,
            permissions: Permissions = .defaultFile
        ) throws(IO.Error) {
            let fd = try create(path: path, permissions: permissions)
            try fd.writeAll(from: contents)
        }

        /// Writes all `contents` to the file at `path`, creating or truncating it.
        @inlinable
        public static func write(
            to path: StaticString,
            contents: borrowing List<UInt8>,
            permissions: Permissions = .defaultFile
        ) throws(IO.Error) {
            let fd = try create(path: path, permissions: permissions)
            try fd.writeAll(from: contents)
        }

        /// Writes all UTF-8 `contents` to the file at `path`, creating or truncating it.
        @inlinable
        public static func write(
            to path: StringSpan,
            contents: StringSpan,
            permissions: Permissions = .defaultFile
        ) throws(IO.Error) {
            let fd = try create(path: PathSpan(path), permissions: permissions)
            try fd.writeAll(from: contents)
        }

        /// Writes all `contents` to the file at `path`, creating or truncating it.
        @inlinable
        public static func write(
            to path: StringSpan,
            contents: borrowing List<UInt8>,
            permissions: Permissions = .defaultFile
        ) throws(IO.Error) {
            let fd = try create(path: PathSpan(path), permissions: permissions)
            try fd.writeAll(from: contents)
        }

        /// Writes all `contents` to the file at `path`, creating or truncating it.
        @inlinable
        public static func write(
            to path: StringSpan,
            contents: StaticString,
            permissions: Permissions = .defaultFile
        ) throws(IO.Error) {
            let fd = try create(path: PathSpan(path), permissions: permissions)
            try fd.writeAll(from: contents)
        }

        #if !Embedded
            /// Reads all bytes from the file at `path` into a Swift standard `[UInt8]` array.
            @inlinable
            @diagnose(ReturnTypeImplicitCopy, as: ignored, reason: "Cold-path scripting API returning owned bytes")
            public static func read(from path: String) throws(IO.Error) -> [UInt8] {
                let fd = try open(path: path, flags: .readOnly)
                return try fd.readAll()
            }

            /// Reads all bytes from the file at `path` into an owned `List<UInt8>` using `allocator`.
            @inlinable
            public static func read(
                from path: String,
                allocator: Allocator = .default
            ) throws(IO.Error) -> List<UInt8> {
                let fd = try open(path: path, flags: .readOnly)
                return try fd.readAll(allocator: allocator)
            }

            /// Reads the file at `path` entirely as a UTF-8 `String`.
            @inlinable
            public static func readString(from path: String) throws(IO.Error) -> String {
                let fd = try open(path: path, flags: .readOnly)
                return try fd.readString()
            }

            /// Reads the file at `path` entirely as a UTF-8 `String`.
            @inlinable
            public static func readString(from path: StaticString) throws(IO.Error) -> String {
                let fd = try open(path: path, flags: .readOnly)
                return try fd.readString()
            }

            /// Writes a `String` to the file at `path`, creating or truncating it.
            @inlinable
            public static func write(
                to path: String,
                contents: String,
                permissions: Permissions = .defaultFile
            ) throws(IO.Error) {
                let fd = try create(path: path, permissions: permissions)
                try fd.writeAll(from: contents)
            }

            /// Writes an array of bytes to the file at `path`, creating or truncating it.
            @inlinable
            public static func write(
                to path: String,
                contents: [UInt8],
                permissions: Permissions = .defaultFile
            ) throws(IO.Error) {
                let fd = try create(path: path, permissions: permissions)
                try fd.writeAll(from: contents)
            }

            /// Writes a `List<UInt8>` to the file at `path`, creating or truncating it.
            @inlinable
            public static func write(
                to path: String,
                contents: borrowing List<UInt8>,
                permissions: Permissions = .defaultFile
            ) throws(IO.Error) {
                let fd = try create(path: path, permissions: permissions)
                try fd.writeAll(from: contents)
            }

            /// Writes a `String` to the file at `path`, creating or truncating it.
            @inlinable
            public static func write(
                to path: StringSpan,
                contents: String,
                permissions: Permissions = .defaultFile
            ) throws(IO.Error) {
                let fd = try create(path: PathSpan(path), permissions: permissions)
                try fd.writeAll(from: contents)
            }

            /// Writes an array of bytes to the file at `path`, creating or truncating it.
            @inlinable
            public static func write(
                to path: StringSpan,
                contents: [UInt8],
                permissions: Permissions = .defaultFile
            ) throws(IO.Error) {
                let fd = try create(path: PathSpan(path), permissions: permissions)
                try fd.writeAll(from: contents)
            }
        #endif

        // MARK: - Lifecycle & Ownership

        /// Lends a borrow-checked, non-escapable view (`FS.BorrowedFile`) over this descriptor.
        @inlinable
        @_lifetime(borrow self)
        public func asBorrowed() -> FS.BorrowedFile {
            FS.BorrowedFile(self)
        }

        /// Relinquishes ownership of the descriptor without closing it.
        @inlinable
        public consuming func release() -> Int32 {
            let fd = rawFd
            discard self
            return fd
        }

        /// Explicitly closes the file descriptor ahead of scope exit.
        public consuming func close() throws(IO.Error) {
            let fd = rawFd
            discard self
            if Self.backend.close(fd) != 0 {
                throw IO.Error.fromErrno()
            }
        }

        deinit {
            if rawFd >= 0 {
                _ = Self.backend.close(rawFd)
            }
        }

        // MARK: - Core Span I/O

        /// Reads up to `buffer.count` bytes into the provided mutable byte span.
        @inlinable
        public func read(into buffer: inout MutableByteSpan) throws(IO.Error) -> Int {
            try asBorrowed().read(into: &buffer)
        }

        /// Hot-path non-throwing read returning a `Result<Int, IO.Error>`.
        @inlinable
        public func tryRead(into buffer: inout MutableByteSpan) -> Result<Int, IO.Error> {
            asBorrowed().tryRead(into: &buffer)
        }

        /// Writes bytes from `buffer` to the descriptor.
        @inlinable
        public func write(from buffer: ByteSpan) throws(IO.Error) -> Int {
            try asBorrowed().write(from: buffer)
        }

        /// Hot-path non-throwing write returning a `Result<Int, IO.Error>`.
        @inlinable
        public func tryWrite(from buffer: ByteSpan) -> Result<Int, IO.Error> {
            asBorrowed().tryWrite(from: buffer)
        }

        /// Writes all bytes from `buffer`, looping until the entire slice is transmitted.
        @inlinable
        public func writeAll(from buffer: ByteSpan) throws(IO.Error) {
            try asBorrowed().writeAll(from: buffer)
        }

        /// Reads up to `buffer.count` bytes at `offset` without mutating the file pointer.
        @inlinable
        public func pread(into buffer: inout MutableByteSpan, offset: Int64) throws(IO.Error) -> Int {
            try asBorrowed().pread(into: &buffer, offset: offset)
        }

        /// Writes bytes from `buffer` at `offset` without mutating the file pointer.
        @inlinable
        public func pwrite(from buffer: ByteSpan, offset: Int64) throws(IO.Error) -> Int {
            try asBorrowed().pwrite(from: buffer, offset: offset)
        }

        /// Reads exact bytes until `buffer` is completely filled.
        @inlinable
        public func readExact(into buffer: inout MutableByteSpan) throws(IO.Error) {
            try asBorrowed().readExact(into: &buffer)
        }

        // MARK: - Kernel Metadata & Manipulation

        /// Queries kernel metadata for this descriptor (size, file type, permissions, mtime).
        @inlinable
        public func metadata() throws(IO.Error) -> Metadata {
            try asBorrowed().metadata()
        }

        /// Truncates or extends the file to the specified size in bytes.
        @inlinable
        public func truncate(to size: Int64) throws(IO.Error) {
            try asBorrowed().truncate(to: size)
        }

        /// Duplicates this file descriptor with close-on-exec (`F_DUPFD_CLOEXEC`),
        /// returning a new owning `File` sharing the open file description and offset.
        @inlinable
        public func duplicate() throws(IO.Error) -> Self {
            try asBorrowed().duplicate()
        }

        /// Whether non-blocking I/O (`O_NONBLOCK`) is enabled on this descriptor.
        @inlinable
        public var isNonBlocking: Bool {
            get throws(IO.Error) {
                try asBorrowed().isNonBlocking
            }
        }

        /// Enables or disables non-blocking I/O mode at runtime via `fcntl`.
        @inlinable
        public func setNonBlocking(_ enable: Bool) throws(IO.Error) {
            try asBorrowed().setNonBlocking(enable)
        }

        // MARK: - Direct Raw Buffer Pointer Overloads

        /// Reads up to `buffer.count` bytes directly into an `UnsafeMutableRawBufferPointer`.
        @inlinable
        public func read(into buffer: UnsafeMutableRawBufferPointer) throws(IO.Error) -> Int {
            try asBorrowed().read(into: buffer)
        }

        /// Reads exact bytes until `buffer` is completely filled.
        @inlinable
        public func readExact(into buffer: UnsafeMutableRawBufferPointer) throws(IO.Error) {
            try asBorrowed().readExact(into: buffer)
        }

        /// Writes bytes directly from an `UnsafeRawBufferPointer`.
        @inlinable
        public func write(from buffer: UnsafeRawBufferPointer) throws(IO.Error) -> Int {
            try asBorrowed().write(from: buffer)
        }

        /// Writes all bytes directly from an `UnsafeRawBufferPointer`.
        @inlinable
        public func writeAll(from buffer: UnsafeRawBufferPointer) throws(IO.Error) {
            try asBorrowed().writeAll(from: buffer)
        }

        // MARK: - List<UInt8> Overloads

        /// Reads up to `maxBytes` from this descriptor and appends them to `list`.
        @inlinable
        public func read(into list: inout List<UInt8>, maxBytes: Int) throws(IO.Error) -> Int {
            try asBorrowed().read(into: &list, maxBytes: maxBytes)
        }

        /// Reads exact bytes until `count` bytes have been appended to `list`.
        @inlinable
        public func readExact(into list: inout List<UInt8>, count: Int) throws(IO.Error) {
            try asBorrowed().readExact(into: &list, count: count)
        }

        /// Writes bytes directly from a `List<UInt8>`.
        @inlinable
        public func write(from list: borrowing List<UInt8>) throws(IO.Error) -> Int {
            try asBorrowed().write(from: list)
        }

        /// Writes all bytes directly from a `List<UInt8>`.
        @inlinable
        public func writeAll(from list: borrowing List<UInt8>) throws(IO.Error) {
            try asBorrowed().writeAll(from: list)
        }

        /// Reads up to `maxBytes` at `offset` without moving the descriptor offset, appending to `list`.
        @inlinable
        public func pread(into list: inout List<UInt8>, maxBytes: Int, offset: Int64) throws(IO.Error) -> Int {
            try asBorrowed().pread(into: &list, maxBytes: maxBytes, offset: offset)
        }

        /// Positional write of bytes from `list` at `offset` without moving the file offset.
        @inlinable
        public func pwrite(from list: borrowing List<UInt8>, offset: Int64) throws(IO.Error) -> Int {
            try asBorrowed().pwrite(from: list, offset: offset)
        }

        // MARK: - StaticString Overloads

        /// Writes bytes directly from a `StaticString` (zero dynamic allocation).
        @inlinable
        public func write(from string: StaticString) throws(IO.Error) -> Int {
            try asBorrowed().write(from: string)
        }

        /// Writes all bytes directly from a `StaticString` (zero dynamic allocation).
        @inlinable
        public func writeAll(from string: StaticString) throws(IO.Error) {
            try asBorrowed().writeAll(from: string)
        }

        /// Positional write of bytes from a `StaticString` at `offset` without moving the file offset.
        @inlinable
        public func pwrite(from string: StaticString, offset: Int64) throws(IO.Error) -> Int {
            try asBorrowed().pwrite(from: string, offset: offset)
        }

        // MARK: - StringSpan Overloads

        /// Writes UTF-8 bytes directly from a zero-copy `StringSpan`.
        @inlinable
        public func write(from span: StringSpan) throws(IO.Error) -> Int {
            try asBorrowed().write(from: span)
        }

        /// Writes all UTF-8 bytes from a zero-copy `StringSpan`.
        @inlinable
        public func writeAll(from span: StringSpan) throws(IO.Error) {
            try asBorrowed().writeAll(from: span)
        }

        /// Positional write of UTF-8 bytes from a zero-copy `StringSpan` at `offset` without moving the file offset.
        @inlinable
        public func pwrite(from span: StringSpan, offset: Int64) throws(IO.Error) -> Int {
            try asBorrowed().pwrite(from: span, offset: offset)
        }

        /// Reads the entire remaining file contents into an explicit linear `Arena`, borrowing as a validated UTF-8 `StringSpan`.
        @inlinable
        @diagnose(UntypedThrows, as: ignored, reason: "Throws its own IO errors in addition to the body's; cannot unify into one typed throws")
        public func readStringSpan<R>(into arena: inout Arena, _ body: (StringSpan) throws -> R) throws -> R {
            try asBorrowed().readStringSpan(into: &arena, body)
        }

        #if !Embedded
            // MARK: - Hosted Array, String & Outcome Conveniences

            /// Reads up to `array.count` bytes directly into an array.
            @inlinable
            public func read(into array: inout [UInt8]) throws(IO.Error) -> Int {
                try asBorrowed().read(into: &array)
            }

            /// Reads exact bytes until `array` is completely filled.
            @inlinable
            public func readExact(into array: inout [UInt8]) throws(IO.Error) {
                try asBorrowed().readExact(into: &array)
            }

            /// Writes bytes directly from an array.
            @inlinable
            public func write(from array: [UInt8]) throws(IO.Error) -> Int {
                try asBorrowed().write(from: array)
            }

            /// Writes all bytes directly from an array.
            @inlinable
            public func writeAll(from array: [UInt8]) throws(IO.Error) {
                try asBorrowed().writeAll(from: array)
            }

            /// Writes bytes directly from a hosted `String`.
            @inlinable
            public func write(from string: String) throws(IO.Error) -> Int {
                try asBorrowed().write(from: string)
            }

            /// Writes all bytes directly from a hosted `String`.
            @inlinable
            public func writeAll(from string: String) throws(IO.Error) {
                try asBorrowed().writeAll(from: string)
            }

            /// Reads up to `array.count` bytes at `offset` directly into an array without modifying the file offset.
            @inlinable
            public func pread(into array: inout [UInt8], offset: Int64) throws(IO.Error) -> Int {
                try asBorrowed().pread(into: &array, offset: offset)
            }

            /// Writes bytes directly from an array at `offset` without modifying the file offset.
            @inlinable
            public func pwrite(from array: [UInt8], offset: Int64) throws(IO.Error) -> Int {
                try asBorrowed().pwrite(from: array, offset: offset)
            }

            /// Writes bytes directly from a hosted `String` at `offset` without modifying the file offset.
            @inlinable
            public func pwrite(from string: String, offset: Int64) throws(IO.Error) -> Int {
                try asBorrowed().pwrite(from: string, offset: offset)
            }

            /// Reads all remaining bytes directly into a Swift standard `[UInt8]` array.
            @inlinable
            @diagnose(ReturnTypeImplicitCopy, as: ignored, reason: "Cold-path scripting API returning owned bytes")
            public func readAll() throws(IO.Error) -> [UInt8] {
                try asBorrowed().readAll()
            }

            /// Vectored write of an arbitrary list of raw buffer pointers using atomic kernel `writev(2)` via `IO.Backend`.
            @inlinable
            public func writev(_ buffers: [UnsafeRawBufferPointer]) throws(IO.Error) -> Int {
                try asBorrowed().writev(buffers)
            }

            // MARK: - Fault-Tolerant Outcome Variants

            /// Reads into `buffer`, returning an `Outcome` containing bytes read alongside any fault.
            @inlinable
            public func readOutcome(into buffer: inout MutableByteSpan) -> Outcome<Int, IO.Error> {
                asBorrowed().readOutcome(into: &buffer)
            }

            /// Reads exact bytes into `buffer`, returning an `Outcome` containing partial bytes read
            /// alongside any fatal error (e.g. `.brokenPipe`, `.wouldBlock`), preserving partial data.
            @inlinable
            public func readExactOutcome(into buffer: inout MutableByteSpan) -> Outcome<Int, IO.Error> {
                asBorrowed().readExactOutcome(into: &buffer)
            }

            /// Reads into `list`, returning an `Outcome` containing bytes read alongside any fault.
            @inlinable
            public func readOutcome(into list: inout List<UInt8>, maxBytes: Int) -> Outcome<Int, IO.Error> {
                asBorrowed().readOutcome(into: &list, maxBytes: maxBytes)
            }

            /// Reads exact bytes into `list`, returning an `Outcome` containing partial bytes read
            /// alongside any fatal error (e.g. `.brokenPipe`, `.wouldBlock`), preserving partial data in `list`.
            @inlinable
            public func readExactOutcome(into list: inout List<UInt8>, count: Int) -> Outcome<Int, IO.Error> {
                asBorrowed().readExactOutcome(into: &list, count: count)
            }

            /// Reads into `array`, returning an `Outcome` containing bytes read alongside any fault.
            @inlinable
            public func readOutcome(into array: inout [UInt8]) -> Outcome<Int, IO.Error> {
                asBorrowed().readOutcome(into: &array)
            }

            /// Reads exact bytes into `array`, returning an `Outcome` containing partial bytes read
            /// alongside any fatal error.
            @inlinable
            public func readExactOutcome(into array: inout [UInt8]) -> Outcome<Int, IO.Error> {
                asBorrowed().readExactOutcome(into: &array)
            }
        #endif

        // MARK: - Vectored I/O (readv / writev)

        /// Vectored write of two byte spans using atomic kernel `writev(2)` routed through `IO.Backend`.
        @inlinable
        public func writev(_ b1: ByteSpan, _ b2: ByteSpan) throws(IO.Error) -> Int {
            try asBorrowed().writev(b1, b2)
        }

        /// Vectored write of three byte spans using atomic kernel `writev(2)` routed through `IO.Backend`.
        @inlinable
        public func writev(_ b1: ByteSpan, _ b2: ByteSpan, _ b3: ByteSpan) throws(IO.Error) -> Int {
            try asBorrowed().writev(b1, b2, b3)
        }

        /// Vectored write of four byte spans using atomic kernel `writev(2)` routed through `IO.Backend`.
        @inlinable
        public func writev(_ b1: ByteSpan, _ b2: ByteSpan, _ b3: ByteSpan, _ b4: ByteSpan) throws(IO.Error) -> Int {
            try asBorrowed().writev(b1, b2, b3, b4)
        }

        /// Vectored read into two mutable byte spans using atomic kernel `readv(2)` routed through `IO.Backend`.
        @inlinable
        public func readv(into b1: inout MutableByteSpan, _ b2: inout MutableByteSpan) throws(IO.Error) -> Int {
            try asBorrowed().readv(into: &b1, &b2)
        }

        /// Vectored read into three mutable byte spans using atomic kernel `readv(2)` routed through `IO.Backend`.
        @inlinable
        public func readv(into b1: inout MutableByteSpan, _ b2: inout MutableByteSpan, _ b3: inout MutableByteSpan)
            throws(IO.Error) -> Int {
            try asBorrowed().readv(into: &b1, &b2, &b3)
        }

        // MARK: - Whole-Buffer Convenience Suite

        /// Reads all remaining bytes into an owned `List<UInt8>` using any procedural `Allocator`.
        @inlinable
        public func readAll(allocator: Allocator = .default) throws(IO.Error) -> List<UInt8> {
            try asBorrowed().readAll(allocator: allocator)
        }

        /// Reads the entire remaining file contents into an explicit linear `Arena`.
        @inlinable
        public func readAll(into arena: inout Arena) throws(IO.Error) -> UnsafeBufferPointer<UInt8> {
            try asBorrowed().readAll(into: &arena)
        }

        /// Reads the entire remaining file contents into an explicit linear `Arena`,
        /// borrowing the resulting bytes as a zero-copy `ByteSpan` inside `body`.
        @inlinable
        @diagnose(UntypedThrows, as: ignored, reason: "Throws its own IO errors in addition to the body's; cannot unify into one typed throws")
        public func readAll<R>(into arena: inout Arena, _ body: (ByteSpan) throws -> R) throws -> R {
            try asBorrowed().readAll(into: &arena, body)
        }

        /// Reads all remaining file contents into an existing `List<UInt8>`.
        @inlinable
        public func readAll(into list: inout List<UInt8>) throws(IO.Error) -> Int {
            try asBorrowed().readAll(into: &list)
        }

        /// Reads remaining file contents into a bounded stack/inline buffer up to its capacity.
        @inlinable
        public func readAll<let Capacity: Int>(into buf: inout InlineByteBuffer<Capacity>) throws(IO.Error) -> Int {
            try asBorrowed().readAll(into: &buf)
        }

        #if !Embedded
            /// Reads the entire remaining contents of this file descriptor as a UTF-8 `String`.
            @inlinable
            public func readString() throws(IO.Error) -> String {
                try asBorrowed().readString()
            }
        #endif

        // MARK: - Seeking, Syncing, Locking

        /// Repositions the file offset for subsequent sequential reads and writes.
        @inlinable
        public func seek(offset: Int64, whence: SeekOrigin = .start) throws(IO.Error) -> Int64 {
            try asBorrowed().seek(offset: offset, whence: whence)
        }

        /// The current byte offset within the file (`stream_position` in Rust, `offsetInFile` in Foundation).
        @inlinable
        public var position: Int64 {
            get throws(IO.Error) {
                try asBorrowed().position
            }
        }

        /// Repositions the file read/write offset to the beginning of the file (offset 0).
        ///
        /// Matches Rust `std::io::Seek::rewind` and Foundation's `fileHandle.seek(toOffset: 0)`.
        @discardableResult
        @inlinable
        public func rewind() throws(IO.Error) -> Int64 {
            try asBorrowed().rewind()
        }

        /// Repositions the file read/write offset to the end of the file.
        ///
        /// Matches Foundation's `fileHandle.seekToEnd()` and Rust's `file.seek(SeekFrom::End(0))`.
        @discardableResult
        @inlinable
        public func seekToEnd() throws(IO.Error) -> Int64 {
            try asBorrowed().seekToEnd()
        }

        /// Repositions the file read/write offset to a specific byte position from the beginning.
        ///
        /// Symmetrical parity alias for Apple Foundation's `fileHandle.seek(toOffset:)`.
        @discardableResult
        @inlinable
        public func seek(toOffset offset: Int64) throws(IO.Error) -> Int64 {
            try asBorrowed().seek(toOffset: offset)
        }

        /// Barrier-synchronizes file data to persistent storage.
        @inlinable
        public func sync() throws(IO.Error) {
            try asBorrowed().sync()
        }

        /// Applies an advisory file lock, returning a move-only RAII guard.
        @inlinable
        @_lifetime(borrow self)
        public func lock(operation: Lock.Operation) throws(IO.Error) -> Lock {
            if Self.backend.flock(rawFd, operation.rawValue) != 0 {
                throw IO.Error.fromErrno()
            }
            return Lock(self)
        }

        /// Executes `body` while holding an advisory file lock, automatically unlocking on exit.
        @inlinable
        @diagnose(UntypedThrows, as: ignored, reason: "Lock acquisition itself can fail; cannot unify lock errors with body errors")
        public func withLock<R>(operation: Lock.Operation, _ body: () throws -> R) throws -> R {
            try asBorrowed().withLock(operation: operation, body)
        }
    }
}
