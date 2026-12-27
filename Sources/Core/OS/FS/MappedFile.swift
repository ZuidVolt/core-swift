#if FS && !Embedded
    // Sources/Core/OS/FS/MappedFile.swift

    #if canImport(Darwin)
        import Darwin
    #elseif canImport(Glibc)
        import Glibc
    #elseif canImport(Musl)
        import Musl
    #endif

    extension FS {
        /// A read-only memory-mapped view of a regular file (`mmap(2)` / `munmap(2)`).
        ///
        /// Ownership is unique (`~Copyable`): the mapping is automatically unmapped when
        /// the `MappedFile` goes out of scope (or earlier via `consume`).
        ///
        /// - Empty files (0 bytes) are handled safely without calling `mmap(2)` (which
        ///   fails with `EINVAL` on POSIX), exposing a 0-length `ByteSpan`.
        /// - Under `VirtualIO` or any non-host `IO.Backend`, falls back transparently to
        ///   reading the file into a heap buffer freed on `deinit`, keeping tests hermetic.
        public struct MappedFile: ~Copyable {
            private enum Backing {
                case empty
                case mmap
                case heapBuffer
            }

            private var base: UnsafeMutableRawPointer?
            public let count: Int
            private let backing: Backing

            /// Opens `path` read-only and maps its entire contents into memory.
            public static func open(at path: PathSpan) throws(IO.Error) -> Self {
                let file = try FS.File.open(path: path, flags: .readOnly)
                return try Self(file: file)
            }

            /// Opens `path` read-only and maps its entire contents into memory.
            public static func open(at path: String) throws(IO.Error) -> Self {
                let file = try FS.File.open(path: path, flags: .readOnly)
                return try Self(file: file)
            }

            /// Maps an already-open read-capable `FS.File` into memory.
            ///
            /// The kernel retains an internal reference to the underlying inode after
            /// `mmap(2)`, so `file` may be closed immediately after this initializer returns.
            public init(file: borrowing FS.File) throws(IO.Error) {
                let meta = try file.metadata()
                guard meta.isFile else {
                    throw meta.isDirectory ? .isDirectory : .invalidArgument
                }
                let size = Int(meta.size)
                guard size > 0 else {
                    self.base = nil
                    self.count = 0
                    self.backing = .empty
                    return
                }

                if Self.isHostBackend(FS.File.backend) {
                    #if canImport(Darwin)
                        let ptr = Darwin.mmap(nil, size, PROT_READ, MAP_PRIVATE, file.rawFd, 0)
                        let failed = (ptr == MAP_FAILED)
                    #elseif canImport(Glibc)
                        let ptr = Glibc.mmap(nil, size, PROT_READ, MAP_PRIVATE, file.rawFd, 0)
                        let failed = (ptr == MAP_FAILED)
                    #elseif canImport(Musl)
                        let ptr = Musl.mmap(nil, size, PROT_READ, MAP_PRIVATE, file.rawFd, 0)
                        let failed = (ptr == MAP_FAILED)
                    #else
                        let ptr: UnsafeMutableRawPointer? = nil
                        let failed = true
                    #endif
                    if failed || ptr == nil {
                        throw FS.File.backend.lastError()
                    }
                    self.base = ptr
                    self.count = size
                    self.backing = .mmap
                } else {
                    let buf = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 1)
                    var filled = 0
                    while filled < size {
                        let n = FS.File.backend.pread(
                            file.rawFd,
                            buf + filled,
                            size - filled,
                            Int64(filled)
                        )
                        if n == 0 { break }
                        if n < 0 {
                            let err = FS.File.backend.lastError()
                            if err == .interrupted { continue }
                            buf.deallocate()
                            throw err
                        }
                        filled += n
                    }
                    self.base = buf
                    self.count = filled
                    self.backing = .heapBuffer
                }
            }

            /// Whether the mapped file is empty (0 bytes).
            @inlinable
            public var isEmpty: Bool { count == 0 }

            /// Borrows the mapped bytes as a zero-copy `ByteSpan`.
            public var bytes: ByteSpan {
                @_lifetime(borrow self)
                get {
                    guard let base, !isEmpty else {
                        return ByteSpan()
                    }
                    let typed = base.assumingMemoryBound(to: UInt8.self)
                    let span = ByteSpan(Span<UInt8>(_unsafeStart: typed, count: count))
                    return _overrideLifetime(span, borrowing: self)
                }
            }

            /// Executes `body` with an `UnsafeRawBufferPointer` view of the mapped bytes.
            public func withUnsafeBytes<R, E: Error>(
                _ body: (UnsafeRawBufferPointer) throws(E) -> R
            ) throws(E) -> R {
                let raw = UnsafeRawBufferPointer(start: base, count: count)
                return try body(raw)
            }

            deinit {
                guard let base else { return }
                switch backing {
                case .empty:
                    break
                case .mmap:
                    #if canImport(Darwin)
                        _ = Darwin.munmap(base, count)
                    #elseif canImport(Glibc)
                        _ = Glibc.munmap(base, count)
                    #elseif canImport(Musl)
                        _ = Musl.munmap(base, count)
                    #endif
                case .heapBuffer:
                    base.deallocate()
                }
            }

            private static func isHostBackend(_ backend: IO.Backend) -> Bool {
                guard backend.context == nil else { return false }
                let currentOpen = unsafeBitCast(backend.openHook, to: UnsafeRawPointer.self)
                let defaultOpen = unsafeBitCast(hostOpen as OpenHook, to: UnsafeRawPointer.self)
                return currentOpen == defaultOpen
            }
        }
    }
#endif
