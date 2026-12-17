#if VirtualIO
    // Sources/Core/OS/IO/VirtualIO+Network.swift
    //
    // Deterministic virtual UDP network bus inside VirtualIO for DST:
    // - Routes unicast & multicast UDP datagrams between bound VirtualSockets.
    // - Enforces subnet boundaries via `Net.Prefix` (`blockedPrefixes`).
    // - Injects deterministic packet loss & bit-flip corruption driven by `Entropy.Backend`.
    // - Computes a running SHA-256 trace digest (`networkTraceDigest()`) so two runs
    //   with the same seed can assert bit-for-bit identical network execution.

    #if !Embedded
        import Synchronization

        extension IO.VirtualIO {
            public struct VirtualNetworkConfig: Sendable {
                /// Percentage (0...100) of UDP datagrams deterministically dropped via `Entropy.Backend`.
                public var dropRatePercent: UInt8
                /// Percentage (0...100) of delivered UDP datagrams that get 1 deterministic bit flipped.
                public var corruptBitRatePercent: UInt8
                /// Destination CIDR prefixes blocked (simulates NAT/firewall/subnet partitions).
                public var blockedPrefixes: [Net.Prefix]

                public init(
                    dropRatePercent: UInt8 = 0,
                    corruptBitRatePercent: UInt8 = 0,
                    blockedPrefixes: [Net.Prefix] = []
                ) {
                    self.dropRatePercent = dropRatePercent
                    self.corruptBitRatePercent = corruptBitRatePercent
                    self.blockedPrefixes = blockedPrefixes
                }
            }

            public struct VirtualNetworkStats: Sendable, Equatable {
                public var packetsSent: UInt64 = 0
                public var packetsDelivered: UInt64 = 0
                public var packetsDropped: UInt64 = 0
                public var packetsCorrupted: UInt64 = 0
                public var packetsBlockedByPrefix: UInt64 = 0

                public init() {}
            }

            /// Returns a snapshot of the running SHA-256 trace digest over all virtual UDP traffic.
            /// Two DST runs with the same `Entropy.withSeed(...)` produce identical digests.
            public func networkTraceDigest() -> Digest256 {
                stateLock.withLock { _ in
                    let copy = networkTraceHasher
                    return copy.finalize()
                }
            }

            private static func extractIP(from address: Net.Address) -> Net.IP? {
                switch address {
                case .ipv4(let v, _): return .v4(v)
                case .ipv6(let octets, _, _, _): return .v6(octets)
                case .unix: return nil
                }
            }

            private static func drawRandomByte() -> UInt8 {
                var b: UInt8 = 0
                _ = withUnsafeMutableBytes(of: &b) { raw in
                    Entropy.Backend.current.fill(raw.baseAddress, 1)
                }
                return b
            }

            private func recordTrace(tag: UInt8, from: [UInt8], to: [UInt8], payload: [UInt8]) {
                var t = tag
                withUnsafeBytes(of: &t) { raw in
                    networkTraceHasher.update(ByteSpan(Span(_unsafeElements: raw.bindMemory(to: UInt8.self))))
                }
                if !from.isEmpty {
                    networkTraceHasher.update(ByteSpan(from.span))
                }
                if !to.isEmpty {
                    networkTraceHasher.update(ByteSpan(to.span))
                }
                if !payload.isEmpty {
                    networkTraceHasher.update(ByteSpan(payload.span))
                }
            }

            public func sendTo(
                fd: Int32,
                buf: UnsafeRawPointer?,
                count: Int,
                flags: Int32,
                addr: UnsafeRawPointer?,
                addrLen: UInt32
            ) -> Int {
                _ = flags
                return stateLock.withLock { _ in
                    guard case .socket(let sender)? = descriptors[fd], !sender.isClosed else {
                        lastErrno = 9  // EBADF
                        return -1
                    }
                    guard let buf, count >= 0, let addr, addrLen > 0 else {
                        lastErrno = 22  // EINVAL
                        return -1
                    }

                    let dstBytes = Array(UnsafeRawBufferPointer(start: addr, count: Int(addrLen)))
                    let dstAddr = Net.Address.fromSockAddr(addr, length: addrLen)
                    var payload = Array(
                        UnsafeBufferPointer(start: buf.assumingMemoryBound(to: UInt8.self), count: count))
                    networkStats.packetsSent += 1

                    // 1. Check CIDR subnet partition boundaries
                    if let dstAddr, let dstIP = Self.extractIP(from: dstAddr) {
                        for prefix in networkConfig.blockedPrefixes where prefix.contains(dstIP) {
                            networkStats.packetsBlockedByPrefix += 1
                            recordTrace(tag: 0xB0, from: sender.localAddress, to: dstBytes, payload: payload)
                            return count  // UDP sendto succeeds locally; network drops across partition
                        }
                    }

                    // 2. Deterministic packet loss via Entropy.Backend
                    if networkConfig.dropRatePercent > 0 {
                        let roll = Self.drawRandomByte() % 100
                        if roll < networkConfig.dropRatePercent {
                            networkStats.packetsDropped += 1
                            recordTrace(tag: 0xD0, from: sender.localAddress, to: dstBytes, payload: payload)
                            return count
                        }
                    }

                    // 3. Deterministic 1-bit wire corruption via Entropy.Backend
                    if networkConfig.corruptBitRatePercent > 0, !payload.isEmpty {
                        let roll = Self.drawRandomByte() % 100
                        if roll < networkConfig.corruptBitRatePercent {
                            let byteIdx = Int(Self.drawRandomByte()) % payload.count
                            let bitIdx = Self.drawRandomByte() & 7
                            payload[byteIdx] ^= (UInt8(1) << bitIdx)
                            networkStats.packetsCorrupted += 1
                        }
                    }

                    // 4. Deliver to matching bound UDP socket(s) (multicast fans out to all bound UDP sockets)
                    let isMulticast = dstAddr.flatMap(Self.extractIP(from:))?.isMulticast ?? false
                    for (otherFd, desc) in descriptors {
                        guard case .socket(let target) = desc, !target.isClosed else { continue }
                        guard target.type == Net.Kind.datagram.rawValue else { continue }
                        if isMulticast {
                            if otherFd != fd, !target.localAddress.isEmpty {
                                target.udpInbox.append((payload: payload, fromAddr: sender.localAddress))
                                networkStats.packetsDelivered += 1
                            }
                        } else if target.localAddress == dstBytes {
                            target.udpInbox.append((payload: payload, fromAddr: sender.localAddress))
                            networkStats.packetsDelivered += 1
                            break
                        }
                    }

                    recordTrace(tag: 0x50, from: sender.localAddress, to: dstBytes, payload: payload)
                    return count
                }
            }

            public func recvFrom(
                fd: Int32,
                buf: UnsafeMutableRawPointer?,
                count: Int,
                flags: Int32,
                addr: UnsafeMutableRawPointer?,
                addrLen: UnsafeMutablePointer<UInt32>?
            ) -> Int {
                _ = flags
                return stateLock.withLock { _ in
                    guard case .socket(let sock)? = descriptors[fd], !sock.isClosed else {
                        lastErrno = 9  // EBADF
                        return -1
                    }
                    guard let buf, count >= 0 else {
                        lastErrno = 22  // EINVAL
                        return -1
                    }
                    guard !sock.udpInbox.isEmpty else {
                        lastErrno = wouldBlockErrno
                        return -1
                    }
                    let packet = sock.udpInbox.removeFirst()
                    let copyCount = min(count, packet.payload.count)
                    if copyCount > 0 {
                        let dst = buf.assumingMemoryBound(to: UInt8.self)
                        for i in 0..<copyCount {
                            dst[i] = packet.payload[i]
                        }
                    }
                    if let addr, let addrLen {
                        let maxAddr = Int(addrLen.pointee)
                        let addrCopy = min(maxAddr, packet.fromAddr.count)
                        let dstAddr = addr.assumingMemoryBound(to: UInt8.self)
                        for i in 0..<addrCopy {
                            dstAddr[i] = packet.fromAddr[i]
                        }
                        addrLen.pointee = UInt32(packet.fromAddr.count)
                    }
                    return copyCount
                }
            }
        }
    #endif
#endif
