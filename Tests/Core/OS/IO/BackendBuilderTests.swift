import Core
import Testing

@Suite("IO.Backend.with Builder")
struct BackendBuilderTests {
    private enum TestError: Error, Equatable {
        case failed
    }

    @Test("Mutates only configured hooks without modifying original")
    func mutatesOnlyConfiguredHooks() {
        let base = IO.Backend.defaultBackend
        let custom = base.with { backend in
            backend.getErrnoHook = { _ in 42 }
            backend.platform = .freestanding
        }

        #expect(custom.getErrno() == 42)
        #expect(custom.platform == .freestanding)
        #expect(base.getErrno() != 42)
    }

    @Test("Propagates typed throws from configure closure")
    func propagatesTypedThrows() {
        var caught: TestError?
        do {
            _ = try IO.Backend.defaultBackend.with { _ throws(TestError) in
                throw TestError.failed
            }
        } catch {
            caught = error
        }
        #expect(caught == .failed)
    }
}
