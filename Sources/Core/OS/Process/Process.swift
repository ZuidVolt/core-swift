// Sources/Core/OS/Process/Process.swift

import CoreCxx

/// The `Process` namespace encapsulates subprocess spawning, streams, signals, and execution status.
///
/// Direct analog to Apple's `swift-subprocess` and Rust's `std::process`.
public enum Process {}

/// Compatibility alias matching Apple's `swift-subprocess` module name.
public typealias Subprocess = Process
