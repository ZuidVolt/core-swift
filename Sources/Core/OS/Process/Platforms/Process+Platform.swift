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

        var totalArgvStrBytes = resolvedPath.utf8.count + 1
        for arg in configuration.arguments.storage {
            totalArgvStrBytes += arg.utf8.count + 1
        }
        let argvHeaderAligned = (argvPtrBytes + (ptrAlign - 1)) & ~(ptrAlign - 1)
        let totalArgvBytes = argvHeaderAligned + totalArgvStrBytes

        guard let argvRaw = allocator.allocate(bytes: totalArgvBytes, alignment: ptrAlign) else {
            throw IO.Error.fromErrno(12)  // ENOMEM
        }
        defer { allocator.deallocate(pointer: argvRaw) }

        let cArgv = argvRaw.bindMemory(to: UnsafePointer<CChar>?.self, capacity: argCount + 1)
        var strWriteCursor = argvRaw.advanced(by: argvHeaderAligned).assumingMemoryBound(to: CChar.self)

        // Write resolvedPath as argv[0]
        resolvedPath.withCString { src in
            strWriteCursor.initialize(from: src, count: resolvedPath.utf8.count + 1)
        }
        cArgv[0] = UnsafePointer(strWriteCursor)
        strWriteCursor = strWriteCursor.advanced(by: resolvedPath.utf8.count + 1)

        // Write remaining arguments
        for (i, arg) in configuration.arguments.storage.enumerated() {
            let len = arg.utf8.count + 1
            arg.withCString { src in
                strWriteCursor.initialize(from: src, count: len)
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
                cEnvpBase = nil  // Use host environ
            } else {
                var fullDict: [String: String] = [:]
                if let environPtr = core_get_environ() {
                    var cur = environPtr
                    while let entry = cur.pointee {
                        let str = String(cString: entry)
                        if let eq = str.firstIndex(of: "=") {
                            let k = String(str[..<eq])
                            let v = String(str[str.index(after: eq)...])
                            fullDict[k] = v
                        }
                        cur += 1
                    }
                }
                for (k, v) in overrides {
                    if let v { fullDict[k.rawValue] = v } else { fullDict.removeValue(forKey: k.rawValue) }
                }
                packEnvDict(fullDict)
            }
        case .custom(let dict):
            var fullDict: [String: String] = [:]
            fullDict.reserveCapacity(dict.count)
            for (k, v) in dict {
                fullDict[k.rawValue] = v
            }
            packEnvDict(fullDict)
        }

        func packEnvDict(_ envDict: [String: String]) {
            let envCount = envDict.count
            let envpPtrBytes = (envCount + 1) * ptrStride
            var envStrBytes = 0
            for (k, v) in envDict {
                envStrBytes += k.utf8.count + 1 + v.utf8.count + 1  // "KEY=VALUE\0"
            }
            let envHeaderAligned = (envpPtrBytes + (ptrAlign - 1)) & ~(ptrAlign - 1)
            let totalEnvBytes = envHeaderAligned + envStrBytes

            if let raw = allocator.allocate(bytes: totalEnvBytes, alignment: ptrAlign) {
                envpRaw = raw
                let cEnvp = raw.bindMemory(to: UnsafePointer<CChar>?.self, capacity: envCount + 1)
                var envCursor = raw.advanced(by: envHeaderAligned).assumingMemoryBound(to: CChar.self)
                var idx = 0
                for (k, v) in envDict {
                    let entry = "\(k)=\(v)"
                    let len = entry.utf8.count + 1
                    entry.withCString { src in
                        envCursor.initialize(from: src, count: len)
                    }
                    cEnvp[idx] = UnsafePointer(envCursor)
                    envCursor = envCursor.advanced(by: len)
                    idx += 1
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
