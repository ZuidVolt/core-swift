// Sources/Core/Paths/Paths+Bridge.swift

#if !Embedded
    extension String {
        /// Lends the string's bytes as a path view inside a scoped closure.
        /// One nesting level instead of `withStringSpan { PathSpan($0) ... }`.
        @inlinable
        public func withPathSpan<R, E: Error>(_ body: (PathSpan) throws(E) -> R) rethrows -> R {
            try withStringSpan { span in
                try body(PathSpan(span))
            }
        }
    }
#endif

extension StaticString {
    /// Lends immortal literal storage as a path view inside a scoped closure.
    /// The borrow is confined to the closure — this is the only sound shape
    /// for literal borrows (a stored `PathSpan` from a literal is
    /// unexpressible, and `ExpressibleByStringLiteral` would hide the borrow).
    @inlinable
    public func withPathSpan<R: ~Copyable, E: Error>(_ body: (PathSpan) throws(E) -> R) throws(E) -> R {
        let raw = Span(_unsafeStart: utf8Start, count: utf8CodeUnitCount)
        return try body(PathSpan(StringSpan(raw)))
    }
}
