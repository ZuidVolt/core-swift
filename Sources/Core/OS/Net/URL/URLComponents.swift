#if Net
    // Sources/Core/OS/Net/URL/URLComponents.swift

    extension Net {
        /// Zero-allocation RFC 3986 parser and component representation for URLs.
        public enum URLComponents {
            /// Internal range offsets of parsed URL components within an underlying string span.
            public struct ParsedRanges: Sendable {
                public var schemeRange: Range<Int>
                public var userinfoRange: Range<Int>?
                public var hostRange: Range<Int>
                public var port: UInt16?
                public var pathRange: Range<Int>
                public var queryRange: Range<Int>?
                public var fragmentRange: Range<Int>?
                public var isIPv6Host: Bool

                @inlinable
                public init(
                    schemeRange: Range<Int>,
                    userinfoRange: Range<Int>?,
                    hostRange: Range<Int>,
                    port: UInt16?,
                    pathRange: Range<Int>,
                    queryRange: Range<Int>?,
                    fragmentRange: Range<Int>?,
                    isIPv6Host: Bool
                ) {
                    self.schemeRange = schemeRange
                    self.userinfoRange = userinfoRange
                    self.hostRange = hostRange
                    self.port = port
                    self.pathRange = pathRange
                    self.queryRange = queryRange
                    self.fragmentRange = fragmentRange
                    self.isIPv6Host = isIPv6Host
                }
            }

            /// A key-value query parameter item borrowed directly from a URL's query string.
            public struct QueryItem: ~Escapable, Copyable, Sendable, Equatable {
                public var name: StringSpan
                public var value: StringSpan?

                @inlinable
                @_lifetime(copy name, copy value)
                public init(name: StringSpan, value: StringSpan? = nil) {
                    self.name = name
                    self.value = value
                }

                @inlinable
                public static func == (lhs: Self, rhs: Self) -> Bool {
                    lhs.name == rhs.name && lhs.value == rhs.value
                }
            }

            /// An iterator over key-value query parameters in a query string.
            public struct QueryIterator: ~Escapable {
                @usableFromInline
                internal var remaining: StringSpan

                @inlinable
                @_lifetime(copy query)
                public init(query: StringSpan) {
                    self.remaining = query
                }

                @inlinable
                @_lifetime(copy self)
                public mutating func next() -> QueryItem? {
                    if remaining.isEmpty { return nil }
                    var end = 0
                    while end < remaining.count, remaining[end] != UInt8(ascii: "&"),
                        remaining[end] != UInt8(ascii: ";") {
                        end += 1
                    }
                    let pair = remaining[0..<end]
                    if end < remaining.count {
                        remaining = remaining[(end + 1)..<remaining.count]
                    } else {
                        remaining = remaining[0..<0]
                    }
                    var eqIdx: Int?
                    for i in 0..<pair.count {
                        if pair[i] == UInt8(ascii: "=") {
                            eqIdx = i
                            break
                        }
                    }
                    if let eq = eqIdx {
                        return QueryItem(name: pair[0..<eq], value: pair[(eq + 1)..<pair.count])
                    }
                    return QueryItem(name: pair, value: nil)
                }
            }

            /// A mutable component builder to construct URLs without heap allocation.
            public struct Builder: ~Escapable, Copyable, Sendable {
                public var scheme: StringSpan
                public var userinfo: StringSpan?
                public var host: StringSpan
                public var isIPv6Host: Bool
                public var port: UInt16?
                public var path: StringSpan
                public var query: StringSpan?
                public var fragment: StringSpan?

                @inlinable
                @_lifetime(copy scheme, copy userinfo, copy host, copy path, copy query, copy fragment)
                public init(
                    scheme: StringSpan = StringSpan(),
                    userinfo: StringSpan? = nil,
                    host: StringSpan = StringSpan(),
                    isIPv6Host: Bool = false,
                    port: UInt16? = nil,
                    path: StringSpan = StringSpan(),
                    query: StringSpan? = nil,
                    fragment: StringSpan? = nil
                ) {
                    self.scheme = scheme
                    self.userinfo = userinfo
                    self.host = host
                    self.isIPv6Host = isIPv6Host
                    self.port = port
                    self.path = path
                    self.query = query
                    self.fragment = fragment
                }

                @inlinable
                @_lifetime(copy url)
                public init(url: Net.URL) {
                    self.scheme = url.scheme
                    self.userinfo = url.userinfo
                    self.host = url.host
                    self.isIPv6Host = url.isIPv6Host
                    self.port = url.port
                    self.path = url.path
                    self.query = url.query
                    self.fragment = url.fragment
                }

                /// Renders the components into a fixed-capacity `FixedURL<Capacity>`.
                @inlinable
                public func render<let Capacity: Int>() throws(IO.Error) -> Net.FixedURL<Capacity> {
                    var str = InlineString<Capacity>()
                    let schemeRange: Range<Int>
                    if !scheme.isEmpty {
                        let sStart = str.count
                        guard str.tryWriteString(scheme) else { throw IO.Error.invalidArgument }
                        schemeRange = sStart..<str.count
                        guard str.tryAppend(UInt8(ascii: ":")) else { throw IO.Error.invalidArgument }
                    } else {
                        schemeRange = 0..<0
                    }

                    var userinfoRange: Range<Int>?
                    let hostRange: Range<Int>
                    if !host.isEmpty || userinfo != nil {
                        guard str.tryAppend(UInt8(ascii: "/")), str.tryAppend(UInt8(ascii: "/")) else {
                            throw IO.Error.invalidArgument
                        }
                        if let uinfo = userinfo, !uinfo.isEmpty {
                            let uStart = str.count
                            guard str.tryWriteString(uinfo), str.tryAppend(UInt8(ascii: "@")) else {
                                throw IO.Error.invalidArgument
                            }
                            userinfoRange = uStart..<(str.count - 1)
                        }
                        if isIPv6Host {
                            guard str.tryAppend(UInt8(ascii: "[")) else { throw IO.Error.invalidArgument }
                        }
                        let hStart = str.count
                        guard str.tryWriteString(host) else { throw IO.Error.invalidArgument }
                        hostRange = hStart..<str.count
                        if isIPv6Host {
                            guard str.tryAppend(UInt8(ascii: "]")) else { throw IO.Error.invalidArgument }
                        }
                        if let p = port {
                            guard str.tryAppend(UInt8(ascii: ":")) else { throw IO.Error.invalidArgument }
                            guard str.tryAppendFormatted(p) else { throw IO.Error.invalidArgument }
                        }
                    } else {
                        hostRange = str.count..<str.count
                    }

                    let pathRange: Range<Int>
                    let pStart = str.count
                    if !path.isEmpty {
                        guard str.tryWriteString(path) else { throw IO.Error.invalidArgument }
                    }
                    pathRange = pStart..<str.count

                    var queryRange: Range<Int>?
                    if let q = query, !q.isEmpty {
                        guard str.tryAppend(UInt8(ascii: "?")) else { throw IO.Error.invalidArgument }
                        let qStart = str.count
                        guard str.tryWriteString(q) else { throw IO.Error.invalidArgument }
                        queryRange = qStart..<str.count
                    }

                    var fragmentRange: Range<Int>?
                    if let f = fragment, !f.isEmpty {
                        guard str.tryAppend(UInt8(ascii: "#")) else { throw IO.Error.invalidArgument }
                        let fStart = str.count
                        guard str.tryWriteString(f) else { throw IO.Error.invalidArgument }
                        fragmentRange = fStart..<str.count
                    }

                    return Net.FixedURL<Capacity>(
                        storage: str,
                        schemeRange: schemeRange,
                        userinfoRange: userinfoRange,
                        hostRange: hostRange,
                        port: port,
                        pathRange: pathRange,
                        queryRange: queryRange,
                        fragmentRange: fragmentRange,
                        isIPv6Host: isIPv6Host
                    )
                }
            }

            /// Parses a URL string span according to RFC 3986 into component ranges without any heap allocation.
            @inlinable
            public static func parseRanges(_ span: StringSpan) throws(IO.Error) -> ParsedRanges {
                let n = span.count
                guard n > 0 else {
                    throw IO.Error.invalidArgument
                }

                // 1. Parse scheme: ALPHA *( ALPHA / DIGIT / "+" / "-" / "." ) ":"
                let firstChar = span[0]
                guard (firstChar >= 0x41 && firstChar <= 0x5A) || (firstChar >= 0x61 && firstChar <= 0x7A) else {
                    throw IO.Error.invalidArgument
                }

                var colonIdx: Int?
                for i in 1..<n {
                    let b = span[i]
                    if b == 0x3A /* ':' */ {
                        colonIdx = i
                        break
                    }
                    let isAlpha = b.isASCIILetter
                    let isDigit = b.isASCIIDigit
                    let isSubDelim = (b == 0x2B /* '+' */ || b == 0x2D /* '-' */ || b == 0x2E /* '.' */)
                    guard isAlpha || isDigit || isSubDelim else {
                        throw IO.Error.invalidArgument
                    }
                }

                guard let colon = colonIdx else {
                    throw IO.Error.invalidArgument
                }

                let schemeRange = 0..<colon
                var cursor = colon + 1

                // 2. Hierarchical part (Authority or direct Path)
                var userinfoRange: Range<Int>?
                var hostRange = cursor..<cursor
                var port: UInt16?
                var isIPv6Host = false

                if cursor + 1 < n, span[cursor] == 0x2F, span[cursor + 1] == 0x2F {
                    cursor += 2
                    let authStart = cursor
                    var authEnd = authStart
                    while authEnd < n, span[authEnd] != 0x2F, span[authEnd] != 0x3F, span[authEnd] != 0x23 { /* '#' */
                        authEnd += 1
                    }

                    // Check for userinfo (before '@')
                    var atIdx: Int?
                    for i in authStart..<authEnd {
                        if span[i] == 0x40 /* '@' */ {
                            atIdx = i
                            break
                        }
                    }

                    let hostPortStart: Int
                    if let at = atIdx {
                        userinfoRange = authStart..<at
                        hostPortStart = at + 1
                    } else {
                        hostPortStart = authStart
                    }

                    // Parse host and optional port
                    if hostPortStart < authEnd, span[hostPortStart] == 0x5B {
                        // IPv6 literal: [ ... ]
                        var closeBracket: Int?
                        for i in (hostPortStart + 1)..<authEnd {
                            if span[i] == 0x5D /* ']' */ {
                                closeBracket = i
                                break
                            }
                        }
                        guard let close = closeBracket else {
                            throw IO.Error.invalidArgument
                        }
                        hostRange = (hostPortStart + 1)..<close
                        isIPv6Host = true

                        var postHost = close + 1
                        if postHost < authEnd {
                            guard span[postHost] == 0x3A /* ':' */ else {
                                throw IO.Error.invalidArgument
                            }
                            postHost += 1
                            if postHost < authEnd {
                                port = try parsePort(span[postHost..<authEnd])
                            }
                        }
                    } else {
                        // IPv4 or reg-name
                        var colonPos: Int?
                        for i in hostPortStart..<authEnd {
                            if span[i] == 0x3A /* ':' */ {
                                colonPos = i
                                break
                            }
                        }

                        if let cPos = colonPos {
                            hostRange = hostPortStart..<cPos
                            let portStart = cPos + 1
                            if portStart < authEnd {
                                port = try parsePort(span[portStart..<authEnd])
                            }
                        } else {
                            hostRange = hostPortStart..<authEnd
                        }
                    }

                    cursor = authEnd
                }

                // 3. Path
                let pathStart = cursor
                var pathEnd = pathStart
                while pathEnd < n, span[pathEnd] != 0x3F, span[pathEnd] != 0x23 {
                    pathEnd += 1
                }
                let pathRange = pathStart..<pathEnd
                cursor = pathEnd

                // 4. Query
                var queryRange: Range<Int>?
                if cursor < n, span[cursor] == 0x3F {
                    cursor += 1
                    let qStart = cursor
                    while cursor < n, span[cursor] != 0x23 {
                        cursor += 1
                    }
                    queryRange = qStart..<cursor
                }

                // 5. Fragment
                var fragmentRange: Range<Int>?
                if cursor < n, span[cursor] == 0x23 {
                    cursor += 1
                    fragmentRange = cursor..<n
                }

                return ParsedRanges(
                    schemeRange: schemeRange,
                    userinfoRange: userinfoRange,
                    hostRange: hostRange,
                    port: port,
                    pathRange: pathRange,
                    queryRange: queryRange,
                    fragmentRange: fragmentRange,
                    isIPv6Host: isIPv6Host
                )
            }

        }

        /// Internal zero-allocation decimal port parser supporting 1 to 5 ASCII digits (0-65535).
        @usableFromInline
        internal static func parsePort(_ span: StringSpan) -> UInt16? {
            guard !span.isEmpty, span.count <= 5 else { return nil }
            var result: UInt32 = 0
            for i in 0..<span.count {
                let b = span[i]
                guard b.isASCIIDigit else { return nil }
                result = result * 10 + UInt32(b - 0x30)
                if result > 65_535 { return nil }
            }
            return UInt16(result)
        }
    }

    extension Net.URLComponents {
        @usableFromInline
        internal static func parsePort(_ span: StringSpan) throws(IO.Error) -> UInt16 {
            guard let port = Net.parsePort(span) else {
                throw IO.Error.invalidArgument
            }
            return port
        }

        /// Parses an RFC 3986 URL from `span`, returning a zero-copy borrowed `Net.URL`.
        @inlinable
        @_lifetime(copy span)
        public static func parse(_ span: StringSpan) throws(IO.Error) -> Net.URL {
            let ranges = try parseRanges(span)
            return Net.URL(
                scheme: span[ranges.schemeRange],
                userinfo: ranges.userinfoRange != nil ? span[ranges.userinfoRange!] : nil,
                host: span[ranges.hostRange],
                port: ranges.port,
                path: span[ranges.pathRange],
                query: ranges.queryRange != nil ? span[ranges.queryRange!] : nil,
                fragment: ranges.fragmentRange != nil ? span[ranges.fragmentRange!] : nil,
                raw: span,
                isIPv6Host: ranges.isIPv6Host
            )
        }

        /// Extracts the first value for a given query parameter name from `query`.
        @inlinable
        @_lifetime(copy query)
        public static func queryItem(named name: StringSpan, in query: StringSpan) -> StringSpan? {
            let n = query.count
            var start = 0
            while start < n {
                var end = start
                while end < n, query[end] != UInt8(ascii: "&"), query[end] != UInt8(ascii: ";") {
                    end += 1
                }
                let pair = query[start..<end]
                var eqIdx: Int?
                for i in 0..<pair.count {
                    if pair[i] == UInt8(ascii: "=") {
                        eqIdx = i
                        break
                    }
                }
                if let eq = eqIdx {
                    let key = pair[0..<eq]
                    if key == name {
                        return pair[(eq + 1)..<pair.count]
                    }
                } else if pair == name {
                    return StringSpan()
                }
                start = end + 1
            }
            return nil
        }

        // MARK: - Percent Encoding / Decoding Helpers

        /// Decodes a percent-encoded string slice into an `InlineString` destination buffer.
        @inlinable
        public static func percentDecode<let Capacity: Int>(
            _ span: StringSpan,
            into target: inout InlineString<Capacity>,
            decodePlusAsSpace: Bool = false
        ) -> Bool {
            let n = span.count
            var i = 0
            while i < n {
                let byte = span[i]
                if byte == UInt8(ascii: "%") {
                    guard i + 2 < n else { return false }
                    guard let h1 = hexValue(span[i + 1]), let h2 = hexValue(span[i + 2]) else { return false }
                    let decoded = (UInt8(h1) << 4) | UInt8(h2)
                    guard target.tryAppend(decoded) else { return false }
                    i += 3
                } else if decodePlusAsSpace, byte == UInt8(ascii: "+") {
                    guard target.tryAppend(UInt8(ascii: " ")) else { return false }
                    i += 1
                } else {
                    guard target.tryAppend(byte) else { return false }
                    i += 1
                }
            }
            return true
        }

        /// Encodes characters not in the RFC 3986 unreserved set into percent-encoded octets (`%XX`) in `target`.
        ///
        /// By default (`encodeSlash == false`), forward slash `/` (0x2F) is preserved.
        @inlinable
        public static func percentEncode<let Capacity: Int>(
            _ span: StringSpan,
            into target: inout InlineString<Capacity>,
            encodeSlash: Bool = false
        ) -> Bool {
            for i in 0..<span.count {
                let b = span[i]
                let isUnreserved =
                    (b >= UInt8(ascii: "A") && b <= UInt8(ascii: "Z"))
                    || (b >= UInt8(ascii: "a") && b <= UInt8(ascii: "z"))
                    || (b >= UInt8(ascii: "0") && b <= UInt8(ascii: "9")) || b == UInt8(ascii: "-")
                    || b == UInt8(ascii: ".") || b == UInt8(ascii: "_") || b == UInt8(ascii: "~")
                if isUnreserved || (!encodeSlash && b == UInt8(ascii: "/")) {
                    guard target.tryAppend(b) else { return false }
                } else {
                    guard target.tryAppend(UInt8(ascii: "%")),
                        target.tryAppend(hexNibble(b >> 4, uppercase: true)),
                        target.tryAppend(hexNibble(b & 0x0F, uppercase: true))
                    else { return false }
                }
            }
            return true
        }
    }

    extension StringSpan {
        /// Decodes percent-encoded octets (`%XX`) into an inline destination string buffer without heap allocation.
        @inlinable
        public func percentDecoded<let Capacity: Int>(
            into target: inout InlineString<Capacity>,
            decodePlusAsSpace: Bool = false
        ) -> Bool {
            Net.URLComponents.percentDecode(self, into: &target, decodePlusAsSpace: decodePlusAsSpace)
        }

        /// Encodes characters not in the RFC 3986 unreserved set into percent-encoded octets (`%XX`) in `target`.
        @inlinable
        public func percentEncoded<let Capacity: Int>(
            into target: inout InlineString<Capacity>,
            encodeSlash: Bool = false
        ) -> Bool {
            Net.URLComponents.percentEncode(self, into: &target, encodeSlash: encodeSlash)
        }
    }

    extension Net.URL {
        /// Resolves a relative or absolute path against this URL, returning a newly rendered `FixedURL<Capacity>`.
        @inlinable
        public func resolving<let Capacity: Int>(path relativePath: StringSpan) throws(IO.Error)
            -> Net.FixedURL<Capacity> {
            var builder = Net.URLComponents.Builder(url: self)
            var pathBuf = InlineString<Capacity>()
            if !relativePath.isEmpty, relativePath[0] == UInt8(ascii: "/") {
                guard pathBuf.tryWriteString(relativePath) else { throw IO.Error.invalidArgument }
            } else {
                let basePath = self.path
                var lastSlash = -1
                for i in 0..<basePath.count {
                    if basePath[i] == UInt8(ascii: "/") {
                        lastSlash = i
                    }
                }
                if lastSlash >= 0 {
                    let dirSlice = basePath[0..<(lastSlash + 1)]
                    guard pathBuf.tryWriteString(dirSlice) else { throw IO.Error.invalidArgument }
                } else {
                    guard pathBuf.tryAppend(UInt8(ascii: "/")) else { throw IO.Error.invalidArgument }
                }
                guard pathBuf.tryWriteString(relativePath) else { throw IO.Error.invalidArgument }
            }
            let rawSpan = pathBuf.asStringSpan()
            let hasTrailingSlash = !relativePath.isEmpty && relativePath[relativePath.count - 1] == UInt8(ascii: "/")
            var normalizedBuf = PathBuffer<Capacity>()
            let ok = rawSpan.withUnsafeBufferPointer { buf in
                let res: (buf: PathBuffer<Capacity>, ok: Bool) = normalizeStaging(
                    buf, absolute: true, trailing: hasTrailingSlash)
                if res.ok { normalizedBuf = res.buf }
                return res.ok
            }
            guard ok else { throw IO.Error.invalidArgument }
            builder.path = normalizedBuf.toPathSpan().asStringSpan()
            builder.query = nil
            builder.fragment = nil
            return try builder.render()
        }
    }

#endif
