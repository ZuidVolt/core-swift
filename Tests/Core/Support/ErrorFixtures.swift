// Tests/Support/ErrorFixtures.swift
//
// Shared test-domain errors for the ErrorHandling suites (Outcome, Result,
// Optional pipelines). Defined once here so bridge, behavior, and pipeline
// tests share the same fault vocabulary without duplication.

/// Human-readable diagnostic fault for behavioral pipeline tests.
enum ParseFault: Error, Sendable, Equatable {
    case invalidToken
    case missingSemicolon
    case badArity(Int)
}

/// Trivially relocatable fault for the explicit-allocator bridges
/// (`List<E>` requires `E: BitwiseCopyable` for memcpy relocation).
enum CodeFault: Error, Sendable, Equatable, BitwiseCopyable {
    case full
    case corrupt
    case timeout
}
