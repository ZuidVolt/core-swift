#if Process
    // Sources/Core/OS/Process/Platforms/Process+Platform.swift

    #if !Embedded

        import CoreCxx

        #if canImport(Darwin)
            import Darwin
        #elseif canImport(Glibc)
            import Glibc
        #elseif canImport(Musl)
            import Musl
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
                let allocator = configuration.effectiveAllocator(allocator)
                let preparation = configuration.preparation
                let environment: Environment
                // Environment validation maps to invalidArgument here: spawn's typed
                // throws(IO.Error) cannot carry SubprocessError (async run
                // pre-validates for exact fidelity).
                do {
                    try configuration.environment.validate()
                    environment = try preparation?.environment(configuration.environment) ?? configuration.environment
                    if preparation != nil { try environment.validate() }
                } catch {
                    throw IO.Error.invalidArgument
                }
                // 1. Resolve executable path
                let resolvedPath: String
                do {
                    if let preparation {
                        resolvedPath = try configuration.executable.resolveExecutablePath(
                            in: environment, preparation: preparation)
                    } else {
                        resolvedPath = try configuration.executable.resolveExecutablePath(in: environment)
                    }
                } catch {
                    throw IO.Error.notFound
                }

                // 2. Setup standard stream pipes and file descriptors
                let streams = try Self.makeSpawnStreams(
                    stdin: consume stdin, stdout: consume stdout, stderr: consume stderr, backend: backend)

                // 3. Prepare C argv array using single contiguous block from procedural allocator
                let argCount = 1 + configuration.arguments.count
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
                let argvBlock = PackedBlock(raw: argvRaw, bytes: totalArgvBytes, allocator: allocator)

                let cArgv = argvBlock.raw.bindMemory(to: UnsafePointer<CChar>?.self, capacity: argCount + 1)
                var strWriteCursor = argvBlock.raw.advanced(by: argvHeaderAligned).assumingMemoryBound(to: CChar.self)

                // Write argv[0]
                if let override {
                    override.withUnsafeBytes { raw in
                        if let base = raw.baseAddress {
                            let dst = strWriteCursor.withMemoryRebound(to: UInt8.self, capacity: override.count + 1) {
                                $0
                            }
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
                var envBlock: PackedBlock?

                switch environment.config {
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
                        envBlock = PackedBlock(raw: raw, bytes: totalEnvBytes, allocator: allocator)
                        let cEnvp = raw.bindMemory(to: UnsafePointer<CChar>?.self, capacity: envCount + 1)
                        var envCursor = raw.advanced(by: envHeaderAligned).assumingMemoryBound(to: CChar.self)
                        var idx = 0
                        for (k, v) in dict {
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
                        cEnvp[envCount] = nil
                        cEnvpBase = UnsafePointer(cEnvp)
                    }
                }

                func packInheritedEnv(_ overrides: [Environment.Key: String?]) {
                    let borrowedEnvironment = HostProcessEnvironment.borrowedEnvironment()
                    var entryCount = 0
                    var envStrBytes = 0
                    var seenKeys: [Environment.Key] = []
                    seenKeys.reserveCapacity(overrides.count)

                    if let environPtr = borrowedEnvironment {
                        var cur = environPtr
                        while let entry = cur.pointee {
                            if let eq = strchr(entry, Int32(UInt8(ascii: "="))) {
                                let keyLen = UnsafePointer(eq) - entry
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
                        envBlock = PackedBlock(raw: raw, bytes: totalEnvBytes, allocator: allocator)
                        let cEnvp = raw.bindMemory(to: UnsafePointer<CChar>?.self, capacity: entryCount + 1)
                        var envCursor = raw.advanced(by: envHeaderAligned).assumingMemoryBound(to: CChar.self)
                        var idx = 0

                        if let environPtr = borrowedEnvironment {
                            var cur = environPtr
                            while let entry = cur.pointee {
                                if let eq = strchr(entry, Int32(UInt8(ascii: "="))) {
                                    let keyLen = UnsafePointer(eq) - entry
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
                                            let dst = envCursor.withMemoryRebound(to: UInt8.self, capacity: totalLen) {
                                                $0
                                            }
                                            dst.initialize(
                                                from: UnsafeRawPointer(entry).assumingMemoryBound(to: UInt8.self),
                                                count: keyLen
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
                        envBlock = PackedBlock(raw: raw, bytes: totalEnvBytes, allocator: allocator)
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

                if cEnvpBase == nil {
                    switch environment.config {
                    case .inherit(let overrides) where overrides.isEmpty:
                        break
                    default:
                        throw IO.Error.fromErrno(12)
                    }
                }

                let opts = configuration.platformOptions
                let workingDirectory = configuration.workingDirectory

                // 5. Invoke backend spawn hook via the shared tail.
                let argvBase = UnsafePointer(cArgv)
                let child = try Self.finishSpawn(
                    resolvedPath: resolvedPath,
                    argv: argvBase,
                    envp: cEnvpBase,
                    streams: consume streams,
                    workingDirectory: workingDirectory,
                    platformOptions: opts,
                    strictExecutablePath: preparation != nil,
                    backend: backend
                )
                // Lifetime anchor: envBlock is only ever freed, never read, so name
                // its end of life explicitly (also silences written-never-read).
                withExtendedLifetime(envBlock) {}
                return child
            }
        }

        extension Subprocess {
            /// Spawns a child process from allocator-backed vectors, borrowing them.
            ///
            /// The caller owns `arguments`/`environment` (typically in an `Arena`);
            /// `argv`/`envp` are packed into a single `allocator` block with no heap
            /// `String`/`Array`/`Dictionary` traffic. Vectors must outlive the call but
            /// may be reused afterwards.
            public static func spawn(
                _ executable: Executable,
                arguments args: borrowing OwnedArgs,
                environment env: borrowing OwnedEnv,
                argv0Override: [UInt8]? = nil,
                workingDirectory: String? = nil,
                platformOptions: PlatformOptions = PlatformOptions(),
                preparation: ProcessPreparation? = nil,
                stdin: consuming Redirection = .inherit,
                stdout: consuming Redirection = .inherit,
                stderr: consuming Redirection = .inherit,
                allocator: Allocator = .default,
                backend: IO.Backend = FS.File.backend
            ) throws(IO.Error) -> ChildProcess {
                // 0. Validate environment entries (same POSIX rules as hosted paths;
                // typed throws maps to invalidArgument — see hosted spawn).
                do {
                    try env.withSpans { blob, offsets in
                        try blob.withUnsafeBufferPointer { buf in
                            guard let base = buf.baseAddress else { return }
                            for i in 0..<offsets.count {
                                let start = offsets[i]
                                let next = (i + 1 < offsets.count) ? offsets[i + 1] : blob.count
                                try Environment.validateRawEntry(
                                    UnsafeBufferPointer(start: base + start, count: next - start))
                            }
                        }
                    }
                } catch {
                    throw IO.Error.invalidArgument
                }
                let resolvedPath: String
                switch executable.storage {
                case .path(let path):
                    resolvedPath = path
                case .executable:
                    let pathKey: StaticString = "PATH"
                    let pathValue =
                        pathKey.withStringSpan { key in
                            env.firstValue(forKey: key.asSpan())
                        } ?? (preparation != nil ? preparation?.fallbackPathValue : HostProcessEnvironment.pathValue())
                    do {
                        resolvedPath = try executable.resolveExecutablePath(
                            withPathValue: pathValue, executableProbe: preparation?.executableProbe)
                    } catch {
                        throw IO.Error.notFound
                    }
                }

                // 2. Setup standard stream pipes and file descriptors
                let streams = try Self.makeSpawnStreams(
                    stdin: consume stdin, stdout: consume stdout, stderr: consume stderr, backend: backend)

                // 3. Pack argv from the vector blob (argv[0] = override ?? resolved path).
                let ptrAlign = MemoryLayout<UnsafePointer<CChar>?>.alignment
                let ptrStride = MemoryLayout<UnsafePointer<CChar>?>.stride
                let argCount = 1 + args.count
                let argvPtrBytes = (argCount + 1) * ptrStride
                let resolvedFirstArgLen = (argv0Override?.count ?? resolvedPath.utf8.count) + 1
                var totalArgvStrBytes = resolvedFirstArgLen
                args.withSpans { blob, offsets in
                    for i in 0..<offsets.count {
                        let start = offsets[i]
                        let next = (i + 1 < offsets.count) ? offsets[i + 1] : blob.count
                        totalArgvStrBytes += (next - start)
                    }
                }
                let argvHeaderAligned = (argvPtrBytes + (ptrAlign - 1)) & ~(ptrAlign - 1)
                let totalArgvBytes = argvHeaderAligned + totalArgvStrBytes
                guard let argvRaw = allocator.allocate(bytes: totalArgvBytes, alignment: ptrAlign) else {
                    throw IO.Error.fromErrno(12)  // ENOMEM
                }
                let argvBlock = PackedBlock(raw: argvRaw, bytes: totalArgvBytes, allocator: allocator)
                let cArgv = argvBlock.raw.bindMemory(to: UnsafePointer<CChar>?.self, capacity: argCount + 1)
                var strWriteCursor = argvBlock.raw.advanced(by: argvHeaderAligned).assumingMemoryBound(to: CChar.self)
                if let argv0Override {
                    argv0Override.withUnsafeBytes { raw in
                        if let base = raw.baseAddress {
                            let dst = strWriteCursor.withMemoryRebound(
                                to: UInt8.self, capacity: argv0Override.count + 1
                            ) {
                                $0
                            }
                            dst.initialize(from: base.assumingMemoryBound(to: UInt8.self), count: argv0Override.count)
                            dst[argv0Override.count] = 0
                        }
                    }
                } else {
                    resolvedPath.withCString { src in
                        strWriteCursor.initialize(from: src, count: resolvedPath.utf8.count + 1)
                    }
                }
                cArgv[0] = UnsafePointer(strWriteCursor)
                strWriteCursor = strWriteCursor.advanced(by: resolvedFirstArgLen)
                args.withSpans { blob, offsets in
                    for i in 0..<offsets.count {
                        let start = offsets[i]
                        let next = (i + 1 < offsets.count) ? offsets[i + 1] : blob.count
                        let len = next - start
                        blob.withUnsafeBufferPointer { buf in
                            if let base = buf.baseAddress {
                                let dst = strWriteCursor.withMemoryRebound(to: UInt8.self, capacity: len) { $0 }
                                dst.initialize(from: base + start, count: len)
                            }
                        }
                        cArgv[i + 1] = UnsafePointer(strWriteCursor)
                        strWriteCursor = strWriteCursor.advanced(by: len)
                    }
                }
                cArgv[argCount] = nil

                // 4. Pack envp from the vector blob (entries already NUL-terminated).
                var cEnvpBase: UnsafePointer<UnsafePointer<CChar>?>?
                var envBlock: PackedBlock?
                let envCount = env.count
                if envCount > 0 || preparation != nil {
                    let envpPtrBytes = (envCount + 1) * ptrStride
                    var envStrBytes = 0
                    env.withSpans { blob, offsets in
                        for i in 0..<offsets.count {
                            let start = offsets[i]
                            let next = (i + 1 < offsets.count) ? offsets[i + 1] : blob.count
                            envStrBytes += (next - start)
                        }
                    }
                    let envHeaderAligned = (envpPtrBytes + (ptrAlign - 1)) & ~(ptrAlign - 1)
                    let totalEnvBytes = envHeaderAligned + envStrBytes
                    guard let raw = allocator.allocate(bytes: totalEnvBytes, alignment: ptrAlign) else {
                        throw IO.Error.fromErrno(12)  // ENOMEM
                    }
                    envBlock = PackedBlock(raw: raw, bytes: totalEnvBytes, allocator: allocator)
                    let cEnvp = raw.bindMemory(to: UnsafePointer<CChar>?.self, capacity: envCount + 1)
                    var envCursor = raw.advanced(by: envHeaderAligned).assumingMemoryBound(to: CChar.self)
                    env.withSpans { blob, offsets in
                        blob.withUnsafeBufferPointer { buf in
                            guard let base = buf.baseAddress else { return }
                            for idx in 0..<offsets.count {
                                let start = offsets[idx]
                                let next = (idx + 1 < offsets.count) ? offsets[idx + 1] : blob.count
                                let len = next - start
                                let dst = envCursor.withMemoryRebound(to: UInt8.self, capacity: len) { $0 }
                                dst.initialize(from: base + start, count: len)
                                cEnvp[idx] = UnsafePointer(envCursor)
                                envCursor = envCursor.advanced(by: len)
                            }
                        }
                    }
                    cEnvp[envCount] = nil
                    cEnvpBase = UnsafePointer(cEnvp)
                }

                let opts = platformOptions

                // 5. Invoke backend spawn hook via the shared tail.
                let argvBase = UnsafePointer(cArgv)
                let child = try Self.finishSpawn(
                    resolvedPath: resolvedPath,
                    argv: argvBase,
                    envp: cEnvpBase,
                    streams: consume streams,
                    workingDirectory: workingDirectory,
                    platformOptions: opts,
                    strictExecutablePath: preparation != nil,
                    backend: backend
                )
                // Lifetime anchor: envBlock is only ever freed, never read, so name
                // its end of life explicitly (also silences written-never-read).
                withExtendedLifetime(envBlock) {}
                return child
            }

            /// Spawns a child process from allocator-backed vectors with a span-typed
            /// working directory.
            ///
            /// The span is resolved to an owned `String` immediately (it cannot be
            /// stored); hosted-only like `Executable.at(PathSpan)`.
            public static func spawn(
                _ executable: Executable,
                arguments args: borrowing OwnedArgs,
                environment env: borrowing OwnedEnv,
                argv0Override: [UInt8]? = nil,
                workingDirectory: borrowing PathSpan,
                platformOptions: PlatformOptions = PlatformOptions(),
                preparation: ProcessPreparation? = nil,
                stdin: consuming Redirection = .inherit,
                stdout: consuming Redirection = .inherit,
                stderr: consuming Redirection = .inherit,
                allocator: Allocator = .default,
                backend: IO.Backend = FS.File.backend
            ) throws(IO.Error) -> ChildProcess {
                try spawn(
                    executable,
                    arguments: args,
                    environment: env,
                    argv0Override: argv0Override,
                    workingDirectory: workingDirectory.toString(),
                    platformOptions: platformOptions,
                    preparation: preparation,
                    stdin: stdin,
                    stdout: stdout,
                    stderr: stderr,
                    allocator: allocator,
                    backend: backend
                )
            }

            /// Spawns a child process from allocator-backed vectors with an
            /// inline-buffer working directory.
            ///
            /// `PathBuffer` is owned, so unlike `PathSpan` this composes anywhere;
            /// stored as an owned `String` on entry.
            public static func spawn<let N: Int>(
                _ executable: Executable,
                arguments args: borrowing OwnedArgs,
                environment env: borrowing OwnedEnv,
                argv0Override: [UInt8]? = nil,
                workingDirectory: PathBuffer<N>,
                platformOptions: PlatformOptions = PlatformOptions(),
                preparation: ProcessPreparation? = nil,
                stdin: consuming Redirection = .inherit,
                stdout: consuming Redirection = .inherit,
                stderr: consuming Redirection = .inherit,
                allocator: Allocator = .default,
                backend: IO.Backend = FS.File.backend
            ) throws(IO.Error) -> ChildProcess {
                try spawn(
                    executable,
                    arguments: args,
                    environment: env,
                    argv0Override: argv0Override,
                    workingDirectory: workingDirectory.toString(),
                    platformOptions: platformOptions,
                    preparation: preparation,
                    stdin: stdin,
                    stdout: stdout,
                    stderr: stderr,
                    allocator: allocator,
                    backend: backend
                )
            }
        }

        // MARK: - Packed allocation guard

        /// A single allocator-backed argv/envp block that frees itself with its exact
        /// byte size on scope exit. Collapses the allocate/track-size/defer-free
        /// bookkeeping at every packing site into one value: construct it after a
        /// successful `allocate` (or assign the `Optional` in fallible pack paths)
        /// and the block lives exactly until the enclosing spawn returns.
        private struct PackedBlock: ~Copyable {
            let raw: UnsafeMutableRawPointer
            let bytes: Int
            let allocator: Allocator

            @inlinable
            init(raw: UnsafeMutableRawPointer, bytes: Int, allocator: Allocator) {
                self.raw = raw
                self.bytes = bytes
                self.allocator = allocator
            }

            deinit { allocator.deallocate(pointer: raw, bytes: bytes) }
        }

        // MARK: - Shared spawn plumbing

        /// Child-end fds plus both ends of every redirected stream for one spawn.
        private struct SpawnStreams: ~Copyable {
            var stdinParent: FS.File?
            var stdoutParent: FS.File?
            var stderrParent: FS.File?
            var stdinChildFd: Int32 = -1
            var stdoutChildFd: Int32 = -1
            var stderrChildFd: Int32 = -1
            var stdinChildFile: FS.File?
            var stdoutChildFile: FS.File?
            var stderrChildFile: FS.File?
        }

        extension Subprocess {
            /// Opens pipes/nulls and sorts parent/child ends. Shared by every spawn path.
            /// On throw, the partially built streams deinit and close owned fds.
            private static func makeSpawnStreams(
                stdin: consuming Redirection,
                stdout: consuming Redirection,
                stderr: consuming Redirection,
                backend: IO.Backend
            ) throws(IO.Error) -> SpawnStreams {
                var streams = SpawnStreams()

                // Stdin setup
                switch consume stdin {
                case .inherit:
                    streams.stdinChildFd = -1
                case .null:
                    let nullFd = backend.open("/dev/null", 0, 0)
                    if nullFd < 0 { throw backend.lastError() }
                    streams.stdinChildFd = nullFd
                    streams.stdinChildFile = .some(FS.File(raw: nullFd))
                case .pipe:
                    let pipe = try IO.Pipe.make(nonBlocking: false, backend: backend)
                    streams.stdinChildFd = pipe.readEnd.rawFd
                    streams.stdinChildFile = .some(consume pipe.readEnd)
                    streams.stdinParent = .some(consume pipe.writeEnd)
                case .file(let file):
                    streams.stdinChildFd = file.rawFd
                    streams.stdinChildFile = .some(consume file)
                case .mergeIntoStdout:
                    // Meaningless for standard input: fail fast instead of misrouting.
                    throw IO.Error.invalidArgument
                }

                // Stdout setup
                switch consume stdout {
                case .inherit:
                    streams.stdoutChildFd = -1
                case .null:
                    let nullFd = backend.open("/dev/null", 1, 0)
                    if nullFd < 0 { throw backend.lastError() }
                    streams.stdoutChildFd = nullFd
                    streams.stdoutChildFile = .some(FS.File(raw: nullFd))
                case .pipe:
                    let pipe = try IO.Pipe.make(nonBlocking: false, backend: backend)
                    streams.stdoutChildFd = pipe.writeEnd.rawFd
                    streams.stdoutChildFile = .some(consume pipe.writeEnd)
                    streams.stdoutParent = .some(consume pipe.readEnd)
                case .file(let file):
                    streams.stdoutChildFd = file.rawFd
                    streams.stdoutChildFile = .some(consume file)
                case .mergeIntoStdout:
                    // Meaningless for standard output (nothing to merge into yet):
                    // fail fast instead of misrouting.
                    throw IO.Error.invalidArgument
                }

                // Stderr setup
                switch consume stderr {
                case .inherit:
                    streams.stderrChildFd = -1
                case .mergeIntoStdout:
                    // 2>&1: duplicate stdout's child descriptor so both streams share
                    // one pipe or file. Stdout was set up above, so its child file is
                    // already settled (borrowed here, never moved).
                    if let stdoutFd = streams.stdoutChildFile?.rawFd {
                        let dupFd = backend.duplicate(stdoutFd)
                        if dupFd >= 0 {
                            streams.stderrChildFd = dupFd
                            streams.stderrChildFile = .some(FS.File(raw: dupFd))
                        } else {
                            // Dup failed; fall back to inherit rather than misroute.
                            streams.stderrChildFd = -1
                        }
                    } else {
                        // Stdout itself was inherited: nothing owned to duplicate, so
                        // stderr inherits too (merged iff the parent merged them).
                        streams.stderrChildFd = -1
                    }
                case .null:
                    let nullFd = backend.open("/dev/null", 1, 0)
                    if nullFd < 0 { throw backend.lastError() }
                    streams.stderrChildFd = nullFd
                    streams.stderrChildFile = .some(FS.File(raw: nullFd))
                case .pipe:
                    let pipe = try IO.Pipe.make(nonBlocking: false, backend: backend)
                    streams.stderrChildFd = pipe.writeEnd.rawFd
                    streams.stderrChildFile = .some(consume pipe.writeEnd)
                    streams.stderrParent = .some(consume pipe.readEnd)
                case .file(let file):
                    streams.stderrChildFd = file.rawFd
                    streams.stderrChildFile = .some(consume file)
                }

                return streams
            }

            /// Shared spawn tail: file actions, backend hook, child-end close, handle.
            ///
            /// `argv`/`envp` point into caller-owned allocator memory that must outlive
            /// this call (callers hold a `PackedBlock` across it).
            @diagnose(
                UntypedThrows, as: ignored, reason: "Stored C-callback configurator; heterogeneous by FFI contract")
            private static func finishSpawn(
                resolvedPath: String,
                argv: UnsafePointer<UnsafePointer<CChar>?>,
                envp: UnsafePointer<UnsafePointer<CChar>?>?,
                streams: consuming SpawnStreams,
                workingDirectory: String?,
                platformOptions opts: PlatformOptions,
                strictExecutablePath: Bool = false,
                backend: IO.Backend
            ) throws(IO.Error) -> ChildProcess {
                var childPid: Int32 = -1
                var childPidFd: Int32 = -1

                let hasCredentials =
                    (opts.userID != nil || opts.groupID != nil
                        || (opts.supplementaryGroups != nil && !opts.supplementaryGroups!.isEmpty))

                var sgroupsArray: [UInt32] = []
                if let sgroups = opts.supplementaryGroups {
                    sgroupsArray = sgroups.map { UInt32($0) }
                }

                var actions = core_spawn_file_actions_t(
                    stdin_fd: streams.stdinChildFd,
                    stdout_fd: streams.stdoutChildFd,
                    stderr_fd: streams.stderrChildFd,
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
                    configurator_ctx: nil,
                    strict_executable_path: strictExecutablePath ? 1 : 0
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
                    sgroupsArray.withUnsafeBufferPointer { sgroupsBuf in
                        actions.sgroups = sgroupsBuf.baseAddress
                        let invokeSpawn = { (actionsPtr: UnsafePointer<core_spawn_file_actions_t>) -> Int32 in
                            backend.processSpawn(
                                outPid: &childPid,
                                outPidFd: &childPidFd,
                                path: cPath,
                                argv: argv,
                                envp: envp,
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
                        if let workingDirectory {
                            return workingDirectory.withCString { cDir in
                                actions.working_dir = cDir
                                return runSpawn()
                            }
                        }
                        return runSpawn()
                    }
                }

                // Child ends of pipes must be closed in parent through backend
                if let f = consume streams.stdinChildFile { _ = backend.close(f.release()) }
                if let f = consume streams.stdoutChildFile { _ = backend.close(f.release()) }
                if let f = consume streams.stderrChildFile { _ = backend.close(f.release()) }

                if spawnError != 0 {
                    // Returned errno (not thread errno): scope it to the
                    // backend's platform or Linux EAGAIN-style codes mis-decode
                    // on simulated backends.
                    throw IO.Error.fromErrno(spawnError, platform: backend.platform)
                }

                return ChildProcess(
                    pid: childPid,
                    pidfd: childPidFd,
                    backend: backend,
                    stdin: consume streams.stdinParent,
                    stdout: consume streams.stdoutParent,
                    stderr: consume streams.stderrParent
                )
            }
        }
    #endif

#endif
