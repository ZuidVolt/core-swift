#if Parsers
    // Sources/Core/DataStructures/MicroJSONReader.swift
    public import CoreCxx

    /// High-level classification of a JSON token or value slice.
    public enum MicroJSONType: UInt8, Sendable, Equatable {
        case invalid = 0
        case object = 1
        case array = 2
        case string = 3
        case number = 4
        case boolean = 5
        case null = 6
    }

    /// A zero-allocation, streaming JSON reader operating over borrowed memory.
    ///
    /// `MicroJSONReader` provides in-situ JSON field extraction and sequential token traversal
    /// accelerated with 16-byte SIMD vector scans. It is designed specifically for bare-metal
    /// microcontrollers (ARM Cortex-M, RISC-V, RP2350) and high-throughput telemetry pipelines.
    ///
    /// ### When to Use
    /// - **Severe memory constraints**: Runs with 0 heap bytes and minimal stack depth where Foundation is unavailable.
    /// - **Sparse field extraction**: Ideal when extracting 1 to 5 keys from a packet (e.g. MQTT telemetry) without building an AST.
    /// - **Zero-copy streaming**: Operates directly on borrowed receive buffers yielding non-owning ``StringSpan`` slices.
    ///
    /// ### When Not to Use
    /// - **Full document deserialization**: Repeated `find(key:)` calls scan sequentially. For mapping an entire document into a large model, a two-pass parser is faster.
    /// - **Unicode / Escape transcoding**: Yields raw UTF-8 byte slices without decoding `\uXXXX` or escaped characters.
    /// - **JSON mutation**: Read-only pull parser; cannot serialize or mutate JSON.
    ///
    /// ### Edge Cases & Notes
    /// - String values returned by `find` retain surrounding quotes unless ``StringSpan/jsonUnquote()`` is called.
    /// - Maximum nesting depth is bounded to 64 levels (`CR_JSON_MAX_DEPTH`) to prevent recursion attacks.
    /// - Reader methods advance an internal cursor. Use ``reset()`` to re-scan from the beginning.
    ///
    /// ### Examples
    /// Direct lookup:
    /// ```swift
    /// if let temp = packet.jsonFind("temp")?.toInt() {
    ///     print("Temp: \(temp)")
    /// }
    /// ```
    ///
    /// Streaming iteration:
    /// ```swift
    /// var reader = MicroJSONReader(packet)
    /// while let (key, value) = reader.nextField() {
    ///     print("\(key.toString()): \(value.toString())")
    /// }
    /// ```
    public struct MicroJSONReader: ~Copyable, ~Escapable {
        @usableFromInline
        internal var state: core_json_reader
        @usableFromInline
        internal let source: StringSpan

        /// Creates a streaming JSON reader over a borrowed `StringSpan`.
        @inlinable
        @_lifetime(copy span)
        public init(_ span: StringSpan) {
            var r = core_json_reader()
            span.withUnsafeBufferPointer { buf in
                let ptr = buf.baseAddress.map {
                    UnsafeRawPointer($0).assumingMemoryBound(to: CChar.self)
                }
                core_json_reader_init(&r, ptr, usize(buf.count))
            }
            self.state = r
            self.source = span
        }

        /// Resets the reader's cursor back to the start of the buffer.
        @inlinable
        public mutating func reset() {
            var r = self.state
            core_json_reader_reset(&r)
            self.state = r
        }

        /// Reads the next key-value field in the current object.
        /// Advances the cursor and returns non-owning zero-copy slices for both key and value.
        @inlinable
        @_lifetime(&self)
        public mutating func nextField() -> (key: StringSpan, value: StringSpan)? {
            guard let base = source.withUnsafeBufferPointer({ $0.baseAddress }) else {
                return nil
            }
            var r = self.state
            var k = core_string_view()
            var v = core_string_view()
            let ok = core_json_next_field(&r, &k, &v)
            self.state = r

            guard ok, let kData = k.data, let vData = v.data else {
                return nil
            }

            let basePtr = UnsafeRawPointer(base).assumingMemoryBound(to: CChar.self)
            let kOffset = Int(kData - basePtr)
            let vOffset = Int(vData - basePtr)

            let keyRange = kOffset..<(kOffset + Int(k.length))
            let valRange = vOffset..<(vOffset + Int(v.length))

            return (key: source[keyRange], value: source[valRange])
        }

        /// Scans sequentially from the current cursor for the specified key in an object.
        @inlinable
        @_lifetime(&self)
        public mutating func find(key: StaticString) -> StringSpan? {
            guard let base = source.withUnsafeBufferPointer({ $0.baseAddress }) else {
                return nil
            }
            var r = self.state
            var outVal = core_string_view()
            let ok = core_json_find(
                &r,
                key.utf8Start,
                usize(key.utf8CodeUnitCount),
                &outVal
            )
            self.state = r

            guard ok, let vData = outVal.data else {
                return nil
            }
            let basePtr = UnsafeRawPointer(base).assumingMemoryBound(to: CChar.self)
            let vOffset = Int(vData - basePtr)
            return source[vOffset..<(vOffset + Int(outVal.length))]
        }

        /// Scans sequentially from the current cursor for the specified key in an object.
        @inlinable
        @_lifetime(&self)
        public mutating func find(key: StringSpan) -> StringSpan? {
            guard let base = source.withUnsafeBufferPointer({ $0.baseAddress }) else {
                return nil
            }
            var r = self.state
            let maybeRange: Range<Int>? = key.withUnsafeBufferPointer { kBuf in
                guard let kStart = kBuf.baseAddress else {
                    return nil
                }
                let kPtr = UnsafeRawPointer(kStart).assumingMemoryBound(to: CChar.self)
                var outVal = core_string_view()
                let ok = core_json_find(&r, kPtr, usize(kBuf.count), &outVal)
                guard ok, let vData = outVal.data else {
                    return nil
                }
                let basePtr = UnsafeRawPointer(base).assumingMemoryBound(to: CChar.self)
                let vOffset = Int(vData - basePtr)
                return vOffset..<(vOffset + Int(outVal.length))
            }
            self.state = r

            guard let range = maybeRange else {
                return nil
            }
            return source[range]
        }

        /// Skips the value at the current cursor position (including deeply nested objects/arrays).
        @inlinable
        public mutating func skipValue() -> Bool {
            var r = self.state
            let ok = core_json_skip_value(&r)
            self.state = r
            return ok
        }

        /// Reads the next string literal and returns its unquoted byte slice.
        @inlinable
        @_lifetime(&self)
        public mutating func readString() -> StringSpan? {
            guard let base = source.withUnsafeBufferPointer({ $0.baseAddress }) else {
                return nil
            }
            var r = self.state
            var outStr = core_string_view()
            let ok = core_json_read_string(&r, &outStr)
            self.state = r

            guard ok, let sData = outStr.data else {
                return nil
            }
            let basePtr = UnsafeRawPointer(base).assumingMemoryBound(to: CChar.self)
            let sOffset = Int(sData - basePtr)
            return source[sOffset..<(sOffset + Int(outStr.length))]
        }
    }

    // ============================================================================
    // StringSpan Ergonomic JSON Extensions
    // ============================================================================

    extension StringSpan {
        /// Direct one-shot search for a key in a JSON object buffer.
        @inlinable
        @_lifetime(borrow self)
        public func jsonFind(_ key: StaticString) -> StringSpan? {
            let maybeRange: Range<Int>? = self.withUnsafeBufferPointer { jsonBuf in
                guard let jsonStart = jsonBuf.baseAddress else {
                    return nil
                }
                var outVal = core_string_view()
                let found = core_json_find_direct(
                    UnsafeRawPointer(jsonStart).assumingMemoryBound(to: CChar.self),
                    usize(jsonBuf.count),
                    key.utf8Start,
                    usize(key.utf8CodeUnitCount),
                    &outVal
                )
                guard found, let valData = outVal.data else {
                    return nil
                }
                let jsonPtr = UnsafeRawPointer(jsonStart).assumingMemoryBound(to: CChar.self)
                let valOffset = Int(valData - jsonPtr)
                return valOffset..<(valOffset + Int(outVal.length))
            }

            guard let range = maybeRange else {
                return nil
            }
            return self[range]
        }

        /// Direct one-shot search for a key in a JSON object buffer.
        @inlinable
        @_lifetime(borrow self)
        public func jsonFind(_ key: StringSpan) -> StringSpan? {
            let maybeRange: Range<Int>? = self.withUnsafeBufferPointer { jsonBuf in
                key.withUnsafeBufferPointer { keyBuf in
                    guard let jsonStart = jsonBuf.baseAddress,
                        let keyStart = keyBuf.baseAddress
                    else {
                        return nil
                    }
                    var outVal = core_string_view()
                    let found = core_json_find_direct(
                        UnsafeRawPointer(jsonStart).assumingMemoryBound(to: CChar.self),
                        usize(jsonBuf.count),
                        UnsafeRawPointer(keyStart).assumingMemoryBound(to: CChar.self),
                        usize(keyBuf.count),
                        &outVal
                    )
                    guard found, let valData = outVal.data else {
                        return nil
                    }
                    let jsonPtr = UnsafeRawPointer(jsonStart).assumingMemoryBound(to: CChar.self)
                    let valOffset = Int(valData - jsonPtr)
                    return valOffset..<(valOffset + Int(outVal.length))
                }
            }

            guard let range = maybeRange else {
                return nil
            }
            return self[range]
        }

        /// Direct one-shot search for a key in a JSON object buffer using a standard Swift String.
        @inlinable
        @_lifetime(borrow self)
        public func jsonFind(_ key: String) -> StringSpan? {
            let maybeRange: Range<Int>? = self.withUnsafeBufferPointer { jsonBuf in
                key.utf8CString.withUnsafeBufferPointer { keyBuf in
                    guard let jsonStart = jsonBuf.baseAddress,
                        let keyStart = keyBuf.baseAddress,
                        keyBuf.count > 1
                    else {
                        return nil
                    }
                    var outVal = core_string_view()
                    let found = core_json_find_direct(
                        UnsafeRawPointer(jsonStart).assumingMemoryBound(to: CChar.self),
                        usize(jsonBuf.count),
                        keyStart,
                        usize(keyBuf.count - 1),
                        &outVal
                    )
                    guard found, let valData = outVal.data else {
                        return nil
                    }
                    let jsonPtr = UnsafeRawPointer(jsonStart).assumingMemoryBound(to: CChar.self)
                    let valOffset = Int(valData - jsonPtr)
                    return valOffset..<(valOffset + Int(outVal.length))
                }
            }

            guard let range = maybeRange else {
                return nil
            }
            return self[range]
        }

        /// Peeks at the leading non-whitespace character to determine the JSON value type.
        @inlinable
        public var jsonType: MicroJSONType {
            withUnsafeBufferPointer { buf in
                guard let ptr = buf.baseAddress else {
                    return .invalid
                }
                let t = core_json_peek_type(
                    UnsafeRawPointer(ptr).assumingMemoryBound(to: CChar.self),
                    usize(buf.count)
                )
                return MicroJSONType(rawValue: UInt8(t)) ?? .invalid
            }
        }

        /// Strips enclosing quotes if present (e.g. `"hello"` -> `hello`).
        @inlinable
        @_lifetime(borrow self)
        public func jsonUnquote() -> StringSpan {
            guard count >= 2, self[0] == UInt8(ascii: "\""), self[count - 1] == UInt8(ascii: "\"") else {
                return self
            }
            return self[1..<(count - 1)]
        }
    }

#endif
