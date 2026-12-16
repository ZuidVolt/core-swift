#if FS
    #if AsyncIO
        // Sources/Core/OS/IO/Pipe+Async.swift

        #if !Embedded

            extension IO.Pipe {
                /// Reads into `buffer` from the read end of the pipe asynchronously, suspending on `.wouldBlock`.
                ///
                /// The pipe must have been created with `nonBlocking: true`.
                @inlinable
                public func read(into buffer: inout MutableByteSpan) async throws(IO.Error) -> Int {
                    try await readEnd.readAsync(into: &buffer)
                }

                /// Writes from `buffer` to the write end of the pipe asynchronously, suspending on `.wouldBlock`.
                ///
                /// The pipe must have been created with `nonBlocking: true`.
                @inlinable
                public func write(from buffer: ByteSpan) async throws(IO.Error) -> Int {
                    try await writeEnd.writeAsync(from: buffer)
                }

                // MARK: - Hosted Array Conveniences

                /// Reads into a Swift standard `[UInt8]` array from the read end of the pipe asynchronously.
                @inlinable
                public func read(into array: inout [UInt8]) async throws(IO.Error) -> Int {
                    try await readEnd.readAsync(into: &array)
                }

                /// Writes from a Swift standard `[UInt8]` array to the write end of the pipe asynchronously.
                @inlinable
                public func write(from array: [UInt8]) async throws(IO.Error) -> Int {
                    try await writeEnd.writeAsync(from: array)
                }
            }

        #endif

    #endif
#endif
