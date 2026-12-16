#if FS
    // Sources/Core/OS/FileMetadata.swift

    extension FS {
        /// The type classification of a filesystem node.
        public enum FileType: UInt8, Sendable, BitwiseCopyable, Equatable, Hashable {
            case regular
            case directory
            case pipe
            case characterDevice
            case blockDevice
            case socket
            case symlink
            case unknown

            /// Initializes a FileType from a POSIX `st_mode` value.
            @inlinable
            public init(mode: UInt32) {
                let fmt = mode & 0o170000  // S_IFMT
                switch fmt {
                case 0o100000: self = .regular  // S_IFREG
                case 0o040000: self = .directory  // S_IFDIR
                case 0o010000: self = .pipe  // S_IFIFO
                case 0o020000: self = .characterDevice  // S_IFCHR
                case 0o060000: self = .blockDevice  // S_IFBLK
                case 0o140000: self = .socket  // S_IFSOCK
                case 0o120000: self = .symlink  // S_IFLNK
                default: self = .unknown
                }
            }
        }

        /// Metadata and status information describing an open file or filesystem object.
        ///
        /// Direct zero-allocation analog to Rust's `std::fs::Metadata` and Apple's `FileStatus`.
        public struct Metadata: Sendable, BitwiseCopyable, Equatable {
            /// The size of the file in bytes. For pipes and special devices, this is typically 0.
            public let size: Int64

            /// The node type (regular file, directory, pipe, socket, device).
            public let fileType: FileType

            /// The standard POSIX permission bitmask.
            public let permissions: Permissions

            /// Last modification timestamp in nanoseconds since Unix epoch.
            public let modifiedNanos: Int64

            /// Device identifier (`st_dev`) of the filesystem containing this file.
            /// Compare for equality to detect same-volume atomic rename eligibility.
            /// `0` indicates an unknown or virtualized device (e.g. `VirtualIO` or mocks).
            public let device: UInt64

            /// Last modification timestamp as a `UnixMoment`.
            @inlinable
            public var modifiedTime: UnixMoment {
                UnixMoment(epochNanos: modifiedNanos)
            }

            @inlinable
            public init(
                size: Int64,
                fileType: FileType,
                permissions: Permissions,
                modifiedNanos: Int64,
                device: UInt64 = 0
            ) {
                self.size = size
                self.fileType = fileType
                self.permissions = permissions
                self.modifiedNanos = modifiedNanos
                self.device = device
            }

            /// Whether this node represents a regular file.
            @inlinable
            public var isFile: Bool {
                fileType == .regular
            }

            /// Whether this node represents a directory.
            @inlinable
            public var isDirectory: Bool {
                fileType == .directory
            }

            /// Whether this node represents a FIFO pipe.
            @inlinable
            public var isPipe: Bool {
                fileType == .pipe
            }

            /// Whether this node represents a character or block device.
            @inlinable
            public var isDevice: Bool {
                fileType == .characterDevice || fileType == .blockDevice
            }

            /// Whether this node represents a Unix domain socket.
            @inlinable
            public var isSocket: Bool {
                fileType == .socket
            }

            /// Whether this node represents a symbolic link.
            @inlinable
            public var isSymlink: Bool {
                fileType == .symlink
            }
        }
    }
#endif
