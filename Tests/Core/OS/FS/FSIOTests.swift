// Tests/IO/FSIOTests.swift

import Foundation
import Testing

@testable import Core

@Suite("FS and IO Architecture Tests")
struct FSIOTests {
    private func tempDir() -> String {
        let path = NSTemporaryDirectory() + "core_fs_test_\(UUID().uuidString)"
        try? FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
        return path
    }

    private func cleanupDir(_ path: String) {
        try? FileManager.default.removeItem(atPath: path)
    }

    @Test("FS Namespace: typealiases and static one-shot operations")
    func testFSNamespaceStaticHelpers() throws {
        let dir = tempDir()
        defer { cleanupDir(dir) }
        let filePath = dir + "/test.txt"

        // FS.write String
        try FS.write(to: filePath, contents: "Hello, Core FS!")

        // FS.read String
        let readBack = try FS.readString(from: filePath)
        #expect(readBack == "Hello, Core FS!")

        // FS.read [UInt8]
        let bytes = try FS.read(from: filePath)
        #expect(bytes == Array("Hello, Core FS!".utf8))

        // FS.open with FS.Flags
        let file = try FS.open(path: filePath, flags: .readOnly)
        var reader = file.buffered()
        let line = try reader.readLine(strippingNewline: true)
        #expect(line == "Hello, Core FS!")

        // FS.rename
        let renamedPath = dir + "/renamed.txt"
        try FS.rename(from: filePath, to: renamedPath)
        #expect(FileManager.default.fileExists(atPath: renamedPath))
        #expect(!FileManager.default.fileExists(atPath: filePath))

        // FS.remove
        try FS.remove(at: renamedPath)
        #expect(!FileManager.default.fileExists(atPath: renamedPath))
    }

    @Test("FS.Options: fluent builder pattern for opening files")
    func testFSOptionsBuilder() throws {
        let dir = tempDir()
        defer { cleanupDir(dir) }
        let filePath = dir + "/options.txt"

        let file = try FS.Options()
            .read()
            .write()
            .create()
            .truncate()
            .open(path: filePath)

        try file.writeAll(from: "Fluent Builder Content")
        _ = try file.seek(offset: 0, whence: .start)

        var reader = file.buffered()
        let content = try reader.readString()
        #expect(content == "Fluent Builder Content")
    }

    @Test("FS.Dir: openat directory-relative operations (real OS)")
    func testFSDirOpenAt() throws {
        let dirPath = tempDir()
        defer { cleanupDir(dirPath) }

        // Open directory handle
        let dir = try FS.Dir.open(dirPath)

        // Write file relative to dir using openat
        try dir.write("relative_file.txt", string: "Relative data via openat")

        // Read file relative to dir using openat
        let content = try dir.read("relative_file.txt")
        #expect(content == "Relative data via openat")

        // Open relative file descriptor
        let relFile = try dir.openFile("relative_file.txt", flags: .readOnly)
        var reader = relFile.buffered()
        let line = try reader.readLine(strippingNewline: true)
        #expect(line == "Relative data via openat")
    }

    @Test("FS.Dir: openat relative operations under VirtualIO mock")
    func testFSDirVirtualIOOpenAt() throws {
        let vIO = VirtualIO.linux()

        try FS.File.withBackend(vIO.makeBackend()) {
            // Create a virtual directory
            let dir = try FS.Dir.open("/workspace/app", flags: [.create, .directory])

            // Relative write
            try dir.write("server.properties", string: "server-port=25565")

            // Relative read
            let content = try dir.read("server.properties")
            #expect(content == "server-port=25565")

            // Relative openFile
            let file = try dir.openFile("server.properties", flags: .readOnly)
            var reader = file.buffered()
            let line = try reader.readLine(strippingNewline: true)
            #expect(line == "server-port=25565")
        }
    }

    @Test("IO Namespace: standard streams, pipe, and IO.copy")
    func testIONamespaceAndStreamCopy() throws {
        // Standard streams exist and have correct descriptors
        #expect(IO.stdin.rawFd == 0)
        #expect(IO.stdout.rawFd == 1)
        #expect(IO.stderr.rawFd == 2)

        // IO.Pipe
        let pipe = try IO.Pipe.make()
        try pipe.writeEnd.writeAll(from: "Piped byte payload")
        try pipe.writeEnd.close()

        let readContent = try pipe.readEnd.readString()
        #expect(readContent == "Piped byte payload")

        // IO.copy bridging between two pipes
        let pipeA = try IO.Pipe.make()
        let pipeB = try IO.Pipe.make()

        let payload = "Hello from Pipe A streamed to Pipe B!"
        try pipeA.writeEnd.writeAll(from: payload)
        try pipeA.writeEnd.close()

        let copied = try IO.copy(from: pipeA.readEnd, to: pipeB.writeEnd)
        #expect(copied == payload.utf8.count)
        try pipeB.writeEnd.close()

        let readFromB = try pipeB.readEnd.readString()
        #expect(readFromB == payload)
    }

    @Test("FS.write(to:bytes: ByteSpan) and File.write(to:contents: ByteSpan)")
    func testFSByteSpanWrite() throws {
        let dir = tempDir()
        defer { cleanupDir(dir) }
        let filePath = dir + "/bytespan.bin"

        let sampleBytes: [UInt8] = [0xDE, 0xAD, 0xBE, 0xEF, 0xCA, 0xFE]
        try sampleBytes.withByteSpan { span in
            try FS.write(to: filePath, bytes: span)
        }

        let readBack = try FS.read(from: filePath)
        #expect(readBack == sampleBytes)
    }

    @Test("FS.remove and FS.rename route through VirtualIO mock backend")
    func testFSRemoveRenameVirtualIO() throws {
        let vIO = VirtualIO.linux()

        try FS.File.withBackend(vIO.makeBackend()) {
            let path = "/virtual/config.json"
            try FS.write(to: path, contents: "{\"active\": true}")

            let renamed = "/virtual/config.backup.json"
            try FS.rename(from: path, to: renamed)

            // Original should be gone, renamed should exist in virtual filesystem
            #expect(throws: IO.Error.notFound) {
                _ = try FS.readString(from: path)
            }
            let backupContent = try FS.readString(from: renamed)
            #expect(backupContent == "{\"active\": true}")

            // Remove backup
            try FS.remove(at: renamed)
            #expect(throws: IO.Error.notFound) {
                _ = try FS.readString(from: renamed)
            }
        }
    }

    @Test("BufferedReader readAll(into: &arena) and readExact unexpectedEOF")
    func testBufferedReaderArenaAndUnexpectedEOF() throws {
        let dir = tempDir()
        defer { cleanupDir(dir) }
        let filePath = dir + "/arena_test.txt"

        let message = "Deterministic systems engineering with Swift 6.4!"
        try FS.write(to: filePath, contents: message)

        let file = try FS.open(path: filePath, flags: .readOnly)
        var reader = file.buffered()
        var arena = Arena(capacity: 1024)
        defer { arena.reset() }

        let readBuf = try reader.readAll(into: &arena)
        #expect(String(decoding: readBuf, as: UTF8.self) == message)

        // Reading past EOF throws unexpectedEOF
        var extra = [UInt8](repeating: 0, count: 8)
        #expect(throws: IO.Error.unexpectedEOF) {
            try extra.withMutableByteSpan { span in
                try reader.readExact(into: &span)
            }
        }
    }

    @Test("FS.FileStream and printLine streaming operations")
    func testFileStreamAndPrintLine() throws {
        let dir = tempDir()
        defer { cleanupDir(dir) }
        let filePath = dir + "/stream_test.txt"

        do {
            var file = try FS.open(path: filePath, flags: [.readWrite, .create])
            file.write("Hello ")
            file.printLine("World")
            file.printLine("Next line")
        }

        let content = try FS.readString(from: filePath)
        #expect(content == "Hello World\nNext line\n")

        // Test FileStream TextOutputStream compatibility
        let streamPath = dir + "/text_output_stream.txt"
        do {
            let file = try FS.open(path: streamPath, flags: [.readWrite, .create])
            var stream = file.stream
            print("Formatted number: \(42)", to: &stream)
            print("Hex: 0x\(String(255, radix: 16))", to: &stream)
        }

        let streamContent = try FS.readString(from: streamPath)
        #expect(streamContent == "Formatted number: 42\nHex: 0xff\n")
    }

    @Test("readAll round-trips multi-chunk payloads byte-exact on host and virtual backends")
    func testReadAllLargeRoundtrip() throws {
        // Crosses several 64 KiB interleave quanta (plus a partial tail), on
        // both backends: pins the chunked drain against truncation, short
        // reads, and off-by-capacity regressions. No timing assertions.
        var payload = [UInt8]()
        payload.reserveCapacity(300_000)
        for i in 0..<300_000 {
            payload.append(UInt8((i &* 2654435761) & 0xFF))
        }
        for platform in [VirtualIO.SimulatedPlatform.darwin, .linux] {
            let vio = VirtualIO(platform: platform)
            vio.files["big.bin"] = VirtualIO.VirtualFile(data: payload)
            try FS.File.withBackend(vio.makeBackend()) {
                let f = try FS.File.open(path: "big.bin", flags: .readOnly)
                let got = try f.readAll()
                #expect(got == payload, "virtual roundtrip exact on \(platform)")
            }
        }
        let dir = tempDir()
        defer { cleanupDir(dir) }
        let filePath = dir + "/big.bin"
        try FS.write(to: filePath, contents: payload)
        let got = try FS.read(from: filePath)
        #expect(got == payload, "host roundtrip exact")
        let listed = try FS.open(path: filePath, flags: .readOnly)
        var list = List<UInt8>(allocator: .system)
        _ = try listed.readAll(into: &list)
        let listBytes = list.withSpan { span in span.withUnsafeBufferPointer { Array($0) } }
        #expect(listBytes == payload, "List variant exact")
    }
}
