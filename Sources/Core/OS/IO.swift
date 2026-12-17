// Sources/Core/OS/IO.swift

#if Embedded
    @usableFromInline
    internal typealias DefaultCopyBuffer = InlineArray<512, UInt8>
#else
    @usableFromInline
    internal typealias DefaultCopyBuffer = InlineArray<16_384, UInt8>
#endif

/// The `IO` namespace encapsulates abstract data stream flows, pipe primitives,
/// standard stream accessors, buffering, and error types.
///
/// Direct analog to Rust's `std::io` and Odin's `core:io`.
public enum IO {
    #if FS
        // MARK: - Standard Streams

        /// Borrowed handle to standard input (`0`).
        @inlinable
        public static var stdin: FS.BorrowedFile {
            FS.BorrowedFile(immortalRaw: 0)
        }

        /// Borrowed handle to standard output (`1`).
        @inlinable
        public static var stdout: FS.BorrowedFile {
            FS.BorrowedFile(immortalRaw: 1)
        }

        /// Borrowed handle to standard error (`2`).
        @inlinable
        public static var stderr: FS.BorrowedFile {
            FS.BorrowedFile(immortalRaw: 2)
        }

        // MARK: - Stream Operations

        /// Copies all bytes from `source` to `destination` until EOF using a stack buffer.
        ///
        /// - Parameters:
        ///   - source: The borrowed descriptor to read from.
        ///   - destination: The borrowed descriptor to write to.
        /// - Returns: Total number of bytes copied.
        @discardableResult
        public static func copy(
            from source: borrowing FS.BorrowedFile,
            to destination: borrowing FS.BorrowedFile
        ) throws(Self.Error) -> Int {
            var buffer = DefaultCopyBuffer(repeating: 0)
            var totalCopied = 0

            while true {
                let n: Int
                do {
                    n = try withUnsafeMutableBytes(of: &buffer) { rawBuf in
                        try source.read(into: rawBuf)
                    }
                } catch let error as Self.Error {
                    throw error
                } catch {
                    throw .ioFailure
                }

                if n == 0 { break }

                do {
                    try withUnsafeBytes(of: buffer) { rawBuf in
                        let slice = UnsafeRawBufferPointer(rebasing: rawBuf.prefix(n))
                        try destination.writeAll(from: slice)
                    }
                } catch let error as Self.Error {
                    throw error
                } catch {
                    throw .ioFailure
                }

                let (advanced, overflow) = totalCopied.addingReportingOverflow(n)
                guard !overflow else { throw Self.Error.ioFailure }
                totalCopied = advanced
            }

            return totalCopied
        }

        /// Copies all bytes from owning `FS.File` source to destination.
        @discardableResult
        @inlinable
        public static func copy(
            from source: borrowing FS.File,
            to destination: borrowing FS.File
        ) throws(Self.Error) -> Int {
            try copy(from: source.asBorrowed(), to: destination.asBorrowed())
        }
    #endif
}
