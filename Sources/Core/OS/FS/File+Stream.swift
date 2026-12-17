#if FS
    #if AsyncIO
        // Sources/Core/OS/FS/File+Stream.swift

        #if !Embedded
            extension FS {
                /// A lightweight `TextOutputStream` adapter over an open file descriptor.
                ///
                /// Enables standard formatted streaming (`print(..., to: &file.stream)`)
                /// directly to file descriptors without heap overhead.
                @frozen
                public struct FileStream: TextOutputStream, Sendable {
                    public let rawFd: Int32

                    public init(raw: Int32) {
                        self.rawFd = raw
                    }

                    public mutating func write(_ string: String) {
                        guard !string.isEmpty else { return }
                        var str = string
                        str.withUTF8 { utf8 in
                            guard let base = utf8.baseAddress, !utf8.isEmpty else { return }
                            var remaining = utf8.count
                            var ptr = base
                            while remaining > 0 {
                                let n = FS.File.backend.write(rawFd, ptr, remaining)
                                if n > 0 {
                                    remaining -= n
                                    ptr = ptr.advanced(by: n)
                                } else if n < 0 {
                                    let err = IO.Error.fromErrno()
                                    if err == .interrupted { continue }
                                    break
                                } else {
                                    break
                                }
                            }
                        }
                    }
                }
            }

            extension FS.File {
                /// Returns a `TextOutputStream` handle targeting this file descriptor.
                public var stream: FS.FileStream {
                    FS.FileStream(raw: rawFd)
                }

                /// Appends string directly to this file, discarding any errors.
                public mutating func write(_ string: String) {
                    _ = try? writeAll(from: string)
                }

                /// Appends string followed by a newline directly to this file.
                public mutating func printLine(_ string: String = "") {
                    _ = try? writeAll(from: string)
                    _ = try? writeAll(from: "\n")
                }
            }

            extension FS.BorrowedFile {
                /// Returns a `TextOutputStream` handle targeting this borrowed file descriptor.
                public var stream: FS.FileStream {
                    FS.FileStream(raw: rawFd)
                }

                /// Appends string directly to this borrowed file, discarding any errors.
                public func write(_ string: String) {
                    _ = try? writeAll(from: string)
                }

                /// Appends string followed by a newline directly to this borrowed file.
                public func printLine(_ string: String = "") {
                    _ = try? writeAll(from: string)
                    _ = try? writeAll(from: "\n")
                }
            }
        #endif

        extension FS.File {
            /// Appends static string followed by a newline directly to this file.
            public mutating func printLine(_ string: StaticString) {
                _ = try? writeAll(from: string)
                _ = try? writeAll(from: "\n")
            }

            /// Appends string span followed by a newline directly to this file.
            public mutating func printLine(_ span: StringSpan) {
                _ = try? writeAll(from: span)
                _ = try? writeAll(from: "\n")
            }
        }

        extension FS.BorrowedFile {
            /// Appends static string followed by a newline directly to this borrowed file.
            public func printLine(_ string: StaticString) {
                _ = try? writeAll(from: string)
                _ = try? writeAll(from: "\n")
            }

            /// Appends string span followed by a newline directly to this borrowed file.
            public func printLine(_ span: StringSpan) {
                _ = try? writeAll(from: span)
                _ = try? writeAll(from: "\n")
            }
        }

    #endif
#endif
