// Tests/Core/OS/Net/HostPrimitivesTests.swift

import Core
import Testing

@Suite("Host primitives (Socket buffer sizes & ThisProcess)")
struct HostPrimitivesTests {
    @Test("Socket.setSendBufferSize and setReceiveBufferSize")
    func socketBufferSizes() throws {
        let pair = try Net.Socket.makePair()
        try pair.first.setSendBufferSize(256 * 1024)
        try pair.first.setReceiveBufferSize(256 * 1024)

        #expect(throws: IO.Error.invalidArgument) {
            try pair.first.setSendBufferSize(0)
        }
        #expect(throws: IO.Error.invalidArgument) {
            try pair.first.setReceiveBufferSize(-1)
        }
    }

    @Test("ThisProcess.id returns a stable positive PID")
    func currentProcessID() {
        let pid1 = ThisProcess.id
        let pid2 = ThisProcess.id
        #expect(pid1 > 0)
        #expect(pid1 == pid2)
    }
}
