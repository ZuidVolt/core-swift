// Tests/Core/Support/VerifiedSuite.swift

import Core
import Testing

/// Unified protocol for verification suites (MC/DC, Metamorphic, Property, Unit).
///
/// Eliminates double-entry bookkeeping by making each suite the single source of
/// truth for its obligations and covering evidence.
protocol VerifiedSuite: Sendable {
    /// The list of verification requirements and behaviors proven by this suite.
    static var requirements: [VerificationRequirement] { get }
}

extension VerifiedSuite {
    /// Requirement IDs automatically synthesized from the single source of truth.
    static var requirementIDs: [String] {
        requirements.map(\.id)
    }
}
