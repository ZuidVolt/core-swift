// Sources/Core/OS/IO/AsyncResult.swift

extension IO {
    /// A tri-state non-blocking outcome signaling either ready completion or `wouldBlock`.
    ///
    /// Avoids Swift error-unwinding and stack allocation overhead on hot polling paths.
    @frozen
    public enum AsyncResult<T: ~Copyable>: ~Copyable {
        case ready(T)
        case wouldBlock
    }
}

extension IO.AsyncResult: Copyable where T: Copyable {}
extension IO.AsyncResult: BitwiseCopyable where T: BitwiseCopyable {}
extension IO.AsyncResult: Equatable where T: Equatable {
    @inlinable
    public static func == (lhs: Self, rhs: Self) -> Bool {
        switch (lhs, rhs) {
        case (.ready(let l), .ready(let r)):
            return l == r
        case (.wouldBlock, .wouldBlock):
            return true
        default:
            return false
        }
    }
}

extension IO.AsyncResult where T: ~Copyable {
    /// Returns `true` if this result represents a ready completion.
    @inlinable
    public var isReady: Bool {
        switch self {
        case .ready: return true
        case .wouldBlock: return false
        }
    }

    /// Returns `true` if this result represents a `.wouldBlock` (`EWOULDBLOCK` / `EAGAIN`) condition.
    @inlinable
    public var isWouldBlock: Bool {
        switch self {
        case .ready: return false
        case .wouldBlock: return true
        }
    }
}

extension IO.AsyncResult where T: Copyable {
    /// Unwraps the ready value, or returns `nil` if the operation would block.
    @inlinable
    public var value: T? {
        switch self {
        case .ready(let v): return v
        case .wouldBlock: return nil
        }
    }
}
