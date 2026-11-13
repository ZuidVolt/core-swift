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
