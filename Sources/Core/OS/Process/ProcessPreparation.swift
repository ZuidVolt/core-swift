#if Process
    #if !Embedded

        public struct ProcessPreparation: Sendable {
            public let inheritedEnvironment: [[UInt8]]
            public let fallbackPathValue: String?
            public let executableProbe: @Sendable (String) -> Bool

            public init(
                inheritedEnvironment: [[UInt8]] = [],
                fallbackPathValue: String? = nil,
                executableProbe: @escaping @Sendable (String) -> Bool
            ) {
                self.inheritedEnvironment = inheritedEnvironment
                self.fallbackPathValue = fallbackPathValue
                self.executableProbe = executableProbe
            }

            func environment(_ environment: Environment) throws(SubprocessError) -> Environment {
                switch environment.config {
                case .inherit(let overrides):
                    try environment.validate()
                    try Environment.custom(inheritedEnvironment).validate()
                    var entries: [[UInt8]] = []
                    entries.reserveCapacity(inheritedEnvironment.count + overrides.count)
                    var seen = Set<Environment.Key>(minimumCapacity: overrides.count)
                    for entry in inheritedEnvironment {
                        var matched = false
                        for (key, value) in overrides {
                            let prefix = Array("\(key.rawValue)=".utf8)
                            guard entry.starts(with: prefix) else { continue }
                            seen.insert(key)
                            if let value {
                                entries.append(prefix + Array(value.utf8))
                            }
                            matched = true
                            break
                        }
                        if !matched { entries.append(entry) }
                    }
                    for (key, value) in overrides {
                        if !seen.contains(key), let value {
                            entries.append(Array("\(key.rawValue)=\(value)".utf8))
                        }
                    }
                    return .custom(entries)
                case .custom, .rawBytes:
                    return environment
                }
            }
        }

    #endif

#endif
