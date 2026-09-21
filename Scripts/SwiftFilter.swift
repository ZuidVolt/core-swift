import Foundation

#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#endif

// MARK: - Global Process & Terminal State

nonisolated(unsafe) var gSlaveFD: Int32 = -1
nonisolated(unsafe) var gChildPID: pid_t = -1

// MARK: - Self-Recompilation Verification

func mtime(of path: String) -> Date? {
    guard let attrs = try? FileManager.default.attributesOfItem(atPath: path),
        let date = attrs[.modificationDate] as? Date
    else {
        return nil
    }
    return date
}

func which(_ tool: String) -> String {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/which")
    process.arguments = [tool]
    let pipe = Pipe()
    process.standardOutput = pipe
    try? process.run()
    process.waitUntilExit()
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    let output = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    return output.isEmpty ? tool : output
}

func checkSelfRecompile() {
    let scriptPath = "Scripts/SwiftFilter.swift"
    let binPath = "Scripts/SwiftFilter"
    let currentExecutable = URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL.path

    if _slowPath(currentExecutable == URL(fileURLWithPath: binPath).standardizedFileURL.path),
        let s = mtime(of: scriptPath),
        let b = mtime(of: binPath),
        _slowPath(s > b)
    {
        fputs("⚙ SwiftFilter.swift modified; recompiling with -Ounchecked...\n", stderr)
        let swiftc = which("swiftc")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: swiftc)
        process.arguments = ["-Ounchecked", scriptPath, "-o", binPath]
        try? process.run()
        process.waitUntilExit()

        guard _fastPath(process.terminationStatus == 0) else {
            fputs("Failed to recompile SwiftFilter\n", stderr)
            exit(1)
        }

        var cArgs = CommandLine.arguments.map { strdup($0) }
        cArgs.append(nil)
        execv(binPath, cArgs)
    }
}

// MARK: - Fast Byte Parsing & In-Place ANSI Skipping

@inline(__always)
func skipANSI(_ buffer: UnsafeBufferPointer<UInt8>, from start: Int) -> Int {
    let count = buffer.count
    guard _slowPath(start < count && buffer[start] == 0x1B) else { return start }
    var i = start + 1
    guard _fastPath(i < count) else { return count }

    let next = buffer[i]
    if _fastPath(next == 0x5B) {  // '[' CSI sequence
        i += 1
        while i < count {
            let c = buffer[i]
            if _slowPath(c >= 0x40 && c <= 0x7E) {
                return i + 1
            }
            i += 1
        }
        return i
    } else if _slowPath(next == 0x5D) {  // ']' OSC sequence
        i += 1
        while i < count {
            if _slowPath(buffer[i] == 0x07) { return i + 1 }
            if _slowPath(buffer[i] == 0x1B && i + 1 < count && buffer[i + 1] == 0x5C) {
                return i + 2
            }
            i += 1
        }
        return i
    } else {
        return i + 1
    }
}

@inline(__always)
func matchesPrefix(
    _ buffer: UnsafeBufferPointer<UInt8>,
    _ prefix: StaticString,
    skipLeadingWhitespace: Bool = true
) -> Bool {
    let pCount = prefix.utf8CodeUnitCount
    guard _fastPath(pCount > 0) else { return true }
    let pPtr = prefix.utf8Start
    let count = buffer.count

    var i = 0
    if skipLeadingWhitespace {
        while i < count {
            let b = buffer[i]
            if _slowPath(b == 0x1B) {
                i = skipANSI(buffer, from: i)
            } else if b == 0x20 || b == 0x09 {
                i += 1
            } else {
                break
            }
        }
    }

    var pIdx = 0
    while i < count && pIdx < pCount {
        let b = buffer[i]
        if _slowPath(b == 0x1B) {
            i = skipANSI(buffer, from: i)
            continue
        }
        if _slowPath(b != pPtr[pIdx]) {
            return false
        }
        i += 1
        pIdx += 1
    }

    return pIdx == pCount
}

@inline(__always)
func containsSubstr(
    _ buffer: UnsafeBufferPointer<UInt8>,
    _ substr: StaticString
) -> Bool {
    let sCount = substr.utf8CodeUnitCount
    guard _fastPath(sCount > 0) else { return true }
    let sPtr = substr.utf8Start
    let bCount = buffer.count
    guard _fastPath(bCount >= sCount) else { return false }

    var i = 0
    let lastPossibleStart = bCount - sCount
    while i <= lastPossibleStart {
        let b = buffer[i]
        if _slowPath(b == 0x1B) {
            i = skipANSI(buffer, from: i)
            continue
        }

        if _slowPath(b == sPtr[0]) {
            var bIdx = i + 1
            var sIdx = 1
            var matched = true

            while sIdx < sCount {
                if _slowPath(bIdx >= bCount) {
                    matched = false
                    break
                }
                let cb = buffer[bIdx]
                if _slowPath(cb == 0x1B) {
                    bIdx = skipANSI(buffer, from: bIdx)
                    continue
                }
                if _slowPath(cb != sPtr[sIdx]) {
                    matched = false
                    break
                }
                bIdx += 1
                sIdx += 1
            }
            if _slowPath(matched) { return true }
        }
        i += 1
    }
    return false
}

// MARK: - Zero-Allocation Byte Range Extractors

@inline(__always)
func findSubstrRange(
    in buffer: UnsafeBufferPointer<UInt8>,
    substr: StaticString,
    from startIdx: Int = 0
) -> Int? {
    let sCount = substr.utf8CodeUnitCount
    guard sCount > 0 else { return startIdx }
    let sPtr = substr.utf8Start
    let bCount = buffer.count
    guard bCount >= sCount else { return nil }

    var i = startIdx
    let lastStart = bCount - sCount
    while i <= lastStart {
        if buffer[i] == sPtr[0] {
            var match = true
            for j in 1..<sCount {
                if buffer[i + j] != sPtr[j] {
                    match = false
                    break
                }
            }
            if match { return i }
        }
        i += 1
    }
    return nil
}

// MARK: - Compiler Diagnostic & Compact State Machine

struct DiagnosticFilterState {
    var isSuppressingDriverDump = false
    var hadFailure = false
    var isCompactTests = false
    var isCapturingFailureContext = false

    // Contiguous pre-allocated failure arena (zero heap allocations during capture)
    var failureBuffer: UnsafeMutablePointer<UInt8>
    var failureBufferCount: Int = 0
    let failureBufferCapacity: Int = 65536  // 64 KiB fits in L1D cache

    init(isCompact: Bool) {
        self.isCompactTests = isCompact
        self.failureBuffer = .allocate(capacity: failureBufferCapacity)
    }

    mutating func appendFailureBytes(_ slice: UnsafeBufferPointer<UInt8>, appendNewline: Bool = true) {
        let needed = slice.count + (appendNewline ? 1 : 0)
        guard failureBufferCount + needed <= failureBufferCapacity else { return }
        memcpy(failureBuffer + failureBufferCount, slice.baseAddress!, slice.count)
        failureBufferCount += slice.count
        if appendNewline {
            failureBuffer[failureBufferCount] = 0x0A
            failureBufferCount += 1
        }
    }

    mutating func deallocate() {
        failureBuffer.deallocate()
    }
}

@inline(__always)
func isDriverDumpStart(_ line: UnsafeBufferPointer<UInt8>) -> Bool {
    if matchesPrefix(line, "error: SwiftDriver") { return true }
    if matchesPrefix(line, "builtin-SwiftDriver") { return true }
    if matchesPrefix(line, "Failed frontend command:") { return true }
    if matchesPrefix(line, "Command line:") { return true }
    if containsSubstr(line, "failed with a nonzero exit code") { return true }
    return false
}

@inline(__always)
func isDiagnosticOrCodeContext(_ line: UnsafeBufferPointer<UInt8>) -> Bool {
    if containsSubstr(line, ": error:") || containsSubstr(line, ": warning:") || containsSubstr(line, ": note:")
        || containsSubstr(line, ": remark:") || containsSubstr(line, "Undefined symbols")
        || containsSubstr(line, "clang: error:") || containsSubstr(line, "ld: ")
    {
        return true
    }
    if containsSubstr(line, " | ") || matchesPrefix(line, "| ") {
        return true
    }
    if matchesPrefix(line, "[") || matchesPrefix(line, "Building for ") || matchesPrefix(line, "Build complete!")
        || matchesPrefix(line, "warning:")
    {
        return true
    }
    if containsSubstr(line, "Fatal error:") || containsSubstr(line, "Assertion failed:")
        || containsSubstr(line, "Segmentation fault") || containsSubstr(line, "Illegal instruction")
        || containsSubstr(line, "Bus error")
    {
        return true
    }
    return false
}

// MARK: - Zero-Allocation Stack-Formatted Suite Row Emitter

@inline(__always)
func writeFormattedSuiteRow(
    outFD: Int32,
    line: UnsafeBufferPointer<UInt8>,
    symbol: StaticString,
    symbolColor: StaticString,
    isFailure: Bool = false
) {
    guard let startQuote = findSubstrRange(in: line, substr: "Suite \"") else { return }
    let nameStart = startQuote + 7
    guard let endQuote = findSubstrRange(in: line, substr: "\"", from: nameStart) else { return }
    let nameLen = endQuote - nameStart

    var durStart = -1
    var durLen = 0
    if let after = findSubstrRange(in: line, substr: "after ", from: endQuote) {
        let ds = after + 6
        if let sec = findSubstrRange(in: line, substr: " seconds", from: ds) {
            durStart = ds
            durLen = sec - ds
        }
    }

    var knownIssuesCount = 0
    if let kw = findSubstrRange(in: line, substr: "with ", from: endQuote) {
        let numStart = kw + 5
        if let numEnd = findSubstrRange(in: line, substr: " known issue", from: numStart) {
            var val = 0
            for k in numStart..<numEnd {
                let c = line[k]
                if c >= 0x30 && c <= 0x39 {
                    val = val * 10 + Int(c - 0x30)
                }
            }
            knownIssuesCount = val
        }
    }

    // Assemble formatted row into a 256-byte stack-resident buffer
    var stackBuf = [UInt8](repeating: 0, count: 256)
    var cursor = 0

    @inline(__always)
    func appendBytes(_ str: StaticString) {
        let count = str.utf8CodeUnitCount
        memcpy(&stackBuf[cursor], str.utf8Start, count)
        cursor += count
    }

    @inline(__always)
    func appendSlice(_ start: Int, _ length: Int) {
        guard length > 0 else { return }
        memcpy(&stackBuf[cursor], line.baseAddress! + start, length)
        cursor += length
    }

    appendBytes("  ")
    appendBytes(symbolColor)
    appendBytes(symbol)
    appendBytes("\u{1B}[0m  ")

    // Pad suite name to 52 characters
    if nameLen > 52 {
        appendSlice(nameStart, 49)
        appendBytes("...")
    } else {
        appendSlice(nameStart, nameLen)
        let spaces = 52 - nameLen
        for _ in 0..<spaces {
            stackBuf[cursor] = 0x20
            cursor += 1
        }
    }

    if isFailure {
        appendBytes(" \u{1B}[1;31mFAILED\u{1B}[0m")
    }

    if durLen > 0 {
        appendBytes(" \u{1B}[90m(")
        appendSlice(durStart, durLen)
        appendBytes("s")
        if knownIssuesCount > 0 {
            appendBytes(", ")
            // Format integer to ASCII digits
            let s = String(knownIssuesCount)
            for b in s.utf8 {
                stackBuf[cursor] = b
                cursor += 1
            }
            appendBytes(" known issues")
        }
        appendBytes(")\u{1B}[0m")
    }
    stackBuf[cursor] = 0x0A
    cursor += 1

    _ = write(outFD, &stackBuf, cursor)
}

// MARK: - Line Evaluator

enum FilterAction {
    case writeOriginal
    case drop
}

func evaluateLine(
    _ line: UnsafeBufferPointer<UInt8>,
    outFD: Int32,
    state: inout DiagnosticFilterState
) -> FilterAction {
    // 1. Check for failure indicators
    if _slowPath(
        matchesPrefix(line, "error:") || containsSubstr(line, "*** TEST FAILED ***")
            || containsSubstr(line, "failed with a nonzero exit code"))
    {
        state.hadFailure = true
    }

    // 2. Command Invocation Dump Suppression
    if _slowPath(isDriverDumpStart(line)) {
        state.isSuppressingDriverDump = true
        return .drop
    }

    if _slowPath(state.isSuppressingDriverDump) {
        if _fastPath(isDiagnosticOrCodeContext(line)) {
            state.isSuppressingDriverDump = false
            return .writeOriginal
        }
        if matchesPrefix(line, "error: Build failed") {
            state.isSuppressingDriverDump = false
            return .writeOriginal
        }
        if matchesPrefix(line, "error: fatalError") {
            return .drop
        }
        let isIndented = line.first == 0x20 || line.first == 0x09
        if !isIndented && !matchesPrefix(line, "-") && !matchesPrefix(line, "/") {
            state.isSuppressingDriverDump = false
            return .writeOriginal
        }
        return .drop
    }

    if _slowPath(matchesPrefix(line, "error: fatalError")) {
        return .drop
    }

    // 3. Compact Tests Mode Filtering
    if state.isCompactTests {
        // Compiler diagnostics, build markers, crash reports pass through untouched
        if isDiagnosticOrCodeContext(line) {
            return .writeOriginal
        }

        // Detect genuine test failure: begin buffering failure context
        if containsSubstr(line, "recorded an issue at") || containsSubstr(line, "Expectation failed:") {
            state.hadFailure = true
            state.isCapturingFailureContext = true
            state.appendFailureBytes(line)
            return .drop
        }

        // Suppress redundant trailing test failure banner
        if matchesPrefix(line, "✘ Test \"") && containsSubstr(line, "failed after") && containsSubstr(line, "issue") {
            return .drop
        }

        // Context continuation buffering (diffs, ASTs, source frames, carets)
        if state.isCapturingFailureContext {
            let isIndented = line.first == 0x20 || line.first == 0x09
            if isIndented || containsSubstr(line, " | ") || matchesPrefix(line, "↳") || containsSubstr(line, "^") {
                state.appendFailureBytes(line)
                return .drop
            }
            state.isCapturingFailureContext = false
        }

        // Silence legacy XCTest noise and framework banners
        if matchesPrefix(line, "Test Suite 'All tests'") || matchesPrefix(line, "Executed 0 tests")
            || matchesPrefix(line, "↳ Testing Library Version:") || matchesPrefix(line, "↳ Target Platform:")
            || matchesPrefix(line, "◇ Test run started.")
        {
            return .drop
        }

        // Silence withKnownIssue passes and notes outside active failure frames
        if containsSubstr(line, "recorded a known issue at") || matchesPrefix(line, "━ Test \"")
            || matchesPrefix(line, "↳") || matchesPrefix(line, "note decision")
        {
            return .drop
        }

        // Silence individual test lifecycle (standard and parameterized)
        if matchesPrefix(line, "◇ Test") || matchesPrefix(line, "✔ Test \"") || matchesPrefix(line, "◇ Suite \"") {
            return .drop
        }

        // Suite Completion: PASS
        if matchesPrefix(line, "✔ Suite \"") {
            writeFormattedSuiteRow(
                outFD: outFD,
                line: line,
                symbol: "✔",
                symbolColor: "\u{1B}[32m",
                isFailure: false
            )
            return .drop
        }

        // Suite Completion: PASS WITH KNOWN ISSUES
        if matchesPrefix(line, "━ Suite \"") {
            writeFormattedSuiteRow(
                outFD: outFD,
                line: line,
                symbol: "✔",
                symbolColor: "\u{1B}[33m",
                isFailure: false
            )
            return .drop
        }

        // Suite Completion: FAIL
        if matchesPrefix(line, "✘ Suite \"") {
            state.hadFailure = true
            writeFormattedSuiteRow(
                outFD: outFD,
                line: line,
                symbol: "✘",
                symbolColor: "\u{1B}[1;31m",
                isFailure: true
            )
            return .drop
        }

        // Overall Test Run Summaries
        if matchesPrefix(line, "━ Test run") || matchesPrefix(line, "✔ Test run") || matchesPrefix(line, "✘ Test run") {
            if state.failureBufferCount > 0 {
                let banner = "\n\u{1B}[1;31m── Test Failures & Diagnostics ──────────────────────────\u{1B}[0m\n"
                banner.withCString { ptr in
                    _ = write(outFD, ptr, strlen(ptr))
                }
                _ = write(outFD, state.failureBuffer, state.failureBufferCount)
                state.failureBufferCount = 0
            }

            // Write spacing and summary
            _ = write(outFD, "\n", 1)
            _ = write(outFD, line.baseAddress!, line.count)
            _ = write(outFD, "\n\n", 2)
            return .drop
        }

        // Default drop for internal runner chatter
        return .drop
    }

    return .writeOriginal
}

// MARK: - Zero-Allocation PTY Streaming Engine

final class PTYFilterEngine {
    private let inFD: Int32
    private let outFD: Int32
    private let buffer: UnsafeMutablePointer<UInt8>
    private let bufferCapacity: Int = 65536  // 64 KiB fits in L1D cache
    private var bufferCount: Int = 0
    private var state: DiagnosticFilterState

    init(inFD: Int32, outFD: Int32, isCompact: Bool) {
        self.inFD = inFD
        self.outFD = outFD
        self.buffer = .allocate(capacity: bufferCapacity)
        self.state = DiagnosticFilterState(isCompact: isCompact)
    }

    deinit {
        buffer.deallocate()
        state.deallocate()
    }

    func run() -> Int32 {
        while true {
            let spaceAvailable = bufferCapacity - bufferCount
            if _slowPath(spaceAvailable == 0) {
                _ = write(outFD, buffer, bufferCount)
                bufferCount = 0
            }

            let bytesRead = read(inFD, buffer + bufferCount, bufferCapacity - bufferCount)
            if _slowPath(bytesRead <= 0) {
                if bytesRead < 0 {
                    let err = errno
                    if err == EINTR { continue }
                    if err == EIO {
                        var status: Int32 = 0
                        if gChildPID > 0 && waitpid(gChildPID, &status, WNOHANG) != 0 {
                            break
                        }
                        usleep(10000)  // 10ms subtask transition buffer
                        continue
                    }
                }
                if bufferCount > 0 {
                    let slice = UnsafeBufferPointer(start: buffer, count: bufferCount)
                    let action = evaluateLine(slice, outFD: outFD, state: &state)
                    if action == .writeOriginal {
                        _ = write(outFD, buffer, bufferCount)
                    }
                }
                break
            }
            bufferCount += bytesRead

            var searchStart = 0
            while searchStart < bufferCount {
                // Vectorized newline search via Darwin NEON memchr
                guard let newlinePtr = Darwin.memchr(buffer + searchStart, 0x0A, bufferCount - searchStart) else {
                    break
                }
                let delim = buffer.distance(to: newlinePtr.assumingMemoryBound(to: UInt8.self))
                let isCRLF = (delim > searchStart && buffer[delim - 1] == 0x0D)

                let lineLength = isCRLF ? (delim - searchStart - 1) : (delim - searchStart)
                let terminatorLength = isCRLF ? 2 : 1

                let slice = UnsafeBufferPointer(start: buffer + searchStart, count: lineLength)
                let action = evaluateLine(slice, outFD: outFD, state: &state)

                if _fastPath(action == .writeOriginal) {
                    _ = write(outFD, buffer + searchStart, lineLength + terminatorLength)
                }

                searchStart = delim + 1
            }

            if searchStart > 0 {
                let unconsumed = bufferCount - searchStart
                if unconsumed > 0 {
                    memmove(buffer, buffer + searchStart, unconsumed)
                }
                bufferCount = unconsumed
            }
        }

        return state.hadFailure ? 1 : 0
    }
}

// MARK: - Main Pipeline Entry

checkSelfRecompile()

var rawArgs = Array(CommandLine.arguments.dropFirst())
var isCompact = false

// Intercept --compact-tests or --compact flag
if let idx = rawArgs.firstIndex(where: { $0 == "--compact-tests" || $0 == "--compact" }) {
    isCompact = true
    rawArgs.remove(at: idx)
}

if !rawArgs.isEmpty {
    let resolvedExecutable = which(rawArgs[0])
    let childArgs = Array(rawArgs.dropFirst())

    var masterFD: Int32 = -1
    var slaveFD: Int32 = -1

    var win = winsize()
    _ = ioctl(STDOUT_FILENO, TIOCGWINSZ, &win)

    var term = termios()
    if tcgetattr(STDIN_FILENO, &term) == 0 {
        term.c_lflag &= ~tcflag_t(ECHO | ECHOE | ECHOK | ECHONL)
    }

    #if canImport(Darwin)
        guard openpty(&masterFD, &slaveFD, nil, &term, &win) == 0 else {
            fputs("Failed to allocate PTY\n", stderr)
            exit(1)
        }
    #endif

    gSlaveFD = slaveFD

    signal(SIGWINCH) { _ in
        var ws = winsize()
        if ioctl(STDOUT_FILENO, TIOCGWINSZ, &ws) == 0 && gSlaveFD >= 0 {
            _ = ioctl(gSlaveFD, TIOCSWINSZ, &ws)
        }
    }

    signal(SIGINT) { _ in
        if gChildPID > 0 {
            kill(gChildPID, SIGINT)
        }
    }

    let process = Process()
    process.executableURL = URL(fileURLWithPath: resolvedExecutable)
    process.arguments = childArgs

    var env = ProcessInfo.processInfo.environment
    env["TERM"] = env["TERM"] ?? "xterm-256color"
    env["CLICOLOR_FORCE"] = "1"
    process.environment = env

    let slaveHandle = FileHandle(fileDescriptor: slaveFD, closeOnDealloc: false)
    process.standardOutput = slaveHandle
    process.standardError = slaveHandle

    do {
        try process.run()
        gChildPID = process.processIdentifier
    } catch {
        fputs("Failed to spawn process: \(error)\n", stderr)
        exit(1)
    }

    close(slaveFD)

    let engine = PTYFilterEngine(inFD: masterFD, outFD: STDOUT_FILENO, isCompact: isCompact)
    let filterStatus = engine.run()

    close(masterFD)
    process.waitUntilExit()
    let childStatus = process.terminationStatus

    exit(childStatus != 0 ? childStatus : filterStatus)
} else {
    let engine = PTYFilterEngine(inFD: STDIN_FILENO, outFD: STDOUT_FILENO, isCompact: isCompact)
    let filterStatus = engine.run()
    exit(filterStatus)
}
