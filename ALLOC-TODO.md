# Allocation control: TODO

Goal: fine-grained control over heap allocation in `Core`, supporting three opt-in domains on top of Swift's default compiler-managed allocation:

| Domain | Policy name | Meaning |
|---|---|---|
| Stack-only | `none` | Zero heap allocation sites. `alloc_stack` and inline storage are fine. |
| Allocate up front | `init-only` | Implicit heap allocation only in `init`/`deinit`/static setup (NASA Power-of-Ten Rule 3). Runtime steady state allocates nothing. |
| Full manual | `manual` | Zero *implicit* heap allocation. Explicit allocator calls (`Allocator.allocate`, `Arena`, `malloc`) are allowed and inventoried. |
| Default | `default` | Swift's normal compiler-managed allocation. Still baselined so regressions are visible. |

Non-goals: removing the heap (it stays a superpower); banning allocation globally; reimplementing the Swift runtime.

## Updated plan (after the drafting round)

Drafted and validated: fail-closed AllocAudit, SIL inventory MVP, EditDistance restore, Statistics `Span`.

Next, in order:

1. **Phase 1 completion** - make the SIL inventory trustworthy and gated: tool-side allowlist with reasons, baseline + diff, golden self-tests, `-sil-stats` cross-check, content-hash cache, attribution improvements, `just check` wiring. Acceptance: `just alloc-audit --sil --policy` exits 0 on the current tree with a committed baseline, fails on a deliberately introduced allocation, and the full matrix runs in CI.
2. **Policy engine (Phase 2)** - `none` / `manual` / `init-only` / `default` per file, named configs, trait coverage report.
3. **Container init seams** - lazy allocation in `HashMap`/`HashSet` (skip `ByteBuffer` until its storage refactor).
4. **Progress render loop** - the largest remaining ungated allocation cluster.
5. **Runtime complement (Phase 3)** - counting/sealed allocators and post-link ELF heap scan.
6. **Structural seams** - SwissTable engine, `PanicMessage`, Arena backing split, `listDirectory`, `BoundedGenerationalPool`, `InlineHashMap` slots.

Ranking rationale at the start of this round, before any probing, was: fail-closed audit, SIL inventory, baseline, EditDistance, eager init, Statistics, Progress, policy engine, runtime allocator, structural work. What changed after probing: EditDistance and Statistics are done (cheap wins), `ByteBuffer` eager-init was demoted (non-optional storage makes it a whole-file refactor), and the baseline/diff step is now the critical path for everything in Phase 2.

## Audit snapshot (committed base `725914e`)

Removed since `e3116a0` (default traits, occurrences): `heap.runtime` 105→71, `heap.existential` 36→5, `heap.box` 15→8, `heap.class` 1→0, `explicit.alloc` 39→32. Gate: 18 sites in 10 files → 1 allowlisted.

Remaining implicit heap (default traits): `PureJson.swift` (29 runtime + 2 box), `PureJsonKeys.swift` (11 runtime + 6 box), `Process/Environment.swift` (6), `FS.swift` (2 existential + 1 closure context), `PathSpan`/`PathBuffer` (3 existential), `Width.swift` (4, Array convenience), `Progress.barLine` (1). Coverage is 86/127 files under default traits and 50/127 under minimal.

Status since this snapshot: `PureJson`/`PureJsonKeys`, `Environment`, `Width` and `Progress` are at zero embedded sites; the `FS`/`Paths` existentials are gone (typed throws) and the directory visitor's closure context is gone with the pull-based `Dir.Iterator` backend ABI; the module-wide `heap.existential` count is zero. The host target now has its own committed baseline in the matrix.

Stack ledger (measured, rv32 Embedded unless noted): `BoundedGenerationalPool<256, UInt8>` 3080 B resident (4104 B for Int), init peak halved by the in-place pool init; `InlineHashMap<64, Int, Int>` 840 B resident but ~1696 B across ops (capacity 16 is the MCU-friendly 216 B); `InlineHashSet<64>` ~1824 B ops; `BufferedReader<4096>` 4108 B (host-shaped default, should be opt-in on Embedded); EditDistance Myers table 2 KiB; panic scratch 256 B; `AllocationProbe` 44 B; `IO.Backend` 232 B rv32-default / 36 B rv32-minimal / 464 B host. Worst measured chain 2656 B (`TcpListener.tryAcceptWithAddress`), no recursion. No long-lived stack-promoted state: 1 short-lived `alloc_ref [stack]`, 0 `partial_apply [on_stack]`, 0 `heap.class`.

## Next stage plan: implicit-heap files, then quality

### A. Implicit-heap files (default-traits inventory, ordered by value/ease)

1. **Decide `PureJson`'s fate first** (29 runtime + 2 box, the single biggest source). It is a heap tree by design; `MicroJSONReader` is its zero-allocation twin. Recommendation: gate the tree tier to `CORE_HAS_HOST_OS || !Embedded`, keep the span reader/writer in Embedded, and declare the hosted remainder `default` policy. This removes ~40 of the 86 implicit sites by scope, not by heroics.
2. **`PureJsonKeys`** (11 runtime + 6 box): the allocating case-conversion paths already have `hasFeature(Embedded)` fallbacks; finish the same treatment for the remaining key materialization or gate it hosted.
3. **`Process/Environment`** (6): host-shaped by nature (`getenv`, string tables). Gate the owning API to hosted and keep the span/owned-args path for children.
4. **`Terminal/Width`** (4): the `[UInt8]` convenience; migrate call sites to the sink form and gate the array twin hosted.
5. **`Progress.barLine`** (1): documented scripting twin. Add an `emitBarLine` sink variant; leave `barLine` as the hosted convenience.
6. **`FS.swift`** (2 existential + 1 closure context): inspect the `withoutActuallyEscaping` visitor and the generic throwing closures; try `@inline(always)` or a function-pointer visitor state to remove the box, verified by SIL.
7. **`PathSpan`/`PathBuffer`** (3 existential): same generic-closure pattern as `InlineString.withSpan`; probe whether the box is a classifier artifact or real, and fix or allowlist with evidence.

### B. Close the coverage gap

Coverage is 86/127 under default traits and 50/127 under minimal. The unproven files are largely host-only code, so the matrix should run the `host` target with the policy file and keep a separate host baseline. That converts "unproven" into "audited under host" without pretending Embedded covers it.

### C. Quality passes

1. Readability batch 3: `OS/IO/Backend*.swift`, `OS/Process/*`, `Memory/AllocationProbe.swift`, `Scripts/AllocAudit.swift`, `Benchmarks/main.swift`.
2. Every public type with storage gets a memory contract: ownership, lifetime, zero-heap claim, stack budget (the `BoundedGenerationalPool`/EditDistance docs are the template).
3. Test depth: exact-record goldens for the audit, mutation-driven adequacy for each container family, and property tests for the new `Outcome`/probe APIs.
4. Policy adoption for files proven clean under both embedded configs, one file at a time, with the baseline diff as the gate.

## Phase 0 - make the existing gate trustworthy (S)

- [x] Fail closed: nonzero compiler exit with no parsed allocation diagnostic is a distinct failure exit code (3), never `✓`. *(drafted in `Scripts/AllocAudit.swift` v2)*
- [x] Classify only allocation diagnostics as sites; report other compiler errors separately. *(drafted)*
- [x] Fix the process pipe deadlock in `run()` (drain stdout/stderr before waiting). *(drafted; demonstrated with a 200KB diagnostic child)*
- [ ] Report mode: `-Wwarning HeapAllocation` so the pass keeps analyzing after the first violation; gate mode: `-Werror HeapAllocation`. **Blocked on Swift 6.4.3**: the `HeapAllocation` warning group is not registered in the installed toolchain (`unknown warning group`); `-no-allocations` remains the only knob.
- [ ] Make `@diagnose(HeapAllocation, as: ignored, reason: "...")` the only sanctioned exception mechanism. **Blocked on Swift 6.4.3**: `@diagnose(HeapAllocation, ...)` is rejected (`diagnostic group identifier unknown`). The exception mechanism must live in the tool as an allowlist with reasons.
- [x] Add `--files`/`--filter` to audit a narrow subset for fast iteration. *(drafted; note: WMO means most subsets still need the full module compile, so filtering is applied to the report, retried after a full compile)*
- [ ] Wire `alloc-audit` into `just check`.
- [ ] Bring flags to parity with EmbeddedCheck (`-fshort-enums`, `-mfloat-abi=soft`, `NonescapableTypes`, `-Xcc -std=c++20`, `-cxx-interoperability-mode=default`, `-Xfrontend -function-sections`, toolchain discovery).
- [ ] Share the target matrix and CoreCxx module-map generation with EmbeddedCheck (one source of truth).

## Phase 1 - SIL allocation inventory (M-L) [in progress]

Goal: a trustworthy, gated inventory. The MVP draft already compiles with `-emit-sil -g`, classifies sites per function, and emits JSON. What remains, in order:

- [x] **Allowlist with reasons (tool-side).** `Scripts/alloc-allow.json`, keyed by `(file, function, kind)` with `max` and a mandatory `reason` (empty reasons are rejected). Gate-mode entries match file + `gate.allocation`; SIL entries match function and kind. Seeded with `Memory/Allocator.swift` (the allocator's own primitive).
- [x] **Baseline + diff.** `Scripts/alloc-baseline.json` keyed by `(target, config, file, mangled, kind)`; `--diff` exits 4 on new/increased groups and reports improvements/removals; `--update-baseline` rewrites it. Mutation-tested: injecting `Array(repeating:)` produced `+ new ... allocRegressionProbe(_:) heap.runtime x1` and exit 4.
- [x] **Golden self-tests.** `Scripts/Fixtures/AllocAudit/{Classifier,Broken}` + `--self-test`: classifier must yield `heap.class`, `heap.runtime`, `heap.closure_context`; allowlist must apply; the broken fixture must fail closed with ordinary errors. Wired as `just alloc-self-test`.
- [ ] **`-sil-stats` cross-check.** Probed: the flags work (`-Xllvm -sil-stats-modules -sil-stats-functions=1 -sil-stats-only-instructions=... -sil-stats-output-file=...`) but the CSV schema (`function_history, inst, <pass>, ...`) is undocumented and version-specific. Deferred rather than baking in a brittle parser.
- [x] **Attribution improvements (partial).** The v2 parser already follows `inlined_at` chains before `parent` scopes; remaining unattributed sites are annotated in the report instead of silently dropped. Deeper outermost-function attribution still open.
- [x] **Content-hash cache.** FNV-1a over tool/compiler identity, triple, traits and every source file; SIL cached under the tool's temp outDir. Measured 4.6s miss → 0.7s hit.
- [x] **Wire into `just check`** (gate mode with the allowlist; `just alloc-diff` and `just alloc-matrix` for the rest).
- [x] **Trait matrix + coverage report.** `--config minimal|default` presets, `just alloc-matrix` writing `.build/alloc-reports/*.json`, and a coverage note (`coverage: N/M source files emitted code`). **Finding**: with default traits under Embedded the module does not compile at this commit (11 errors: `String.withStringSpan`/`StringSpan.toString` are host-gated but used by `Parsers`/`Terminal`), so `default` reports exit 3 until those APIs get Embedded twins. Minimal config covers 47/124 files.

Findings from Phase 1 probing: trait-enabled Embedded builds are currently broken (see above); the gate's only real site is the allocator primitive (now allowlisted with a reason); synthetic `<unknown>:` allocation diagnostics are instantiation-dependent and cannot be attributed to source, so only named sites and SIL records count as evidence.

Classifier reference (as implemented in the v2 draft):

  | SIL construct | Kind | Implicit? |
  |---|---|---|
  | `alloc_stack` | `stack` | n/a (not heap) |
  | `alloc_ref` / `alloc_ref_dynamic` (not `[stack]`) | `heap.class` | implicit |
  | `alloc_box`, `alloc_existential_box` | `heap.box` | implicit |
  | `alloc_global` | `global.storage` | n/a (static) |
  | `partial_apply` (not `[on_stack]`) | `heap.closure_context` | implicit |
  | `begin_apply`, async `apply` | `coroutine` | implicit (callee-allocated is fine) |
  | `apply` to `_allocateUninitializedArray`, `_allocateBufferUninitialized`, `swift_allocObject`, `swift_slowAlloc`, `swift_allocBox` | `heap.runtime` | implicit |
  | `apply` to `Allocator.allocate`, `Arena` init, `UnsafeMutableRawPointer.allocate`, `malloc` | `explicit.alloc` | explicit |



## Phase 1.5 - finish the inventory (do before Phase 2)

An independent adversarial review of v2.1 confirmed a set of integrity bugs. Fixed ones are marked; the rest are the remaining work, ordered.

- [x] **Cache key covers toolchain + C++ header.** Key now includes `swiftc --version` and `core_cxx_abi.h` contents; cache writes are atomic (temp file + `rename`).
- [x] **Run isolation.** Artifacts live in a per-PID `run-<pid>` directory; the shared cache is written atomically, so concurrent runs cannot parse half-written SIL.
- [x] **Baseline integrity.** `--update-baseline` merges per `(target, config)` instead of clobbering; schema version is validated on load; it refuses non-default `--path`; the config label derives from the trait set when `--config` is absent.
- [x] **Coverage floor.** `--diff` with zero covered Core files exits 5 instead of passing with entries "removed".
- [x] **Fail-loud options.** `--diff`/`--update-baseline` in gate mode are usage errors; an explicitly named missing `--allow` is a usage error; repeated `--config` is rejected; unknown traits are rejected and trait dependencies expanded (`Net` implies `AsyncIO`, ...).
- [x] **Allowlist hardening.** `max` is required, functions match exactly, kinds are validated, and entries that match nothing are reported.
- [x] **Parser markers.** `try_apply` handled; `posix_memalign`/`calloc`/`realloc` and `swift_allocError`/`swift_allocEmptyBox`/`swift_makeBoxUnique` classified.
- [x] **Fix the Embedded-traits compile break.** Owned-`String` convenience twins in `JSONArray`, `PureJson` and `Terminal.Width` are now host-gated (`#if CORE_HAS_HOST_OS || !Embedded`), and `PureJson` fault text uses a literal fallback in Embedded. `--config default` now compiles: 108 sites across 71 functions with all traits on.
- [x] **Keep multiplicity.** Same-line allocations aggregate into a per-site `count` (text `xN`, JSON `count`, baseline counts sum it).
- [x] **Attribution quality (partial).** Async applies now carry `heap.async`; `begin_apply` stays info-only `coroutine` (frames may be callee-allocated), which removed the false positives on `HashMap.deinit`/`FixedList.==`. Outermost-function resolution still open.
- [x] **Classifier versioning.** `classifierVersion` is part of the SIL cache key, so classifier changes can no longer reuse stale results.
- [x] **Golden self-tests (stack forms).** The classifier fixture now includes a stack-promoted class instance and a non-escaping closure, and the self-test asserts they are never classified as `heap.class`/`heap.closure_context`. Still open: exact-record rather than substring assertions; a callee-allocated coroutine fixture is snippet-only (no real compiler output observed by two lanes).
- [x] **JSON report completeness.** Baseline diff lists and allowlisted sites (with their reasons) are in the report; stdout stays valid JSON when updating the baseline.
- [x] **Coverage detail.** `--verbose` lists compiled-out files per config.
- [x] **Host target (`host`).** Host triple derived per platform, no Embedded/CORE_FREESTANDING defines, `-D CORE_HAS_HOST_OS`, SIL-only (gate is a usage error). Full-trait host run: 654 sites across 451 functions.
- [x] **CI job with JSON artifacts.** `workflow_dispatch` job builds the tool, runs the host inventory, uploads `alloc-report.json` (unverified until it runs on a runner).
- [x] **Cache pruning.** Cache entries older than 7 days are removed on startup.
- [x] **Gate diagnostic anchoring.** Indented continuation and snippet lines are rejected before classification.
- [ ] **`-sil-stats` cross-check (optional).** The flags work, but the CSV schema is undocumented and version-specific.

Finding: **policies are configuration-dependent.** Under the host config the adopted `none` files show 25 violations (existential-boxed closures in `Array.withSpan` - real host allocations). Policy rules now support `targets` scoping, so embedded-only rules no longer lie on the host. Host-only residual: 5 boxed generic closures in `Memory` (`withDefault`/`withAllocator`/`withTemporaryScope`) plus the deliberately host-only `SlotKey.description` - worth investigating the closure boxing separately.

Exploration results not yet integrated (all throwaway drafts, vetted for plausibility but not re-verified in-tree):
- **Attribution**: a conservative "attribute the function that owns the scope supplying the location" rule renames 50 of 652 default-config sites and reduces name/location mismatches from 87 to 49 with zero init-context flips. Recording `alloc_ref [stack]`/`partial_apply [on_stack]` as stack sites surfaces 141 real instances that are currently invisible per site.
- **Callee-allocated coroutines**: `@yield_once_2` is the marker, but no such `begin_apply` was observed in real SIL - only a hand-written SIL snippet can test it, so it is inventory transparency, not a heap fix.
- **PanicMessage**: protocol + generic overloads showed no ambiguity across 16 host/embedded compile configurations; `InlineString` conformance is `-no-allocations` clean (zero box/ref/existential in SIL). Named entry points alone fail on bare literals in Embedded, so the protocol-with-overloads shape is the one to pursue.

## Phase 2 - policy engine (M)

Goal: turn the inventory into enforceable per-file policies for the three memory domains (plus the default), without regressing hosted builds.

### Semantics

| Policy | `stack`, `global.storage` | `heap.*` (implicit) | `explicit.alloc` | `coroutine`, `heap.existential` |
|---|---|---|---|---|
| `none` (stack-only) | allowed | violation | violation (allocator call can reach the heap; allowlist for proven-arena wrappers) | violation (frames may be heap) |
| `init-only` (allocate up front) | allowed | allowed only in `init`/`deinit`/static initializers | same as `heap.*` | allowed only in the same contexts |
| `manual` (no implicit heap) | allowed | violation | allowed, inventoried | violation |
| `default` | allowed | allowed, baselined | allowed, baselined | allowed, baselined |

Function context for `init-only`: name contains `init(`, or mangled contains `fC` (init) / `fD` (deinit) / `WZ` (global initializer) / `vpfi` (default property initializer). Everything else is steady state.

### Files

`Scripts/alloc-policy.json`:

```json
{
  "schemaVersion": 1,
  "defaultPolicy": "default",
  "configs": { "minimal": { "traits": [] }, "default": { "traits": ["FS", "..."] } },
  "policies": [
    { "path": "Sources/Core/DataStructures/Inline*.swift", "policy": "none" },
    { "path": "Sources/Core/Memory/*.swift", "policy": "manual" },
    { "path": "Sources/Core/OS/Net/**", "policy": "default" }
  ]
}
```

- Globs: `*` within a path component, `**` across components, `?` single character.
- Resolution: last matching entry wins (files are ordered, most specific last); `defaultPolicy` when nothing matches.
- Unknown policy names, bad globs, and entries that match no compiled file are usage errors (the last one optionally a coverage failure).
- Allowlist and policy compose: allowlist removes a site first, policy judges the rest. Every allowlist entry keeps its `reason` and `max`.

### CLI and exits

- `--policy <file>` implies `--sil`; `--policy` without `--diff` still reports but exits 0 unless a violation exists (1).
- Exit codes: 0 clean, 1 policy violation, 2 usage, 3 tool failure, 4 baseline regression, 5 coverage failure (policy references a file compiled out under this config).
- `--json` gains per-site `policy` and `policyViolation` fields and a `summary.violations`.

### Reporting

- Text: group violations by file and policy, show `file:line kind function`, and end with `policy: N violation(s) in M file(s), K file(s) checked`.
- JSON: sites carry their policy; a `violations` array mirrors the baseline diff shape.

### Status (slice 1)

- [x] Policy data model + glob matcher (`*`, `**`, `?`) + validation; matcher and semantics covered by `--self-test`.
- [x] Attach a policy to every kept site; violations computed per the table.
- [x] `init-only` function-context classification (`init(`, `fC`, `fD`, `WZ`, `vpfi`).
- [x] Exit code 1 for violations, summary counts, text and JSON reporting (`policy`/`policyViolation` per site, `summary.policyViolations`).
- [x] `just alloc-policy` recipe and a package-wide `Scripts/alloc-policy.json` (default policy, no rules yet).
- [x] Policy fixtures as source dirs + mutation tests (the semantics are self-checked, not e2e yet). *(self-test now runs policy semantics over the compiled classifier fixture: init-context sites pass `init-only`, steady-state sites are rejected)*
- [ ] Matrix integration and CI artifact.
- [x] Per-file adoption started: `Memory/**` is `manual`; `Array+Span`, `ByteReader`, `ByteWriter`, `InlineList`, `InlineString`, `MutableByteSpan`, `SPSCRingBuffer` are `none`. Zero violations under both `minimal` and `default` configs.

Observed with real runs: `none` over `DataStructures/**` -> 10 violations in 8 files (exit 1); `init-only` everywhere -> 15 of 25 sites violate, 10 init-context sites pass; `manual` over `Memory/**` -> 0 violations with 13 explicit allocator sites allowed; empty policy -> 0 violations. **Known false-positive source**: `begin_apply` is counted as allocating, so `none` flags yield-based accessors like `HashMap.deinit` and `FixedList.==`; the callee-allocated distinction is a Phase 1.5 item.

### Implementation order

1. Policy data model + glob matcher + validation (with unit-style self-tests).
2. Attach a policy to every kept site; compute violations per the table.
3. `init-only` function-context classification.
4. Exit codes, summary, text and JSON reporting.
5. Fixtures per policy (`none` with a box, `manual` with an allocator call, `init-only` with an init and a steady-state alloc) and mutation tests (add an allocation to a `none` file -> exit 1).
6. `just alloc-policy` recipe and matrix integration; CI artifact.
7. Only then: per-file policy adoption across `Sources/Core`, starting with the already-clean inline/data-structure files and `Memory/` as `manual`.

### Dependencies and risks

- Needs Phase 1.5 items 1-4 first: a policy engine over under-counted, partially attributed sites creates false confidence.
- `none` on allocator-calling code is inherently approximate: the tool sees the allocator call, not its backing memory. The allowlist is the escape hatch, and it must stay small.
- The trait matrix determines what is even checked: a file compiled out under a config cannot be certified, hence exit 5 rather than silent success.
- Keep `default` as the package-wide policy until every stricter file passes in the matrix; adopt per file, not per tree.

## Phase 3 - runtime complement (M)

- [x] Shared counting allocator: `AllocationProbe` in `Sources/Core/Memory/AllocationProbe.swift` records allocations, frees, bytes, live/peak bytes and denials, forwarding to any base `Allocator` (`Allocator.probing(over:)`).
- [x] `SealedAllocator`: `probe.seal(trapping:)` denies (or panics on) any allocation or resize after setup while frees stay allowed - the allocate-up-front domain, enforced at runtime.
- [x] Benchmark peak bytes for arena-backed vs default workloads: section [10] of `Benchmarks/main.swift` prints peak bytes/alloc counts for a 10k-append workload over `.system` vs an `Arena`, reconciles equal checksums, and demonstrates the sealed domain. Not yet written to a history file.
- [ ] Post-link heap-symbol scan of final firmware ELFs via `Seal undef`/`symbols` with the same denylist as the C++ archive gate. *Reassessed as low value*: the firmware links without libc, so undefined heap symbols already fail the link, and support stubs define only intentional traps.
- [ ] Property test convention: "zero allocations after warm-up" for hot APIs.

## Small seams in Core (ranked)

- [ ] 1. `Terminal/Progress.swift` render loop (M): **done** - `renderBar` now emits integers directly (`formatInt64`), the tips table is a switch, and clock/rate are emitted byte-wise with length helpers; all 9 golden tests pass byte-identically. Remaining allocation in the file is `barLine`, the documented once-allocating scripting twin.
- [x] 2. `Algorithms/EditDistance.swift` (S): restored to Embedded with `InlineArray<256, UInt64>` plus an `Arena`-backed long-input overload (`editDistanceBytes(_:_:using:)`). Tests pass; inline table measured ~20% faster than the array table (97 vs 121 ms, 400k calls).
- [x] 3. `Memory/GenerationalPool.swift` `BoundedGenerationalPool` (S/M): now a thin forwarding wrapper over `InlineGenerationalPool` (fully inline storage, zero heap); allocator/arena initializers kept for source compatibility. Its two heap-contract tests were updated to the zero-allocation contract.
- [x] 4. `Algorithms/Statistics.swift::quantileSorted` (S): `Span<Double>` overload added; the array version forwards. Existing quantile tests pass through it.
- [x] 5. `OS/FS.swift::listDirectory` (M): added `forEachDirectoryEntry(at:_ body: (StringSpan) -> Void)` backed by stack-resident visitor state (`withoutActuallyEscaping`, no class box, no per-entry Strings); the `[String]` convenience is now hosted-only.
- [x] 6a. `List()` default capacity is now 0 (lazy): one source line + one test expectation, 56 List tests pass. Empty `List<Int>` saves 128 B; non-empty append allocation behavior is unchanged (first growth was already 0 -> 16).
- [x] 6b. `HashMap()` no-argument init ambiguity fixed with an explicit `init()` plus a regression test (previously it did not compile).
- [ ] 6c. HashMap/ByteBuffer lazy storage. Exploration lane (throwaway, vetted): HashMap honest optional storage = 199 lines, sentinel variant = 56 lines, ByteBuffer sentinel = 31 lines. Existing suites do NOT construct capacity-0 containers and pass with the empty-state guards removed (then segfault), so empty-state tests must land first. `removeAll`-keeps-buffer was rejected (silently changes the contract while retaining 34 KB).
- [x] 7. `Terminal/Width.swift::stripANSI` (S): primary sink form `stripANSI(_:_ emit: (UInt8) -> Void)`; the `[UInt8]` variant forwards.
- [x] 8. `Parsers/JSONArray.swift` (S): callback form `forEachJSONArrayElement` (zero allocation, early-stop); the array form forwards to it.
- [x] 9. `InlineHashMap`/`InlineHashSet` init from `[Element]` (S): generalized to `some Sequence` (`HashMap.uniqueKeysWithValues` too); capacity precondition enforced per element.
- [x] 10. Inline slots: shared-tag `Slot` enum landed for `InlineHashMap` (-24% at Capacity 64, 16 layout/zero-heap tests pass, no new heap kinds). `InlineHashSet` gains nothing from it (`Optional<Element>` is already minimal). Raw payload arrays are not generically expressible on Swift 6.4.3 (`InlineArray` has no uninitialized-memory initializer). A lazy-`Optional` variant measured -47%/-46% but was rejected: removed elements stay alive until slot reuse.
- [ ] 11. SwissTable engine (L): four copies of the probe engine -> `SwissTable<Storage>`.
- [ ] 12. `PanicMessage` protocol (M): dynamic diagnostics in Embedded without heap (`StaticString`, `InlineString<C>`, gated `String` conformers).
- [ ] 13. `Arena` backing (M): runtime `Backing` enum -> `BorrowedArena`/`OwnedArena` or `Arena<Backing>`; `Arena(capacity:)` should fail at compile time on Embedded, not trap.
- [ ] 14. `Outcome` fault storage (L): `[E]` -> generic collection with `[E]` default.
- [x] 15. `IO.Backend.current` copy: measured 448 B (default traits) / 72 B (minimal), and the copy does NOT fold away (`TaskLocal.get_aeic` + 449-byte memcpy per access, ~50 ns). The struct copy is not the real cost - the task-local lookup is. Landed the recommended plain-hoisting migrations (one backend per operation + `backend.lastError()`) in Socket/Tcp/Unix close-split paths, File+Async retry loops and BufferedReader; 42 tests pass. Rejected: `_read` accessor (measured a wash or worse), pointer accessor (same codegen, lifetime hazard), `withCurrent` copy form (no gain over hoisting). Follow-up design: gated borrow path (~6 ns) needs an atomic override counter; boxing the payload (~35 ns) changes public task-local storage.

## Guardrails

- Heap stays the default; every zero-allocation mode is opt-in per module or file.
- Never regress hosted builds for an embedded win; run the narrowest test suite for each touched area.
- Every allowlisted allocation carries a `reason` and a bound.
- Expand the inline tier only where it is used; `InlineHashMap` at 64 entries is already bigger than the heap map.
- No `git clean`, `git restore .`, `git checkout .`, or `git reset --hard`.

## Done criteria per draft

- Compiles for the target(s) it claims.
- Narrow tests for the touched area pass (`swift test --filter <Suite>`).
- For seam fixes: before/after measurement (allocation count, `.text` size, or benchmark) recorded in the report.
- `Scripts/AllocAudit` output is the evidence for policy changes.
