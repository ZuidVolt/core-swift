// Sources/Core/DataStructures/SPSCRingBuffer.swift

public import CoreCxx

/// A single-producer single-consumer (SPSC) lock-free, zero-heap ring buffer.
///
/// Designed for low-latency communications between interrupt service routines (ISRs)
/// and foreground threads, or between cooperative task executors.
///
/// ### Design Principles:
/// - **Zero Heap Allocation**: Storage is 100% inline via SE-0452 `InlineArray`.
/// - **Single-Cycle Power-of-Two Indexing**: Enforces `Capacity.isPowerOfTwo` allowing `& (Capacity - 1)` wrapping.
/// - **Monotonic Glitch-Free Arithmetic**: Unsigned 32-bit `&-` wrapping subtract handles counter wraparounds without discontinuities.
/// - **Hardware Memory Ordering**: Load-acquire and store-release atomic operations across host and freestanding embedded targets.
/// - **Move-Only Safety**: `~Copyable` prevents accidental copies and aliasing.
@frozen
public struct SPSCRingBuffer<let Capacity: Int, Element: BitwiseCopyable>: ~Copyable {
    @usableFromInline
    internal var storage: InlineArray<Capacity, Element>

    @usableFromInline
    internal var head: UInt32 = 0

    @usableFromInline
    internal var tail: UInt32 = 0

    @usableFromInline
    internal var mask: UInt32 {
        UInt32(Capacity - 1)
    }

    // MARK: - Initializers

    /// Initializes an empty ring buffer.
    /// Available when `Element` conforms to `ExpressibleByIntegerLiteral` (e.g. `UInt8`, `Int32`).
    @inlinable
    public init() where Element: ExpressibleByIntegerLiteral {
        precondition(Capacity > 0 && (Capacity & (Capacity - 1)) == 0, "Capacity must be a power of two")
        self.storage = InlineArray(repeating: 0)
        self.head = 0
        self.tail = 0
    }

    /// Initializes an empty ring buffer pre-filling storage with `value`.
    @inlinable
    public init(repeating value: Element) {
        precondition(Capacity > 0 && (Capacity & (Capacity - 1)) == 0, "Capacity must be a power of two")
        self.storage = InlineArray(repeating: value)
        self.head = 0
        self.tail = 0
    }

    // MARK: - Status Properties

    /// Maximum capacity of this ring buffer.
    @inlinable
    public var capacity: Int {
        Capacity
    }

    /// Number of elements currently queued in the buffer.
    @inlinable
    public var count: Int {
        let h = withUnsafePointer(to: head) { core_atomic_load32_acquire($0) }
        let t = withUnsafePointer(to: tail) { core_atomic_load32_acquire($0) }
        return Int(h &- t)
    }

    /// Remaining available capacity for pushing new elements.
    @inlinable
    public var availableCapacity: Int {
        Capacity - count
    }

    /// Whether the ring buffer contains zero elements.
    @inlinable
    public var isEmpty: Bool {
        let h = withUnsafePointer(to: head) { core_atomic_load32_acquire($0) }
        let t = withUnsafePointer(to: tail) { core_atomic_load32_acquire($0) }
        return h == t
    }

    /// Whether the ring buffer is completely full.
    @inlinable
    public var isFull: Bool {
        let h = withUnsafePointer(to: head) { core_atomic_load32_acquire($0) }
        let t = withUnsafePointer(to: tail) { core_atomic_load32_acquire($0) }
        return (h &- t) == UInt32(Capacity)
    }

    // MARK: - Core Sequential Operations

    /// Enqueues a single element into the buffer.
    /// Returns `true` if pushed, or `false` if the buffer was full.
    @inlinable
    @discardableResult
    public mutating func push(_ element: Element) -> Bool {
        let h = head
        let t = withUnsafePointer(to: tail) { core_atomic_load32_acquire($0) }
        if (h &- t) == UInt32(Capacity) {
            return false
        }
        storage[Int(h & mask)] = element
        withUnsafeMutablePointer(to: &head) {
            core_atomic_store32_release($0, h &+ 1)
        }
        return true
    }

    /// Dequeues a single element from the buffer.
    /// Returns the element, or `nil` if the buffer was empty.
    @inlinable
    public mutating func pop() -> Element? {
        let t = tail
        let h = withUnsafePointer(to: head) { core_atomic_load32_acquire($0) }
        if h == t {
            return nil
        }
        let element = storage[Int(t & mask)]
        withUnsafeMutablePointer(to: &tail) {
            core_atomic_store32_release($0, t &+ 1)
        }
        return element
    }

    /// Peeks at the next element to be dequeued without removing it.
    @inlinable
    public func peek() -> Element? {
        let t = withUnsafePointer(to: tail) { core_atomic_load32_acquire($0) }
        let h = withUnsafePointer(to: head) { core_atomic_load32_acquire($0) }
        if h == t {
            return nil
        }
        return storage[Int(t & mask)]
    }

    /// Clears all elements from the buffer.
    @inlinable
    public mutating func clear() {
        let h = withUnsafePointer(to: head) { core_atomic_load32_acquire($0) }
        withUnsafeMutablePointer(to: &tail) {
            core_atomic_store32_release($0, h)
        }
    }
}

// MARK: - Byte-Oriented Bulk Operations

extension SPSCRingBuffer where Element == UInt8 {
    /// Pushes bytes from `bytes` into the ring buffer, up to available capacity.
    /// Returns the number of bytes pushed.
    @inlinable
    @discardableResult
    public mutating func push(contentsOf bytes: ByteSpan) -> Int {
        var pushed = 0
        let countToPush = min(bytes.count, availableCapacity)
        for i in 0..<countToPush {
            let b = bytes[i]
            _ = push(b)
            pushed += 1
        }
        return pushed
    }

    /// Pops bytes from the ring buffer into `buffer`, up to available elements.
    /// Returns the number of bytes popped.
    @inlinable
    @discardableResult
    public mutating func pop(into buffer: inout MutableByteSpan) -> Int {
        var popped = 0
        let countToPop = min(buffer.count, count)
        for i in 0..<countToPop {
            if let b = pop() {
                buffer[i] = b
                popped += 1
            } else {
                break
            }
        }
        return popped
    }
}

// MARK: - Concurrent Split Handles

extension SPSCRingBuffer {
    /// Concurrent split handles for `SPSCRingBuffer`.
    public struct SplitHandles: ~Copyable {
        public var producer: Producer
        public var consumer: Consumer

        @inlinable
        public init(producer: consuming Producer, consumer: consuming Consumer) {
            self.producer = producer
            self.consumer = consumer
        }
    }

    /// Splits this ring buffer into disjoint concurrent handles.
    @inlinable
    public mutating func split() -> SplitHandles {
        let elemPtr = withUnsafeMutablePointer(to: &storage) {
            $0.withMemoryRebound(to: Element.self, capacity: Capacity) { $0 }
        }
        let hPtr = withUnsafeMutablePointer(to: &head) { $0 }
        let tPtr = withUnsafeMutablePointer(to: &tail) { $0 }
        return SplitHandles(
            producer: Producer(elementPtr: elemPtr, headPtr: hPtr, tailPtr: tPtr),
            consumer: Consumer(elementPtr: elemPtr, headPtr: hPtr, tailPtr: tPtr)
        )
    }

    /// Concurrent producer handle for `SPSCRingBuffer`.
    public struct Producer: ~Copyable, @unchecked Sendable {
        @usableFromInline
        internal let elementPtr: UnsafeMutablePointer<Element>
        @usableFromInline
        internal let headPtr: UnsafeMutablePointer<UInt32>
        @usableFromInline
        internal let tailPtr: UnsafeMutablePointer<UInt32>
        @usableFromInline
        internal let mask: UInt32
        @usableFromInline
        internal let capacity: UInt32

        @inlinable
        public init(
            elementPtr: UnsafeMutablePointer<Element>,
            headPtr: UnsafeMutablePointer<UInt32>,
            tailPtr: UnsafeMutablePointer<UInt32>
        ) {
            self.elementPtr = elementPtr
            self.headPtr = headPtr
            self.tailPtr = tailPtr
            self.mask = UInt32(Capacity - 1)
            self.capacity = UInt32(Capacity)
        }

        @inlinable
        public init(buffer: UnsafeMutablePointer<SPSCRingBuffer>) {
            let elemPtr = withUnsafeMutablePointer(to: &buffer.pointee.storage) {
                $0.withMemoryRebound(to: Element.self, capacity: Capacity) { $0 }
            }
            let hPtr = withUnsafeMutablePointer(to: &buffer.pointee.head) { $0 }
            let tPtr = withUnsafeMutablePointer(to: &buffer.pointee.tail) { $0 }
            self.init(elementPtr: elemPtr, headPtr: hPtr, tailPtr: tPtr)
        }

        @inlinable
        public var availableCapacity: Int {
            Int(capacity) - Int(core_atomic_load32_acquire(headPtr) &- core_atomic_load32_acquire(tailPtr))
        }

        @inlinable
        public var isFull: Bool {
            let h = core_atomic_load32_acquire(headPtr)
            let t = core_atomic_load32_acquire(tailPtr)
            return (h &- t) == capacity
        }

        @inlinable
        @discardableResult
        public func push(_ element: Element) -> Bool {
            let h = headPtr.pointee
            let t = core_atomic_load32_acquire(tailPtr)
            if (h &- t) == capacity {
                return false
            }
            elementPtr.advanced(by: Int(h & mask)).pointee = element
            core_atomic_store32_release(headPtr, h &+ 1)
            return true
        }
    }

    /// Concurrent consumer handle for `SPSCRingBuffer`.
    public struct Consumer: ~Copyable, @unchecked Sendable {
        @usableFromInline
        internal let elementPtr: UnsafeMutablePointer<Element>
        @usableFromInline
        internal let headPtr: UnsafeMutablePointer<UInt32>
        @usableFromInline
        internal let tailPtr: UnsafeMutablePointer<UInt32>
        @usableFromInline
        internal let mask: UInt32
        @usableFromInline
        internal let capacity: UInt32

        @inlinable
        public init(
            elementPtr: UnsafeMutablePointer<Element>,
            headPtr: UnsafeMutablePointer<UInt32>,
            tailPtr: UnsafeMutablePointer<UInt32>
        ) {
            self.elementPtr = elementPtr
            self.headPtr = headPtr
            self.tailPtr = tailPtr
            self.mask = UInt32(Capacity - 1)
            self.capacity = UInt32(Capacity)
        }

        @inlinable
        public init(buffer: UnsafeMutablePointer<SPSCRingBuffer>) {
            let elemPtr = withUnsafeMutablePointer(to: &buffer.pointee.storage) {
                $0.withMemoryRebound(to: Element.self, capacity: Capacity) { $0 }
            }
            let hPtr = withUnsafeMutablePointer(to: &buffer.pointee.head) { $0 }
            let tPtr = withUnsafeMutablePointer(to: &buffer.pointee.tail) { $0 }
            self.init(elementPtr: elemPtr, headPtr: hPtr, tailPtr: tPtr)
        }

        @inlinable
        public var count: Int {
            let h = core_atomic_load32_acquire(headPtr)
            let t = core_atomic_load32_acquire(tailPtr)
            return Int(h &- t)
        }

        @inlinable
        public var isEmpty: Bool {
            let h = core_atomic_load32_acquire(headPtr)
            let t = core_atomic_load32_acquire(tailPtr)
            return h == t
        }

        @inlinable
        public func pop() -> Element? {
            let t = tailPtr.pointee
            let h = core_atomic_load32_acquire(headPtr)
            if h == t {
                return nil
            }
            let element = elementPtr.advanced(by: Int(t & mask)).pointee
            core_atomic_store32_release(tailPtr, t &+ 1)
            return element
        }

        @inlinable
        public func peek() -> Element? {
            let t = tailPtr.pointee
            let h = core_atomic_load32_acquire(headPtr)
            if h == t {
                return nil
            }
            return elementPtr.advanced(by: Int(t & mask)).pointee
        }
    }
}
