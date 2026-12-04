import Synchronization
import Testing

@testable import Core

#if !Embedded && !hasFeature(Embedded)
    @Suite("Native thread adapter tests")
    struct NativeThreadTests {
        private final class Context {
            var entered = false
        }

        @Test("Failed creation releases the transferred retain and clears the handle")
        func failedCreateOwnership() {
            weak var observed: Context?
            do {
                let context = Context()
                observed = context
                var handle: UInt = 123
                let error = NativeThread.createRetaining(
                    context, handle: &handle,
                    entry: { _ in
                        Issue.record("Failed creation must not invoke the entry")
                        return nil
                    },
                    create: { output, _, raw in
                        #expect(raw == Unmanaged.passUnretained(context).toOpaque())
                        #expect(output.pointee == 0)
                        output.pointee = 456
                        return 11
                    })
                #expect(error == 11)
                #expect(handle == 0)
                #expect(observed === context)
            }
            #expect(observed == nil)
        }

        @Test("Successful creation transfers the original context without boxing")
        func successfulCreateOwnership() {
            weak var observed: Context?
            do {
                let context = Context()
                observed = context
                var handle: UInt = 0
                let error = NativeThread.createRetaining(
                    context, handle: &handle,
                    entry: { raw in
                        let pointer: UnsafeMutableRawPointer? = raw
                        let context = Unmanaged<Context>.fromOpaque(pointer!).takeRetainedValue()
                        context.entered = true
                        return nil
                    },
                    create: { output, entry, raw in
                        #expect(raw == Unmanaged.passUnretained(context).toOpaque())
                        _ = entry(raw)
                        output.pointee = 456
                        return 0
                    })
                #expect(error == 0)
                #expect(handle == 456)
                #expect(context.entered)
            }
            #expect(observed == nil)
        }

        @Test("Reactor creation failure releases its context and backend descriptors")
        func reactorFailureOwnership() throws {
            let backend = VirtualIO()
            weak var observed: IO.Reactor.WorkerContext?
            do {
                let context = try IO.Reactor.WorkerContext(backend: backend.makeBackend())
                observed = context
                let error = IO.Reactor.Driver.spawnReactorThread(
                    context: context,
                    create: { output, _, raw in
                        #expect(raw == Unmanaged.passUnretained(context).toOpaque())
                        output.pointee = 456
                        return 11
                    })
                #expect(error == 11)
                #expect(context.threadSlot.load(ordering: .acquiring) == 0)
                #expect(!backend.reactors.isEmpty)
            }
            #expect(observed == nil)
            #expect(backend.reactors.isEmpty)
            #expect(backend.descriptors.isEmpty)
        }

        @Test("Reactor publishes the handle only after successful creation")
        func reactorHandlePublication() throws {
            let backend = VirtualIO()
            weak var observed: IO.Reactor.WorkerContext?
            do {
                let context = try IO.Reactor.WorkerContext(backend: backend.makeBackend())
                observed = context
                context.stop()
                let error = IO.Reactor.Driver.spawnReactorThread(
                    context: context,
                    create: { output, entry, raw in
                        #expect(context.threadSlot.load(ordering: .acquiring) == 0)
                        #expect(raw == Unmanaged.passUnretained(context).toOpaque())
                        _ = entry(raw)
                        output.pointee = 456
                        return 0
                    })
                #expect(error == 0)
                #expect(context.threadSlot.load(ordering: .acquiring) == 456)
                context.threadSlot.store(0, ordering: .releasing)
                context.joinLoop()
                context.joinLoop()
            }
            #expect(observed == nil)
            #expect(backend.reactors.isEmpty)
            #expect(backend.descriptors.isEmpty)
        }

        #if (!CORE_FREESTANDING || CORE_ENABLE_HOST_THREADS) && !arch(arm) && (canImport(Darwin) || (os(Linux) && (canImport(Glibc) || canImport(Musl))))
            @Test("Native create and join preserve the raw context and return errors")
            func nativeCreateAndJoin() {
                var value = 0
                withUnsafeMutablePointer(to: &value) { pointer in
                    var handle: UInt = 0
                    let error = NativeThread.create(
                        &handle,
                        entry: { raw in
                            let pointer: UnsafeMutableRawPointer? = raw
                            pointer!.assumingMemoryBound(to: Int.self).pointee = 42
                            return nil
                        }, context: UnsafeMutableRawPointer(pointer))
                    #expect(error == 0)
                    if error == 0 {
                        #expect(handle != 0)
                        #expect(NativeThread.join(handle) == 0)
                    }
                }
                #expect(value == 42)
                #expect(NativeThread.join(0) == 22)
                #expect(NativeThread.detach(0) == 22)
            }

            @Test("Blocking worker failure releases context and keeps native storage addresses")
            func blockingWorkerFailureOwnershipAndStorage() {
                weak var observed: FS.BlockingExecutor.Context?
                do {
                    let context = FS.BlockingExecutor.Context()
                    observed = context
                    let mutexAddress = withUnsafePointer(to: &context.mutex) { UInt(bitPattern: $0) }
                    let conditionAddress = withUnsafePointer(to: &context.cond) { UInt(bitPattern: $0) }
                    var handle: UInt = 0
                    let error = FS.BlockingExecutor.spawnWorker(
                        context: context, handle: &handle,
                        create: { _, _, raw in
                            let worker = Unmanaged<FS.BlockingExecutor.Context>.fromOpaque(raw).takeUnretainedValue()
                            #expect(worker === context)
                            #expect(withUnsafePointer(to: &worker.mutex) { UInt(bitPattern: $0) } == mutexAddress)
                            #expect(withUnsafePointer(to: &worker.cond) { UInt(bitPattern: $0) } == conditionAddress)
                            #expect(NativeSync.lock(&worker.mutex) == 0)
                            #expect(NativeSync.signal(&worker.cond) == 0)
                            #expect(NativeSync.broadcast(&worker.cond) == 0)
                            #expect(NativeSync.unlock(&worker.mutex) == 0)
                            return 11
                        })
                    #expect(error == 11)
                    #expect(handle == 0)
                    #expect(withUnsafePointer(to: &context.mutex) { UInt(bitPattern: $0) } == mutexAddress)
                    #expect(withUnsafePointer(to: &context.cond) { UInt(bitPattern: $0) } == conditionAddress)
                }
                #expect(observed == nil)
            }
        #else
            @Test("Reactor remains callable and reports unsupported thread creation")
            func unsupportedReactor() {
                let backend = VirtualIO()
                do {
                    _ = try IO.Reactor.Driver(backend: backend.makeBackend())
                    Issue.record("Unsupported reactor creation must throw")
                } catch {
                    #expect(error == IO.Error.other(NativeThread.unsupported))
                }
                #expect(backend.reactors.isEmpty)
                #expect(backend.descriptors.isEmpty)
            }

            @Test("Unavailable native creation is explicit and does not consume context")
            func unsupportedCreation() {
                var value = 0
                withUnsafeMutablePointer(to: &value) { pointer in
                    var handle: UInt = 123
                    let error = NativeThread.create(
                        &handle,
                        entry: { _ in
                            Issue.record("Unsupported creation must not invoke the entry")
                            return nil
                        }, context: UnsafeMutableRawPointer(pointer))
                    #expect(error == NativeThread.unsupported)
                    #expect(handle == 0)
                    #expect(NativeThread.join(handle) == NativeThread.unsupported)
                    #expect(NativeThread.detach(handle) == NativeThread.unsupported)
                }
            }
        #endif
    }
#endif
