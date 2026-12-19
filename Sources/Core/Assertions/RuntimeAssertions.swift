// Sources/Core/Assertions/RuntimeAssertions.swift
//
// Reading order: the always-available forms first (StaticString literals and
// PanicMessage values), family by family; the String-message overloads need the
// full stdlib, so they are grouped behind one `#if !Embedded` at the end.

// MARK: - Always-on assertions
//
// These checks are explicit branches, not compiler traps: they stay enabled
// regardless of Swift's `-Ounchecked` flag, which strips `precondition`. That
// always-on contract is the point (JPL Rule 5: assertion density is a
// first-class reliability metric; checks guard conditions that should never
// happen).
//
// The always-available forms use forced inlining (`@inline(always)`, not the
// `@inline(__always)` hint) so the happy path compiles to a single predictable
// branch folded into the caller, while keeping a real debug frame - unlike
// `@_transparent`. `runtimeAssertDynamic` is the exception: it is `@inlinable`
// because it exists for call sites that cannot inline (function pointers,
// dynamic dispatch).
//
// Message autoclosures evaluate only on the failure path: a passing check costs
// one branch and never builds a message.
//
// Failures route through the `reportViolation` family in Panic.swift, which
// invokes the installed `Panic.handler` and **returns** - a recording hook
// (tests) resumes execution instead of killing the process. Embedded hooks that
// must halt simply never return (spin/reset), FreeRTOS `configASSERT` style.
//
// Allocation on the failure path:
// - `StaticString` message: prefix + message are copied into a 256-byte stack
//   scratch buffer (NUL-terminated; over-long messages truncate) and handed to
//   the hook as a C string. Zero heap.
// - `PanicMessage` message: the same stack assembly, with bytes supplied by the
//   message type. Zero heap for `InlineString`/`StaticString`; a `String`
//   message may already have allocated before it arrives.
// - `String` message (the `#if !Embedded` section at the end): prefix and
//   message are interpolated into a `String` first, which can allocate.

// MARK: - Assert

/// Asserts `condition`, reporting `message` if it is false. Always enabled,
/// including `-Ounchecked` builds; zero heap on the failure path.
///
/// ### Use for
/// Invariants that must hold at a point in the code (data-structure integrity,
/// protocol states). Aim for JPL-style density: the important checks, always on.
/// ### Do not use for
/// Bounds checks on hot subscripts (keep compiler `precondition` there - zero
/// hook overhead and `-Ounchecked` stripping semantics must not change
/// silently), or fallible operations with a valid continuation (return
/// `Bool`/`Optional`).
@inline(always)
public func runtimeAssert(
    _ condition: @autoclosure () -> Bool,
    _ message: StaticString,
    file: StaticString = #file,
    line: UInt = #line
) {
    if _slowPath(!condition()) {
        reportViolationStatic("Assertion Failed: ", message, file: file, line: line)
    }
}

/// Asserts `condition` with a `PanicMessage` assembled on the stack (for
/// example an `InlineString` carrying runtime values). Same always-on
/// semantics and hook output as the `StaticString` form; the reporter never
/// allocates heap.
@inline(always)
public func runtimeAssert<M: PanicMessage>(
    _ condition: @autoclosure () -> Bool,
    _ message: @autoclosure () -> M,
    file: StaticString = #file,
    line: UInt = #line
) {
    if _slowPath(!condition()) {
        reportViolationMessage("Assertion Failed: ", message(), file: file, line: line)
    }
}

/// Non-inlined `runtimeAssert` for call sites that cannot inline (function
/// pointers, dynamic dispatch). Same semantics as `runtimeAssert`; prefer that
/// everywhere a call site is statically visible.
@inlinable
public func runtimeAssertDynamic(
    _ condition: @autoclosure () -> Bool,
    _ message: StaticString,
    file: StaticString = #file,
    line: UInt = #line
) {
    if _slowPath(!condition()) {
        reportViolationStatic("Assertion Failed: ", message, file: file, line: line)
    }
}

// MARK: - Precondition

/// Asserts `condition` before an operation, reporting `message` if it is
/// false. Always enabled, including `-Ounchecked` builds; zero heap on the
/// failure path.
///
/// ### Use for
/// Entry guards on `mutating` operations and initializers (capacity,
/// alignment, non-nil storage) - conditions the caller, not the data, is
/// responsible for.
/// ### Do not use for
/// Conditions the callee can repair (return `Bool`/`Optional`/`tryInsert`
/// instead), or per-element hot-loop checks (hoist them out of the loop).
@inline(always)
public func runtimePrecondition(
    _ condition: @autoclosure () -> Bool,
    _ message: StaticString,
    file: StaticString = #file,
    line: UInt = #line
) {
    if _slowPath(!condition()) {
        reportViolationStatic("Precondition Failed: ", message, file: file, line: line)
    }
}

/// `runtimePrecondition` with a stack-assembled `PanicMessage`: entry guards can
/// report counts, indices, alignments or errnos without heap allocation.
@inline(always)
public func runtimePrecondition<M: PanicMessage>(
    _ condition: @autoclosure () -> Bool,
    _ message: @autoclosure () -> M,
    file: StaticString = #file,
    line: UInt = #line
) {
    if _slowPath(!condition()) {
        reportViolationMessage("Precondition Failed: ", message(), file: file, line: line)
    }
}

// MARK: - Tiger precondition (positive/negative space)

/// Asserts positive and/or negative space before an operation.
///
/// Both `positive` and `negative` must hold (each defaults to `true`, so a
/// one-sided check can omit the other). `positive` names the required space,
/// `negative` the boundary it must stay inside, e.g.
/// `positive: index >= 0, negative: index < count`. A false `negative` reports
/// exactly like a false `positive`, with its own prefix; it does not mean
/// "must not hold".
///
/// ### Use for
/// Range/bounds entry guards stated as two conditions.
/// ### Do not use for
/// Single conditions - that is the simple overload above.
@inline(always)
public func runtimePrecondition(
    positive: @autoclosure () -> Bool = true,
    negative: @autoclosure () -> Bool = true,
    _ message: StaticString,
    file: StaticString = #file,
    line: UInt = #line
) {
    if _slowPath(!positive()) {
        reportViolationStatic("Precondition (Positive Space) Failed: ", message, file: file, line: line)
    }
    if _slowPath(!negative()) {
        reportViolationStatic("Precondition (Negative Space) Failed: ", message, file: file, line: line)
    }
}

/// Tiger `runtimePrecondition` with a stack-assembled `PanicMessage`: same
/// two-space semantics and prefixes, no heap allocation in the reporter.
@inline(always)
public func runtimePrecondition<M: PanicMessage>(
    positive: @autoclosure () -> Bool = true,
    negative: @autoclosure () -> Bool = true,
    _ message: @autoclosure () -> M,
    file: StaticString = #file,
    line: UInt = #line
) {
    if _slowPath(!positive()) {
        reportViolationMessage("Precondition (Positive Space) Failed: ", message(), file: file, line: line)
    }
    if _slowPath(!negative()) {
        reportViolationMessage("Precondition (Negative Space) Failed: ", message(), file: file, line: line)
    }
}

// MARK: - Postcondition

/// Asserts `condition` after an operation, reporting `message` if it is false.
/// Always enabled, including `-Ounchecked` builds; zero heap on the failure
/// path.
///
/// ### Use for
/// Exit guarantees (count updated, buffer sealed, checksum written) - the
/// conditions the operation itself promises its caller.
/// ### Do not use for
/// Validating external input on entry (that is `runtimePrecondition`).
@inline(always)
public func runtimePostcondition(
    _ condition: @autoclosure () -> Bool,
    _ message: StaticString,
    file: StaticString = #file,
    line: UInt = #line
) {
    if _slowPath(!condition()) {
        reportViolationStatic("Postcondition Failed: ", message, file: file, line: line)
    }
}

// MARK: - Tiger postcondition (positive/negative space)

/// Asserts positive and/or negative space after an operation.
///
/// Both `positive` and `negative` must hold (each defaults to `true`, so a
/// one-sided check can omit the other). `positive` names the promised space,
/// `negative` the boundary it stays inside. A false `negative` reports exactly
/// like a false `positive`, with its own prefix; it does not mean "must not
/// hold".
///
/// ### Use for
/// Exit guarantees stated as two conditions.
/// ### Do not use for
/// Single conditions - that is the simple overload above.
@inline(always)
public func runtimePostcondition(
    positive: @autoclosure () -> Bool = true,
    negative: @autoclosure () -> Bool = true,
    _ message: StaticString,
    file: StaticString = #file,
    line: UInt = #line
) {
    if _slowPath(!positive()) {
        reportViolationStatic("Postcondition (Positive Space) Failed: ", message, file: file, line: line)
    }
    if _slowPath(!negative()) {
        reportViolationStatic("Postcondition (Negative Space) Failed: ", message, file: file, line: line)
    }
}

// MARK: - Full-stdlib only: String messages
//
// Everything below is gated on `#if !Embedded`: it needs the full stdlib, not a
// host OS. The codebase's other predicate, `CORE_HAS_HOST_OS || !Embedded`,
// appears where an OS is required - for example the default panic hook in
// Panic.swift - and is deliberately not used here: forming a `String` message
// works on any target that ships the full stdlib.
//
// These overloads are for messages computed at runtime. The failure path forms
// a `String` (prefix + message), which can allocate, then hands it to the hook;
// prefer the `StaticString` or `PanicMessage` forms above when the message is a
// literal or can be assembled on the stack.

#if !Embedded
    /// `runtimeAssert` with a runtime `String` message. Same always-on
    /// semantics and hook output as the `StaticString` form, but the message is
    /// interpolated into a `String` on the failure path (which can allocate).
    @inline(always)
    public func runtimeAssert(
        _ condition: @autoclosure () -> Bool,
        _ message: @autoclosure () -> String,
        file: StaticString = #file,
        line: UInt = #line
    ) {
        if _slowPath(!condition()) {
            reportViolation("Assertion Failed: \(message())", file: file, line: line)
        }
    }

    /// `runtimeAssertDynamic` with a runtime `String` message.
    @inlinable
    public func runtimeAssertDynamic(
        _ condition: @autoclosure () -> Bool,
        _ message: @autoclosure () -> String,
        file: StaticString = #file,
        line: UInt = #line
    ) {
        if _slowPath(!condition()) {
            reportViolation("Assertion Failed: \(message())", file: file, line: line)
        }
    }

    /// `runtimePrecondition` with a runtime `String` message.
    @inline(always)
    public func runtimePrecondition(
        _ condition: @autoclosure () -> Bool,
        _ message: @autoclosure () -> String,
        file: StaticString = #file,
        line: UInt = #line
    ) {
        if _slowPath(!condition()) {
            reportViolation("Precondition Failed: \(message())", file: file, line: line)
        }
    }

    /// Tiger `runtimePrecondition` with a runtime `String` message.
    @inline(always)
    public func runtimePrecondition(
        positive: @autoclosure () -> Bool = true,
        negative: @autoclosure () -> Bool = true,
        _ message: @autoclosure () -> String,
        file: StaticString = #file,
        line: UInt = #line
    ) {
        if _slowPath(!positive()) {
            reportViolation("Precondition (Positive Space) Failed: \(message())", file: file, line: line)
        }
        if _slowPath(!negative()) {
            reportViolation("Precondition (Negative Space) Failed: \(message())", file: file, line: line)
        }
    }

    /// `runtimePostcondition` with a runtime `String` message.
    @inline(always)
    public func runtimePostcondition(
        _ condition: @autoclosure () -> Bool,
        _ message: @autoclosure () -> String,
        file: StaticString = #file,
        line: UInt = #line
    ) {
        if _slowPath(!condition()) {
            reportViolation("Postcondition Failed: \(message())", file: file, line: line)
        }
    }

    /// Tiger `runtimePostcondition` with a runtime `String` message.
    @inline(always)
    public func runtimePostcondition(
        positive: @autoclosure () -> Bool = true,
        negative: @autoclosure () -> Bool = true,
        _ message: @autoclosure () -> String,
        file: StaticString = #file,
        line: UInt = #line
    ) {
        if _slowPath(!positive()) {
            reportViolation("Postcondition (Positive Space) Failed: \(message())", file: file, line: line)
        }
        if _slowPath(!negative()) {
            reportViolation("Postcondition (Negative Space) Failed: \(message())", file: file, line: line)
        }
    }
#endif
