// Sources/Core/OS/Process/SubprocessOutputSequence.swift

import CoreCxx
import Synchronization

#if !Embedded

    /// An asynchronous sequence that streams output chunks from a child process.
    ///
    /// Driven by `IO.Reactor.Driver` via `backend.read` on a non-blocking pipe.
    public struct SubprocessOutputSequence: AsyncSequence, @unchecked Sendable {
        public typealias Element = [UInt8]

        fileprivate final class State: @unchecked Sendable {
            let rawFd: Int32
            let backend: IO.Backend
            let processIdentifier: Int32
            private let isIterating = Atomic<Bool>(false)

            init(rawFd: Int32, backend: IO.Backend, processIdentifier: Int32) {
                self.rawFd = rawFd
                self.backend = backend
                self.processIdentifier = processIdentifier
            }

            deinit {
                if rawFd >= 0 {
                    _ = backend.close(rawFd)
                }
            }

            func claimIteration() -> Bool {
                isIterating.compareExchange(
                    expected: false,
                    desired: true,
                    ordering: .acquiringAndReleasing
                ).exchanged
            }
        }

        private let state: State

        public init(rawFd: Int32, backend: IO.Backend = FS.File.backend, processIdentifier: Int32) {
            self.state = State(rawFd: rawFd, backend: backend, processIdentifier: processIdentifier)
        }

        public init(file: consuming FS.File, backend: IO.Backend = FS.File.backend, processIdentifier: Int32) {
            self.init(rawFd: file.release(), backend: backend, processIdentifier: processIdentifier)
        }

        public func makeAsyncIterator() -> AsyncIterator {
            let claimed = state.claimIteration()
            return AsyncIterator(state: state, isAuthorized: claimed)
        }

        /// Exposes this output sequence as a line-by-line stream.
        public var lines: AsyncLineSequence {
            let dupFd = state.rawFd >= 0 ? state.backend.duplicate(state.rawFd) : -1
            return AsyncLineSequence(owningFd: dupFd, backend: state.backend)
        }

        public struct AsyncIterator: AsyncIteratorProtocol {
            public typealias Element = [UInt8]

            private let state: State
            private let isAuthorized: Bool
            private var isEOF: Bool = false
            private var buffer: [UInt8]

            fileprivate init(state: State, isAuthorized: Bool) {
                self.state = state
                self.isAuthorized = isAuthorized
                self.buffer = [UInt8](repeating: 0, count: 8_192)
            }

            public mutating func next() async -> [UInt8]? {
                guard isAuthorized, !isEOF, state.rawFd >= 0 else { return nil }

                while true {
                    var attemptCount: Int = -1
                    var attemptErr: IO.Error?

                    buffer.withUnsafeMutableBytes { rawBuf in
                        guard let base = rawBuf.baseAddress else { return }
                        let n = state.backend.read(state.rawFd, base, rawBuf.count)
                        if n >= 0 {
                            attemptCount = n
                        } else {
                            attemptErr = IO.Error.fromErrno()
                        }
                    }

                    if attemptCount >= 0 {
                        if attemptCount == 0 {
                            isEOF = true
                            return nil
                        }
                        return Array(buffer[0..<attemptCount])
                    }

                    if let err = attemptErr {
                        if err == .interrupted { continue }
                        if err == .wouldBlock {
                            let driver = IO.Reactor.Driver.current ?? IO.Reactor.Driver.shared
                            do {
                                try await driver.waitForRead(fd: state.rawFd)
                                continue
                            } catch {
                                isEOF = true
                                return nil
                            }
                        }
                        isEOF = true
                        return nil
                    }
                }
            }
        }
    }

#endif
