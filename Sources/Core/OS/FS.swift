// Sources/Core/OS/FS.swift

#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#endif

/// The `FS` namespace encapsulates filesystem entities, paths, directory handles,
/// open options, permissions, and atomic metadata operations.
///
/// Direct analog to Rust's `std::fs` and Odin's `core:os`.
public enum FS {
    // MARK: - Freestanding One-Shot Helpers

    /// Opens or creates a file at the specified path.
    @inlinable
    public static func open(
        path: PathSpan,
        flags: Flags = .readOnly,
        permissions: Permissions = .defaultFile
    ) throws(IO.Error) -> File {
        try File.open(path: path, flags: flags, permissions: permissions)
    }

    /// Opens or creates a file using fluent `FS.Options`.
    @inlinable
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
    @inlinable
    public static func read(
        from path: PathSpan,
        allocator: Allocator = .default
    ) throws(IO.Error) -> List<UInt8> {
        try File.read(from: path, allocator: allocator)
    }

    /// Writes raw `bytes` to the file at `path`, creating or truncating it atomically.
    @inlinable
    public static func write(
        to path: PathSpan,
        bytes: ByteSpan,
        permissions: Permissions = .defaultFile
    ) throws(IO.Error) {
        let fd = try File.create(path: path, permissions: permissions)
        try fd.writeAll(from: bytes)
    }

    /// Writes `contents` to the file at `path`, creating or truncating it atomically.
    @inlinable
    public static func write(
        to path: PathSpan,
        contents: borrowing List<UInt8>,
        permissions: Permissions = .defaultFile
    ) throws(IO.Error) {
        try File.write(to: path, contents: contents, permissions: permissions)
    }

    /// Writes `contents` string span to the file at `path`, creating or truncating it atomically.
    @inlinable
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
        @inlinable
        public static func open(
            _ path: String,
            flags: Flags = .readOnly,
            permissions: Permissions = .defaultFile
        ) throws(IO.Error) -> File {
            try File.open(path: path, flags: flags, permissions: permissions)
        }

        /// Opens a file at the specified hosted String path.
        @inlinable
        public static func open(
            path: String,
            flags: Flags = .readOnly,
            permissions: Permissions = .defaultFile
        ) throws(IO.Error) -> File {
            try File.open(path: path, flags: flags, permissions: permissions)
        }

        /// Opens a file at the specified hosted String path using fluent `FS.Options`.
        @inlinable
        public static func open(
            _ path: String,
            options: Options
        ) throws(IO.Error) -> File {
            try File.open(path: path, options: options)
        }

        /// Opens a file at the specified hosted String path using fluent `FS.Options`.
        @inlinable
        public static func open(
            path: String,
            options: Options
        ) throws(IO.Error) -> File {
            try File.open(path: path, options: options)
        }

        /// Reads the entire contents of a file at `path` into a byte array.
        @inlinable
        public static func read(from path: String) throws(IO.Error) -> [UInt8] {
            try File.read(from: path)
        }

        /// Reads the entire contents of a file at `path` into a UTF-8 String.
        @inlinable
        public static func readString(from path: String) throws(IO.Error) -> String {
            try File.readString(from: path)
        }

        /// Writes raw bytes to the file at `path`, creating or truncating it atomically.
        @inlinable
        public static func write(
            to path: String,
            bytes: ByteSpan,
            permissions: Permissions = .defaultFile
        ) throws(IO.Error) {
            let fd = try File.create(path: path, permissions: permissions)
            try fd.writeAll(from: bytes)
        }

        /// Writes a UTF-8 string to the file at `path`, creating or truncating it atomically.
        @inlinable
        public static func write(
            to path: String,
            contents: String,
            permissions: Permissions = .defaultFile
        ) throws(IO.Error) {
            try File.write(to: path, contents: contents, permissions: permissions)
        }

        /// Writes bytes to the file at `path`, creating or truncating it atomically.
        @inlinable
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
    #endif
}
