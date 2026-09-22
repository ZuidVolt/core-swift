import Core
import Testing

/// Worked example: hybrid syscall routing with `MockBackend` (no Core edits).
///
/// Allowlisted paths delegate to the host backend; everything else is
/// captured into a `VirtualIO` sidecar. Copy this pattern for sandboxed
/// artifact writes, test doubles that need selective host passthrough, or
/// policy-enforcing backends.
///
/// Deliberately NOT a `VerifiedSuite`: this documents a usage pattern, not a
/// behavior contract — traceability obligations belong to the production
/// paths it exercises (covered by `PipeTests`, `ErrnoMCDCTests`, et al.).
@Suite("Example: MockBackend allowlist router")
struct MockBackendRouterExampleTests {
    /// Paths under this prefix reach the real filesystem; all others land
    /// in the virtual sidecar. Prefix routing keeps `openat` relative-path
    /// traffic on the base backend (out of scope, documented, not silent).
    static let allowPrefix = "/tmp/core-router-allow-"

    /// The policy stated once: allowlisted paths run on the host backend,
    /// everything else is captured into the virtual sidecar (whose fds join
    /// the owned set for close/read/write routing). Both open hooks delegate
    /// here so the rule cannot drift between them.
    static func route(
        path: String,
        host: () -> Int32,
        virtual: () -> Int32,
        owned: FdSet,
        mock: MockBackend,
        vbe: IO.Backend
    ) -> Int32 {
        if path.hasPrefix(Self.allowPrefix) {
            let rc = host()
            mock.lastErrno = rc < 0 ? mock.base.getErrno() : 0
            return rc
        }
        let fd = virtual()
        if fd >= 0 { owned.insert(fd) } else { mock.lastErrno = vbe.getErrno() }
        return fd
    }

    static func makeRouter() -> (IO.Backend, VirtualIO, MockBackend, FdSet) {
        let vio = VirtualIO(platform: .darwin)
        let vbe = vio.makeBackend()
        let mock = MockBackend(base: .host)
        let owned = FdSet()

        mock.onOpen = { path, flags, mode in
            Self.route(
                path: path,
                host: { path.withCString { mock.base.open($0, flags, mode) } },
                virtual: { path.withCString { vbe.open($0, flags, mode) } },
                owned: owned, mock: mock, vbe: vbe)
        }
        // FS routes file opens through openat (dirfd-relative); without this
        // hook absolute paths would silently fall through to the host base.
        mock.onOpenat = { dirfd, path, flags, mode in
            guard path.hasPrefix("/") else {
                return path.withCString { mock.base.openat(dirfd, $0, flags, mode) }
            }
            return Self.route(
                path: path,
                host: { path.withCString { mock.base.openat(dirfd, $0, flags, mode) } },
                virtual: { path.withCString { vbe.openat(dirfd, $0, flags, mode) } },
                owned: owned, mock: mock, vbe: vbe)
        }
        mock.onClose = { fd in
            defer { owned.remove(fd) }
            return owned.contains(fd) ? vbe.close(fd) : mock.base.close(fd)
        }
        mock.onRead = { fd, buf, count in
            owned.contains(fd) ? vbe.read(fd, buf, count) : mock.base.read(fd, buf, count)
        }
        mock.onWrite = { fd, buf, count in
            owned.contains(fd) ? vbe.write(fd, buf, count) : mock.base.write(fd, buf, count)
        }
        mock.onUnlink = { path in
            let (rc, host): (Int32, Bool) =
                if path.hasPrefix(Self.allowPrefix) {
                    (path.withCString { mock.base.unlink($0) }, true)
                } else {
                    (path.withCString { vbe.unlink($0) }, false)
                }
            mock.lastErrno = rc < 0 ? (host ? mock.base.getErrno() : vbe.getErrno()) : 0
            return rc
        }
        return (mock.makeBackend(), vio, mock, owned)
    }

    @Test("Allowlisted paths round-trip on host; the rest is captured virtually")
    func routing() throws {
        let (backend, vio, _, owned) = Self.makeRouter()
        let allowed = "\(Self.allowPrefix)real.txt"
        let denied = "/tmp/core-router-denied.txt"
        try FS.File.withBackend(backend) {
            try FS.write(to: allowed, contents: "HOST")
            #expect(try FS.readString(from: allowed) == "HOST")
            #expect(vio.files[allowed] == nil)

            try FS.write(to: denied, contents: "VIRT")
            #expect(try FS.readString(from: denied) == "VIRT")
            #expect(vio.files[denied] != nil)

            do {
                _ = try FS.readString(from: "/tmp/core-router-no-such.txt")
                Issue.record("expected throw reading a nonexistent virtual path")
            } catch {
                #expect((error as? IO.Error) == .notFound)
            }
            try FS.remove(at: allowed)
        }
        // No trace on the real FS; nothing left open anywhere.
        #expect(denied.withCString { FS.File.defaultBackend.open($0, 0, 0) } < 0)
        #expect(owned.isEmpty)
        #expect(vio.descriptors.isEmpty)
    }
}

/// Reference-type fd set for router closures (each closure captures the
/// reference, never a copy, so open/close/read/write agree on ownership).
/// Single-threaded use only, matching the synchronous legs it serves; reach
/// for `Synchronization.Mutex` if hooks ever run off-thread.
final class FdSet: @unchecked Sendable {
    private var fds = Set<Int32>()
    func insert(_ fd: Int32) { fds.insert(fd) }
    func remove(_ fd: Int32) { fds.remove(fd) }
    func contains(_ fd: Int32) -> Bool { fds.contains(fd) }
    var isEmpty: Bool { fds.isEmpty }
}
