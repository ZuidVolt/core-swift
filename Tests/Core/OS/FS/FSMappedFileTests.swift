// Tests/Core/OS/FS/FSMappedFileTests.swift
import Core
import Testing

@Suite("FS.MappedFile Tests")
struct FSMappedFileTests {
    @Test("host MappedFile maps non-empty, multi-page, and empty files")
    func hostMappedFileRoundTrip() throws {
        try FS.withTemporaryDirectory(prefix: "core-mmap-") { dir in
            let smallPath = "\(dir)/small.bin"
            try FS.write(to: smallPath, contents: "hello mmap world")

            let mapped = try FS.MappedFile.open(at: smallPath)
            #expect(mapped.count == 16)
            #expect(mapped.isEmpty == false)
            let span = mapped.bytes
            #expect(span.count == 16)
            #expect(span[0] == UInt8(ascii: "h"))
            #expect(span[15] == UInt8(ascii: "d"))

            let text = mapped.withUnsafeBytes { raw in
                String(decoding: raw, as: UTF8.self)
            }
            #expect(text == "hello mmap world")

            // Empty file: must succeed with count == 0 and safe deinit.
            let emptyPath = "\(dir)/empty.bin"
            try FS.write(to: emptyPath, contents: "")
            let emptyMapped = try FS.MappedFile.open(at: emptyPath)
            #expect(emptyMapped.isEmpty == true)
            #expect(emptyMapped.count == 0)
            #expect(emptyMapped.bytes.isEmpty == true)

            // Multi-page file (64 KiB) + mapping survives after FS.File closes.
            let bigPath = "\(dir)/big.bin"
            let payload = [UInt8](repeating: 0xAB, count: 65_536)
            try payload.withUnsafeBufferPointer { ptr in
                try FS.write(to: bigPath, bytes: ByteSpan(ptr.span))
            }

            let bigMapped: FS.MappedFile = try {
                let file = try FS.File.open(path: bigPath, flags: .readOnly)
                return try FS.MappedFile(file: file)
            }()
            #expect(bigMapped.count == 65_536)
            #expect(bigMapped.bytes[0] == 0xAB)
            #expect(bigMapped.bytes[65_535] == 0xAB)

            // Directory must be rejected with .isDirectory.
            #expect(throws: IO.Error.isDirectory) {
                _ = try FS.MappedFile.open(at: dir)
            }

            // Missing path must fail with .notFound.
            #expect(throws: IO.Error.notFound) {
                _ = try FS.MappedFile.open(at: "\(dir)/missing.bin")
            }
        }
    }

    @Test("virtual MappedFile falls back hermetically under VirtualIO")
    func virtualMappedFileFallback() throws {
        let vio = IO.VirtualIO.darwin()
        try FS.File.withBackend(vio.makeBackend()) {
            try FS.makeDirectories(at: "/v/maps")
            try FS.write(to: "/v/maps/data.txt", contents: "virtual-mmap-payload")
            try FS.write(to: "/v/maps/empty.txt", contents: "")

            let mapped = try FS.MappedFile.open(at: "/v/maps/data.txt")
            #expect(mapped.count == 20)
            let decoded = mapped.withUnsafeBytes { String(decoding: $0, as: UTF8.self) }
            #expect(decoded == "virtual-mmap-payload")

            let empty = try FS.MappedFile.open(at: "/v/maps/empty.txt")
            #expect(empty.isEmpty == true)
            #expect(empty.bytes.isEmpty == true)

            #expect(throws: IO.Error.isDirectory) {
                _ = try FS.MappedFile.open(at: "/v/maps")
            }
        }
    }
}
