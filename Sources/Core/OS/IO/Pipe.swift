#if FS
    // Sources/Core/OS/Pipe.swift

    extension IO {
        /// A move-only pair of connected descriptors for unidirectional communication.
        ///
        /// Models an operating system pipe where data written to `writeEnd` can be read from `readEnd`.
        @frozen
        public struct Pipe: ~Copyable {
            public var readEnd: FS.File
            public var writeEnd: FS.File

            @inlinable
            public init(read: consuming FS.File, write: consuming FS.File) {
                self.readEnd = read
                self.writeEnd = write
            }

            /// Creates a new operating system pipe.
            ///
            /// Always configures both ends with `O_CLOEXEC` to prevent descriptor leaks across child process spawns.
            /// If `nonBlocking` is true, also applies `O_NONBLOCK` for event loop / reactor integration.
            public static func make(nonBlocking: Bool = false, backend: IO.Backend = FS.File.backend) throws(IO.Error)
                -> Self {
                let flags: Int32 = 1 | (nonBlocking ? 2 : 0)
                var fdsOut: (Int32, Int32) = (-1, -1)
                let err: IO.Error? = withUnsafeTemporaryAllocation(of: Int32.self, capacity: 2) { fds in
                    if backend.pipe(fds.baseAddress, flags) != 0 {
                        return IO.Error.fromErrno()
                    }
                    fdsOut = (fds[0], fds[1])
                    return nil
                }
                if let err { throw err }
                return Self(read: FS.File(raw: fdsOut.0), write: FS.File(raw: fdsOut.1))
            }
        }
    }
#endif
