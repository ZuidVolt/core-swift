// Tests/OS/Net/NetPropertyTests.swift
//
// Generative property-based tests for Net domain: Address, URL, and Socket state-machines under VirtualIO.

import Core
import PropertyBased
import Testing

#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#elseif canImport(Musl)
    import Musl
#endif

@Suite("Net Domain Generative Property Tests")
struct NetPropertyTests {

    // MARK: - 1. Address Roundtrip Property

    @Test("Net.Address sockaddr conversion round-trip property")
    func testAddressSockAddrRoundTrip() async {
        let addrGen = Gen<Net.Address>.address()
        await propertyCheck(input: addrGen) { addr in
            let roundtripped = addr.withSockAddr { ptr, len in
                Net.Address.fromSockAddr(ptr, length: len)
            }
            #expect(roundtripped != nil)
            #expect(roundtripped == addr)
        }
    }

    @Test("Net.Address port matches expected port")
    func testAddressPort() async {
        let addrGen = Gen<Net.Address>.address()
        await propertyCheck(input: addrGen) { addr in
            switch addr {
            case .ipv4(_, let port):
                #expect(addr.port == port)
            case .ipv6(_, let port, _, _):
                #expect(addr.port == port)
            case .unix:
                #expect(addr.port == nil)
            }
        }
    }

    // MARK: - 2. URL RFC 3986 Properties

    @Test("Net.URL parsing round-trip across randomized valid URLs")
    func testURLParsingRoundTrip() async {
        let urlGen = Gen<URLTestData>.urlData()
        await propertyCheck(input: urlGen) { data in
            data.rendered.withStringSpan { span in
                do throws(IO.Error) {
                    let url = try Net.URL(parsing: span)
                    #expect(url.scheme.toString() == data.scheme)
                    #expect(url.host.toString() == data.host)
                    #expect(url.port == data.port)
                    #expect(url.path.toString() == data.path)
                    #expect(url.query?.toString() == data.query)
                    #expect(url.fragment?.toString() == data.fragment)
                } catch {
                    Issue.record("Failed to parse rendered URL \(data.rendered): \(error)")
                }
            }
        }
    }

    // MARK: - 3. Socket State-Machine Property under VirtualIO

    @Test("NetSocketOp sequence integrity under VirtualIO in-memory transmission")
    func testSocketOpsUnderVirtualIO() async throws {
        let opsGen = Gen<[NetSocketOp]>.socketOps(count: 3...15, maxPayloadSize: 64)
        await propertyCheck(input: opsGen) { ops in
            let vIO = VirtualIO()
            do {
                try FS.File.withBackend(vIO.makeBackend()) {
                    let pair = try Net.Socket.makePair(domain: .unix, type: .stream, nonBlocking: true)
                    var expectedTransmitted: [UInt8] = []

                    for op in ops {
                        switch op {
                        case .write(let bytes):
                            guard !bytes.isEmpty else { break }
                            var written = 0
                            bytes.withByteSpan { span in
                                do throws(IO.Error) {
                                    let res = try pair.first.tryWrite(from: span)
                                    if case .ready(let n) = res {
                                        written = n
                                    }
                                } catch {
                                    // Sockets might be shutdown or full, expected error handling
                                }
                            }
                            if written > 0 {
                                expectedTransmitted.append(contentsOf: bytes.prefix(written))
                            }

                        case .read(let count):
                            guard count > 0 else { break }
                            var buf = [UInt8](repeating: 0, count: count)
                            var bytesRead = 0
                            buf.withMutableByteSpan { span in
                                do throws(IO.Error) {
                                    let res = try pair.second.tryRead(into: &span)
                                    if case .ready(let n) = res {
                                        bytesRead = n
                                    }
                                } catch {
                                    // Sockets might be shutdown or empty
                                }
                            }
                            if bytesRead > 0 {
                                let slice = expectedTransmitted.prefix(bytesRead)
                                #expect(buf.prefix(bytesRead).elementsEqual(slice))
                                expectedTransmitted.removeFirst(bytesRead)
                            }

                        case .setNonBlocking(let nb):
                            try pair.first.setNonBlocking(nb)
                            try pair.second.setNonBlocking(nb)

                        case .shutdown(let mode):
                            _ = try? pair.first.shutdown(how: mode)
                        }
                    }
                }
            } catch {
                Issue.record("VirtualIO socket operations failed with error: \(error)")
            }
        }
    }

    // MARK: - 4. IPv6 Endpoint Parsing Property

    @Test("Net.Address IPv6 endpoint parsing property across arbitrary hex groups and ports")
    func testIPv6EndpointParsingProperty() async {
        let epGen = Gen<IPv6EndpointData>.ipv6Endpoint()
        await propertyCheck(input: epGen) { ep in
            ep.stringRepresentation.withStringSpan { span in
                let parsed = Net.Address.parse(span)
                #expect(parsed != nil, "Failed to parse \(ep.stringRepresentation)")
                if let parsed {
                    #expect(parsed == ep.originalAddress)
                    #expect(parsed.port == ep.expectedPort)
                }
            }
        }
    }

    // MARK: - 5. Stream Halves Split Property under VirtualIO

    @Test("Net.Split stream halves payload transmission integrity under VirtualIO")
    func testSplitStreamHalvesProperty() async throws {
        let opsGen = Gen<[SplitStreamOp]>.splitOps(count: 3...12, maxPayloadSize: 64)
        await propertyCheck(input: opsGen) { ops in
            let vIO = VirtualIO()
            do {
                try FS.File.withBackend(vIO.makeBackend()) {
                    let pair = try Net.Socket.makePair(domain: .unix, type: .stream, nonBlocking: true)
                    let stream1 = Net.UnixStream(socket: pair.first)
                    let stream2 = Net.UnixStream(socket: pair.second)

                    let split1 = try stream1.split()
                    let split2 = try stream2.split()

                    var expectedPayload: [UInt8] = []

                    for op in ops {
                        switch op {
                        case .write(let bytes):
                            guard !bytes.isEmpty else { break }
                            var written = 0
                            bytes.withByteSpan { span in
                                if case .ready(let n) = try? split1.write.tryWrite(from: span) {
                                    written = n
                                }
                            }
                            if written > 0 {
                                expectedPayload.append(contentsOf: bytes.prefix(written))
                            }

                        case .read(let count):
                            guard count > 0 else { break }
                            var buf = [UInt8](repeating: 0, count: count)
                            var readBytes = 0
                            buf.withMutableByteSpan { span in
                                if case .ready(let n) = try? split2.read.tryRead(into: &span) {
                                    readBytes = n
                                }
                            }
                            if readBytes > 0 {
                                #expect(buf.prefix(readBytes).elementsEqual(expectedPayload.prefix(readBytes)))
                                expectedPayload.removeFirst(readBytes)
                            }

                        case .pollWrite(let bytes):
                            guard !bytes.isEmpty else { break }
                            var written = 0
                            bytes.withByteSpan { span in
                                if case .success(.ready(let n)) = split1.write.pollWrite(from: span) {
                                    written = n
                                }
                            }
                            if written > 0 {
                                expectedPayload.append(contentsOf: bytes.prefix(written))
                            }

                        case .pollRead(let count):
                            guard count > 0 else { break }
                            var buf = [UInt8](repeating: 0, count: count)
                            var readBytes = 0
                            buf.withMutableByteSpan { span in
                                if case .success(.ready(let n)) = split2.read.pollRead(into: &span) {
                                    readBytes = n
                                }
                            }
                            if readBytes > 0 {
                                #expect(buf.prefix(readBytes).elementsEqual(expectedPayload.prefix(readBytes)))
                                expectedPayload.removeFirst(readBytes)
                            }
                        }
                    }
                }
            } catch {
                Issue.record("Split stream halves property failed: \(error)")
            }
        }
    }

    // MARK: - 6. BorrowedSocket Non-Throwing Polling Property

    @Test("Net.BorrowedSocket pollRead and pollWrite property under VirtualIO")
    func testBorrowedSocketPollingProperty() throws {
        let vIO = VirtualIO()
        try FS.File.withBackend(vIO.makeBackend()) {
            let pair = try Net.Socket.makePair(domain: .unix, type: .stream, nonBlocking: true)
            let b1 = pair.first.borrow()
            let b2 = pair.second.borrow()

            // 1. Initial read on empty socket should be wouldBlock
            var emptyBuf = [UInt8](repeating: 0, count: 16)
            let pollRes = emptyBuf.withMutableByteSpan { span in
                b2.pollRead(into: &span)
            }
            #expect(pollRes == .success(.wouldBlock))

            // 2. Non-throwing pollWrite
            let data: [UInt8] = [1, 2, 3, 4, 5, 6, 7, 8]
            let writeRes = data.withByteSpan { span in
                b1.pollWrite(from: span)
            }
            #expect(writeRes == .success(.ready(8)))

            // 3. Non-throwing pollRead gets the data
            let readRes = emptyBuf.withMutableByteSpan { span in
                b2.pollRead(into: &span)
            }
            #expect(readRes == .success(.ready(8)))
            #expect(emptyBuf.prefix(8).elementsEqual(data))
        }
    }
}
