#if Process
    // Sources/Core/OS/Process/OwnedArgs.swift
    //
    // Allocator-backed flat argument and environment vectors.
    //
    // Unlike `Arguments` / `Environment` (hosted `Sendable` conveniences over
    // `String` / `Array` / `Dictionary`), these types store NUL-joined bytes in a
    // caller-provided `Allocator` (system, `Arena`, pool) plus an offset table, so
    // a single `spawn` can run with zero libc `malloc` when the caller supplies an
    // arena. Spans are copied on append and never stored (`~Escapable` cannot live
    // in escapable storage).
    //
    // `OwnedArgs` owns the single unsafe core (blob + offsets + rollback);
    // `OwnedEnv` composes it, adding only `key=value` assembly.

    #if !Embedded

        // MARK: - OwnedArgs

        /// A move-only, allocator-backed argv list: NUL-joined bytes + offsets.
        public struct OwnedArgs: ~Copyable, @unchecked Sendable {
            @usableFromInline
            internal var blob: List<UInt8>
            @usableFromInline
            internal var offsets: List<Int>

            public init(argumentCapacity: Int = 16, byteCapacity: Int = 256, allocator: Allocator = .default) {
                self.blob = List<UInt8>(capacity: max(byteCapacity, 1), allocator: allocator)
                self.offsets = List<Int>(capacity: max(argumentCapacity, 1), allocator: allocator)
            }

            public init(in arena: inout Arena, argumentCapacity: Int = 16, byteCapacity: Int = 256) {
                self.blob = List<UInt8>(in: &arena, capacity: max(byteCapacity, 1))
                self.offsets = List<Int>(in: &arena, capacity: max(argumentCapacity, 1))
            }

            public var count: Int { offsets.count }

            public var isEmpty: Bool { offsets.isEmpty }

            /// Appends a raw argument, copying its bytes plus a NUL terminator. Traps on OOM.
            public mutating func append(_ span: borrowing Span<UInt8>) {
                let start = blob.count
                for i in 0..<span.count {
                    blob.append(span[i])
                }
                blob.append(0)
                offsets.append(start)
            }

            public mutating func append(_ span: borrowing ByteSpan) {
                append(span.asSpan())
            }

            public mutating func append(_ span: borrowing StringSpan) {
                append(span.asSpan())
            }

            /// Fallible append: returns `false` without recording the entry when the
            /// backing allocator is exhausted. Rolls back any partial bytes.
            @discardableResult
            public mutating func tryAppend(_ span: borrowing Span<UInt8>) -> Bool {
                let start = blob.count
                for i in 0..<span.count {
                    if !blob.tryAppend(span[i]) {
                        rollback(to: start)
                        return false
                    }
                }
                if !blob.tryAppend(0) {
                    rollback(to: start)
                    return false
                }
                if !offsets.tryAppend(start) {
                    rollback(to: start)
                    return false
                }
                return true
            }

            @discardableResult
            public mutating func tryAppend(_ span: borrowing ByteSpan) -> Bool {
                tryAppend(span.asSpan())
            }

            @discardableResult
            public mutating func tryAppend(_ span: borrowing StringSpan) -> Bool {
                tryAppend(span.asSpan())
            }

            /// Lends the raw blob and offset table for zero-copy packing.
            @inlinable
            public func withSpans<R, E: Error>(_ body: (Span<UInt8>, Span<Int>) throws(E) -> R) rethrows -> R {
                try blob.withSpan { bs in
                    try offsets.withSpan { os in
                        try body(bs, os)
                    }
                }
            }

            /// Returns the value of the first `KEY=VALUE` entry matching `key`, or nil.
            /// Decodes straight from the blob slice — no intermediate staging allocation.
            public func firstValue(forKey key: borrowing Span<UInt8>) -> String? {
                withSpans { blob, offsets in
                    for i in 0..<offsets.count {
                        let start = offsets[i]
                        let next = (i + 1 < offsets.count) ? offsets[i + 1] : blob.count
                        let len = next - start - 1  // Exclude the NUL terminator.
                        guard len > key.count, blob[start + key.count] == UInt8(ascii: "=") else { continue }
                        var matches = true
                        for j in 0..<key.count {
                            if blob[start + j] != key[j] {
                                matches = false
                                break
                            }
                        }
                        guard matches else { continue }
                        let value = blob.extracting((start + key.count + 1)..<(start + len))
                        return value.withUnsafeBufferPointer { buf in
                            String(decoding: buf, as: UTF8.self)
                        }
                    }
                    return nil
                }
            }

            // MARK: Byte primitives (shared with OwnedEnv for key=value assembly)

            @usableFromInline
            internal var byteCount: Int { blob.count }

            @inlinable
            internal mutating func appendByte(_ byte: UInt8) {
                blob.append(byte)
            }

            @inlinable
            internal mutating func tryAppendByte(_ byte: UInt8) -> Bool {
                blob.tryAppend(byte)
            }

            @inlinable
            internal mutating func recordEntry(at start: Int) {
                offsets.append(start)
            }

            @inlinable
            internal mutating func tryRecordEntry(at start: Int) -> Bool {
                offsets.tryAppend(start)
            }

            @inlinable
            internal mutating func rollback(to start: Int) {
                while blob.count > start { _ = blob.popLast() }
            }
        }

        // MARK: - OwnedEnv

        /// A move-only, allocator-backed envp list: NUL-joined `KEY=VALUE` bytes + offsets.
        ///
        /// Composes `OwnedArgs` (same NUL-joined-blob layout); only `key=value`
        /// assembly lives here.
        public struct OwnedEnv: ~Copyable, @unchecked Sendable {
            @usableFromInline
            internal var vec: OwnedArgs

            public init(entryCapacity: Int = 16, byteCapacity: Int = 512, allocator: Allocator = .default) {
                self.vec = OwnedArgs(argumentCapacity: entryCapacity, byteCapacity: byteCapacity, allocator: allocator)
            }

            public init(in arena: inout Arena, entryCapacity: Int = 16, byteCapacity: Int = 512) {
                self.vec = OwnedArgs(in: &arena, argumentCapacity: entryCapacity, byteCapacity: byteCapacity)
            }

            public var count: Int { vec.count }

            public var isEmpty: Bool { vec.isEmpty }

            /// Appends a pre-formed `KEY=VALUE` entry. Traps on OOM.
            public mutating func append(_ span: borrowing Span<UInt8>) {
                vec.append(span)
            }

            /// Appends a pre-formed `KEY=VALUE` entry from borrowed bytes. Traps on OOM.
            public mutating func append(_ span: borrowing ByteSpan) {
                vec.append(span)
            }

            /// Appends a pre-formed `KEY=VALUE` entry from a borrowed UTF-8 slice. Traps on OOM.
            public mutating func append(_ span: borrowing StringSpan) {
                vec.append(span)
            }

            /// Appends `key=value` from two spans, inserting the `=` separator. Traps on OOM.
            public mutating func append(key: borrowing Span<UInt8>, value: borrowing Span<UInt8>) {
                let start = vec.byteCount
                for i in 0..<key.count {
                    vec.appendByte(key[i])
                }
                vec.appendByte(UInt8(ascii: "="))
                for i in 0..<value.count {
                    vec.appendByte(value[i])
                }
                vec.appendByte(0)
                vec.recordEntry(at: start)
            }

            @discardableResult
            public mutating func tryAppend(_ span: borrowing Span<UInt8>) -> Bool {
                vec.tryAppend(span)
            }

            @discardableResult
            public mutating func tryAppend(_ span: borrowing ByteSpan) -> Bool {
                vec.tryAppend(span)
            }

            @discardableResult
            public mutating func tryAppend(_ span: borrowing StringSpan) -> Bool {
                vec.tryAppend(span)
            }

            @discardableResult
            public mutating func tryAppend(key: borrowing Span<UInt8>, value: borrowing Span<UInt8>) -> Bool {
                let start = vec.byteCount
                for i in 0..<key.count {
                    if !vec.tryAppendByte(key[i]) {
                        vec.rollback(to: start)
                        return false
                    }
                }
                if !vec.tryAppendByte(UInt8(ascii: "=")) {
                    vec.rollback(to: start)
                    return false
                }
                for i in 0..<value.count {
                    if !vec.tryAppendByte(value[i]) {
                        vec.rollback(to: start)
                        return false
                    }
                }
                if !vec.tryAppendByte(0) {
                    vec.rollback(to: start)
                    return false
                }
                if !vec.tryRecordEntry(at: start) {
                    vec.rollback(to: start)
                    return false
                }
                return true
            }

            /// Lends the raw blob and offset table for zero-copy packing.
            @inlinable
            public func withSpans<R, E: Error>(_ body: (Span<UInt8>, Span<Int>) throws(E) -> R) rethrows -> R {
                try vec.withSpans(body)
            }

            /// Returns the value of the first `KEY=VALUE` entry matching `key`, or nil.
            public func firstValue(forKey key: borrowing Span<UInt8>) -> String? {
                vec.firstValue(forKey: key)
            }
        }
    #endif

#endif
