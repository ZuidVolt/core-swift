// Tests/Core/OS/FS/BackendHooksTests.swift

import Core
import Testing

@Suite("Backend hooks: isExecutable, volumeInfo, device, preallocate, poll")
struct BackendHooksTests {
    @Test("FS.isExecutable(at:) on host and VirtualIO")
    func isExecutableHostAndVirtual() throws {
        // Host: /bin/sh is executable, nonexistent is not
        #expect(FS.isExecutable(at: "/bin/sh") == true)
        #expect(FS.isExecutable(at: "/nonexistent-core-swift-probe-12345") == false)

        // VirtualIO: hermetic executable check
        let vio = VirtualIO()
        try FS.File.withBackend(vio.makeBackend()) {
            _ = try FS.File.open(
                path: "/bin/tool",
                flags: [.writeOnly, .create, .truncate],
                permissions: FS.Permissions(rawValue: 0o755)
            )
            _ = try FS.File.open(
                path: "/tmp/data",
                flags: [.writeOnly, .create, .truncate],
                permissions: FS.Permissions(rawValue: 0o644)
            )
            #expect(FS.isExecutable(at: "/bin/tool") == true)
            #expect(FS.isExecutable(at: "/tmp/data") == false)
            #expect(FS.isExecutable(at: "/missing") == false)
        }
    }

    @Test("FS.volumeInfo(at:) returns non-zero capacity on host and VirtualIO")
    func volumeInfoHostAndVirtual() throws {
        let info = try FS.volumeInfo(at: "/")
        #expect(info.totalBytes > 0)
        #expect(info.blockSize > 0)
        #expect(info.availableBytes <= info.totalBytes)

        #expect(throws: IO.Error.notFound) {
            _ = try FS.volumeInfo(at: "/nonexistent-core-swift-vol-12345")
        }

        let vio = VirtualIO()
        try FS.File.withBackend(vio.makeBackend()) {
            let vinfo = try FS.volumeInfo(at: "/")
            #expect(vinfo.availableBytes == UInt64.max)
            #expect(vinfo.blockSize == 4096)
        }
    }

    @Test("Metadata.device is stable on host and 0 on VirtualIO")
    func metadataDevice() throws {
        let m1 = try FS.metadata(at: "/bin/sh")
        let m2 = try FS.metadata(at: "/bin/sh")
        #expect(m1.device == m2.device)
        #expect(m1.device != 0)

        let vio = VirtualIO()
        try FS.File.withBackend(vio.makeBackend()) {
            _ = try FS.File.open(path: "/a", flags: [.writeOnly, .create, .truncate])
            let vm = try FS.metadata(at: "/a")
            #expect(vm.device == 0)
        }
    }

    @Test("FS.File.preallocate extends file on host and VirtualIO without shrinking")
    func preallocateHostAndVirtual() throws {
        let path = "/tmp/core-swift-prealloc-\(ThisProcess.id).bin"
        defer { try? FS.remove(at: path) }

        let file = try FS.File.open(path: path, flags: [.readWrite, .create, .truncate])
        try file.preallocate(bytes: 65_536)
        #expect(try file.metadata().size == 65_536)
        // Re-preallocate smaller must not shrink
        try file.preallocate(bytes: 4_096)
        #expect(try file.metadata().size == 65_536)
        // 0 is a no-op
        try file.preallocate(bytes: 0)
        #expect(try file.metadata().size == 65_536)

        let vio = VirtualIO()
        try FS.File.withBackend(vio.makeBackend()) {
            let vf = try FS.File.open(path: "/vpre", flags: [.readWrite, .create, .truncate])
            try vf.preallocate(bytes: 1024)
            #expect(try vf.metadata().size == 1024)
            try vf.preallocate(bytes: 128)
            #expect(try vf.metadata().size == 1024)
        }
    }

    @Test("Socket.waitReady / waitReadable / waitWritable")
    func socketPoll() throws {
        let pair = try Net.Socket.makePair()
        #expect(try pair.first.waitWritable(timeout: .zero) == true)
        #expect(try pair.first.waitReadable(timeout: .milliseconds(20)) == false)

        let payload: [UInt8] = [42]
        _ = try payload.withByteSpan { try pair.second.tryWrite(from: $0) }
        #expect(try pair.first.waitReadable(timeout: .seconds(1)) == true)

        #expect(throws: IO.Error.invalidArgument) {
            _ = try pair.first.waitReadable(timeout: .milliseconds(-1))
        }
    }

    @Test("FS.File.tryLock acquires non-blocking lock and returns nil on contention")
    func fileTryLock() throws {
        let path = "/tmp/core-swift-trylock-\(ThisProcess.id).lock"
        defer { try? FS.remove(at: path) }

        let f1 = try FS.File.open(path: path, flags: [.readWrite, .create, .truncate])
        let f2 = try FS.File.open(path: path, flags: [.readWrite])

        var guard1 = try f1.tryLock(operation: .exclusive)
        let acquired1 = guard1 != nil
        #expect(acquired1)

        // Second open file description sees contention -> nil (not throw)
        let guard2 = try f2.tryLock(operation: .exclusive)
        let acquired2 = guard2 != nil
        #expect(!acquired2)

        try guard1?.unlock()
        let guard3 = try f2.tryLock(operation: .exclusive)
        let acquired3 = guard3 != nil
        #expect(acquired3)
    }
}
