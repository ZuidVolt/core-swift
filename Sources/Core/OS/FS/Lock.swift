#if FS
    // Sources/Core/OS/FileLock.swift

    extension FS {
        /// A move-only, non-escapable RAII guard holding an advisory file lock.
        ///
        /// Conforms to `~Escapable`, statically guaranteeing at compile time that the lock
        /// cannot outlive the borrowed `FS.File` or `FS.BorrowedFile` that created it.
        /// Automatically releases the lock on `deinit` when the guard exits scope.
        /// Also supports explicit `.unlock()` for fine-grained lifetime control.
        public struct Lock: ~Copyable, ~Escapable {
            public typealias Operation = FS.LockOperation
            @usableFromInline
            internal var fd: Int32

            @inlinable
            @_lifetime(borrow owner)
            internal init(_ owner: borrowing FS.BorrowedFile) {
                self.fd = owner.rawFd
            }

            @inlinable
            @_lifetime(borrow owner)
            internal init(_ owner: borrowing FS.File) {
                self.fd = owner.rawFd
            }

            /// Whether this lock guard currently holds an active lock.
            @inlinable
            public var isLocked: Bool {
                fd >= 0
            }

            /// Explicitly unlocks the file descriptor ahead of scope exit.
            public mutating func unlock() throws(IO.Error) {
                guard fd >= 0 else { return }
                let currentFd = fd
                fd = -1
                let unlockOp: Int32 = FS.LockOperation.unlock.rawValue
                if FS.File.backend.flock(currentFd, unlockOp) != 0 {
                    throw IO.Error.fromErrno()
                }
            }

            deinit {
                if fd >= 0 {
                    let unlockOp: Int32 = FS.LockOperation.unlock.rawValue
                    _ = FS.File.backend.flock(fd, unlockOp)
                }
            }
        }
    }
#endif
