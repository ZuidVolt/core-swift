# Embedded Fibers & Cooperative Coroutines in Core-Swift

This document serves as an exhaustive architectural reference and lab report on building **out-of-order, cooperative multitasking (Fibers / Coroutines)** for bare-metal embedded microcontrollers (ARM Cortex-M, RISC-V) and systems programming without an operating system runtime.

---

## 1. The Core Problem: Why Standard Async Fails on Embedded

In high-level Swift on macOS, iOS, or Linux, asynchronous programming relies on **Swift Concurrency** (`async`/`await`, `Task`, `TaskGroup`, `AsyncStream`). Under the hood, this requires:
1. **`libswift_Concurrency.dylib`**: A dynamic runtime responsible for scheduling and cooperative thread pools.
2. **Dynamic Task Heap Allocation**: Every `Task { ... }` invokes `_swift_task_alloc` and `_swift_task_create` to allocate task context frames on the global heap.
3. **OS Kernel Primitives**: Kernel thread preemption, condition variables, and I/O event loops (`epoll` on Linux, `kqueue` on Darwin).

On a bare-metal microcontroller (e.g. STM32 ARM Cortex-M4, ESP32 RISC-V):
- **There is no OS kernel**: No threads, no file descriptors, and no dynamic linkers.
- **There is no global heap by default**: Memory is bound by static SRAM (often 32 KB – 256 KB) and managed strictly via arenas or fixed pools.
- **`#pragma clang poison malloc free`**: Any implicit heap allocation or missing runtime symbol violates freestanding compliance.

Yet, real-world embedded firmware demands **out-of-order operations**:
- A temperature sensor reading takes 20 ms over I2C (must not block the CPU).
- A UART command packet arrives via interrupt (must be processed immediately).
- A motor control loop must tick at 1 kHz with deterministic latency.

---

## 2. Experimental Verification Matrix

To evaluate what is possible today with Apple Swift 6.4 (`swiftlang-6.4.0.27.1`) and Clang 2100, we created an isolated test suite running under:
- **Embedded Flag Emulation**: `-Wwarning EmbeddedRestrictions` / `-Werror EmbeddedRestrictions`.
- **Bare-Metal C++23 Flags**: `-std=c++2b -ffreestanding -fno-exceptions -fno-rtti -nostdinc++`.
- **Cross-Compilation Targets**:
  - ARM Cortex-M4: `--target=armv7em-none-none-eabi -mcpu=cortex-m4 -mthumb`
  - RISC-V 32-bit: `--target=riscv32-unknown-none-elf -march=rv32imc -mabi=ilp32`

### Results Matrix

| Mechanism | Embedded Mode | Zero Heap Allocations | Zero Undefined Symbols | Compiler Diagnostics |
| :--- | :--- | :--- | :--- | :--- |
| **Swift `Task { ... }`** | ❌ Fails on Bare Metal | ❌ Emits `_swift_task_alloc` | ❌ Fails link time (`libswift_Concurrency`) | Missing concurrency runtime symbols |
| **Pure Swift State Machine** | ✔ Compiles Cleanly | ✔ 100% Zero Heap | ✔ 100% Resolved | Zero warnings with `@convention(c)` |
| **Freestanding C++23 Coroutine** | ✔ Cortex-M4 & RISC-V | ✔ 100% Zero Heap (via pool) | ✔ 100% Resolved (`nm -u` clean) | Requires intrinsic traits (no `<coroutine>`) |
| **Swift `~Copyable` C++ Bridge** | ✔ Compiles Cleanly | ✔ 100% Zero Heap | ✔ 100% Resolved | Move-only RAII with automatic `deinit` |

---

## 3. Experiment 1: Deconstructing Swift Concurrency on Embedded

We compiled a minimal Swift async function and task:
```swift
func fetchValue() async -> Int {
    return 42
}

Task {
    let val = await fetchValue()
    print("val: \(val)")
}
```

### Symbol Inspection (`nm -u`)
Inspecting the compiled object file revealed the following unresolved external dependencies:
```
_swift_task_alloc
_swift_task_create
_swift_task_dealloc
_swift_task_switch
_swift_allocObject
_swift_release
_swift_retain
```

### Insight
While the Swift compiler *can* compile the body of an `async` function into a state machine struct, **invoking `Task { ... }` or scheduling asynchronous tasks fundamentally relies on `libswift_Concurrency` and dynamic task allocation.** Until Embedded Swift provides a standardized single-threaded static task executor, native `Task` cannot run on bare-metal microcontrollers without custom runtime shims.

---

## 4. Experiment 2: Pure Swift State Machine Fibers (Zero ARC, Zero Heap)

To achieve cooperative execution in 100% pure Swift, we tested building a stackless state-machine fiber using `~Copyable` move semantics and `@convention(c)` step procedures to guarantee zero ARC overhead.

```swift
public enum FiberStatus: UInt8, Sendable {
    case ready
    case suspended
    case completed
}

public struct RawFiber: ~Copyable {
    public typealias StepProc = @convention(c) (UnsafeMutableRawPointer?) -> UInt8

    public var context: UnsafeMutableRawPointer?
    public private(set) var status: FiberStatus
    private let step: StepProc

    public init(context: UnsafeMutableRawPointer?, step: StepProc) {
        self.context = context
        self.status = .ready
        self.step = step
    }

    public mutating func resume() -> FiberStatus {
        guard status != .completed else { return .completed }
        let rawStatus = step(context)
        self.status = FiberStatus(rawValue: rawStatus) ?? .completed
        return self.status
    }
}
```

### Usage Example
```swift
struct TaskData {
    var step: Int = 0
    var accumulator: Int = 0
}

func taskStep(ctx: UnsafeMutableRawPointer?) -> UInt8 {
    guard let ctx else { return FiberStatus.completed.rawValue }
    let task = ctx.assumingMemoryBound(to: TaskData.self)
    switch task.pointee.step {
    case 0:
        task.pointee.accumulator += 10
        task.pointee.step = 1
        return FiberStatus.suspended.rawValue
    case 1:
        task.pointee.accumulator += 20
        task.pointee.step = 2
        return FiberStatus.suspended.rawValue
    default:
        task.pointee.accumulator += 30
        task.pointee.step = 3
        return FiberStatus.completed.rawValue
    }
}

var myData = TaskData()
var fiber = RawFiber(context: &myData, step: taskStep)

while fiber.resume() != .completed {
    print("Suspended at: \(myData.accumulator)")
}
```

### Findings
- **Strengths**: 100% pure Swift, zero heap allocations, zero ARC retain/release calls, guaranteed static dispatch.
- **Weaknesses**: The developer must manually structure the code as a state machine (`switch task.pointee.step`) and manually spill local variables into `TaskData`. It lacks the linear readability of `yield` or `await`.

---

## 5. Experiment 3: Freestanding C++23 Coroutines (`co_yield` / `co_await`)

C++20/C++23 introduces stackless coroutines where the compiler automatically transforms linear code with `co_yield` or `co_await` into an optimized state machine. However, under freestanding embedded constraints (`-nostdinc++`), the standard `<coroutine>` header is missing.

### Step 1: Freestanding Compiler Coroutine Traits
We reconstructed the required compiler traits in namespace `std` using Clang's built-in `__builtin_coro_*` intrinsics:

```cpp
namespace std {
template <typename R, typename... Args>
struct coroutine_traits {
    using promise_type = typename R::promise_type;
};

template <typename Promise = void>
struct coroutine_handle;

template <>
struct coroutine_handle<void> {
    void* ptr = nullptr;
    constexpr coroutine_handle() noexcept = default;
    constexpr coroutine_handle(void* p) noexcept : ptr(p) {}
    constexpr void* address() const noexcept { return ptr; }
    static constexpr coroutine_handle from_address(void* p) noexcept { return {p}; }
    void resume() const noexcept { __builtin_coro_resume(ptr); }
    void destroy() const noexcept { __builtin_coro_destroy(ptr); }
    bool done() const noexcept { return __builtin_coro_done(ptr); }
};

template <typename Promise>
struct coroutine_handle : coroutine_handle<void> {
    using coroutine_handle<void>::coroutine_handle;
    static constexpr coroutine_handle from_address(void* p) noexcept { return {p}; }

    // NOTE: In Clang, the 3rd argument (from_promise) is:
    //   true  = compute coroutine frame address from promise pointer
    //   false = compute promise pointer from coroutine frame address
    static coroutine_handle from_promise(Promise& p) noexcept {
        return {__builtin_coro_promise(&p, alignof(Promise), true)};
    }
    Promise& promise() const noexcept {
        return *static_cast<Promise*>(__builtin_coro_promise(this->ptr, alignof(Promise), false));
    }
};

struct suspend_always {
    constexpr bool await_ready() const noexcept { return false; }
    constexpr void await_suspend(coroutine_handle<>) const noexcept {}
    constexpr void await_resume() const noexcept {}
};

struct suspend_never {
    constexpr bool await_ready() const noexcept { return true; }
    constexpr void await_suspend(coroutine_handle<>) const noexcept {}
    constexpr void await_resume() const noexcept {}
};
} // namespace std
```

### Step 2: Overloading `operator new` to Eliminate Global Heap
By default, C++ coroutines call global `operator new` (`__Znwm`) to allocate their frame. By defining static allocation operators directly on `promise_type`, we redirect frame allocation to our static pool allocator:

```cpp
struct GeneratorTask {
    struct promise_type {
        int current_value = 0;

        // Redirect coroutine frame to static memory / pool allocator
        void* operator new(usize size) noexcept {
            return fiber_pool_alloc(size);
        }
        void operator delete(void* ptr, usize size) noexcept {
            fiber_pool_free(ptr, size);
        }

        GeneratorTask get_return_object() noexcept {
            return GeneratorTask{std::coroutine_handle<promise_type>::from_promise(*this)};
        }
        std::suspend_always initial_suspend() noexcept { return {}; }
        std::suspend_always final_suspend() noexcept { return {}; }
        void return_void() noexcept {}
        void unhandled_exception() noexcept {}

        std::suspend_always yield_value(int val) noexcept {
            current_value = val;
            return {};
        }
    };

    std::coroutine_handle<promise_type> handle;
};
```

### Step 3: Natural Coroutine Syntax
```cpp
static GeneratorTask sensor_polling_coro() {
    co_yield 100; // Suspend and yield reading
    co_yield 200;
    co_yield 300;
}
```

### Verification
When compiled with `--target=armv7em-none-none-eabi -mcpu=cortex-m4` and `--target=riscv32-unknown-none-elf`, running `llvm-nm --undefined-only` produced **zero undefined symbols**. No `malloc`, no `free`, no `libc++`, no exceptions.

---

## 6. Experiment 4: The Swift `~Copyable` C++ Coroutine Bridge

To safely consume this C++ coroutine from Swift without leaking memory or violating ownership, we created a thin C ABI bridge:

### C Header (`c_coro.h`)
```c
#ifndef C_CORO_H
#define C_CORO_H
#include <stdbool.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct CoreFiberBridge {
    void* handle;
    int current_value;
    bool is_done;
} CoreFiberBridge;

CoreFiberBridge core_fiber_create(void);
void core_fiber_resume(CoreFiberBridge* fiber);
void core_fiber_destroy(CoreFiberBridge* fiber);

#ifdef __cplusplus
}
#endif
#endif
```

### Swift Move-Only Wrapper (`CxxFiber.swift`)
```swift
public struct CxxFiber: ~Copyable {
    private var raw: CoreFiberBridge

    public init() {
        self.raw = core_fiber_create()
    }

    public mutating func next() -> Int? {
        guard !raw.is_done else { return nil }
        core_fiber_resume(&raw)
        if raw.is_done {
            return nil
        }
        return Int(raw.current_value)
    }

    public var isDone: Bool {
        raw.is_done
    }

    deinit {
        // Safe RAII cleanup of the C++ coroutine frame
        var temp = raw
        core_fiber_destroy(&temp)
    }
}
```

### Execution Output
```swift
var fiber = CxxFiber()
while let value = fiber.next() {
    print("Swift received from C++ Coroutine Fiber: \(value)")
}
print("Fiber finished!")
```
```
Swift received from C++ Coroutine Fiber: 100
Swift received from C++ Coroutine Fiber: 200
Swift received from C++ Coroutine Fiber: 300
Fiber finished!
```

---

## 7. Discovered Edge Cases & Technical Lessons

1. **The `__builtin_coro_promise` Inversion Trap**:
   - In Clang's LLVM intrinsic `@llvm.coro.promise(ptr, align, from_promise)`:
   - When converting `from_promise` (address of promise $\to$ address of frame), the 3rd argument **must be `true`**.
   - When converting `from_address` (address of frame $\to$ address of promise), the 3rd argument **must be `false`**.
   - Reversing these flags causes `h.promise()` to compute an invalid offset, resulting in memory corruption or immediate termination.
2. **Swift `~Copyable` Deinit Invariance**:
   - In Swift, inside `deinit` on a `~Copyable` struct, `self` is immutable. Passing `&raw` directly to a C function taking `inout` fails compilation.
   - Solution: Copy the raw handle struct into a local variable (`var temp = raw; core_fiber_destroy(&temp)`).
3. **Compiler Frame Sizing & HALO**:
   - LLVM supports **HALO (Heap Allocation Elimination Optimization)**. If the coroutine frame lifetime is known at compile time and enclosed in the caller, LLVM will completely eliminate allocation and place the frame directly into the caller's stack frame!
   - For long-lived fibers, sizing the pool block appropriately (e.g. 64–128 bytes) easily handles most embedded control routines.

---

## 8. Personal Thoughts & Architectural Assessment

1. **The Beauty of the Division of Labor**:
   - **C++23's Role**: Leaf-level state machine synthesis. Clang's coroutine lowerer writes the complex switch tables, saves register states across suspension points, and eliminates stack duplication.
   - **Swift's Role**: Ergonomics, lifetime enforcement, and ownership. Move-only `~Copyable` guarantees single ownership, deterministic `deinit` destruction, and zero reference counting.
2. **Cooperative Scheduling on Bare Metal**:
   - Pairing this Fiber abstraction with our `PoolAllocator` and a `FixedRingBuffer` enables an embedded event loop that can juggle dozens of interleaved I/O operations with zero OS, zero threads, and deterministic microsecond latency.

---

## 9. Future Hypotheses & Experimental Roadmap

Here are the concrete hypotheses and experiments to pursue for creating a completely pure, idiomatic Swift fiber abstraction with the lowest possible overhead:

### Hypothesis 1: The Swift Macro Generator (`@Fiber` / `#generateState`)
- **Premise**: Instead of writing C++ or manual `switch state` boilerplate, a Swift 6 attached macro `@Fiber` could parse a linear Swift function and synthesize an internal `enum Step` state machine at compile time.
- **Experiment**: Build a prototype Swift Macro that accepts `yield(value)` statements and unrolls local variable assignments into a flat context struct.

### Hypothesis 2: Ultra-Fast Stackful Context Switching (Assembly Leaf)
- **Premise**: Stackless coroutines require knowing the suspension points at compile time. A *stackful fiber* (cooperative green thread) allows suspending deep inside nested function calls.
- **Mechanism**: A minimal 8-instruction ARM Cortex-M Assembly shim:
  ```assembly
  // arm_fiber_switch(void** old_sp, void* new_sp)
  push {r4-r11, lr}
  str  sp, [r0]
  mov  sp, r1
  pop  {r4-r11, pc}
  ```
- **Experiment**: Allocate small 1 KB stack slices directly from our `PoolAllocator` and test switching between two cooperative fibers in < 15 nanoseconds.

### Hypothesis 3: Single-Threaded Embedded Executor for Native `async/await`
- **Premise**: Swift Evolution is exploring custom static task executors for Embedded Swift.
- **Experiment**: Investigate whether we can implement the Swift Task Executor SPI (`SerialExecutor`) in pure Swift backed by our `FixedRingBuffer` to run standard Swift `async`/`await` functions without `libswift_Concurrency.dylib`.

### Hypothesis 4: The Hardware-Ticked Fiber Runloop
- **Premise**: Connect the fiber scheduler directly to a hardware timer (e.g. SysTick) and interrupt-driven ring buffer.
- **Experiment**: Construct an event-driven scheduler in `Core` where fibers register for deadlines or event masks, and the scheduler resumes the highest-priority fiber with zero dynamic allocations.
