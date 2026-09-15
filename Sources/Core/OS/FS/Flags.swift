// Sources/Core/OS/FileFlags.swift

#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#else
    private let O_RDONLY: CInt = 0
    private let O_WRONLY: CInt = 1
    private let O_RDWR: CInt = 2
    private let O_CREAT: CInt = 0o100
    private let O_EXCL: CInt = 0o200
    private let O_TRUNC: CInt = 0o1000
    private let O_APPEND: CInt = 0o2000
    private let O_NONBLOCK: CInt = 0o4000
    private let O_CLOEXEC: CInt = 0o2000000
    private let O_SYNC: CInt = 0o4010000
    private let O_DIRECTORY: CInt = 0o0200000

    private let SEEK_SET: CInt = 0
    private let SEEK_CUR: CInt = 1
    private let SEEK_END: CInt = 2

    private let LOCK_SH: CInt = 1
    private let LOCK_EX: CInt = 2
    private let LOCK_NB: CInt = 4
    private let LOCK_UN: CInt = 8
#endif

extension FS {
    /// Standard POSIX permission bits for newly created files.
    public struct Permissions: Sendable, BitwiseCopyable, Equatable, Hashable, ExpressibleByIntegerLiteral {
        public var rawValue: UInt32

        @inlinable
        public init(rawValue: UInt32) {
            self.rawValue = rawValue
        }

        @inlinable
        public init(integerLiteral value: UInt32) {
            self.rawValue = value
        }

        /// Standard permissions for regular files: read/write for owner, read for others (`0o644`).
        public static let defaultFile: Permissions = Self(rawValue: 0o644)

        /// Standard permissions for regular files (`defaultFile`).
        public static let defaultPermissions: Permissions = defaultFile

        /// Standard permissions for directories: rwx for owner, rx for others (`0o755`).
        public static let defaultDirectory: Permissions = Self(rawValue: 0o755)

        /// Read-only permissions (`0o444`).
        public static let readOnly: Permissions = Self(rawValue: 0o444)

        /// Full access permissions (`0o777`).
        public static let all: Permissions = Self(rawValue: 0o777)
    }

    /// Bitset options configuring how a file or descriptor is opened.
    public struct Flags: OptionSet, Sendable, Hashable {
        public let rawValue: UInt32

        @inlinable
        public init(rawValue: UInt32) {
            self.rawValue = rawValue
        }

        public static let readOnly = Self(rawValue: 1 << 0)
        public static let writeOnly = Self(rawValue: 1 << 1)
        public static let readWrite = Self(rawValue: 1 << 2)
        public static let create = Self(rawValue: 1 << 3)
        public static let truncate = Self(rawValue: 1 << 4)
        public static let append = Self(rawValue: 1 << 5)
        public static let exclusive = Self(rawValue: 1 << 6)
        public static let nonBlocking = Self(rawValue: 1 << 7)
        public static let closeOnExec = Self(rawValue: 1 << 8)
        public static let sync = Self(rawValue: 1 << 9)
        public static let directory = Self(rawValue: 1 << 10)

        /// Translates these flags into the platform POSIX `open(2)` flags integer.
        public var posixFlags: Int32 {
            var flags: Int32 = 0

            if contains(.readWrite) {
                flags |= O_RDWR
            } else if contains(.writeOnly) {
                flags |= O_WRONLY
            } else {
                flags |= O_RDONLY
            }

            if contains(.create) { flags |= O_CREAT }
            if contains(.truncate) { flags |= O_TRUNC }
            if contains(.append) { flags |= O_APPEND }
            if contains(.exclusive) { flags |= O_EXCL }
            if contains(.nonBlocking) { flags |= O_NONBLOCK }
            if contains(.closeOnExec) { flags |= O_CLOEXEC }
            if contains(.sync) { flags |= O_SYNC }
            if contains(.directory) { flags |= O_DIRECTORY }

            return flags
        }
    }

    /// Fluent builder configuration for opening files (Rust `std::fs::OpenOptions` parity).
    public struct Options: Sendable, Equatable, Hashable {
        public var readMode: Bool
        public var writeMode: Bool
        public var appendMode: Bool
        public var truncateMode: Bool
        public var createMode: Bool
        public var createNewMode: Bool
        public var nonBlockingMode: Bool
        public var closeOnExecMode: Bool
        public var syncMode: Bool
        public var permissions: Permissions

        @inlinable
        public init() {
            self.readMode = false
            self.writeMode = false
            self.appendMode = false
            self.truncateMode = false
            self.createMode = false
            self.createNewMode = false
            self.nonBlockingMode = false
            self.closeOnExecMode = true
            self.syncMode = false
            self.permissions = .defaultFile
        }

        /// Translates configuration into strongly-typed `Flags`.
        @inlinable
        public var flags: Flags {
            var f: Flags = []
            if readMode, writeMode || appendMode {
                f.insert(.readWrite)
            } else if writeMode || appendMode {
                f.insert(.writeOnly)
            } else {
                f.insert(.readOnly)
            }

            if appendMode { f.insert(.append) }
            if truncateMode { f.insert(.truncate) }
            if createMode || createNewMode { f.insert(.create) }
            if createNewMode { f.insert(.exclusive) }
            if nonBlockingMode { f.insert(.nonBlocking) }
            if closeOnExecMode { f.insert(.closeOnExec) }
            if syncMode { f.insert(.sync) }
            return f
        }

        @inlinable
        public static var readOnly: Self {
            Self().read()
        }

        @inlinable
        public static var readWrite: Self {
            Self().read().write()
        }

        @inlinable
        public static var writeOnly: Self {
            Self().write()
        }

        @inlinable
        public func read(_ enabled: Bool = true) -> Self {
            var copy = self
            copy.readMode = enabled
            return copy
        }

        @inlinable
        public func write(_ enabled: Bool = true) -> Self {
            var copy = self
            copy.writeMode = enabled
            return copy
        }

        @inlinable
        public func append(_ enabled: Bool = true) -> Self {
            var copy = self
            copy.appendMode = enabled
            return copy
        }

        @inlinable
        public func truncate(_ enabled: Bool = true) -> Self {
            var copy = self
            copy.truncateMode = enabled
            return copy
        }

        @inlinable
        public func create(_ enabled: Bool = true) -> Self {
            var copy = self
            copy.createMode = enabled
            return copy
        }

        @inlinable
        public func exclusive(_ enabled: Bool = true) -> Self {
            var copy = self
            copy.createNewMode = enabled
            return copy
        }

        /// Configures atomic creation of a new file, failing if the file already exists (`O_CREAT | O_EXCL`).
        /// Matches Rust `std::fs::OpenOptions::create_new`.
        @inlinable
        public func createNew(_ enabled: Bool = true) -> Self {
            var copy = self
            copy.createNewMode = enabled
            return copy
        }

        @inlinable
        public func nonBlocking(_ enabled: Bool = true) -> Self {
            var copy = self
            copy.nonBlockingMode = enabled
            return copy
        }

        @inlinable
        public func closeOnExec(_ enabled: Bool = true) -> Self {
            var copy = self
            copy.closeOnExecMode = enabled
            return copy
        }

        @inlinable
        public func sync(_ enabled: Bool = true) -> Self {
            var copy = self
            copy.syncMode = enabled
            return copy
        }

        @inlinable
        public func permissions(_ perm: Permissions) -> Self {
            var copy = self
            copy.permissions = perm
            return copy
        }

        /// Opens or creates the file at the specified path using this configuration.
        @inlinable
        public func open(path: PathSpan) throws(IO.Error) -> File {
            try File.open(path: path, options: self)
        }

        /// Opens or creates the file at the specified zero-copy `StringSpan` path.
        @inlinable
        public func open(path: StringSpan) throws(IO.Error) -> File {
            try File.open(path: PathSpan(path), options: self)
        }

        /// Opens or creates the file using a compile-time static string literal path.
        @inlinable
        public func open(path: StaticString) throws(IO.Error) -> File {
            try File.open(path: path, flags: flags, permissions: permissions)
        }

        #if !Embedded
            /// Opens or creates the file at the specified hosted String path.
            @inlinable
            public func open(path: String) throws(IO.Error) -> File {
                try File.open(path: path, options: self)
            }
        #endif
    }

    /// Positioning reference for descriptor seeks (POSIX `lseek(2)` `whence`).
    public enum SeekOrigin: Sendable, Equatable, Hashable {
        /// Seek relative to the beginning of the file.
        case start
        /// Seek relative to the current file offset.
        case current
        /// Seek relative to the end of the file.
        case end

        public var posixWhence: Int32 {
            switch self {
            case .start: return SEEK_SET
            case .current: return SEEK_CUR
            case .end: return SEEK_END
            }
        }
    }

    /// Advisory file locking operations (POSIX `flock(2)` / OFD locks).
    public struct LockOperation: OptionSet, Sendable, Hashable {
        public let rawValue: Int32

        @inlinable
        public init(rawValue: Int32) {
            self.rawValue = rawValue
        }

        /// Shared read lock.
        public static let shared = Self(rawValue: LOCK_SH)
        /// Exclusive write lock.
        public static let exclusive = Self(rawValue: LOCK_EX)
        /// Non-blocking attempt: fails with `IO.Error.wouldBlock` if already locked.
        public static let nonBlocking = Self(rawValue: LOCK_NB)
        /// Unlock existing lock.
        public static let unlock = Self(rawValue: LOCK_UN)
    }
}
