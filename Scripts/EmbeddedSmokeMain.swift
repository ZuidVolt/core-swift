// EmbeddedSmokeMain.swift — macOS hosted-embedded IO smoke entry point.
//
// Compiled INTO module Core (appended to the Core sources list, Embedded +
// CORE_HAS_HOST_OS, macOS triple) so it can use Core's internals directly.
// Exercises the two hosted-embedded shim paths:
//   * core_host_open  via backend.openFile (variadic open(2))
//   * core_host_errno via backend.getErrno (errno macro)
// plus a pipe roundtrip, and prints a machine-checkable verdict.
#if canImport(Darwin)
import Darwin
#endif

@main
struct EmbeddedSmokeMain {
    static var failures: Int32 = 0

    static func check(_ ok: Bool, _ name: StaticString) {
        if ok {
            print("SMOKE PASS: \(name)")
        } else {
            print("SMOKE FAIL: \(name)")
            failures += 1
        }
    }

    static func main() {
        // 0. Libc identity: the same binary reports which C library it runs
        // against. Under a musl guest (Alpine) this line proves the musl
        // runtime; under glibc it names the version; elsewhere unknown.
        #if canImport(Musl)
            print("SMOKE LIBC: musl")
        #elseif canImport(Glibc)
            print("SMOKE LIBC: glibc (version query omitted)")
        #elseif canImport(Darwin)
            print("SMOKE LIBC: libSystem")
        #else
            print("SMOKE LIBC: unknown")
        #endif

        let backend = FS.File.backend
        let smokePath = "/tmp/core_embedded_smoke.txt"
        var writeBuf = [UInt8](repeating: 0, count: 64)
        for i in 0..<64 { writeBuf[i] = UInt8(truncatingIfNeeded: (i &* 31) &+ 7) }
        var readBuf = [UInt8](repeating: 0, count: 64)

        smokePath.withCString { cPath in
            _ = backend.unlink(cPath)

            // 1. open(2) through the C shim (variadic; unimportable under Embedded).
            let fd = backend.openFile(
                cPath,
                flags: FS.Options.readWrite.create(true).truncate(true).flags,
                0o644)
            check(fd >= 0, "openFile readWrite+create+truncate")

            if fd >= 0 {
                // 2. write then pread back and compare byte-for-byte.
                let written = writeBuf.withUnsafeBytes { ptr in
                    backend.write(fd, ptr.baseAddress, 64)
                }
                check(written == 64, "write 64 bytes")

                let got = readBuf.withUnsafeMutableBytes { ptr in
                    backend.pread(fd, ptr.baseAddress, 64, 0)
                }
                check(got == 64, "pread 64 bytes")

                var match = true
                for i in 0..<64 {
                    if readBuf[i] != writeBuf[i] { match = false }
                }
                check(match, "roundtrip bytes match")

                let closed = backend.close(fd)
                check(closed == 0, "close")

                // 3. errno through the C shim (macro; unimportable under Embedded).
                let bad = backend.openFile(
                    "/nonexistent-dir-xyz/core_embedded_smoke.txt",
                    flags: FS.Options.readOnly.flags, 0)
                check(bad < 0, "missing path fails open")
                let err = backend.getErrno()
                check(err != 0, "getErrno nonzero after failed open")
            }
        }

        // 4. pipe roundtrip on the real host backend (fds[0] read, fds[1] write).
        var pipeFds = [Int32](repeating: -1, count: 2)
        let pipeRc = pipeFds.withUnsafeMutableBufferPointer { ptr in
            backend.pipe(ptr.baseAddress, 1)
        }
        check(pipeRc == 0, "pipe")
        if pipeRc == 0 {
            let w = writeBuf.withUnsafeBytes { ptr in
                backend.write(pipeFds[1], ptr.baseAddress, 16)
            }
            check(w == 16, "pipe write 16 bytes")
            var pbuf = [UInt8](repeating: 0, count: 16)
            let r = pbuf.withUnsafeMutableBytes { ptr in
                backend.read(pipeFds[0], ptr.baseAddress, 16)
            }
            check(r == 16, "pipe read 16 bytes")
            var pmatch = true
            for i in 0..<16 {
                if pbuf[i] != writeBuf[i] { pmatch = false }
            }
            check(pmatch, "pipe bytes match")
            _ = backend.close(pipeFds[0])
            _ = backend.close(pipeFds[1])
        }

        // 5. FS namespace roundtrip through the host backend
        // (mkdir/listdir/rmdir/getcwd are embedded-safe: byte spans only).
        // Comparisons stay at the UTF-8 byte level: `String.==` routes
        // through normalization-aware machinery whose tables the embedded
        // stdlib does not ship. String-twin FS helpers are hosted-only
        // (`#if !Embedded`), so embedded code goes through `PathSpan`.
        "/tmp/core_embedded_smoke_dir".withStringSpan { rawDir in
            let dir = PathSpan(rawDir)
            _ = try? FS.removeDirectory(at: dir)
            try? FS.makeDirectory(at: dir)
            check(FS.exists(at: dir), "mkdir visible via exists")
            let names = (try? FS.listDirectory(at: dir)) ?? ["<err>"]
            check(names.isEmpty, "empty dir lists empty")
            let cwdBytes = Array(((try? FS.currentDirectory()) ?? "").utf8)
            check(cwdBytes.first == .some(0x2F), "getcwd absolute")
            try? FS.removeDirectory(at: dir)
            check(!FS.exists(at: dir), "rmdir removes")
        }

        // 6. Key mapping on ASCII (identical on both configurations; the
        // embedded ASCII fallback is what runs here).
        func utf8Eq(_ s: String, _ t: String) -> Bool { Array(s.utf8) == Array(t.utf8) }
        check(utf8Eq(PureJson.convertToSnakeCase("myURLProperty"), "my_url_property"), "snakeCase ASCII")
        check(utf8Eq(PureJson.convertFromSnakeCase("user_name"), "userName"), "camelCase ASCII")
        check(
            utf8Eq(PureJson.convertToSnakeCase("École"), "École"),
            "snakeCase non-ASCII passthrough (embedded divergence)")

        // 7. Terminal measuring (byte-walked, no Unicode tables: the same
        // code that runs on freestanding targets). Byte comparisons only.
        check(Terminal.cellWidth("hi") == 2, "cellWidth ascii")
        check(Terminal.cellWidth("\u{1B}[31mhi\u{1B}[0m") == 2, "cellWidth skips SGR")
        check(Terminal.cellWidth("日本") == 4, "cellWidth wide")
        check(Terminal.cellWidth("a\u{1B}[2Xb") == 3, "cellWidth terminator kept")
        check(utf8Eq(Terminal.stripANSI("\u{1B}[31mhi"), "hi"), "stripANSI")
        check(utf8Eq(Terminal.truncateToWidth("hello", width: 2), "he"), "truncate ascii")
        check(Terminal.terminalWidth() >= 1, "terminalWidth positive")

        if failures == 0 {
            print("SMOKE RESULT: PASS")
        } else {
            print("SMOKE RESULT: FAIL")
        }
        #if canImport(Darwin)
        Darwin.exit(failures == 0 ? 0 : 1)
        #endif
    }
}
