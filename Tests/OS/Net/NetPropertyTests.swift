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
}
