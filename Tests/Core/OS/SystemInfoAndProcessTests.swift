import Core
import Testing

@Suite("SystemInfo & ThisProcess Tests")
struct SystemInfoAndProcessTests {
    @Test("SystemInfo reports sane host telemetry")
    func hostTelemetry() {
        let snap = SystemInfo.current()
        #expect(snap.cpuCoreCount >= 1)
        #expect(snap.pageSize >= 4_096)
        #expect(snap.totalMemoryBytes > 0)
        #expect(snap.availableMemoryBytes > 0)
        #expect(snap.availableMemoryBytes <= snap.totalMemoryBytes)
        #expect(!snap.hostname.isEmpty)
    }

    @Test("SystemInfo.withOverride injects deterministic snapshot for DST")
    func overrideTelemetry() {
        let fake = SystemInfo.Snapshot(
            cpuCoreCount: 4,
            totalMemoryBytes: 512 * 1_024 * 1_024,
            availableMemoryBytes: 384 * 1_024 * 1_024,
            pageSize: 4_096,
            hostname: "pi-zero-2w"
        )
        SystemInfo.withOverride(fake) {
            #expect(SystemInfo.current() == fake)
            #expect(SystemInfo.cpuCoreCount() == 4)
            #expect(SystemInfo.totalMemoryBytes() == 512 * 1_024 * 1_024)
            #expect(SystemInfo.availableMemoryBytes() == 384 * 1_024 * 1_024)
            #expect(SystemInfo.hostname() == "pi-zero-2w")
        }
    }

    @Test("SystemInfo.parseLinuxMemAvailableBytes handles MemAvailable and legacy fallback")
    func parseMeminfo() {
        let modern = """
            MemTotal:         500000 kB
            MemFree:          100000 kB
            MemAvailable:     320000 kB
            Buffers:           20000 kB
            Cached:           150000 kB
            """
        #expect(SystemInfo.parseLinuxMemAvailableBytes(from: modern) == 320_000 * 1_024)

        let legacy = """
            MemTotal:         500000 kB
            MemFree:          100000 kB
            Buffers:           20000 kB
            Cached:           150000 kB
            """
        #expect(SystemInfo.parseLinuxMemAvailableBytes(from: legacy) == 270_000 * 1_024)
        #expect(SystemInfo.parseLinuxMemAvailableBytes(from: "") == nil)
    }

    @Test("ThisProcess.isProcessAlive works on host and VirtualIO")
    func processLiveness() {
        #expect(ThisProcess.isProcessAlive(pid: ThisProcess.id))
        #expect(!ThisProcess.isProcessAlive(pid: 0))
        #expect(!ThisProcess.isProcessAlive(pid: -1))

        let vio = VirtualIO(platform: .linux)
        vio.processes[4242] = VirtualIO.VirtualProcess(pid: 4242, isExited: false)
        vio.processes[4243] = VirtualIO.VirtualProcess(pid: 4243, isExited: true)

        IO.Backend.with(vio.makeBackend()) {
            #expect(ThisProcess.isProcessAlive(pid: 4242))
            #expect(!ThisProcess.isProcessAlive(pid: 4243))
            #expect(!ThisProcess.isProcessAlive(pid: 9999))
        }
    }

    @Test("ThisProcess.ShutdownSignalPipe delivers signals cleanly on host and VirtualIO")
    func shutdownSignalPipe() throws {
        // Host leg (avoid mutating process-global SIGPIPE disposition in parallel test runner)
        let hostPipe = try ThisProcess.ShutdownSignalPipe()
        #expect(hostPipe.readDescriptor >= 0)
        #expect(hostPipe.drainSignal() == nil)
        hostPipe.trigger(signal: .terminate)
        #expect(hostPipe.drainSignal() == .terminate)
        #expect(hostPipe.drainSignal() == nil)

        // VirtualIO leg
        let vio = VirtualIO(platform: .linux)
        try IO.Backend.with(vio.makeBackend()) {
            let vPipe = try ThisProcess.ShutdownSignalPipe()
            #expect(vPipe.drainSignal() == nil)
            vPipe.trigger(signal: .interrupt)
            #expect(vPipe.drainSignal() == .interrupt)
            #expect(vPipe.drainSignal() == nil)
        }
    }

    @Test("ThisProcess identity and ResourceLimit queries succeed on host")
    func identityAndResourceLimits() throws {
        #expect(ThisProcess.id > 0)
        #expect(ThisProcess.parentId > 0)
        #expect(ThisProcess.uid == ThisProcess.effectiveUid || ThisProcess.effectiveUid == 0)
        #expect(ThisProcess.gid == ThisProcess.effectiveGid || ThisProcess.effectiveGid == 0)

        let nofile = try ThisProcess.getResourceLimit(.openFiles)
        if let soft = nofile.soft {
            #expect(soft >= 16)
        }
        // Re-applying the exact current limit is a safe idempotent check for setrlimit(2).
        try ThisProcess.setResourceLimit(.openFiles, to: nofile)
        let after = try ThisProcess.getResourceLimit(.openFiles)
        #expect(after == nofile)

        _ = try ThisProcess.getResourceLimit(.coreDumpBytes)
        _ = try ThisProcess.getResourceLimit(.stackBytes)
    }
}
