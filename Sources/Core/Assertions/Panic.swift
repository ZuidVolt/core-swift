// Sources/Core/Assertions/Panic.swift
//
// Reading order: hooks and handler, public panic entry points, PanicMessage
// and its conformances, zero-heap reporters, then the hosted-only machinery
// grouped at the end behind its gates.

// MARK: - Hook and handler

/// A C-convention panic hook: zero ARC, zero context allocation, callable from
/// embedded firmware and interrupt-adjacent code.
///
/// Parameters arrive as plain C values so no Swift reference counting crosses
/// the hook boundary:
/// - `message`: the formatted failure message, or `nil` if none was provided.
///   Valid only for the duration of the call — copy it if you must keep it.
/// - `file`: the `#file` path as a C string, or `nil` when unavailable.
///   Embedded hooks that need fixed-size telemetry should map this to a local
///   integer file-ID table (their own static storage) instead of logging the path.
/// - `line`: the `#line` number.
/// - `context`: the opaque pointer installed alongside the hook (test recorders,
///   per-subsystem state). May be `nil`.
///
/// A hook that returns transfers control back to the caller: assertions resume
/// execution (the test-interception pattern), while `panic()` traps. Embedded
/// hooks that must never resume — the normal case — spin, reset, or park
/// peripherals instead of returning (FreeRTOS `configASSERT` style: disable
/// interrupts and sit in a loop so the debugger halts on the offending line).
public typealias PanicHook =
    @convention(c) (
        _ message: UnsafePointer<CChar>?,
        _ file: UnsafePointer<CChar>?,
        _ line: UInt32,
        _ context: UnsafeMutableRawPointer?
    ) -> Void

/// An installed panic handler: the hook plus its opaque context.
public struct PanicHandler: Copyable {
    public var hook: PanicHook
    public var context: UnsafeMutableRawPointer?

    @inlinable
    public init(hook: PanicHook, context: UnsafeMutableRawPointer? = nil) {
        self.hook = hook
        self.context = context
    }
}

/// The hook installed on embedded targets before firmware configures one: there
/// is no host default, so touching the handler early is a fatal configuration
/// error rather than a silent trap.
@usableFromInline
internal func uninitializedPanicHook(
    message: UnsafePointer<CChar>?,
    file: UnsafePointer<CChar>?,
    line: UInt32,
    context: UnsafeMutableRawPointer?
) {
    fatalError("Panic.handler was accessed before being configured; host defaults are disabled")
}

/// The global panic handler — the assertion analogue of `Allocator.default`.
///
/// - On hosted platforms this defaults to trapping with the failure message,
///   so an unhandled violation behaves exactly like `fatalError`.
/// - On embedded targets this starts **unconfigured** (`uninitialized`), and
///   firmware must install a cleanup hook at boot (flush UART, park peripherals,
///   stop the watchdog, spin) — there are no exit codes on bare metal, so the
///   hook *is* the failure behavior.
/// - Tests install a recording hook via `withHook`, which restores the previous
///   handler on scope exit. This is the `AssertFatalAdapter` pattern: violations
///   become ordinary recorded events instead of dead test runners.
///
/// Single-owner rule (same contract as `Allocator.default`): set once at boot,
/// swap only under serialized test scopes. No locks are used anywhere on this path.
public enum Panic {
    #if CORE_HAS_HOST_OS || (!CORE_FREESTANDING && !hasFeature(Embedded) && !Embedded && (canImport(Darwin) || (os(Linux) && (canImport(Glibc) || canImport(Musl)))))
        /// The active panic handler. Defaults to trapping with the message.
        public static nonisolated(unsafe) var handler = PanicHandler(hook: defaultPanicHook)
    #else
        /// The active panic handler. Starts unconfigured — install a cleanup hook
        /// during device boot before any assertion can fire.
        public static nonisolated(unsafe) var handler = PanicHandler(hook: uninitializedPanicHook)
    #endif

    /// Temporarily installs `newHandler` for the duration of `body`, restoring
    /// the previous handler on exit. The test-interception primitive.
    @inlinable
    public static func withHook<R, E: Error>(
        _ newHandler: PanicHandler,
        _ body: () throws(E) -> R
    ) rethrows -> R {
        let previous = Self.handler
        Self.handler = newHandler
        defer { Self.handler = previous }
        return try body()
    }
}

// MARK: - Public panic entry points (always available)

/// Static-string `panic`: identical hook behavior to `panic(_: String)` with
/// zero heap allocation on the failure path. The hook receives the message
/// unchanged (no prefix, matching `panic`); if the hook returns, the process
/// traps on a short small-string literal, never a formatted `String`.
@inlinable
public func panic(_ message: StaticString, file: StaticString = #file, line: UInt = #line) -> Never {
    reportViolationStatic("", message, file: file, line: line)
    fatalError("Core panic")
}

/// Dynamic-message `panic`: same hook behavior and no prefix as the other
/// overloads, but the message is any `PanicMessage` assembled on the stack.
///
/// This is the allocator-corruption case: after an OOM or a corrupted
/// allocator, forming a `String` can trap before the hook ever runs, while an
/// `InlineString` carrying the requested size, alignment or failing mode costs
/// no heap. If the hook returns, the process traps.
@inlinable
public func panic(
    _ message: some PanicMessage,
    file: StaticString = #file,
    line: UInt = #line
) -> Never {
    reportViolationMessage("", message, file: file, line: line)
    fatalError("Core panic")
}

// MARK: - PanicMessage

/// A failure message that can assemble itself into a caller-provided scratch
/// buffer without heap allocation.
///
/// Conformances cover the message types the assertion family can carry:
/// `StaticString` and `InlineString` everywhere, `String` only on hosted
/// platforms. `InlineString` is the dynamic case: it renders runtime values
/// (counts, indices, errnos) on the stack, which is the only way to get a
/// non-literal diagnostic in a stack-only (`none`) or manual-allocation build.
public protocol PanicMessage {
    /// Appends this message's UTF-8 bytes into `buffer`, stopping before the
    /// final (NUL-reserved) slot. Advances `count` past every byte written.
    func appendBytes(into buffer: UnsafeMutableBufferPointer<CChar>, count: inout Int)
}

extension StaticString: PanicMessage {
    @inlinable
    public func appendBytes(into buffer: UnsafeMutableBufferPointer<CChar>, count: inout Int) {
        appendStaticBytes(self, into: buffer, count: &count)
    }
}

extension InlineString: PanicMessage {
    @inlinable
    public func appendBytes(into buffer: UnsafeMutableBufferPointer<CChar>, count: inout Int) {
        withSpan { span in
            var i = 0
            while count < buffer.count - 1, i < span.count {
                buffer[count] = CChar(bitPattern: span[i])
                count += 1
                i += 1
            }
        }
    }
}

// MARK: - Zero-heap reporters (always available)

/// Copies one `StaticString`'s UTF-8 bytes into a scratch buffer, stopping
/// before the buffer's final (NUL-reserved) slot. Zero heap, always.
@usableFromInline
@inline(__always)
internal func appendStaticBytes(
    _ s: StaticString,
    into buf: UnsafeMutableBufferPointer<CChar>,
    count: inout Int
) {
    s.withUTF8Buffer { src in
        var i = src.startIndex
        while count < buf.count - 1, i < src.endIndex {
            buf[count] = CChar(bitPattern: src[i])
            count += 1
            i = src.index(after: i)
        }
    }
}

/// Zero-heap violation reporter for the `StaticString` assertion overloads.
///
/// Assembles `prefix + message` on the stack (bounded 256-byte scratch with
/// NUL terminator; pathologically long literals truncate rather than
/// allocate) and invokes the hook. Unlike `reportViolation`, no `String` is
/// ever formed, so a failure caused by heap exhaustion or allocator
/// corruption cannot mask itself with a secondary allocation trap before the
/// hook emits telemetry. Byte-identical hook output to `reportViolation` for
/// inputs that fit (all assertion prefixes + ordinary literals do).
@usableFromInline
@inline(never)
internal func reportViolationStatic(
    _ prefix: StaticString,
    _ message: StaticString,
    file: StaticString,
    line: UInt
) {
    withUnsafeTemporaryAllocation(of: CChar.self, capacity: 256) { buf in
        var n = 0
        appendStaticBytes(prefix, into: buf, count: &n)
        appendStaticBytes(message, into: buf, count: &n)
        buf[n] = 0
        let handler = Panic.handler
        let messagePtr = UnsafePointer(buf.baseAddress!)
        if file.hasPointerRepresentation {
            file.utf8Start.withMemoryRebound(to: CChar.self, capacity: 1) { filePtr in
                handler.hook(messagePtr, filePtr, UInt32(line), handler.context)
            }
        } else {
            handler.hook(messagePtr, nil, UInt32(line), handler.context)
        }
    }
}

/// Zero-heap violation reporter for arbitrary `PanicMessage` values.
///
/// Same contract as `reportViolationStatic`: assembles `prefix + message` in a
/// bounded 256-byte stack scratch with NUL terminator (over-long messages
/// truncate rather than allocate) and invokes the hook. The message supplies
/// its own bytes, so Embedded callers can render runtime values without a
/// `String`.
@usableFromInline
@inline(never)
internal func reportViolationMessage<M: PanicMessage>(
    _ prefix: StaticString,
    _ message: M,
    file: StaticString,
    line: UInt
) {
    var scratch = InlineArray<256, CChar>(repeating: 0)
    withUnsafeMutableBytes(of: &scratch) { raw in
        let buf = raw.bindMemory(to: CChar.self)
        var n = 0
        prefix.appendBytes(into: buf, count: &n)
        message.appendBytes(into: buf, count: &n)
        buf[n] = 0
        let handler = Panic.handler
        let messagePtr = UnsafePointer(buf.baseAddress!)
        if file.hasPointerRepresentation {
            file.utf8Start.withMemoryRebound(to: CChar.self, capacity: 1) { filePtr in
                handler.hook(messagePtr, filePtr, UInt32(line), handler.context)
            }
        } else {
            handler.hook(messagePtr, nil, UInt32(line), handler.context)
        }
    }
}

// MARK: - Hosted-only machinery
//
// Everything below needs a host OS or at least a full (non-Embedded) stdlib.
// Two predicates are in play: the default hook needs a host OS, while String
// messages and the async hook only need the full stdlib.

#if CORE_HAS_HOST_OS || !Embedded
    @usableFromInline
    internal func defaultPanicHook(
        message: UnsafePointer<CChar>?,
        file: UnsafePointer<CChar>?,
        line: UInt32,
        context: UnsafeMutableRawPointer?
    ) {
        if let message {
            fatalError(String(cString: message))
        } else {
            fatalError("Core panic (no message)")
        }
    }
#endif

#if !Embedded
    extension Panic {
        /// Async variant for scoped hooks spanning `await` boundaries (async tests,
        /// structured-concurrency pipelines).
        @inlinable
        public static func withHook<R, E: Error>(
            _ newHandler: PanicHandler,
            _ body: () async throws(E) -> R
        ) async rethrows -> R {
            let previous = Self.handler
            Self.handler = newHandler
            defer { Self.handler = previous }
            return try await body()
        }
    }

    /// Outlined cold-path hook invocation shared by assertions and `panic()`.
    /// Performs the message/file C-string dance and calls the installed hook.
    /// Returns normally when the hook returns — resuming is the caller's decision.
    @usableFromInline
    @inline(never)
    internal func invokePanicHook(_ message: String, file: StaticString, line: UInt) {
        let handler = Panic.handler
        message.withCString { messagePtr in
            if file.hasPointerRepresentation {
                file.utf8Start.withMemoryRebound(to: CChar.self, capacity: 1) { filePtr in
                    handler.hook(messagePtr, filePtr, UInt32(line), handler.context)
                }
            } else {
                handler.hook(messagePtr, nil, UInt32(line), handler.context)
            }
        }
    }

    /// Outlined cold-path violation reporter for the assertion family: invokes the
    /// hook and **returns**, so a recording hook (tests) resumes execution instead
    /// of killing the process. `@inline(never)` keeps failure logic out of the hot
    /// instruction cache and preserves a debuggable frame.
    @usableFromInline
    @inline(never)
    internal func reportViolation(_ message: String, file: StaticString, line: UInt) {
        invokePanicHook(message, file: file, line: line)
    }

    @usableFromInline
    @inline(never)
    internal func panicColdTrap(_ message: String, file: StaticString, line: UInt) -> Never {
        invokePanicHook(message, file: file, line: line)
        fatalError(message, file: file, line: line)
    }

    /// **Panic (never returns).**
    ///
    /// Invokes the installed `Panic.handler` with the message and source location,
    /// then traps if the hook returns. The funnel for every unrecoverable library
    /// failure (exhausted allocators, impossible states).
    ///
    /// On hosted targets with no custom hook this compiles down to effectively
    /// `fatalError`. On embedded targets the installed cleanup hook decides what
    /// happens instead of an exit code that does not exist on bare metal.
    ///
    /// ### Use for
    /// Failures with no valid continuation: allocation failures, unreachable states.
    /// ### Do not use for
    /// Recoverable or test-observable conditions — use the `runtimePrecondition`
    /// family (which resumes when the hook returns) or `Bool`/`Optional` fast paths.
    @inlinable
    public func panic(_ message: String, file: StaticString = #file, line: UInt = #line) -> Never {
        panicColdTrap(message, file: file, line: line)
    }

    extension String: PanicMessage {
        @inlinable
        public func appendBytes(into buffer: UnsafeMutableBufferPointer<CChar>, count: inout Int) {
            withCString { src in
                var i = 0
                while count < buffer.count - 1, src[i] != 0 {
                    buffer[count] = src[i]
                    count += 1
                    i += 1
                }
            }
        }
    }
#endif
