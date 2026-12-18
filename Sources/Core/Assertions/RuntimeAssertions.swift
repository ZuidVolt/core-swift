// Sources/Core/Assertions/RuntimeAssertions.swift

// MARK: - Tiger-Style Always-On Assertions
//
// These checks are explicit branches, not compiler traps: they stay enabled
// regardless of Swift's `-Ounchecked` flag (which strips `precondition`).
// That always-on contract is the point (JPL Rule 5: assertion density is a
// first-class reliability metric; checks guard conditions that should never
// happen). All assertion functions are `@inline(__always)` so the happy path
// compiles to a single predictable branch with the check folded into the
// caller — while keeping a real debug frame, unlike `@_transparent`.
// Message autoclosures evaluate only on the failure path: zero happy-path cost.
//
// Failures route through `reportViolation`, which invokes the installed
// `Panic.handler` and **returns** — a recording hook (tests) resumes execution
// instead of killing the process. Embedded hooks that must halt simply never
// return (spin/reset), FreeRTOS `configASSERT` style.

/// A runtime assertion that is always enabled, in release and embedded builds alike.
///
/// ### Use for
/// Invariants that must hold at a point in the code (data-structure integrity,
/// protocol states). Aim for JPL-style density: the important checks, always on.
/// ### Do not use for
/// Bounds checks on hot subscripts (keep compiler `precondition` there — zero
/// hook overhead and `-Ounchecked` stripping semantics must not change silently),
/// or fallible operations with a valid continuation (return `Bool`/`Optional`).
#if !Embedded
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
#endif

/// Static-string `runtimeAssert`: identical hook output with zero heap
/// allocation on the failure path. String literals re-resolve here
/// automatically; reach for the `String` overload only when the message must
/// be computed at runtime.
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

/// Dynamic-message `runtimeAssert`: same always-on semantics and hook output as
/// the `String`/`StaticString` overloads, but the message assembles on the
/// stack (a `PanicMessage` value such as `InlineString`), so Embedded callers
/// can render runtime values without heap allocation.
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

/// A dynamic runtime assertion for contexts where the check cannot inline
/// (function pointers, dynamic dispatch). Same semantics as `runtimeAssert`
/// without the forced inlining — prefer `runtimeAssert` everywhere else.
///
/// ### Use for
/// Assertion callbacks stored or passed dynamically where `@inline(__always)`
/// cannot apply.
/// ### Do not use for
/// Anything statically visible at the call site — that is `runtimeAssert`.
#if !Embedded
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
#endif

/// Static-string `runtimeAssertDynamic`: zero-heap failure path, same hook output.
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

/// Simple precondition: asserts a single condition before an operation.
/// Always enabled, including `-Ounchecked` builds.
///
/// ### Use for
/// Entry guards on `mutating` operations and initializers (capacity, alignment,
/// non-nil storage) — conditions the caller, not the data, is responsible for.
/// ### Do not use for
/// Conditions the callee can repair (return `Bool`/`Optional`/`tryInsert`
/// instead), or per-element hot-loop checks (hoist them out of the loop).
#if !Embedded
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
#endif

/// Static-string `runtimePrecondition`: zero-heap failure path, same hook output.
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

/// Dynamic-message `runtimePrecondition`: same always-on semantics and hook
/// output as the `String`/`StaticString` overloads, but the message assembles
/// on the stack (`InlineString` in Embedded), so entry guards can report
/// counts, indices, alignments or errnos without heap allocation.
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

/// Tiger-style precondition: asserts positive and/or negative space before an operation.
///
/// ### Use for
/// Range/bounds entry guards stated as two conditions that must both hold:
/// `positive` names the required space, `negative` names the boundary it must
/// stay inside, e.g. `positive: index >= 0, negative: index < count`. A false
/// `negative` reports exactly like a false `positive`; it does not mean
/// "must not hold".
/// ### Do not use for
/// Single conditions — that is the simple overload above.
#if !Embedded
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
#endif

/// Static-string tiger `runtimePrecondition`: zero-heap failure path, same hook output.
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

/// Dynamic-message tiger `runtimePrecondition`: stack-assembled message,
/// identical prefixes and semantics to the `String`/`StaticString` forms.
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

/// Simple postcondition: asserts a single condition after an operation.
/// Always enabled, including `-Ounchecked` builds.
///
/// ### Use for
/// Exit guarantees (count updated, buffer sealed, checksum written) — the
/// conditions the operation itself promises its caller.
/// ### Do not use for
/// Validating external input on entry (that is `runtimePrecondition`).
#if !Embedded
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
#endif

/// Static-string `runtimePostcondition`: zero-heap failure path, same hook output.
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

/// Tiger-style postcondition: asserts positive and/or negative space after an operation.
///
/// ### Use for
/// Exit guarantees stated as two conditions that must both hold: `positive`
/// names the promised space, `negative` names the boundary it stays inside.
/// A false `negative` reports exactly like a false `positive`; it does not
/// mean "must not hold".
/// ### Do not use for
/// Single conditions — that is the simple overload above.
#if !Embedded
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

/// Static-string tiger `runtimePostcondition`: zero-heap failure path, same hook output.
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
