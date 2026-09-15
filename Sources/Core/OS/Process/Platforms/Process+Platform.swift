// Sources/Core/OS/Process/Platforms/Process+Platform.swift

import CoreCxx

#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#endif

extension Subprocess {
    /// Spawns a child process according to the provided configuration and stream redirections.
    ///
    /// All file descriptor operations and process management hooks are dispatched through `backend`.
    /// All temporary argument and environment buffers are allocated through procedural `allocator`.
    ///
    /// - Parameters:
    ///   - configuration: Executable, arguments, environment, cwd, and platform options.
    ///   - stdin: The stream redirection for standard input.
    ///   - stdout: The stream redirection for standard output.
    ///   - stderr: The stream redirection for standard error.
    ///   - allocator: The procedural memory allocator for temporary argument and environment storage.
    ///   - backend: The IO backend hook table for descriptor and process primitives.
    /// - Returns: A move-only `ChildProcess` handle managing the lifetime of the process.
    public static func spawn(
        _ configuration: Configuration,
        stdin: consuming Redirection = .inherit,
        stdout: consuming Redirection = .inherit,
        stderr: consuming Redirection = .inherit,
        allocator: Allocator = .default,
        backend: IO.Backend = FS.File.backend
    ) throws(IO.Error) -> ChildProcess {
        // 1. Resolve executable path
        let resolvedPath: String
        do {
            resolvedPath = try configuration.executable.resolveExecutablePath(
                withPathValue: configuration.environment.pathValue()
            )
        } catch {
            throw IO.Error.notFound
        }

        // 2. Setup standard stream pipes and file descriptors
        var stdinParent: FS.File?
        var stdoutParent: FS.File?
        var stderrParent: FS.File?

        var stdinChildFd: Int32 = -1
        var stdoutChildFd: Int32 = -1
        var stderrChildFd: Int32 = -1

        var stdinChildFile: FS.File?
        var stdoutChildFile: FS.File?
        var stderrChildFile: FS.File?

        // Stdin setup
        switch consume stdin {
        case .inherit:
            stdinChildFd = -1
        case .null:
            let nullFd = backend.open("/dev/null", 0, 0)
            if nullFd < 0 { throw IO.Error.fromErrno(backend.getErrno()) }
            stdinChildFd = nullFd
            stdinChildFile = .some(FS.File(raw: nullFd))
        case .pipe:
            let pipe = try IO.Pipe.make(nonBlocking: false, backend: backend)
            stdinChildFd = pipe.readEnd.rawFd
            stdinChildFile = .some(consume pipe.readEnd)
            stdinParent = .some(consume pipe.writeEnd)
        case .file(let file):
            stdinChildFd = file.rawFd
            stdinChildFile = .some(consume file)
        }

        // Stdout setup
        switch consume stdout {
        case .inherit:
            stdoutChildFd = -1
        case .null:
            let nullFd = backend.open("/dev/null", 1, 0)
            if nullFd < 0 { throw IO.Error.fromErrno(backend.getErrno()) }
            stdoutChildFd = nullFd
            stdoutChildFile = .some(FS.File(raw: nullFd))
        case .pipe:
            let pipe = try IO.Pipe.make(nonBlocking: false, backend: backend)
            stdoutChildFd = pipe.writeEnd.rawFd
            stdoutChildFile = .some(consume pipe.writeEnd)
            stdoutParent = .some(consume pipe.readEnd)
        case .file(let file):
            stdoutChildFd = file.rawFd
            stdoutChildFile = .some(consume file)
        }

        // Stderr setup
        switch consume stderr {
        case .inherit:
            stderrChildFd = -1
        case .null:
            let nullFd = backend.open("/dev/null", 1, 0)
            if nullFd < 0 { throw IO.Error.fromErrno(backend.getErrno()) }
            stderrChildFd = nullFd
            stderrChildFile = .some(FS.File(raw: nullFd))
        case .pipe:
            let pipe = try IO.Pipe.make(nonBlocking: false, backend: backend)
            stderrChildFd = pipe.writeEnd.rawFd
            stderrChildFile = .some(consume pipe.writeEnd)
            stderrParent = .some(consume pipe.readEnd)
        case .file(let file):
            stderrChildFd = file.rawFd
            stderrChildFile = .some(consume file)
        }

        // 3. Prepare C argv array using single contiguous block from procedural allocator
        let argCount = 1 + configuration.arguments.storage.count
        let ptrAlign = MemoryLayout<UnsafePointer<CChar>?>.alignment
        let ptrStride = MemoryLayout<UnsafePointer<CChar>?>.stride
        let argvPtrBytes = (argCount + 1) * ptrStride

        let override = configuration.arguments.executablePathOverride
        let resolvedFirstArgLen = (override?.count ?? resolvedPath.utf8.count) + 1
        var totalArgvStrBytes = resolvedFirstArgLen
        for arg in configuration.arguments.elements {
            totalArgvStrBytes += arg.count + 1
        }
        let argvHeaderAligned = (argvPtrBytes + (ptrAlign - 1)) & ~(ptrAlign - 1)
        let totalArgvBytes = argvHeaderAligned + totalArgvStrBytes

        guard let argvRaw = allocator.allocate(bytes: totalArgvBytes, alignment: ptrAlign) else {
            throw IO.Error.fromErrno(12)  // ENOMEM
        }
        defer { allocator.deallocate(pointer: argvRaw) }

        let cArgv = argvRaw.bindMemory(to: UnsafePointer<CChar>?.self, capacity: argCount + 1)
        var strWriteCursor = argvRaw.advanced(by: argvHeaderAligned).assumingMemoryBound(to: CChar.self)

        // Write argv[0]
        if let override {
            override.withUnsafeBytes { raw in
                if let base = raw.baseAddress {
                    let dst = strWriteCursor.withMemoryRebound(to: UInt8.self, capacity: override.count + 1) { $0 }
                    dst.initialize(from: base.assumingMemoryBound(to: UInt8.self), count: override.count)
                    dst[override.count] = 0
                }
            }
        } else {
            resolvedPath.withCString { src in
                strWriteCursor.initialize(from: src, count: resolvedPath.utf8.count + 1)
            }
        }
        cArgv[0] = UnsafePointer(strWriteCursor)
        strWriteCursor = strWriteCursor.advanced(by: resolvedFirstArgLen)

        // Write remaining arguments
        for (i, arg) in configuration.arguments.elements.enumerated() {
            let len = arg.count + 1
            arg.withUnsafeBytes { raw in
                if let base = raw.baseAddress {
                    let dst = strWriteCursor.withMemoryRebound(to: UInt8.self, capacity: len) { $0 }
                    dst.initialize(from: base.assumingMemoryBound(to: UInt8.self), count: arg.count)
                    dst[arg.count] = 0
                }
            }
            cArgv[i + 1] = UnsafePointer(strWriteCursor)
            strWriteCursor = strWriteCursor.advanced(by: len)
        }
        cArgv[argCount] = nil

        // 4. Prepare C envp array using single contiguous block from procedural allocator
        var cEnvpBase: UnsafePointer<UnsafePointer<CChar>?>?
        var envpRaw: UnsafeMutableRawPointer?
        defer {
            if let envpRaw {
                allocator.deallocate(pointer: envpRaw)
            }
        }

        switch configuration.environment.config {
        case .inherit(let overrides):
            if overrides.isEmpty {
                cEnvpBase = nil  // Use host environ directly
            } else {
                packInheritedEnv(overrides)
            }
        case .custom(let dict):
            packCustomEnv(dict)
        case .rawBytes(let rawEntries):
            packRawEnvEntries(rawEntries)
        }

        func packCustomEnv(_ dict: [Environment.Key: String]) {
            let envCount = dict.count
            let envpPtrBytes = (envCount + 1) * ptrStride
            var envStrBytes = 0
            for (k, v) in dict {
                envStrBytes += k.rawValue.utf8.count + 1 + v.utf8.count + 1
            }
            let envHeaderAligned = (envpPtrBytes + (ptrAlign - 1)) & ~(ptrAlign - 1)
            let totalEnvBytes = envHeaderAligned + envStrBytes

            if let raw = allocator.allocate(bytes: totalEnvBytes, alignment: ptrAlign) {
                envpRaw = raw
                let cEnvp = raw.bindMemory(to: UnsafePointer<CChar>?.self, capacity: envCount + 1)
                var envCursor = raw.advanced(by: envHeaderAligned).assumingMemoryBound(to: CChar.self)
                var idx = 0
                for (k, v) in dict {
                    let kCount = k.rawValue.utf8.count
                    let vCount = v.utf8.count
                    let totalLen = kCount + 1 + vCount + 1
                    let dst = envCursor.withMemoryRebound(to: UInt8.self, capacity: totalLen) { $0 }
                    k.rawValue.withCString { src in
                        dst.initialize(from: UnsafeRawPointer(src).assumingMemoryBound(to: UInt8.self), count: kCount)
                    }
                    dst[kCount] = UInt8(ascii: "=")
                    v.withCString { src in
                        (dst + kCount + 1).initialize(
                            from: UnsafeRawPointer(src).assumingMemoryBound(to: UInt8.self), count: vCount)
                    }
                    dst[kCount + 1 + vCount] = 0
                    cEnvp[idx] = UnsafePointer(envCursor)
                    envCursor = envCursor.advanced(by: totalLen)
                    idx += 1
                }
                cEnvp[envCount] = nil
                cEnvpBase = UnsafePointer(cEnvp)
            }
        }

        func packInheritedEnv(_ overrides: [Environment.Key: String?]) {
            var entryCount = 0
            var envStrBytes = 0
            var seenKeys: [Environment.Key] = []
            seenKeys.reserveCapacity(overrides.count)

            if let environPtr = core_get_environ() {
                var cur = environPtr
                while let entry = cur.pointee {
                    if let eq = strchr(entry, Int32(UInt8(ascii: "="))) {
                        let keyLen = eq - entry
                        var isOverridden = false
                        for (k, v) in overrides {
                            if k.rawValue.utf8.count == keyLen, strncmp(entry, k.rawValue, keyLen) == 0 {
                                isOverridden = true
                                if !seenKeys.contains(k) { seenKeys.append(k) }
                                if let v {
                                    entryCount += 1
                                    envStrBytes += keyLen + 1 + v.utf8.count + 1
                                }
                                break
                            }
                        }
                        if !isOverridden {
                            entryCount += 1
                            envStrBytes += strlen(entry) + 1
                        }
                    }
                    cur += 1
                }
            }

            for (k, v) in overrides {
                if let v, !seenKeys.contains(k) {
                    entryCount += 1
                    envStrBytes += k.rawValue.utf8.count + 1 + v.utf8.count + 1
                }
            }

            let envpPtrBytes = (entryCount + 1) * ptrStride
            let envHeaderAligned = (envpPtrBytes + (ptrAlign - 1)) & ~(ptrAlign - 1)
            let totalEnvBytes = envHeaderAligned + envStrBytes

            if let raw = allocator.allocate(bytes: totalEnvBytes, alignment: ptrAlign) {
                envpRaw = raw
                let cEnvp = raw.bindMemory(to: UnsafePointer<CChar>?.self, capacity: entryCount + 1)
                var envCursor = raw.advanced(by: envHeaderAligned).assumingMemoryBound(to: CChar.self)
                var idx = 0

                if let environPtr = core_get_environ() {
                    var cur = environPtr
                    while let entry = cur.pointee {
                        if let eq = strchr(entry, Int32(UInt8(ascii: "="))) {
                            let keyLen = eq - entry
                            var overrideVal: String??
                            for (k, v) in overrides {
                                if k.rawValue.utf8.count == keyLen, strncmp(entry, k.rawValue, keyLen) == 0 {
                                    overrideVal = .some(v)
                                    break
                                }
                            }
                            if let overrideVal {
                                if let v = overrideVal {
                                    let vCount = v.utf8.count
                                    let totalLen = keyLen + 1 + vCount + 1
                                    let dst = envCursor.withMemoryRebound(to: UInt8.self, capacity: totalLen) { $0 }
                                    dst.initialize(
                                        from: UnsafeRawPointer(entry).assumingMemoryBound(to: UInt8.self), count: keyLen
                                    )
                                    dst[keyLen] = UInt8(ascii: "=")
                                    v.withCString { src in
                                        (dst + keyLen + 1).initialize(
                                            from: UnsafeRawPointer(src).assumingMemoryBound(to: UInt8.self),
                                            count: vCount)
                                    }
                                    dst[keyLen + 1 + vCount] = 0
                                    cEnvp[idx] = UnsafePointer(envCursor)
                                    envCursor = envCursor.advanced(by: totalLen)
                                    idx += 1
                                }
                            } else {
                                let totalLen = strlen(entry) + 1
                                envCursor.initialize(from: entry, count: totalLen)
                                cEnvp[idx] = UnsafePointer(envCursor)
                                envCursor = envCursor.advanced(by: totalLen)
                                idx += 1
                            }
                        }
                        cur += 1
                    }
                }

                for (k, v) in overrides {
                    if let v, !seenKeys.contains(k) {
                        let kCount = k.rawValue.utf8.count
                        let vCount = v.utf8.count
                        let totalLen = kCount + 1 + vCount + 1
                        let dst = envCursor.withMemoryRebound(to: UInt8.self, capacity: totalLen) { $0 }
                        k.rawValue.withCString { src in
                            dst.initialize(
                                from: UnsafeRawPointer(src).assumingMemoryBound(to: UInt8.self), count: kCount)
                        }
                        dst[kCount] = UInt8(ascii: "=")
                        v.withCString { src in
                            (dst + kCount + 1).initialize(
                                from: UnsafeRawPointer(src).assumingMemoryBound(to: UInt8.self), count: vCount)
                        }
                        dst[kCount + 1 + vCount] = 0
                        cEnvp[idx] = UnsafePointer(envCursor)
                        envCursor = envCursor.advanced(by: totalLen)
                        idx += 1
                    }
                }

                cEnvp[entryCount] = nil
                cEnvpBase = UnsafePointer(cEnvp)
            }
        }

        func packRawEnvEntries(_ entries: [[UInt8]]) {
            let envCount = entries.count
            let envpPtrBytes = (envCount + 1) * ptrStride
            var envStrBytes = 0
            for entry in entries {
                let trimmedCount = entry.last == 0 ? max(0, entry.count - 1) : entry.count
                envStrBytes += trimmedCount + 1
            }
            let envHeaderAligned = (envpPtrBytes + (ptrAlign - 1)) & ~(ptrAlign - 1)
            let totalEnvBytes = envHeaderAligned + envStrBytes

            if let raw = allocator.allocate(bytes: totalEnvBytes, alignment: ptrAlign) {
                envpRaw = raw
                let cEnvp = raw.bindMemory(to: UnsafePointer<CChar>?.self, capacity: envCount + 1)
                var envCursor = raw.advanced(by: envHeaderAligned).assumingMemoryBound(to: CChar.self)
                for (idx, entry) in entries.enumerated() {
                    let trimmedCount = entry.last == 0 ? max(0, entry.count - 1) : entry.count
                    let len = trimmedCount + 1
                    entry.withUnsafeBytes { rawBuf in
                        if let base = rawBuf.baseAddress {
                            let dst = envCursor.withMemoryRebound(to: UInt8.self, capacity: len) { $0 }
                            dst.initialize(from: base.assumingMemoryBound(to: UInt8.self), count: trimmedCount)
                            dst[trimmedCount] = 0
                        }
                    }
                    cEnvp[idx] = UnsafePointer(envCursor)
                    envCursor = envCursor.advanced(by: len)
                }
                cEnvp[envCount] = nil
                cEnvpBase = UnsafePointer(cEnvp)
            }
        }

        // 5. Invoke backend spawn hook
        var childPid: Int32 = -1
        var childPidFd: Int32 = -1

        let opts = configuration.platformOptions
        let hasCredentials =
            (opts.userID != nil || opts.groupID != nil
                || (opts.supplementaryGroups != nil && !opts.supplementaryGroups!.isEmpty))

        var sgroupsArray: [UInt32] = []
        if let sgroups = opts.supplementaryGroups {
            sgroupsArray = sgroups.map { UInt32($0) }
        }

        var actions = core_spawn_file_actions_t(
            stdin_fd: stdinChildFd,
            stdout_fd: stdoutChildFd,
            stderr_fd: stderrChildFd,
            working_dir: nil,
            create_session: opts.createSession ? 1 : 0,
            process_group_id: opts.processGroupID.map { Int32($0) } ?? -1,
            has_credentials: hasCredentials ? 1 : 0,
            user_id: opts.userID.map { UInt32($0) } ?? 0,
            group_id: opts.groupID.map { UInt32($0) } ?? 0,
            sgroups_count: Int32(sgroupsArray.count),
            sgroups: nil,
            qos_class: Int32(opts.qualityOfService.rawValue),
            configurator: nil,
            configurator_ctx: nil
        )

        #if canImport(Darwin)
            typealias SpawnConfigFn =
                @Sendable (inout posix_spawnattr_t?, inout posix_spawn_file_actions_t?) throws -> Void
            if opts.preSpawnProcessConfigurator != nil {
                actions.configurator = { ctx, attrs, fas in
                    guard let ctx else { return 0 }
                    let config = ctx.assumingMemoryBound(to: SpawnConfigFn.self).pointee
                    let attrPtr = attrs.assumingMemoryBound(to: posix_spawnattr_t?.self)
                    let faPtr = fas.assumingMemoryBound(to: posix_spawn_file_actions_t?.self)
                    do {
                        try config(&attrPtr.pointee, &faPtr.pointee)
                        return 0
                    } catch {
                        return 1  // EPERM
                    }
                }
            }
        #endif

        let spawnError: Int32 = resolvedPath.withCString { cPath in
            let argvBase = UnsafePointer(cArgv)
            return sgroupsArray.withUnsafeBufferPointer { sgroupsBuf in
                actions.sgroups = sgroupsBuf.baseAddress
                let invokeSpawn = { (actionsPtr: UnsafePointer<core_spawn_file_actions_t>) -> Int32 in
                    backend.processSpawn(
                        outPid: &childPid,
                        outPidFd: &childPidFd,
                        path: cPath,
                        argv: argvBase,
                        envp: cEnvpBase,
                        actions: actionsPtr
                    )
                }
                let runSpawn = { () -> Int32 in
                    #if canImport(Darwin)
                        if let spawnConfig = opts.preSpawnProcessConfigurator {
                            return withUnsafePointer(to: spawnConfig) { configPtr in
                                actions.configurator_ctx = UnsafeMutableRawPointer(mutating: configPtr)
                                return withUnsafePointer(to: actions, invokeSpawn)
                            }
                        }
                    #endif
                    return withUnsafePointer(to: actions, invokeSpawn)
                }
                if let workingDirectory = configuration.workingDirectory {
                    return workingDirectory.withCString { cDir in
                        actions.working_dir = cDir
                        return runSpawn()
                    }
                }
                return runSpawn()
            }
        }

        // 6. Child ends of pipes must be closed in parent through backend
        if let f = stdinChildFile { _ = backend.close(f.release()) }
        if let f = stdoutChildFile { _ = backend.close(f.release()) }
        if let f = stderrChildFile { _ = backend.close(f.release()) }

        if spawnError != 0 {
            throw IO.Error.fromErrno(spawnError)
        }

        return ChildProcess(
            pid: childPid,
            pidfd: childPidFd,
            backend: backend,
            stdin: consume stdinParent,
            stdout: consume stdoutParent,
            stderr: consume stderrParent
        )
    }
}
