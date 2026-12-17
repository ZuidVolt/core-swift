#if Net
    // Sources/Core/OS/Net/URL/URL.swift

    extension Net {
        /// A zero-allocation, borrowed view of an RFC 3986 Uniform Resource Locator (URL).
        ///
        /// Layout: Non-escapable struct containing `StringSpan` slices over an underlying
        /// buffer or string. Safe for Bare-Metal Embedded Swift targets.
        public struct URL: ~Escapable, Copyable, Sendable, Equatable {
            public var scheme: StringSpan
            public var userinfo: StringSpan?
            public var host: StringSpan
            public var port: UInt16?
            public var path: StringSpan
            public var query: StringSpan?
            public var fragment: StringSpan?
            public var raw: StringSpan
            public var isIPv6Host: Bool

            @inlinable
            @_lifetime(copy scheme, copy userinfo, copy host, copy path, copy query, copy fragment, copy raw)
            public init(
                scheme: StringSpan,
                userinfo: StringSpan? = nil,
                host: StringSpan,
                port: UInt16? = nil,
                path: StringSpan = StringSpan(),
                query: StringSpan? = nil,
                fragment: StringSpan? = nil,
                raw: StringSpan,
                isIPv6Host: Bool = false
            ) {
                self.scheme = scheme
                self.userinfo = userinfo
                self.host = host
                self.port = port
                self.path = path
                self.query = query
                self.fragment = fragment
                self.raw = raw
                self.isIPv6Host = isIPv6Host
            }

            @inlinable
            @_lifetime(copy span)
            public init(parsing span: StringSpan) throws(IO.Error) {
                self = try Net.URLComponents.parse(span)
            }

            /// Computes the effective port, using the explicit port if available, or defaulting
            /// to well-known protocol ports (80 for http/ws, 443 for https/wss, 22 for ssh, 21 for ftp).
            @inlinable
            public var effectivePort: UInt16 {
                if let port { return port }
                switch scheme.count {
                case 2:
                    if scheme == "ws" { return 80 }
                case 3:
                    if scheme == "wss" { return 443 }
                    if scheme == "ssh" { return 22 }
                    if scheme == "ftp" { return 21 }
                case 4:
                    if scheme == "http" { return 80 }
                case 5:
                    if scheme == "https" { return 443 }
                default:
                    break
                }
                return 0
            }

            /// Returns the query item value associated with the given key name, if present in the query string.
            @inlinable
            @_lifetime(borrow self)
            public func queryItem(named name: StringSpan) -> StringSpan? {
                guard let query else { return nil }
                return Net.URLComponents.queryItem(named: name, in: query)
            }

            /// Returns an iterator over all key-value query parameters.
            @inlinable
            @_lifetime(borrow self)
            public func queryItems() -> Net.URLComponents.QueryIterator {
                Net.URLComponents.QueryIterator(query: query ?? StringSpan())
            }

            /// Returns the file extension of `path`, or `nil` if none exists.
            @inlinable
            @_lifetime(borrow self)
            public func pathExtension() -> StringSpan? {
                let last = lastPathComponent()
                if last.isEmpty { return nil }
                var dotIdx: Int?
                var i = last.count - 1
                while i >= 0 {
                    if last[i] == 0x2E /* '.' */ {
                        dotIdx = i
                        break
                    }
                    i -= 1
                }
                guard let dot = dotIdx else { return nil }
                // If dot is the very first character (e.g. .gitignore), or at the end, RFC / standard path rules treat as no extension
                if dot == 0 || dot == last.count - 1 {
                    return nil
                }
                return last[(dot + 1)..<last.count]
            }

            /// Returns the last component of `path`.
            @inlinable
            @_lifetime(borrow self)
            public func lastPathComponent() -> StringSpan {
                if path.isEmpty { return StringSpan() }
                var end = path.count
                while end > 0, path[end - 1] == 0x2F {
                    end -= 1
                }
                if end == 0 {
                    return path[0..<1]  // "/"
                }
                var start = end
                while start > 0, path[start - 1] != 0x2F {
                    start -= 1
                }
                return path[start..<end]
            }

            @inlinable
            public static func == (lhs: Self, rhs: Self) -> Bool {
                lhs.scheme == rhs.scheme && lhs.userinfo == rhs.userinfo && lhs.host == rhs.host
                    && lhs.port == rhs.port && lhs.path == rhs.path && lhs.query == rhs.query
                    && lhs.fragment == rhs.fragment && lhs.isIPv6Host == rhs.isIPv6Host
            }
        }

        /// An inline, stack-allocated URL with compile-time fixed storage capacity.
        /// Zero heap allocations, full value semantics (`Copyable`, `Sendable`).
        public struct FixedURL<let Capacity: Int>: Copyable, Sendable, Equatable {
            public var storage: InlineString<Capacity>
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
                storage: InlineString<Capacity>,
                schemeRange: Range<Int>,
                userinfoRange: Range<Int>?,
                hostRange: Range<Int>,
                port: UInt16?,
                pathRange: Range<Int>,
                queryRange: Range<Int>?,
                fragmentRange: Range<Int>?,
                isIPv6Host: Bool
            ) {
                self.storage = storage
                self.schemeRange = schemeRange
                self.userinfoRange = userinfoRange
                self.hostRange = hostRange
                self.port = port
                self.pathRange = pathRange
                self.queryRange = queryRange
                self.fragmentRange = fragmentRange
                self.isIPv6Host = isIPv6Host
            }

            @inlinable
            public init(parsing span: StringSpan) throws(IO.Error) {
                guard span.count <= Capacity - 1 else {
                    throw IO.Error.invalidArgument
                }
                let storage = InlineString<Capacity>(span)
                let parsed = try Net.URLComponents.parseRanges(storage.asStringSpan())
                self.storage = storage
                self.schemeRange = parsed.schemeRange
                self.userinfoRange = parsed.userinfoRange
                self.hostRange = parsed.hostRange
                self.port = parsed.port
                self.pathRange = parsed.pathRange
                self.queryRange = parsed.queryRange
                self.fragmentRange = parsed.fragmentRange
                self.isIPv6Host = parsed.isIPv6Host
            }

            #if CORE_HAS_HOST_OS || !Embedded
                @inlinable
                public init(parsing string: String) throws(IO.Error) {
                    do {
                        self = try string.withStringSpan { span in
                            try Self(parsing: span)
                        }
                    } catch let err as IO.Error {
                        throw err
                    } catch {
                        throw IO.Error.invalidArgument
                    }
                }
            #endif

            @inlinable
            @_lifetime(borrow self)
            public func asURL() -> Net.URL {
                let span = storage.asStringSpan()
                return Net.URL(
                    scheme: span[schemeRange],
                    userinfo: userinfoRange != nil ? span[userinfoRange!] : nil,
                    host: span[hostRange],
                    port: port,
                    path: span[pathRange],
                    query: queryRange != nil ? span[queryRange!] : nil,
                    fragment: fragmentRange != nil ? span[fragmentRange!] : nil,
                    raw: span,
                    isIPv6Host: isIPv6Host
                )
            }

            @inlinable
            public static func == (lhs: Self, rhs: Self) -> Bool {
                lhs.storage == rhs.storage
            }
        }
    }

#endif
