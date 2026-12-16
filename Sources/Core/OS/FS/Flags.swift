#if FS
    // Sources/Core/OS/FileFlags.swift

    #if canImport(Darwin)
        import Darwin
    #elseif canImport(Glibc)
        import Glibc
    #elseif canImport(Musl)
        import Musl
    #else
        // Open-flag numerics live in FS.Flags.posixFlags(for:) as explicit
        // per-platform tables; only seek/flock fallbacks remain here.
        private let SEEK_SET: CInt = 0
        private let SEEK_CUR: CInt = 1
        private let SEEK_END: CInt = 2

        private let LOCK_SH: CInt = 1
        private let LOCK_EX: CInt = 2
        private let LOCK_NB: CInt = 4
        private let LOCK_UN: CInt = 8
    #endif

    extension FS {
        /// Canonical open(2) flag-bit tables, one per platform ABI. Single source
        /// of truth for both directions: FS.Flags.posixFlags(for:) encodes with
        /// these, VirtualIO.open decodes with these. Darwin and Linux share bit
        /// positions across different options (Darwin O_TRUNC (1024) is Linux
        /// O_APPEND (1024); Darwin O_EXCL (2048) is Linux O_NONBLOCK (2048);
        /// Darwin O_CREAT (512) is Linux O_TRUNC (512)), so no decoder may OR
        /// both tables together. Darwin numbers verified against <fcntl.h>.
        public struct OpenFlagBits: Sendable, Equatable {
            public var create: Int32
            public var exclusive: Int32
            public var truncate: Int32
            public var append: Int32
            public var nonBlocking: Int32
            public var closeOnExec: Int32
            public var sync: Int32
            public var directory: Int32

            public static let darwin = Self(
                create: 512, exclusive: 2_048, truncate: 1_024, append: 8,
                nonBlocking: 4, closeOnExec: 16_777_216, sync: 128, directory: 1_048_576)

            #if arch(arm64) || arch(arm)
                // ARM/AArch64 Linux defines O_DIRECTORY as 0o40000 (16_384);
                // 0o200000 (65_536) is O_DIRECT there and causes EINVAL.
                public static let linux = Self(
                    create: 64, exclusive: 128, truncate: 512, append: 1_024,
                    nonBlocking: 2_048, closeOnExec: 524_288, sync: 1_052_672, directory: 16_384)
            #else
                public static let linux = Self(
                    create: 64, exclusive: 128, truncate: 512, append: 1_024,
                    nonBlocking: 2_048, closeOnExec: 524_288, sync: 1_052_672, directory: 65_536)
            #endif

            public static func bits(for platform: IO.Platform) -> Self {
                switch platform {
                case .darwin: return .darwin
                // Freestanding firmware has no OS open(2); the Linux table is
                // the canonical encoding.
                case .linux, .freestanding: return .linux
                }
            }
        }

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
            /// Uses the host platform's constants (matching the ambient kernel ABI).
            public var posixFlags: Int32 {
                posixFlags(for: .current)
            }

            /// Translates these flags into the `open(2)` flags integer for the
            /// given target platform, using the canonical OpenFlagBits tables so
            /// the translation is host-independent. Callers opening through a
            /// backend must pass that backend's platform (or use
            /// IO.Backend.openFile, which does).
            public func posixFlags(for platform: IO.Platform) -> Int32 {
                let bits = OpenFlagBits.bits(for: platform)
                let raw = self.rawValue

                // Branchless access mode (bits 0..2)
                let accessMode: Int32 = (raw & 4) != 0 ? 2 : ((raw & 2) != 0 ? 1 : 0)

                // Branchless modifier expansion (bits 3..10)
                var flags = accessMode
                flags |= Int32((raw >> 3) & 1) * bits.create
                flags |= Int32((raw >> 4) & 1) * bits.truncate
                flags |= Int32((raw >> 5) & 1) * bits.append
                flags |= Int32((raw >> 6) & 1) * bits.exclusive
                flags |= Int32((raw >> 7) & 1) * bits.nonBlocking
                flags |= Int32((raw >> 8) & 1) * bits.closeOnExec
                flags |= Int32((raw >> 9) & 1) * bits.sync
                flags |= Int32((raw >> 10) & 1) * bits.directory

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
#endif
