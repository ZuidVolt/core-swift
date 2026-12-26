import Core
import Testing

@Suite("FS Directory, Temp, Permissions & HardLink Tests")
struct FSDirectoryAndTempTests {
    // MARK: - Host legs

    @Test("host withTemporaryDirectory creates, scopes, and recursively cleans up")
    func hostWithTemporaryDirectory() throws {
        var capturedDir = ""
        try FS.withTemporaryDirectory(prefix: "core-dir-test-") { dir in
            capturedDir = dir
            #expect(FS.exists(at: dir))
            #expect(try FS.metadata(at: dir).isDirectory)

            try FS.makeDirectories(at: dir + "/a/b/c")
            // Idempotent re-call succeeds
            try FS.makeDirectories(at: dir + "/a/b/c")
            try FS.write(to: dir + "/a/b/c/file.txt", contents: "nested")

            // File blocking a directory component fails with .notADirectory
            #expect(throws: IO.Error.notADirectory) {
                try FS.makeDirectories(at: dir + "/a/b/c/file.txt/child")
            }

            try FS.syncDirectory(at: dir + "/a/b/c")
        }
        #expect(!FS.exists(at: capturedDir))
    }

    @Test("host removeTree never follows symlinks into external directories")
    func hostRemoveTreeDoesNotFollowSymlinks() throws {
        try FS.withTemporaryDirectory(prefix: "core-rm-ext-") { external in
            try FS.write(to: external + "/keep.txt", contents: "precious")

            try FS.withTemporaryDirectory(prefix: "core-rm-tree-") { tree in
                try FS.makeDirectories(at: tree + "/sub")
                try FS.symlink(at: tree + "/sub/ext-link", to: external)
                try FS.removeTree(at: tree)
                #expect(!FS.exists(at: tree))
            }

            // External target must remain completely intact.
            #expect(try FS.readString(from: external + "/keep.txt") == "precious")
        }
    }

    @Test("host chmod, fchmod, setModificationTime, hardLink, and makeTemporaryFile")
    func hostPermissionsTimestampsHardLinkTempFile() throws {
        try FS.withTemporaryDirectory(prefix: "core-meta-test-") { dir in
            let tmp = try FS.makeTemporaryFile(prefix: "secret-", in: dir)
            try tmp.file.writeAll(from: "hello-inode")
            try tmp.file.setPermissions(FS.Permissions(rawValue: 0o600))
            #expect((try FS.metadata(at: tmp.path).permissions.rawValue & 0o777) == 0o600)

            try FS.setPermissions(at: tmp.path, FS.Permissions(rawValue: 0o640))
            #expect((try FS.metadata(at: tmp.path).permissions.rawValue & 0o777) == 0o640)

            let targetMoment = UnixMoment(epochNanos: 1_700_000_000_000_000_000)
            try FS.setModificationTime(at: tmp.path, targetMoment)
            #expect(try FS.metadata(at: tmp.path).modifiedNanos == targetMoment.epochNanos)

            let linkPath = dir + "/hardlink.txt"
            try FS.hardLink(at: linkPath, to: tmp.path)
            try FS.remove(at: tmp.path)
            #expect(!FS.exists(at: tmp.path))
            #expect(try FS.readString(from: linkPath) == "hello-inode")
        }
    }

    // MARK: - VirtualIO legs (both Darwin and Linux simulated platforms)

    @Test("virtual makeDirectories, removeTree, withTemporaryDirectory, and chdir")
    func virtualDirectoriesAndTemp() throws {
        for platform in [VirtualIO.SimulatedPlatform.darwin, .linux] {
            let vio = VirtualIO(platform: platform)
            try FS.File.withBackend(vio.makeBackend()) {
                try FS.makeDirectory(at: "/tmp")
                try FS.makeDirectory(at: "/external")
                try FS.write(to: "/external/safe.txt", contents: "untouched")

                var created = ""
                try FS.withTemporaryDirectory(prefix: "vio-", in: "/tmp") { dir in
                    created = dir
                    try FS.makeDirectories(at: dir + "/x/y/z")
                    try FS.makeDirectories(at: dir + "/x/y/z")
                    try FS.write(to: dir + "/x/y/z/data.txt", contents: "ok")
                    try FS.symlink(at: dir + "/x/ext", to: "/external")

                    try FS.changeDirectory(to: dir + "/x/y")
                    #expect(try FS.currentDirectory() == dir + "/x/y")
                    try FS.changeDirectory(to: "z")
                    #expect(try FS.currentDirectory() == dir + "/x/y/z")
                    try FS.syncDirectory(at: dir + "/x/y/z")
                }

                #expect(!FS.exists(at: created))
                #expect(try FS.readString(from: "/external/safe.txt") == "untouched")
            }
        }
    }

    @Test("virtual chmod, fchmod, utimens, hardLink inode sharing, and makeTemporaryFile")
    func virtualPermissionsTimestampsAndHardLink() throws {
        let vio = VirtualIO(platform: .linux)
        try FS.File.withBackend(vio.makeBackend()) {
            try FS.makeDirectory(at: "/tmp")
            let tmp = try FS.makeTemporaryFile(prefix: "k-", in: "/tmp")
            try tmp.file.writeAll(from: "shared-data")
            try tmp.file.setPermissions(FS.Permissions(rawValue: 0o600))
            #expect(try FS.metadata(at: tmp.path).permissions.rawValue == 0o600)

            try FS.setPermissions(at: tmp.path, FS.Permissions(rawValue: 0o644))
            #expect(try FS.metadata(at: tmp.path).permissions.rawValue == 0o644)

            let stamp = UnixMoment(epochNanos: 1_710_000_000_123_456_789)
            try FS.setModificationTime(at: tmp.path, stamp)
            #expect(try FS.metadata(at: tmp.path).modifiedNanos == stamp.epochNanos)

            let alias = "/tmp/alias.txt"
            try FS.hardLink(at: alias, to: tmp.path)
            #expect(throws: IO.Error.alreadyExists) {
                try FS.hardLink(at: alias, to: tmp.path)
            }
            try FS.remove(at: tmp.path)
            #expect(try FS.readString(from: alias) == "shared-data")
        }
    }
}
