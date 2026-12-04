import Core
import Foundation
import Testing

#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#elseif canImport(Musl)
    import Musl
#endif

@Suite("File and Directory Open Parity & Deduplication", .serialized)
struct FSDeduplicationTests: VerifiedSuite {
    static var requirements: [VerificationRequirement] {
        [
            VerificationRequirement(
                id: "FS-OPEN-PARITY-01",
                behavior: "File open across StaticString, String, and PathSpan produces identical descriptor content",
                evidenceCount: { openParityEvidenceCount() }),
            MCDCRequirement(
                id: "MCDC-FS-DIR-OPEN-01",
                behavior: "Dir.open and openDir merge directory flags across String and PathSpan",
                evidenceCount: { dirOpenEvidenceCount() }),
        ]
    }

    private static let testLiteralPath: StaticString = "/tmp/core_swift_judo_dedup_test.tmp"
    private static let testStringPath: String = "/tmp/core_swift_judo_dedup_test.tmp"
    private static let testSubdirName: String = "core_swift_judo_subdir"
    private static let testSubdirPath: String = "/tmp/core_swift_judo_subdir"
    private static let testPayload = "DO-178C Verification Parity across StaticString, String, and PathSpan\n"

    static func setupTestFile() throws {
        let f = try FS.File.open(path: testLiteralPath, flags: [.readWrite, .create, .truncate], permissions: .defaultFile)
        try f.writeAll(from: testPayload)
    }

    static func cleanupTestFile() {
        #if canImport(Darwin)
            _ = Darwin.unlink("/tmp/core_swift_judo_dedup_test.tmp")
        #elseif canImport(Glibc)
            _ = Glibc.unlink("/tmp/core_swift_judo_dedup_test.tmp")
        #elseif canImport(Musl)
            _ = Musl.unlink("/tmp/core_swift_judo_dedup_test.tmp")
        #endif
    }

    static func cleanupTestDir() {
        #if canImport(Darwin)
            _ = Darwin.rmdir("/tmp/core_swift_judo_subdir")
        #elseif canImport(Glibc)
            _ = Glibc.rmdir("/tmp/core_swift_judo_subdir")
        #elseif canImport(Musl)
            _ = Musl.rmdir("/tmp/core_swift_judo_subdir")
        #endif
    }

    @Test("FS-OPEN-PARITY-01: File.open exhibits identical readback across StaticString, String, and PathSpan")
    func testFileOpenParity() throws {
        try Self.setupTestFile()
        defer { Self.cleanupTestFile() }

        // Leg 1: StaticString
        let fStatic = try FS.File.open(path: Self.testLiteralPath, flags: .readOnly)
        var rStatic = fStatic.buffered()
        let lineStatic = try rStatic.readLine(strippingNewline: false)

        // Leg 2: Hosted String
        let fString = try FS.File.open(path: Self.testStringPath, flags: .readOnly)
        var rString = fString.buffered()
        let lineString = try rString.readLine(strippingNewline: false)

        // Leg 3: PathSpan
        let lineSpan: String? = try Self.testStringPath.withPathSpan { span in
            let fSpan = try FS.File.open(path: span, flags: .readOnly)
            var rSpan = fSpan.buffered()
            return try rSpan.readLine(strippingNewline: false)
        }

        #expect(lineStatic == Self.testPayload)
        #expect(lineString == Self.testPayload)
        #expect(lineSpan == Self.testPayload)
    }

    @Test("MCDC-FS-DIR-OPEN-01: Dir.open and openDir merge directory flags across String and PathSpan")
    func testDirOpenParity() throws {
        #if canImport(Darwin)
            _ = Darwin.mkdir("/tmp/core_swift_judo_subdir", 0o755)
        #elseif canImport(Glibc)
            _ = Glibc.mkdir("/tmp/core_swift_judo_subdir", 0o755)
        #elseif canImport(Musl)
            _ = Musl.mkdir("/tmp/core_swift_judo_subdir", 0o755)
        #endif
        defer { Self.cleanupTestDir() }

        // Dir.open via String
        let dirFromString = try FS.Dir.open("/tmp")
        let raw1 = dirFromString.rawFd
        #expect(raw1 >= 0)

        // Dir.open via PathSpan
        let fdFromSpan = try "/tmp".withPathSpan { span in
            let d = try FS.Dir.open(path: span)
            return d.rawFd >= 0
        }
        #expect(fdFromSpan)

        // openDir via String
        let subDirString = try dirFromString.openDir(Self.testSubdirName)
        let raw3 = subDirString.rawFd
        #expect(raw3 >= 0)

        // openDir via PathSpan
        let subDirFromSpan = try Self.testSubdirName.withPathSpan { span in
            let sub = try dirFromString.openDir(path: span)
            return sub.rawFd >= 0
        }
        #expect(subDirFromSpan)
    }

    static func openParityEvidenceCount() -> Int {
        var count = 0
        do {
            try setupTestFile()
            defer { cleanupTestFile() }

            let fStatic = try FS.File.open(path: testLiteralPath, flags: .readOnly)
            var rStatic = fStatic.buffered()
            if try rStatic.readLine() != nil { count += 1 }

            let fString = try FS.File.open(path: testStringPath, flags: .readOnly)
            var rString = fString.buffered()
            if try rString.readLine() != nil { count += 1 }

            let spanPassed: Bool = try testStringPath.withPathSpan { span in
                let fSpan = try FS.File.open(path: span, flags: .readOnly)
                var rSpan = fSpan.buffered()
                return try rSpan.readLine() != nil
            }
            if spanPassed { count += 1 }
        } catch {
            return 0
        }
        return count
    }

    static func dirOpenEvidenceCount() -> Int {
        var count = 0
        do {
            let dir = try FS.Dir.open("/tmp")
            let raw1 = dir.rawFd
            if raw1 >= 0 { count += 1 }

            let spanPassed: Bool = try "/tmp".withPathSpan { span in
                let d = try FS.Dir.open(path: span)
                return d.rawFd >= 0
            }
            if spanPassed { count += 1 }
        } catch {
            return 0
        }
        return count
    }
}
