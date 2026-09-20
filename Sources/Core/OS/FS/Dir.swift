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
            let fd = try File.open(path: path, flags: dirFlags)
            return Self(raw: fd.release())
        }

        #if !Embedded
            /// Opens a directory at the specified string path.
            public static func open(
                _ path: String,
                flags: Flags = [.readOnly, .directory, .closeOnExec]
            ) throws(IO.Error) -> Self {
                var dirFlags = flags
                dirFlags.insert([.readOnly, .directory, .closeOnExec])
                let raw = path.withCString { cPath in
                    File.backend.openFile(
                        cPath,
                        flags: dirFlags,
                        Permissions.defaultDirectory.rawValue
                    )
                }
                if raw < 0 {
                    throw File.backend.lastError()
                }
                return Self(raw: raw)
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
            let raw = path.withCString { cPath in
                File.backend.openFile(
                    at: rawFd,
                    cPath,
                    flags: dirFlags,
                    Permissions.defaultDirectory.rawValue
                )
            }
            if raw < 0 {
                throw File.backend.lastError()
            }
            return Self(raw: raw)
        }

        #if !Embedded
            /// Opens a subdirectory relative to this directory descriptor using `openat`.
            public borrowing func openDir(
                _ path: String,
                flags: Flags = [.readOnly, .directory, .closeOnExec]
            ) throws(IO.Error) -> Self {
                var dirFlags = flags
                dirFlags.insert([.readOnly, .directory, .closeOnExec])
                let raw = path.withCString { cPath in
                    File.backend.openFile(
                        at: rawFd,
                        cPath,
                        flags: dirFlags,
                        Permissions.defaultDirectory.rawValue
                    )
                }
                if raw < 0 {
                    throw File.backend.lastError()
                }
                return Self(raw: raw)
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
