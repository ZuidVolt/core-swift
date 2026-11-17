import Core
import Foundation
import Testing

/// Composition-layer FS tests: exists/metadata/copy/atomic-write built from
/// already-routed primitives. Every behavior runs on the host leg (real
/// temp files) and the virtual leg (VirtualIO.linux, hermetic by
/// construction — `/virtual/...` paths cannot leak to the host).
@Suite("FS Composition Tests", .serialized)
struct FSCompositionTests {
    private func tempPath(_ name: String) -> String {
        "\(NSTemporaryDirectory())core_cmp_\(UUID().uuidString)_\(name)"
    }

    private func cleanup(_ path: String) {
        try? FS.remove(at: path)
    }

    @Test("exists sees files, misses absences")
    func exists() throws {
        let missing = tempPath("missing.bin")
        defer { cleanup(missing) }
        #expect(!FS.exists(at: missing))
        try FS.write(to: missing, contents: "x")
        #expect(FS.exists(at: missing))
        #expect(FS.exists(at: NSTemporaryDirectory()))
    }

    @Test("exists routes through the virtual backend")
    func existsVirtual() throws {
        let vIO = VirtualIO.linux()
        try FS.File.withBackend(vIO.makeBackend()) {
            #expect(!FS.exists(at: "/virtual/nope.bin"))
            try FS.write(to: "/virtual/yes.bin", contents: "v")
            #expect(FS.exists(at: "/virtual/yes.bin"))
        }
    }

    @Test("metadata reports size and kind; missing throws notFound")
    func metadata() throws {
        let path = tempPath("meta.bin")
        defer { cleanup(path) }
        let bytes = Array("hello metadata".utf8)
        try bytes.withByteSpan { span in
            try FS.write(to: path, bytes: span)
        }
        let m = try FS.metadata(at: path)
        #expect(m.size == Int64(bytes.count))
        #expect(m.isFile)
        #expect(!m.isDirectory)
        let dir = try FS.metadata(at: NSTemporaryDirectory())
        #expect(dir.isDirectory)
        #expect(throws: IO.Error.notFound) {
            _ = try FS.metadata(at: tempPath("absent.bin"))
        }
    }

    @Test("copy round-trips bytes, truncates, fails closed")
    func copy() throws {
        // Empty file.
        let empty = tempPath("empty.bin")
        let emptyDst = tempPath("empty-copy.bin")
        defer {
            cleanup(empty)
            cleanup(emptyDst)
        }
        try FS.write(to: empty, contents: "")
        try FS.copy(from: empty, to: emptyDst)
        #expect(try FS.read(from: emptyDst) == [])

        // 1 MiB deterministic binary (multi-chunk: exercises the loop).
        let big = tempPath("big.bin")
        let bigDst = tempPath("big-copy.bin")
        defer {
            cleanup(big)
            cleanup(bigDst)
        }
        let payload = (0..<1_048_576).map { UInt8($0 % 251) }
        try payload.withByteSpan { span in
            try FS.write(to: big, bytes: span)
        }
        try FS.copy(from: big, to: bigDst)
        #expect(try FS.read(from: bigDst) == payload)

        // Truncation: longer destination is cut to source length.
        let short = tempPath("short.bin")
        defer { cleanup(short) }
        try FS.write(to: short, contents: "abc")
        try FS.copy(from: short, to: bigDst)
        #expect(try FS.readString(from: bigDst) == "abc")

        // Same file (lexical) refuses instead of truncating your only copy.
        #expect(throws: IO.Error.invalidArgument) {
            try FS.copy(from: short, to: short)
        }
        #expect(throws: IO.Error.notFound) {
            try FS.copy(from: tempPath("ghost.bin"), to: tempPath("ghost-copy.bin"))
        }
    }

    @Test("copy stays inside the virtual backend")
    func copyVirtual() throws {
        let vIO = VirtualIO.linux()
        try FS.File.withBackend(vIO.makeBackend()) {
            try FS.write(to: "/virtual/a.bin", contents: "virtual-bytes")
            try FS.copy(from: "/virtual/a.bin", to: "/virtual/b.bin")
            #expect(try FS.readString(from: "/virtual/b.bin") == "virtual-bytes")
            #expect(FS.exists(at: "/virtual/b.bin"))
            #expect(!FS.exists(at: "/virtual/a.bin.tmp"))
        }
    }

    @Test("atomic write lands content with no staging remnant")
    func atomicWrite() throws {
        let path = tempPath("atomic.txt")
        defer {
            cleanup(path)
            cleanup(path + ".tmp")
        }
        try FS.writeAtomically(to: path, contents: "first")
        #expect(try FS.readString(from: path) == "first")
        #expect(!FS.exists(at: path + ".tmp"))
        try FS.writeAtomically(to: path, contents: "second")
        #expect(try FS.readString(from: path) == "second")
        #expect(!FS.exists(at: path + ".tmp"))
        #expect(throws: IO.Error.self) {
            try FS.writeAtomically(to: "/nonexistent-dir-xyz/atomic.txt", contents: "x")
        }
    }

    @Test("atomic write stays inside the virtual backend")
    func atomicWriteVirtual() throws {
        let vIO = VirtualIO.linux()
        try FS.File.withBackend(vIO.makeBackend()) {
            try FS.writeAtomically(to: "/virtual/state.json", contents: "{\"a\":1}")
            #expect(try FS.readString(from: "/virtual/state.json") == "{\"a\":1}")
            #expect(!FS.exists(at: "/virtual/state.json.tmp"))
        }
    }
}
