import Core
import Foundation
import Testing

/// Namespace operations: mkdir/rmdir/listdir/getcwd/realpath, host legs and
/// hermetic VirtualIO legs on both simulated platforms. The virtual platform
/// parameter selects errno tables, so the Linux mappings are verified on any
/// host without leaving the process.
@Suite("FS Namespace Tests")
struct NamespaceTests {
    private func tempRoot(_ tag: String) -> String {
        NSTemporaryDirectory() + "core_ns_test_\(UUID().uuidString)_\(tag)"
    }

    private func cleanup(_ path: String) {
        try? FS.remove(at: path)
        try? FS.removeDirectory(at: path)
    }

    // MARK: - Host legs

    @Test("mkdir round-trips; duplicates and missing parents fail typed")
    func hostMkdir() throws {
        let base = tempRoot("mkdir")
        defer { cleanup(base) }
        try FS.makeDirectory(at: base)
        #expect(FS.exists(at: base))
        #expect(throws: IO.Error.alreadyExists) {
            try FS.makeDirectory(at: base)
        }
        #expect(throws: IO.Error.notFound) {
            try FS.makeDirectory(at: base + "/nope/deep")
        }
        // Trailing slash is tolerated, not significant.
        try FS.makeDirectory(at: base + "/sub/")
        #expect(FS.exists(at: base + "/sub"))
        try FS.removeDirectory(at: base + "/sub")
        try FS.removeDirectory(at: base)
        #expect(!FS.exists(at: base))
    }

    @Test("rmdir enforces empty-only with typed errors")
    func hostRmdir() throws {
        let base = tempRoot("rmdir")
        defer {
            cleanup(base + "/f.txt")
            cleanup(base)
        }
        try FS.makeDirectory(at: base)
        try FS.write(to: base + "/f.txt", contents: "x")
        #expect(throws: IO.Error.directoryNotEmpty) {
            try FS.removeDirectory(at: base)
        }
        try FS.remove(at: base + "/f.txt")
        try FS.removeDirectory(at: base)
        #expect(throws: IO.Error.notFound) {
            try FS.removeDirectory(at: base)
        }
        try FS.write(to: base + ".f", contents: "x")
        defer { cleanup(base + ".f") }
        #expect(throws: IO.Error.notADirectory) {
            try FS.removeDirectory(at: base + ".f")
        }
    }

    @Test("listdir reports names, unsorted, without dot entries")
    func hostListdir() throws {
        let base = tempRoot("ls")
        defer {
            cleanup(base + "/sub/n.txt")
            cleanup(base + "/sub")
            cleanup(base + "/a.txt")
            cleanup(base + "/.hidden")
            cleanup(base)
        }
        try FS.makeDirectory(at: base)
        try FS.write(to: base + "/a.txt", contents: "a")
        try FS.write(to: base + "/.hidden", contents: "h")
        try FS.makeDirectory(at: base + "/sub")
        try FS.write(to: base + "/sub/n.txt", contents: "n")
        #expect(Set(try FS.listDirectory(at: base)) == ["a.txt", ".hidden", "sub"])
        #expect(throws: IO.Error.notFound) {
            _ = try FS.listDirectory(at: base + "/ghost")
        }
        #expect(throws: IO.Error.notADirectory) {
            _ = try FS.listDirectory(at: base + "/a.txt")
        }
    }

    @Test("forEachDirectoryEntry streams the same names as listDirectory")
    func hostListdirCallback() throws {
        let base = tempRoot("lscb")
        defer {
            cleanup(base + "/sub")
            cleanup(base + "/a.txt")
            cleanup(base)
        }
        try FS.makeDirectory(at: base)
        try FS.write(to: base + "/a.txt", contents: "a")
        try FS.makeDirectory(at: base + "/sub")
        var names: [String] = []
        try base.withPathSpan { path in
            try FS.forEachDirectoryEntry(at: path) { span in
                names.append(span.toString())
            }
        }
        #expect(Set(names) == Set(try FS.listDirectory(at: base)))
        #expect(throws: IO.Error.notFound) {
            try (base + "/ghost").withPathSpan { path in
                try FS.forEachDirectoryEntry(at: path) { _ in }
            }
        }
    }

    @Test("getcwd and realpath agree with the process")
    func hostCwdRealpath() throws {
        let cwd = try FS.currentDirectory()
        #expect(cwd.hasPrefix("/"))
        #expect(FS.exists(at: cwd))
        // Identity, dot handling, and missing-target failure.
        #expect(try FS.realpath(cwd) == cwd)
        #expect(try FS.realpath(cwd + "/././.") == cwd)
        #expect(throws: IO.Error.notFound) {
            _ = try FS.realpath(cwd + "/definitely-not-here-xyz")
        }
        #if !os(Linux)
            // /tmp is a symlink to private/tmp on macOS: resolution is real.
            #expect(try FS.realpath("/tmp") == "/private/tmp")
        #else
            #expect(try FS.realpath("/tmp") == "/tmp")
        #endif
    }

    // MARK: - Virtual legs (both platforms)

    @Test("virtual mkdir/rmdir mirror host semantics and errnos")
    func virtualMkdirRmdir() throws {
        for platform in [VirtualIO.SimulatedPlatform.darwin, .linux] {
            let vio = VirtualIO(platform: platform)
            try FS.File.withBackend(vio.makeBackend()) {
                try FS.makeDirectory(at: "/v")
                try FS.makeDirectory(at: "/v/newdir")
                #expect(FS.exists(at: "/v/newdir"))
                #expect(throws: IO.Error.alreadyExists) {
                    try FS.makeDirectory(at: "/v/newdir")
                }
                #expect(throws: IO.Error.notFound) {
                    try FS.makeDirectory(at: "/v/deep/nest")
                }
                try FS.write(to: "/v/newdir/f.txt", contents: "v")
                #expect(throws: IO.Error.directoryNotEmpty) {
                    try FS.removeDirectory(at: "/v/newdir")
                }
                try FS.remove(at: "/v/newdir/f.txt")
                try FS.removeDirectory(at: "/v/newdir")
                #expect(!FS.exists(at: "/v/newdir"))
                #expect(throws: IO.Error.notFound) {
                    try FS.removeDirectory(at: "/v/newdir")
                }
            }
        }
    }

    @Test("virtual listdir mirrors host shape")
    func virtualListdir() throws {
        let vio = VirtualIO(platform: .linux)
        try FS.File.withBackend(vio.makeBackend()) {
            try FS.makeDirectory(at: "/v")
            try FS.makeDirectory(at: "/v/dir")
            try FS.write(to: "/v/dir/b.txt", contents: "b")
            try FS.write(to: "/v/dir/a.txt", contents: "a")
            try FS.write(to: "/v/top.txt", contents: "t")
            #expect(Set(try FS.listDirectory(at: "/v")) == ["dir", "top.txt"])
            #expect(Set(try FS.listDirectory(at: "/v/dir")) == ["a.txt", "b.txt"])
            #expect(throws: IO.Error.notFound) {
                _ = try FS.listDirectory(at: "/v/ghost")
            }
            #expect(throws: IO.Error.notADirectory) {
                _ = try FS.listDirectory(at: "/v/top.txt")
            }
            try FS.makeDirectory(at: "/v/empty")
            #expect(try FS.listDirectory(at: "/v/empty") == [])
        }
    }

    @Test("virtual getcwd and realpath are lexical and hermetic")
    func virtualCwdRealpath() throws {
        let vio = VirtualIO(platform: .darwin)
        try FS.File.withBackend(vio.makeBackend()) {
            #expect(try FS.currentDirectory() == "/")
            vio.currentDirectory = "/v/wd"
            #expect(try FS.currentDirectory() == "/v/wd")
            try FS.makeDirectory(at: "/v")
            try FS.makeDirectory(at: "/v/wd")
            try FS.write(to: "/v/wd/f.txt", contents: "x")
            #expect(try FS.realpath("/v/wd/../wd/./f.txt") == "/v/wd/f.txt")
            // Relative paths anchor at the virtual cwd, like host getcwd.
            #expect(try FS.realpath("f.txt") == "/v/wd/f.txt")
            #expect(throws: IO.Error.notFound) {
                _ = try FS.realpath("/v/nope/nothing")
            }
        }
    }
}
