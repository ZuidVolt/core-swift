#if Process
    import CoreCxx

    /// Process environment reads (Rust `std::env` shape, procedural).
    ///
    /// Host-only: without a host OS there is no environment table at all, so
    /// `getenvValue` reports absence and `environmentTable` (inherently
    /// heap-shaped) is compiled out. No Foundation, no heap beyond the
    /// returned values.
    ///
    /// ### Contract (all runtime-probed on Darwin; same libc semantics on Linux)
    /// - Missing (or empty name) → `nil`. Unset and never-set are
    ///   indistinguishable — POSIX provides no signal for the difference.
    /// - Present-but-empty → `""` (non-nil: presence and content differ).
    /// - First match wins when the table holds duplicates (matches libc `getenv`;
    ///   pinned by a synthetic-table unit test since libc entry points dedupe).
    /// - Entries without `=` are skipped (matches swift-subprocess's
    ///   `currentEnvironmentValues`, which also skips them).
    /// - Invalid UTF-8 bytes repair to U+FFFD (never trap, never silently drop).
    /// - A NUL byte in `name` can never match (C strings end there) → `nil`,
    ///   fail-closed instead of a truncated-prefix lookup.
    /// - Snapshot discipline (copied from swift-subprocess): the table is copied
    ///   under the environ lock (`environ_lock_np` on Apple via
    ///   `<libc_private.h>`, no-op elsewhere) and parsed after unlock, so a
    ///   concurrent `setenv` cannot catch a walk mid-reallocation. This still
    ///   does not make `setenv` itself safe — mutating the process-global table
    ///   from a library stays the caller's decision, and Core vends no
    ///   set/unset twins (tests use platform `setenv` directly).
    ///
    /// ### Virtual testing
    /// `ProcessEnvironment.withTable` scopes parent-env reads to a fixed table
    /// (total replacement, restored on exit — the `Clock.withBackend`
    /// precedent). Combine with `withBackend(VirtualIO...)` for fully hermetic
    /// subprocess tests: virtual children plus a virtual parent environment.
    /// Scoping affects parent reads only — child environments still come from
    /// the spawn config (explicit `.custom`/`.updating` or the VirtualIO table),
    /// never from the scoped table.
    ///
    /// ### Migration note
    /// Byte-identical contract to the `getenvValue` copies in yt-local/Dugite/
    /// tern `CoreExtension/System.swift`, except NUL names now fail closed
    /// instead of truncating. Delete the copies.

    // The parent-environment reads are host-shaped: they hand back owned
    // `String`s and array snapshots, and a freestanding target has no
    // environment table at all (`core_get_environ` returns null there). They
    // are hosted-only; freestanding builds keep the same entry points as
    // fail-closed stubs so callers (Terminal COLUMNS, tests) compile unchanged.
    // Child-process environments (`Configuration.Environment`, `OwnedEnv`) are
    // a separate span/allocator-backed path and are not gated here.
    #if CORE_HAS_HOST_OS || !Embedded
        /// Value of `name`, or nil when absent (see contract above).
        public func getenvValue(_ name: String) -> String? {
            guard !name.isEmpty, !name.utf8.contains(0) else { return nil }
            #if !Embedded
                if let scoped = ProcessEnvironment.scoped { return scoped[name] }
            #endif
            return envLookup(name, in: snapshotEnviron())
        }

        /// First match wins (matches libc `getenv`). Internal for direct unit
        /// testing with synthetic tables — libc entry points dedupe, so a real
        /// duplicate-key table is unconstructible through any public API.
        internal func envLookup(_ name: String, in table: [[UInt8]]) -> String? {
            let nb = Array(name.utf8)
            for entry in table {
                if entry.count > nb.count, entry[nb.count] == 0x3D, entry.starts(with: nb) {
                    return String(decoding: entry[(nb.count + 1)...], as: UTF8.self)
                }
            }
            return nil
        }

        /// Every `KEY=value` pair in process order (first match is `getenvValue`'s
        /// answer). Entries without `=` are skipped. Invalid UTF-8 repairs to
        /// U+FFFD (see `getenvValue`).
        @diagnose(
            ReturnTypeImplicitCopy, as: ignored,
            reason: "Snapshot of process-global state; owned copy is the point")
        public func environmentTable() -> [(key: String, value: String)] {
            #if !Embedded
                if let scoped = ProcessEnvironment.scoped {
                    return scoped.sorted { $0.key < $1.key }.map { (key: $0.key, value: $0.value) }
                }
            #endif
            var out: [(key: String, value: String)] = []
            for entry in snapshotEnviron() {
                guard let eq = entry.firstIndex(of: 0x3D) else { continue }
                out.append(
                    (
                        key: String(decoding: entry[..<eq], as: UTF8.self),
                        value: String(decoding: entry[(eq + 1)...], as: UTF8.self)
                    ))
            }
            return out
        }
    #else
        /// Freestanding stub: there is no process environment table, so every
        /// read reports absence without materializing one. (`environmentTable`
        /// is not stubbed: its return type is inherently heap-shaped, so it is
        /// hosted-only.)
        public func getenvValue(_ name: String) -> String? { nil }
    #endif

    /// Scoped parent-environment override for hermetic tests (see contract
    /// above). Total replacement while in scope; nesting restores the outer
    /// table.
    public enum ProcessEnvironment: Sendable {
        #if !Embedded
            /// Task-local override table. `nil` (the default) means read the host.
            @TaskLocal
            @usableFromInline
            internal static var scoped: [String: String]?
        #endif

        /// Runs `body` with parent-env reads served from `table` instead of the
        /// host process. Restores the previous table on exit (nestable).
        @inlinable
        public static func withTable<R, E: Error>(_ table: [String: String], _ body: () throws(E) -> R) rethrows -> R {
            #if !Embedded
                try $scoped.withValue(table) {
                    try body()
                }
            #else
                try body()
            #endif
        }
    }

    #if CORE_HAS_HOST_OS || !Embedded
        /// Copies the host environment table under the environ lock. Parsing happens
        /// on the copy, after unlock (same shape as swift-subprocess's
        /// `withCopiedEnv`: minimal work under the lock, zero borrowed state out).
        @diagnose(
            ReturnTypeImplicitCopy, as: ignored,
            reason: "Snapshot of process-global state; owned copy is the point")
        private func snapshotEnviron() -> [[UInt8]] {
            core_lock_environ()
            defer { core_unlock_environ() }
            guard let table = core_get_environ() else { return [] }
            var out: [[UInt8]] = []
            var i = 0
            while let entry = table[i] {
                var bytes: [UInt8] = []
                var j = 0
                while entry[j] != 0 {
                    bytes.append(UInt8(bitPattern: entry[j]))
                    j += 1
                }
                out.append(bytes)
                i += 1
            }
            return out
        }
    #endif
#endif
