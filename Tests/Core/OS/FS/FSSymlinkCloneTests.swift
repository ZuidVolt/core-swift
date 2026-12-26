import Core
import Foundation
import Testing

/// Symlink, `lstat` (`symlinkMetadata`), atomic symlink swap, `isWritable`, and
/// copy-on-write `clone` tests — verified on both the host filesystem and
/// hermetic `VirtualIO` (Darwin & Linux simulated platforms).
@Suite("FS Symlink & Clone Tests")
struct FSSymlinkCloneTests {
    private func tempRoot(_ tag: String) -> String {
        NSTemporaryDirectory() + "core_fs_sym_\(UUID().uuidString)_\(tag)"
    }

    private func cleanup(_ path: String) {
        try? FS.remove(at: path)
        try? FS.removeDirectory(at: path)
    }

    // MARK: - Host legs

    @Test("host symlink, readlink, and symlinkMetadata distinguish links from targets")
    func hostSymlinkAndLstat() throws {
        let base = tempRoot("sym")
        defer {
            cleanup(base + "/link")
            cleanup(base + "/target.txt")
            cleanup(base)
        }
        try FS.makeDirectory(at: base)
        try FS.write(to: base + "/target.txt", contents: "hello-symlink")
        try FS.symlink(at: base + "/link", to: base + "/target.txt")

        #expect(try FS.readlink(at: base + "/link") == base + "/target.txt")
        let lmeta = try FS.symlinkMetadata(at: base + "/link")
        #expect(lmeta.isSymlink)
        #expect(!lmeta.isFile)

        let tmeta = try FS.metadata(at: base + "/link")
        #expect(tmeta.isFile)
        #expect(tmeta.size == 13)
        #expect(try FS.readString(from: base + "/link") == "hello-symlink")

        #expect(throws: IO.Error.alreadyExists) {
            try FS.symlink(at: base + "/link", to: base + "/target.txt")
        }
        #expect(throws: IO.Error.invalidArgument) {
            _ = try FS.readlink(at: base + "/target.txt")
        }
        #expect(throws: IO.Error.notFound) {
            _ = try FS.symlinkMetadata(at: base + "/missing")
        }
    }

    @Test("host atomicSymlinkSwap creates and atomically replaces release symlinks")
    func hostAtomicSymlinkSwap() throws {
        let base = tempRoot("swap")
        defer {
            cleanup(base + "/current")
            cleanup(base + "/v1.txt")
            cleanup(base + "/v2.txt")
            cleanup(base)
        }
        try FS.makeDirectory(at: base)
        try FS.write(to: base + "/v1.txt", contents: "release-1")
        try FS.write(to: base + "/v2.txt", contents: "release-2")

        try FS.atomicSymlinkSwap(at: base + "/current", to: base + "/v1.txt")
        #expect(try FS.readlink(at: base + "/current") == base + "/v1.txt")
        #expect(try FS.readString(from: base + "/current") == "release-1")

        try FS.atomicSymlinkSwap(at: base + "/current", to: base + "/v2.txt")
        #expect(try FS.readlink(at: base + "/current") == base + "/v2.txt")
        #expect(try FS.readString(from: base + "/current") == "release-2")
        #expect(FS.isWritable(at: base))
    }

    @Test("host clone copies file data and rejects existing destination")
    func hostClone() throws {
        let base = tempRoot("clone")
        defer {
            cleanup(base + "/dst.txt")
            cleanup(base + "/src.txt")
            cleanup(base)
        }
        try FS.makeDirectory(at: base)
        try FS.write(to: base + "/src.txt", contents: "cow-payload")

        try FS.clone(from: base + "/src.txt", to: base + "/dst.txt")
        #expect(try FS.readString(from: base + "/dst.txt") == "cow-payload")

        #expect(throws: IO.Error.alreadyExists) {
            try FS.clone(from: base + "/src.txt", to: base + "/dst.txt")
        }
        #expect(throws: IO.Error.notFound) {
            try FS.clone(from: base + "/nope.txt", to: base + "/out.txt")
        }
    }

    // MARK: - VirtualIO legs (both simulated platforms)

    @Test("virtual symlink, readlink, lstat, and directory-prefix symlink traversal")
    func virtualSymlinkAndTraversal() throws {
        for platform in [VirtualIO.SimulatedPlatform.darwin, .linux] {
            let vio = VirtualIO(platform: platform)
            try FS.File.withBackend(vio.makeBackend()) {
                try FS.makeDirectory(at: "/deploy")
                try FS.makeDirectory(at: "/deploy/releases")
                try FS.makeDirectory(at: "/deploy/releases/r1")
                try FS.makeDirectory(at: "/deploy/releases/r2")
                try FS.write(to: "/deploy/releases/r1/app.txt", contents: "v1")
                try FS.write(to: "/deploy/releases/r2/app.txt", contents: "v2")

                try FS.atomicSymlinkSwap(at: "/deploy/current", to: "releases/r1")
                #expect(try FS.symlinkMetadata(at: "/deploy/current").isSymlink)
                #expect(try FS.readlink(at: "/deploy/current") == "releases/r1")
                #expect(try FS.readString(from: "/deploy/current/app.txt") == "v1")
                #expect(Set(try FS.listDirectory(at: "/deploy")).contains("current"))

                try FS.atomicSymlinkSwap(at: "/deploy/current", to: "releases/r2")
                #expect(try FS.readlink(at: "/deploy/current") == "releases/r2")
                #expect(try FS.readString(from: "/deploy/current/app.txt") == "v2")

                try FS.remove(at: "/deploy/current")
                #expect(throws: IO.Error.notFound) {
                    _ = try FS.symlinkMetadata(at: "/deploy/current")
                }
            }
        }
    }

    @Test("virtual clone tracks cloneCount, clones directory trees, and falls back on ENOTSUP")
    func virtualCloneAndFallback() throws {
        let vio = VirtualIO(platform: .linux)
        try FS.File.withBackend(vio.makeBackend()) {
            try FS.makeDirectory(at: "/src")
            try FS.write(to: "/src/a.txt", contents: "alpha")
            try FS.symlink(at: "/src/link", to: "a.txt")

            try FS.clone(from: "/src", to: "/dst")
            #expect(vio.cloneCount == 1)
            #expect(try FS.readString(from: "/dst/a.txt") == "alpha")
            #expect(try FS.readlink(at: "/dst/link") == "a.txt")

            #expect(throws: IO.Error.alreadyExists) {
                try FS.clone(from: "/src", to: "/dst")
            }

            // Simulate a volume where cloneFile returns ENOTSUP (95 on Linux):
            // FS.clone must fall back cleanly to FS.copy for regular files.
            let noCloneBackend = vio.makeBackend().with { b in
                b.cloneFileHook = { ctx, _, _ in
                    if let ctx {
                        Unmanaged<VirtualIO>.fromOpaque(ctx).takeUnretainedValue().lastErrno = 95
                    }
                    return -1
                }
            }
            try FS.File.withBackend(noCloneBackend) {
                try FS.clone(from: "/src/a.txt", to: "/fallback.txt")
                #expect(try FS.readString(from: "/fallback.txt") == "alpha")
            }
        }
    }
}
