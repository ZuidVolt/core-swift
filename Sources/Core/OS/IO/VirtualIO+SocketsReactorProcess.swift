#if VirtualIO
    // Sources/Core/OS/IO/VirtualIO+SocketsReactorProcess.swift

    #if !Embedded
        import CoreCxx
        import Synchronization

        extension VirtualIO {
            // MARK: - Socket Operations

            internal func _socketLocked(
                domain: Int32, type: Int32, protocolNumber: Int32, nonblocking: Int32, cloexec: Int32
            ) -> Int32 {
                let fd = nextFd
                nextFd += 1
                let sock = VirtualSocket(
                    domain: domain,
                    type: type,
                    protocolNumber: protocolNumber,
                    isNonBlocking: nonblocking != 0
                )
                descriptors[fd] = .socket(sock)
                return fd
            }

            public func socket(domain: Int32, type: Int32, protocolNumber: Int32, nonblocking: Int32, cloexec: Int32)
                -> Int32 {
                stateLock.withLock { _ in
                    _socketLocked(
                        domain: domain, type: type, protocolNumber: protocolNumber, nonblocking: nonblocking,
                        cloexec: cloexec)
                }
            }

            public func socketpair(
                domain: Int32,
                type: Int32,
                protocolNumber: Int32,
                nonblocking: Int32,
                cloexec: Int32,
                fds: UnsafeMutablePointer<Int32>?
            ) -> Int32 {
                stateLock.withLock { _ in
                    guard let fds else {
                        lastErrno = 14  // EFAULT
                        return -1
                    }
                    let fd1 = _socketLocked(
                        domain: domain, type: type, protocolNumber: protocolNumber, nonblocking: nonblocking,
                        cloexec: cloexec)
                    let fd2 = _socketLocked(
                        domain: domain, type: type, protocolNumber: protocolNumber, nonblocking: nonblocking,
                        cloexec: cloexec)
                    guard case .socket(let s1)? = descriptors[fd1], case .socket(let s2)? = descriptors[fd2] else {
                        lastErrno = 9
                        return -1
                    }
                    s1.isConnected = true
                    s1.peerFd = fd2
                    s2.isConnected = true
                    s2.peerFd = fd1
                    fds[0] = fd1
                    fds[1] = fd2
                    return 0
                }
            }

            public func bind(fd: Int32, addr: UnsafeRawPointer?, addrlen: UInt32) -> Int32 {
                stateLock.withLock { _ in
                    guard case .socket(let sock)? = descriptors[fd], let addr, addrlen > 0 else {
                        lastErrno = 9  // EBADF
                        return -1
                    }
                    let addrBytes = Array(UnsafeRawBufferPointer(start: addr, count: Int(addrlen)))
                    for (otherFd, otherDesc) in descriptors where otherFd != fd {
                        if case .socket(let otherSock) = otherDesc {
                            if otherSock.localAddress == addrBytes, otherSock.isListening || otherSock.isConnected {
                                lastErrno = (platform == .darwin ? 48 : 98)  // EADDRINUSE
                                return -1
                            }
                        }
                    }
                    sock.localAddress = addrBytes
                    return 0
                }
            }

            public func listen(fd: Int32, backlog: Int32) -> Int32 {
                stateLock.withLock { _ in
                    guard case .socket(let sock)? = descriptors[fd] else {
                        lastErrno = 9
                        return -1
                    }
                    sock.isListening = true
                    sock.backlog = max(1, Int(backlog))
                    return 0
                }
            }

            public func accept(
                fd: Int32,
                addr: UnsafeMutableRawPointer?,
                addrlen: UnsafeMutablePointer<UInt32>?,
                nonblocking: Int32,
                cloexec: Int32
            ) -> Int32 {
                stateLock.withLock { _ in
                    guard case .socket(let listener)? = descriptors[fd], listener.isListening else {
                        lastErrno = 22  // EINVAL
                        return -1
                    }
                    if let fault = listener.faultNextAcceptErrno {
                        listener.faultNextAcceptErrno = nil
                        lastErrno = fault
                        return -1
                    }
                    if listener.pendingConnections.isEmpty {
                        lastErrno = wouldBlockErrno
                        return -1
                    }
                    let clientFd = listener.pendingConnections.removeFirst()
                    guard case .socket(let clientSock)? = descriptors[clientFd] else {
                        lastErrno = wouldBlockErrno
                        return -1
                    }
                    if nonblocking != 0 {
                        clientSock.isNonBlocking = true
                    }
                    if let addr, let addrlen {
                        precondition(clientSock.peerAddress.count <= Int(UInt32.max))
                        let copyCount = min(Int(addrlen.pointee), clientSock.peerAddress.count)
                        if copyCount > 0 {
                            clientSock.peerAddress.withUnsafeBytes { raw in
                                addr.copyMemory(from: raw.baseAddress!, byteCount: copyCount)
                            }
                        }
                        addrlen.pointee = UInt32(clientSock.peerAddress.count)
                    }
                    return clientFd
                }
            }

            public func connect(fd: Int32, addr: UnsafeRawPointer?, addrlen: UInt32) -> Int32 {
                stateLock.withLock { _ in
                    guard case .socket(let sock)? = descriptors[fd], let addr, addrlen > 0 else {
                        lastErrno = 9
                        return -1
                    }
                    if let fault = sock.faultNextConnectErrno {
                        sock.faultNextConnectErrno = nil
                        lastErrno = fault
                        return -1
                    }
                    let targetAddr = Array(UnsafeRawBufferPointer(start: addr, count: Int(addrlen)))
                    var foundListener: (Int32, VirtualSocket)?
                    for (lFd, lDesc) in descriptors {
                        if case .socket(let lSock) = lDesc, lSock.isListening, lSock.localAddress == targetAddr {
                            foundListener = (lFd, lSock)
                            break
                        }
                    }
                    guard let (_, listener) = foundListener else {
                        lastErrno = (platform == .darwin ? 61 : 111)  // ECONNREFUSED
                        return -1
                    }
                    if listener.pendingConnections.count >= listener.backlog {
                        lastErrno = (platform == .darwin ? 61 : 111)  // ECONNREFUSED (queue full)
                        return -1
                    }
                    let serverFd = nextFd
                    nextFd += 1
                    let serverSock = VirtualSocket(
                        domain: sock.domain,
                        type: sock.type,
                        protocolNumber: sock.protocolNumber,
                        isNonBlocking: false
                    )
                    serverSock.isConnected = true
                    serverSock.peerFd = fd
                    serverSock.localAddress = targetAddr
                    serverSock.peerAddress = sock.localAddress

                    sock.isConnected = true
                    sock.peerFd = serverFd
                    sock.peerAddress = targetAddr

                    descriptors[serverFd] = .socket(serverSock)
                    listener.pendingConnections.append(serverFd)
                    return 0
                }
            }

            public func shutdown(fd: Int32, how: Int32) -> Int32 {
                stateLock.withLock { _ in
                    guard case .socket(let sock)? = descriptors[fd] else {
                        lastErrno = 9
                        return -1
                    }
                    if how == 0 || how == 2 {
                        sock.isRxShutdown = true
                    }
                    if how == 1 || how == 2 {
                        sock.isTxShutdown = true
                        if let peerFd = sock.peerFd, case .socket(let peer)? = descriptors[peerFd] {
                            peer.isRxShutdown = true
                        }
                    }
                    return 0
                }
            }

            public func getsockname(fd: Int32, addr: UnsafeMutableRawPointer?, addrlen: UnsafeMutablePointer<UInt32>?)
                -> Int32 {
                stateLock.withLock { _ in
                    guard case .socket(let sock)? = descriptors[fd], let addr, let addrlen else {
                        lastErrno = 9
                        return -1
                    }
                    let copyCount = min(Int(addrlen.pointee), sock.localAddress.count)
                    if copyCount > 0 {
                        sock.localAddress.withUnsafeBytes { raw in
                            addr.copyMemory(from: raw.baseAddress!, byteCount: copyCount)
                        }
                    }
                    addrlen.pointee = UInt32(sock.localAddress.count)
                    return 0
                }
            }

            public func getpeername(fd: Int32, addr: UnsafeMutableRawPointer?, addrlen: UnsafeMutablePointer<UInt32>?)
                -> Int32 {
                stateLock.withLock { _ in
                    guard case .socket(let sock)? = descriptors[fd], let addr, let addrlen else {
                        lastErrno = 9
                        return -1
                    }
                    guard sock.isConnected else {
                        lastErrno = (platform == .darwin ? 57 : 107)  // ENOTCONN
                        return -1
                    }
                    let copyCount = min(Int(addrlen.pointee), sock.peerAddress.count)
                    if copyCount > 0 {
                        sock.peerAddress.withUnsafeBytes { raw in
                            addr.copyMemory(from: raw.baseAddress!, byteCount: copyCount)
                        }
                    }
                    addrlen.pointee = UInt32(sock.peerAddress.count)
                    return 0
                }
            }

            public func setsockopt(fd: Int32, level: Int32, optname: Int32, optval: UnsafeRawPointer?, optlen: UInt32)
                -> Int32 {
                stateLock.withLock { _ in
                    guard case .socket? = descriptors[fd] else {
                        lastErrno = 9
                        return -1
                    }
                    return 0
                }
            }

            public func getsockopt(
                fd: Int32, level: Int32, optname: Int32, optval: UnsafeMutableRawPointer?,
                optlen: UnsafeMutablePointer<UInt32>?
            ) -> Int32 {
                stateLock.withLock { _ in
                    guard case .socket(let sock)? = descriptors[fd] else {
                        lastErrno = 9
                        return -1
                    }
                    let expectedLevel: Int32 = platform == .darwin ? 0xFFFF : 1
                    let expectedErrorOpt: Int32 = platform == .darwin ? 0x1007 : 4
                    if level != expectedLevel {
                        lastErrno = 92  // ENOPROTOOPT
                        return -1
                    }
                    if optname == expectedErrorOpt {
                        if let optval, let optlen, optlen.pointee >= 4 {
                            let errVal: Int32 = sock.faultNextConnectErrno ?? 0
                            sock.faultNextConnectErrno = nil
                            UnsafeMutableRawPointer(optval).storeBytes(of: errVal, as: Int32.self)
                            optlen.pointee = 4
                            return 0
                        }
                    }
                    return 0
                }
            }

            // MARK: - Reactor Operations

            public func reactorCreate(cloexec: Int32) -> Int32 {
                stateLock.withLock { _ in
                    let fd = nextFd
                    nextFd += 1
                    descriptors[fd] = .reactor(VirtualReactor())
                    return fd
                }
            }

            public func reactorCtl(reactorFd: Int32, op: Int32, targetFd: Int32, interests: UInt32, token: UInt64)
                -> Int32 {
                stateLock.withLock { _ in
                    guard case .reactor(let reactor)? = descriptors[reactorFd] else {
                        lastErrno = 9
                        return -1
                    }
                    if platform == .linux {
                        if op == 1 {  // ADD
                            if reactor.interests[targetFd] != nil {
                                lastErrno = 17  // EEXIST
                                return -1
                            }
                        } else if op == 2 {  // MOD
                            if reactor.interests[targetFd] == nil {
                                lastErrno = 2  // ENOENT
                                return -1
                            }
                        }
                    }
                    if op == 3 {  // DEL
                        reactor.interests.removeValue(forKey: targetFd)
                        return 0
                    }
                    reactor.interests[targetFd] = VirtualReactor.Interest(
                        targetFd: targetFd, events: interests, token: token, isDisarmed: false
                    )
                    return 0
                }
            }

            public func reactorPoll(
                reactorFd: Int32, events: UnsafeMutableRawPointer?, maxEvents: Int32, timeoutNanos: Int64
            )
                -> Int32 {
                // Compute under the lock; the bounded sleep below runs unlocked so
                // background poll loops never serialize all backend traffic.
                let triggered: Int32 = stateLock.withLock { _ in
                    guard case .reactor(let reactor)? = descriptors[reactorFd], let events, maxEvents > 0 else {
                        lastErrno = 9
                        return -1
                    }
                    let eventsPtr = events.assumingMemoryBound(to: VirtualReactor.Event.self)
                    var triggered = 0

                    for (targetFd, interest) in reactor.interests {
                        if interest.isDisarmed { continue }
                        if triggered >= Int(maxEvents) { break }
                        var flags: UInt32 = 0
                        if let desc = descriptors[targetFd] {
                            switch desc {
                            case .socket(let sock):
                                if (interest.events & 1) != 0 {
                                    if sock.isListening {
                                        if !sock.pendingConnections.isEmpty {
                                            flags |= 1
                                        }
                                    } else if !sock.rxBuffer.isEmpty || sock.isRxShutdown
                                        || (sock.peerFd != nil
                                            && (descriptors[sock.peerFd!]?.asSocket?.isClosed ?? true)) {
                                        flags |= 1
                                    }
                                }
                                if (interest.events & 2) != 0 {
                                    if sock.isConnected, !sock.isTxShutdown {
                                        if let peerFd = sock.peerFd, let peer = descriptors[peerFd]?.asSocket {
                                            if peer.rxBuffer.count < peer.rxCapacity {
                                                flags |= 2
                                            }
                                        }
                                    }
                                }
                                if sock.isClosed || (sock.isRxShutdown && sock.isTxShutdown) {
                                    flags |= 4  // hangup
                                }
                            case .file(let entry):
                                if (interest.events & 1) != 0 {
                                    if entry.isPipeReadEnd {
                                        if !entry.file.pipeBuffer.isEmpty || entry.file.isWriteClosed {
                                            flags |= 1
                                        }
                                    } else {
                                        flags |= 1
                                    }
                                }
                                if (interest.events & 2) != 0 {
                                    if entry.isPipeWriteEnd {
                                        if entry.file.pipeBuffer.count < 65_536 {
                                            flags |= 2
                                        }
                                    } else {
                                        flags |= 2
                                    }
                                }
                            case .reactor:
                                break
                            }
                        }

                        if flags != 0 {
                            eventsPtr[triggered] = VirtualReactor.Event(token: interest.token, flags: flags, error: 0)
                            triggered += 1
                            if (interest.events & 8) != 0 {  // ONESHOT
                                reactor.interests[targetFd]?.isDisarmed = true
                            }
                        }
                    }
                    return Int32(triggered)
                }
                if triggered == 0, timeoutNanos > 0 {
                    // Sleep up to timeoutNanos (capped at 10ms) to prevent busy-spinning in background reactor workers.
                    let sleepNanos = min(timeoutNanos, 10_000_000)
                    hostWaitNanos(sleepNanos)
                }
                return triggered
            }

            // MARK: - Process Execution

            public func processPreparation(
                inheritedEnvironment: [[UInt8]] = [],
                fallbackPathValue: String? = nil
            ) -> ProcessPreparation {
                ProcessPreparation(
                    inheritedEnvironment: inheritedEnvironment,
                    fallbackPathValue: fallbackPathValue
                ) { [self] path in
                    let basename = path.split(separator: "/").last.map(String.init) ?? path
                    return processHandlers[path] != nil || processHandlers[basename] != nil
                        || ["echo", "true", "false", "env", "cat"].contains(basename)
                }
            }

            public func registerProcessHandler(path: String, handler: @escaping VirtualProcessHandler) {
                // Explicit return selects the Void withLock overload under
                // warnings-as-errors (single-expression bodies infer generic R).
                stateLock.withLock { _ in
                    processHandlers[path] = handler
                    return
                }
            }

            /// Preloads fixed stdin bytes for spawns of `path` (see `stagedStdin`).
            public func registerStdin(_ bytes: [UInt8], forPath path: String) {
                // Explicit return: see registerProcessHandler.
                stateLock.withLock { _ in
                    stagedStdin[path] = bytes
                    return
                }
            }

            /// Removes any staged stdin for `path`.
            public func clearStdin(forPath path: String) {
                // Explicit return: see registerProcessHandler.
                stateLock.withLock { _ in
                    stagedStdin.removeValue(forKey: path)
                    return
                }
            }

            /// Stages trickle-feed bytes for a pipe: held in the reservoir and
            /// released into the pipe buffer as the reader drains it, instead of
            /// landing all at once like a handler write. Call from a process
            /// handler with its stdout/stderr fds to simulate a flooding child
            /// through a bounded pipe (`pipeCapacity`); without a capacity the
            /// first drained read releases everything (degenerates to preload).
            /// Runs outside lock regions (handlers are invoked unlocked), so it
            /// takes `stateLock` itself; the read path touches the dict directly
            /// under its own lock.
            public func stageDrip(_ bytes: [UInt8], to fd: Int32) {
                guard !bytes.isEmpty, fd >= 0 else { return }
                stateLock.withLock { _ in
                    guard let file = descriptors[fd]?.file else { return }
                    dripReservoir[ObjectIdentifier(file), default: []].append(contentsOf: bytes)
                    return
                }
            }

            /// Read/write for spawn builtins: the builtins run outside any
            /// lock region, and `read`/`write` now acquire `stateLock` internally.
            func lockedWrite(fd: Int32, buf: UnsafeRawPointer?, count: Int) -> Int {
                self.write(fd: fd, buf: buf, count: count)
            }

            func lockedRead(fd: Int32, buf: UnsafeMutableRawPointer?, count: Int) -> Int {
                self.read(fd: fd, buf: buf, count: count)
            }

            public func processSpawn(
                path: String,
                argv: UnsafePointer<UnsafePointer<CChar>?>,
                envp: UnsafePointer<UnsafePointer<CChar>?>?,
                actions: UnsafeRawPointer?,
                outPid: UnsafeMutablePointer<Int32>?,
                outPidFd: UnsafeMutablePointer<Int32>?
            ) -> Int32 {
                lastErrno = 0
                var args: [String] = []
                var curArgv = argv
                while let ptr = curArgv.pointee {
                    args.append(String(cString: ptr))
                    curArgv += 1
                }

                var env: [String: String] = [:]
                if let envp {
                    var cur = envp
                    while let ptr = cur.pointee {
                        let str = String(cString: ptr)
                        if let eq = str.firstIndex(of: "=") {
                            let k = String(str[..<eq])
                            let v = String(str[str.index(after: eq)...])
                            env[k] = v
                        }
                        cur += 1
                    }
                }

                let typedActions = actions?.assumingMemoryBound(to: core_spawn_file_actions_t.self)
                let stdinFd = typedActions?.pointee.stdin_fd ?? -1
                let stdoutFd = typedActions?.pointee.stdout_fd ?? -1
                let stderrFd = typedActions?.pointee.stderr_fd ?? -1

                let pid: Int32 = processLock.withLock { _ in
                    let pid = nextPid
                    nextPid += 1
                    return pid
                }
                outPid?.pointee = pid
                outPidFd?.pointee = -1

                let basename = path.split(separator: "/").last.map(String.init) ?? path
                var exitCode: Int32 = 0

                // Staged stdin: preload the pipe buffer so the handler observes
                // batch input deterministically. Reads past exhaustion hit the
                // normal empty-pipe EOF rule.
                stateLock.withLock { _ in
                    if stdinFd >= 0,
                        let fixture = stagedStdin[path] ?? stagedStdin[basename],
                        !fixture.isEmpty,
                        descriptors[stdinFd]?.file?.isPipe == true {
                        descriptors[stdinFd]?.file?.pipeBuffer.append(contentsOf: fixture)
                    }

                    // The child holds the stdin read end past finishSpawn's child-end
                    // close (which only drops the parent's copy): count it so parent
                    // writes do not EPIPE while the child can still read. Write-side
                    // accounting is deliberately untouched — async EOF detection
                    // depends on its current eager shape.
                    if stdinFd >= 0, descriptors[stdinFd]?.file?.isPipe == true {
                        descriptors[stdinFd]?.file?.openReadEnds += 1
                    }
                }

                // Builtins must loop on short writes: `maxChunkSize` fault injection
                // (and pipe backpressure) can return fewer bytes than requested.
                func writeAll(fd: Int32, bytes: [UInt8]) {
                    bytes.withUnsafeBytes { raw in
                        guard let base = raw.baseAddress else { return }
                        var done = 0
                        while done < raw.count {
                            let n = lockedWrite(fd: fd, buf: base.advanced(by: done), count: raw.count - done)
                            if n <= 0 {
                                if n < 0, lastErrno == 4 { continue }  // EINTR retry
                                break
                            }
                            done += Int(n)
                        }
                    }
                }

                let handlerToRun = stateLock.withLock { _ in processHandlers[path] ?? processHandlers[basename] }
                if let handler = handlerToRun {
                    exitCode = handler(self, args, env, stdinFd, stdoutFd, stderrFd)
                } else if basename == "echo" {
                    let text = args.dropFirst().joined(separator: " ") + "\n"
                    if stdoutFd >= 0 {
                        writeAll(fd: stdoutFd, bytes: Array(text.utf8))
                    }
                    exitCode = 0
                } else if basename == "true" {
                    exitCode = 0
                } else if basename == "false" {
                    exitCode = 1
                } else if basename == "env" {
                    var output = ""
                    for (k, v) in env {
                        output += "\(k)=\(v)\n"
                    }
                    if stdoutFd >= 0 {
                        writeAll(fd: stdoutFd, bytes: Array(output.utf8))
                    }
                    exitCode = 0
                } else if basename == "cat" {
                    if stdinFd >= 0, stdoutFd >= 0 {
                        var buf = [UInt8](repeating: 0, count: 4_096)
                        while true {
                            let readBytes = buf.withUnsafeMutableBytes { raw in
                                lockedRead(fd: stdinFd, buf: raw.baseAddress!, count: raw.count)
                            }
                            if readBytes <= 0 { break }
                            let chunk = Array(buf[0..<readBytes])
                            writeAll(fd: stdoutFd, bytes: chunk)
                        }
                    }
                    exitCode = 0
                } else if stateLock.withLock({ _ in files[path] != nil || files["/" + path] != nil }) {
                    exitCode = 0
                } else {
                    lastErrno = 2  // ENOENT
                    return 2
                }

                processLock.withLock { _ in
                    processes[pid] = VirtualProcess(
                        pid: pid,
                        exitStatus: exitCode,
                        isExited: !holdProcessesRunning,
                        terminationSignal: 0,
                        path: path,
                        arguments: args,
                        environment: env,
                        stdinFd: stdinFd,
                        stdoutFd: stdoutFd,
                        stderrFd: stderrFd
                    )
                }
                return 0
            }

            public func processWaitPid(
                pid: Int32,
                pidfd: Int32,
                status: UnsafeMutablePointer<Int32>?,
                options: Int32
            ) -> Int32 {
                // Blocking poll like a real waitpid without WNOHANG: only the
                // lock is held per iteration, never across the sleep, so a second
                // task can finish the process concurrently.
                while true {
                    enum Poll {
                        case pending
                        case done(Int32)
                        case missing
                    }
                    let poll: Poll = processLock.withLock { _ in
                        guard let entry = processes[pid] else { return .missing }
                        if !entry.isExited {
                            if (options & 1) != 0 { return .done(0) }  // WNOHANG
                            return .pending
                        }
                        if let status {
                            if entry.terminationSignal != 0 {
                                status.pointee = entry.terminationSignal & 0x7F
                            } else {
                                status.pointee = (entry.exitStatus & 0xFF) << 8
                            }
                        }
                        processes.removeValue(forKey: pid)
                        return .done(pid)
                    }
                    switch poll {
                    case .missing:
                        lastErrno = 10  // ECHILD
                        return -1
                    case .done(let code):
                        lastErrno = 0
                        return code
                    case .pending:
                        hostWaitNanos(1_000_000)
                    }
                }
            }

            /// Completes a held process with the given exit status. Returns false
            /// when the pid is unknown or already exited.
            @discardableResult
            public func finishProcess(pid: Int32, exitStatus: Int32 = 0) -> Bool {
                processLock.withLock { _ in
                    guard var entry = processes[pid], !entry.isExited else { return false }
                    entry.isExited = true
                    entry.exitStatus = exitStatus
                    processes[pid] = entry
                    return true
                }
            }

            public func processKill(
                pid: Int32,
                pidfd: Int32,
                sig: Int32,
                flags: Int32
            ) -> Int32 {
                processLock.withLock { _ in
                    guard var entry = processes[pid] else {
                        lastErrno = 3  // ESRCH
                        return -1
                    }
                    if sig == 0 {
                        if entry.isExited {
                            lastErrno = 3  // ESRCH
                            return -1
                        }
                        lastErrno = 0
                        return 0
                    }
                    // NOTE: stricter than Unix — a real kill() on an unreaped
                    // zombie succeeds without changing waitpid status, but here
                    // any signal overwrites the recorded exit (even on an
                    // already-exited entry). Sync teardown relies on this: the
                    // isPotentiallyStillAlive guard never signals dead children,
                    // preserving their true status (see terminateReapsExited —
                    // without the guard the status clobbers to signaled).
                    entry.terminationSignal = sig
                    if sig == 9 || !trappedSignals.contains(sig) {
                        entry.isExited = true
                    }
                    processes[pid] = entry
                    lastErrno = 0
                    return 0
                }
            }

            // MARK: - Backend Generation

            public func makeBackend() -> IO.Backend {
                let ctx = Unmanaged.passUnretained(self).toOpaque()
                var backend = IO.Backend(
                    open: vOpen,
                    close: vClose,
                    read: vRead,
                    write: vWrite,
                    pread: vPRead,
                    pwrite: vPWrite,
                    seek: vSeek,
                    sync: vSync,
                    pipe: vPipe,
                    flock: vFlock,
                    stat: vStat,
                    truncate: vTruncate,
                    duplicate: vDuplicate,
                    isNonBlocking: vIsNonBlocking,
                    setNonBlocking: vSetNonBlocking,
                    writev: vWritev,
                    readv: vReadv,
                    openat: vOpenAt,
                    unlink: vUnlink,
                    mkdir: vMkdir,
                    rmdir: vRmdir,
                    listDirOpen: vListDirOpen,
                    listDirNext: vListDirNext,
                    listDirClose: vListDirClose,
                    getcwd: vGetcwd,
                    realpath: vRealpath,
                    terminalWidth: vTerminalWidth,
                    isTerminal: vIsTerminal,
                    rename: vRename,
                    getErrno: vGetErrno,
                    socket: vSocket,
                    socketpair: vSocketPair,
                    bind: vBind,
                    listen: vListen,
                    accept: vAccept,
                    connect: vConnect,
                    shutdown: vShutdown,
                    getsockname: vGetSockName,
                    getpeername: vGetPeerName,
                    setsockopt: vSetSockOpt,
                    getsockopt: vGetSockOpt,
                    send: vSend,
                    reactorCreate: vReactorCreate,
                    reactorCtl: vReactorCtl,
                    reactorPoll: vReactorPoll,
                    processSpawn: vProcessSpawn,
                    processWaitPid: vProcessWaitPid,
                    processKill: vProcessKill,
                    processPeekExited: vProcessPeekExited,
                    access: vAccess,
                    volumeInfo: vVolumeInfo,
                    poll: vPoll,
                    preallocate: vPreallocate,
                    lstat: vLstat,
                    symlink: vSymlink,
                    readlink: vReadlink,
                    cloneFile: vCloneFile,
                    chmod: vChmod,
                    fchmod: vFchmod,
                    hardLink: vHardLink,
                    utimens: vUtimens,
                    chdir: vChdir,
                    platform: platform == .darwin ? .darwin : .linux,
                    context: ctx
                )
                backend.sendToHook = vSendTo
                backend.recvFromHook = vRecvFrom
                backend.owner = self
                return backend
            }
        }
    #endif

#endif
