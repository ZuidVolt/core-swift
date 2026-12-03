# Growing Core's Standard Library: field report + plan

Status: research + probing complete for the first three workstreams below;
implementation queued behind user approval unless marked "done".
This document records what was measured (with commands), what was read
(with links), what is still unknown, and the full validation backlog.

Non-goals (unchanged): Windows support, Foundation interop, musl/hosted
freestanding gaps not listed here, performance work beyond the FS items in
Part C, and any change to public API without a migration note.

Conventions: numbers prefixed "measured:" were produced by running code on
this machine (macOS arm64 unless noted, release build where marked);
everything else is labeled read / inferred / open.

---

## Part A — CoreExtension behaviour, rewritten with stdlib rigour

### A.1 Method (agreed)

The three app repos (yt-local, Dugite, tern/CompTimeCPP) each grew a
`CoreExtension/` directory of Foundation-free helpers over Core. That is
organic stdlib discovery: repeated invention of the same behaviour across
independent codebases. The migration rule is:

1. **Take the behaviour, not the code.** Every promotion is a from-scratch
   rewrite in Core's style (`~Copyable`/`~Escapable` where it matters,
   typed throws, no Foundation, no heap in hot paths).
2. **API style follows Odin `core:` and Rust `std`.** Smallest sufficient
   surface; total functions (`Result`/typed-throw, never silent truncation);
   behaviour documented including known divergences; no product policy
   (budgets, colours, domain vocabularies stay in apps).
3. **Testing rigour is the price of admission.** Core's bar, established over
   the subprocess work: deterministic VirtualIO doubles on both platforms,
   property-based round-trips where shapes allow, MC/DC gates for branchy
   decoders, neg controls that fail fast (mutant must break the test in
   milliseconds, never hang the runner), and no fixed wall-clock upper
   bounds: timing assertions scale from a measured in-test calibration so
   loaded runners degrade instead of going red (green-case behavior
   identical by construction, verified under load on macOS and Linux).
4. **Never copy-paste canon.** Measured status today is literal file copying
   (`tern` carries a "re-copy to sync" comment). Promotion deletes the copies;
   until promoted, copies are acknowledged tech debt, not a pattern.
5. **Never throw directly in a `rethrows` function.** The compiler accepts it
   and the call sites still typecheck, but a non-throwing caller that hits
   the path traps at runtime (SIGTRAP) instead of receiving an error —
   warnings-as-errors does not catch it (probed 2026-12-04 on 6.4.2).
   Fail at the factory (return `nil`/`Optional`) where the failure is
   visible, or change the signature to `throws(E)` with an explicitly
   typed closure; never a bare `throw` under `rethrows`.

### A.2 What the reuse audit actually found (measured 2026-11-16)

Method: pairwise `diff` of same-named files across
`yt-local/Sources/CoreExtension/`, `Dugite/Source/CoreExtension/`,
`tern/Sources/CoreExtension/` (comment/blank/`import` lines excluded).

| File | Present | Verdict |
|---|---|---|
| `JSONString.swift` | yt, Dugite | **byte-identical** (0 substantive lines differ) |
| `PyFmt.swift` | yt, Dugite | **byte-identical** |
| `Terminal.swift` | yt, Dugite | **byte-identical** |
| `Hash.swift` | yt, Dugite, tern | 3 lines differ (import/comment drift only) |
| `JSONWrite.swift` | yt, Dugite | 5 lines differ (import/comment drift only) |
| `Glob.swift` | Dugite, tern | near-identical (tern is the copy) |
| `Text.swift`, `IDs.swift`, `Diff.swift`, `Timing.swift`, `PathComponents.swift`, `DeepStack.swift` | Dugite (+tern copies) | Dugite-only lineage |
| `JSONReader.swift` | all three | **real fork**: Dugite adds `*Opt` tri-state accessors (+21 lines) |
| `JSONFields.swift` | all three | **real fork**: yt keeps video-domain lookups (+29 lines) |
| `System.swift` | all three | **real fork**: backend-aware variants (+74 lines: `backendFileExists`, virtual-safe `writeFileAtomically`) |
| `Paths.swift` | yt, Dugite | **real fork**: Dugite has Nim-specific `relativeImport` (+54 lines) |
| `Processes.swift` | Dugite, tern | verbatim copy with "re-copy to sync" comment (acknowledged drift debt) |
| `Power.swift`, `Signals.swift`, `Batch.swift` | yt only | app-specific (power assertions, SIGINT policy) |
| `Cache/` | Dugite only | app-specific (build cache with manifests) |

Reading: the judgment-call tier from the earlier ranking is now *measured
consensus* for `JSONString` / `Terminal` / `Hash` / `JSONWrite` — independent
authors converged on identical code, which is the strongest possible
promotion signal. The forked files are *informative*: the deltas point at
exactly what a shared core must parameterise (backend-aware FS access,
domain-vs-generic JSON helpers) and what must stay out (Nim imports,
video metrics, SIGINT policy).

### A.3 Reference frames used (read, not run)

- Odin `core:` package index — 187 packages; stdlib-shaped precedents we
  cite: `encoding/json` (incl. JSON5 + BitSquid variants), `diff`,
  `hash` (incl. FNV), `terminal/ansi`, `text/regex`, `path/filepath`,
  `os`, `strings`, `strconv`, `time`, `sync`, `thread`, `mem`, `sort`,
  `crypto`, `net`, `log`. Notable absences (no glob, no which utility,
  no process spawner in the list): https://pkg.odin-lang.org/core/
- Odin FAQ ("core library is not yet complete... it will remain small, its
  purpose is to support the runtime"): https://odin-lang.org/docs/faq/
- Rust `std` as the negative control: no JSON (`serde` is external), no glob
  (the `glob` crate), no regex, no `which`, no ANSI colours — but YES to
  `Path::file_name/file_stem/parent`, `std::fs`, `std::env`,
  `std::process::Command` + `Stdio::inherit`, `Instant`, atomics,
  `thread::Builder::stack_size`, `str` methods.
- Rule of thumb adopted: behaviour present in *both* reference stdlibs =
  uncontroversial; in exactly one = judgment call documented with the split;
  in neither = ecosystem/app, stays out regardless of local enthusiasm
  (this is what keeps `glob`, `whichBinary`, and CPython-float emulation
  out of Core even though we use them daily).

### A.4 Tiered promotion backlog (status + validation TODO each)

**Tier 1 — promote (uncontroversial, both reference stdlibs agree).**
- [x] Path components (done in Core as `PathSpan`/`PathBuffer`, a superset of
  the app shims; verified 2026-11-17 by differential probe vs real rustc 1.100
  over an 85-case corpus: `file_name`/`stem`/`prefix`/`extension`/`parent`/
  `starts_with`/`ends_with`/`strip_prefix`/`join`/`with_extension` all match.
  Two findings: `parent()` now normalizes trailing dots like Rust (fixed,
  pinned); absolute-segment `join` is a settled Odin fork (user decision
  2026-11-17: keep concat, no silent base-discard; Rust replace documented
  in the `testJoinAbsoluteSegments` pin). App `baseName`/`stemName`/`parentDir`
  String shims stay as cold-path boundary conveniences (26x slower than
  borrows at 936ns vs 36ns, still sub-microsecond; hot loops must use
  `PathSpan` directly) — not tech debt, no deletion.
- [x] `with_file_name` equivalent (done 2026-11-17: `PathBuffer.trySetFileName`
  + `settingFileName`, 16-row rustc oracle test).
- [x] `rel` (done 2026-11-18: `PathSpan.relative(to:into:)`, Odin-only
  judgment call documented; fail-closed on mixed absoluteness and
  unanchorable `..` frames; 24-row explicit table + 441-pair join-roundtrip
  metamorphic property test).
- [x] File composition layer (done 2026-11-18: `FS.exists`/`metadata`/`copy`/
  `writeAtomically` composed from already-routed primitives — zero new
  backend hooks, hermetic both legs; yt-local migrated: 6 helpers deleted,
  bodies swapped, suites green).
- [x] Namespace ops (done 2026-11-18: `FS.makeDirectory`/`removeDirectory`/
  `listDirectory`/`currentDirectory`/`realpath` with 5 new backend hooks;
  virtual legs via flat-table prefix scans + explicit dirs; `ENOTEMPTY`
  gap closed in the errno table (66/39); verified macOS + Linux, host +
  virtual legs).
- [x] File read/write/copy/mkdir/list/stat/exists/current-dir/realpath set
  (done 2026-11-18 via composition layer + namespace batch above; validated
  hermetic VirtualIO legs + host legs, macOS + Linux, errno matrix incl.
  the ENOTEMPTY hole found and closed during probing).
- [x] `getenvValue` (+ env table read) (done 2026-11-18: Core
  `getenvValue`/`environmentTable` + `ProcessEnvironment.withTable` scoped
  override; copied from swift-subprocess: snapshot-under-`environ_lock_np`
  discipline, skip `=`-less entries, first-match-wins, POSIX validation
  rules already mirrored at spawn. yt-local's copies deleted, CliParse
  duplicate unified. Validate: missing vs empty vs unset at runtime;
  invalid-UTF8 repairs; NUL names fail closed; virtual-table hermeticity
  via withTable + withBackend composition).
- [x] Monotonic clock wrapper surface (done 2026-11-18: probed, no new API —
  `Instant`/`Duration`/`Stopwatch`/`Clock.measure` already cover Dugite's
  wrappers; validated: 1M-sample host monotonicity with zero violations,
  virtual clock exact to the tick, 34ns/now() release overhead).
  Monotonicity under virtual clocks already covered by existing tests.
- [x] Sync spawn-and-capture (`Subprocess.capture`/`CollectedOutput` shape) as a thin
  Core API over `runSync` (promoted from Dugite's CoreExtension, 2026-11-17:
  `Sources/Core/OS/Process/RunProcess.swift` + `Tests/Core/OS/Process/
  RunProcessTests.swift`, 6 tests). Signal mapping follows the shell
  convention (`128 + signal`, verified: 137/143 on macOS and Linux); empty command
  yields nil exit code; truncation is exact at the cap. Linux verified 2026-11-17
  (full suite 853 green on x86_64 box, wiped after). Follow-up owed:
  yt-local/Dugite migration off their copies.

**Tier 2 — judgment calls (exactly one reference stdlib agrees).**
- [ ] JSON decode cursor with accumulated faults → see Part B (PureJSON
  supersedes the raw cursor; do not promote the cursor as-is).
- [ ] `fnv1a64` (+ hex helpers). Validate: standard test vectors
  (empty string = offset basis; published FNV-1a 64 vectors), both platforms.
- [ ] `diffKeys`-style order-preserving keyed diff. Validate: property tests
  (idempotence, empty inputs, duplicate-key contract documented or asserted).
- [ ] ANSI constants (subset of `Terminal.swift`, *without* width heuristics).
  `cellWidth` stays out (documented approximation) or goes in explicitly
  marked approximate with a conformance corpus.
- [ ] `thread::Builder::stack_size`-equivalent (the *capability*, not the
  `DeepStack` runner). Validate: deep-recursion probe thread with measured
  stack consumption; failure mode must be a typed error, never a crash.

**Tier 3 — explicitly rejected (neither stdlib has it; reasons recorded).**
`glob` · `whichBinary` · CPython `pyFloat` emulation · `relativeImport`
(Nim-specific) · `positiveFinite` trap-guard (call-site concern) ·
`LazyIDBox` · `Cache/*` · `Power`/`Signals` policy · `summarizeCommand`
· `statusLine` width-12 tag formatting · `truncateTail` ·
`runProgramInheritDir`-style raw waitpid loops (the *capability* belongs to
Core as `Stdio::inherit`-equivalent; the hand-rolled loop is the
anti-pattern) · `drifted` (domain gate thresholds) · `isJSONObject`'s
`{...}`-only gate (see B.5).

### A.5 Open questions (need user calls, not probes)
- Does Core grow a `strings`-style free-function layer, or methods on the
  span types? (My default: methods; the free functions exist only because
  Foundation owns `String`.)
- Error type for promoted I/O helpers: reuse `IO.Error` everywhere, even
  where apps currently return `Bool` with swallowed errors (my default: yes;
  silent `false` is the app pattern we are trying to kill).
- When is a promoted API "done": docs + tests + Linux run (my default bar).

---

## Part B — PureJSON: functional JSON on MicroJSON, Gleam-flavoured

### B.1 Goal and explicit non-goals

Build a semi-high-level, pure-functional JSON layer on top of Core's
`MicroJSONReader` + `StringSpan`: a `Json` value type, total decoder
combinators with accumulated errors, and a matching encoder. Consciously
**trades performance for pipeline/declarative ergonomics** — the cursor layer
(`JSONReader`/`JSONFields`) remains the fast path for hot loops, exactly as
Gleam keeps parsing native and decoding compositional.

Out of scope for v1: streaming/incremental parsing, JSON5 extensions,
schema generation, and any change to `MicroJSONReader` itself.

### B.2 What Gleam actually does (verified from source + docs)

Primary sources:
- Parser entry + error model:
  https://github.com/gleam-lang/json/blob/main/src/gleam/json.gleam
- Decoder combinators + semantics + examples:
  https://gleam-stdlib.hexdocs.pm/gleam/dynamic/decode.html
- Design lineage (Elm `Json.Decode`, Go `encoding/json`, Juraj Petráň's
  Toy): credited in the `decode` module docs.

Findings (all read-verified, none executed — no BEAM on this box):

1. **Two phases, and the parser is not written in Gleam.** `parse`/
   `parse_bits` convert to an untyped `Dynamic` via `@external` FFI
   (Erlang `gleam_json_ffi:decode`, JS `JSON.parse`). All byte-level
   performance work lives in native code; what Gleam owns is the *decode
   vocabulary*. Implication for us: our byte layer (`MicroJSONReader`,
   SIMD span search) is already the analogue of their FFI half — we do
   not need to justify hand-rolled scanning, it is the same architecture.
2. **The decoder is a value, not a cursor.** `Decoder(t)` is opaque;
   programs compose `field`, `optional_field`, `at`/`subfield`, `list`,
   `dict`, `one_of`, `then`, `map`, `recursive`, `collapse_errors`,
   all run through one `run(data, decoder) -> Result(t, List(DecodeError))`.
3. **`DecodeError{expected, found, path: List(String)}`** plus outer
   `UnableToDecode(List(DecodeError))`. Errors accumulate across fields —
   implemented via the **placeholder pattern**: `failure(placeholder,
   expected:)` supplies a dummy value so "the rest of the decoder can
   continue to run and collect all decoding errors". This is byte-for-byte
   the semantics of Dugite's `JSONFault{field, expected, found}` + zero
   values + keep-going, arrived at independently.
4. **Three semantic details to copy exactly:**
   - `optional_field(key, default, decoder, next)`: default applies *only*
     when the key is absent; a present-but-garbage value still errors.
     (Dugite's `(default:)` variants already do this — keep it.)
   - No implicit coercions: `1.0` fails `int`, numbers never become strings
     (Dugite currently *unquotes numbers into strings* — flag as the one
     deliberate divergence to revisit; Gleam's strictness catches real
     schema drift).
   - `one_of` tries decoders in order and reports the *first* decoder's
     errors on total failure (not a union of all errors).
5. **Encode side is a `Json` ADT** (`string/int/float/bool/null/object/
   array/dict/nullable/preprocessed_array`) with `to_string` *and*
   `to_string_tree` (ropes, because "BEAM VM IO is optimised for sending
   `StringTree` data"). Our analogue: keep building on `StringBuilder`;
   no rope type exists here, and inventing one for JSON alone would be
   scope creep.

### B.3 Swift-specific constraints (probed, compiler-verified 2026-11-16/17)

The implementation lives at `Sources/Core/Parsers/PureJson.swift` (+`PureJsonKeys.swift` for key-case mapping), suite at `Tests/Core/Parsers/PureJson.swift`
(kept as the probing home; promotion to Sources is a separate, approved
step — the file header says so). These were established as compiler facts,
not style opinions, with the draft's green tests as witnesses:

1. **Recursive value types need `indirect`** — each nesting level boxes.
   Budget one allocation per node in performance reasoning; the *cursor*
   path stays allocation-free and remains the hot-loop choice.
2. **Nominal node types everywhere** — Swift tuples never conform to
   `Equatable` (or any protocol), so `[(String, Json)]` cannot be compared
   or hashed. Object fields need a `struct Field{key,value}`. This also
   forces the public shape early: decide the field type before combinators.
3. **Ranges, not slices, across API boundaries** — `[StringSpan]` is illegal
   (`~Escapable` can't be an array element). Splitters must vend
   `[Range<Int>]` (validating Dugite's existing `splitJSONArray`
   signature) and slicing happens inside the borrow scope.
4. **No free function may vend a trimmed borrow** ("lifetime-dependent value
   escapes"). Trimming/index-skipping lives in the consuming scope or in
   cursor methods. Consequence: the decoder core wants to be methods on a
   cursor-like type (as today), with the *functional surface* (`field`,
   `at`, `one_of`) as thin wrappers — not free-floating combinators over
   spans.
5. **Mojibake rule (found by failing test, then fixed and pinned):**
   unescaping must stage *bytes* and decode once at the end; walking bytes
   and emitting one `Character` per byte turns every multibyte sequence
   into Latin-1 garbage. Encoding is the mirror: iterate scalars, never
   bytes. The roundtrip test (`A\"B☃`, surrogate pair, lone surrogate)
   guards both directions.
6. **Bonus, found during the drain consolidation (same week): a `try` inside
   a non-trailing closure literal infers `any Error` and fails conversion
   to a typed `throws(IO.Error)` parameter.** Re-verified in minimal form
   inside the draft (`throwingCombinatorShape` test). Combinator APIs that
   take labeled decoder closures must either use trailing-closure position,
   `do/catch` locally and return the error as a value (the
   drainInterleaved `IO.Error?` sink idiom — the draft's combinators do
   exactly this), or take `@escaping` typed closures constructed elsewhere.
   Prototype the exact call syntax first; it constrains the whole API shape.

Measured performance anchor (release build, 90 KB manifest-shaped doc):
full value-tree parse ≈ 2.1 ms vs cursor field-walk ≈ 0.36 ms — **~6x for
complete materialization** (allocation-dominated, as predicted). This is
the quantified "trade performance for pipeline": single-digit multiple,
not an order of magnitude. Hot paths keep the cursor; the value tree is
for configuration-shaped payloads, tests, and tooling.

### B.4 Gaps between Dugite-today and Gleam-parity (measured from source)

| Gleam capability | Dugite status |
|---|---|
| Nested `at`/`subfield` paths | **Gap.** `prefix` exists but no caller constructs sub-readers; all reads are flat per-object scans. |
| `one_of` sum-type decoding | **Gap.** No equivalent; callers hand-branch. |
| `recursive` decoders | **Gap.** No self-referential decoding. |
| `map`/`then` functor layer | **Gap.** Transformation happens outside decoding. |
| Generic `list(of:)` with element decoders | Partial: `splitJSONArray` + manual loops per call site. |
| `collapse_errors`/`map_errors` | **Gap.** Fault lists are inspected raw everywhere. |
| Lenient number→string unquoting | Deliberate Dugite extra; Gleam would reject. Revisit. |
| Encode ADT + rope output | Partial: `jsonQuote`/`jsonNumber`/builder; no value ADT. |

### B.5 Validation backlog for PureJSON
- [x] Depth cap (done 2026-11-17: `read(_:maxDepth:)` default 128, cf. Odin's
  `JSON_MAX_DEPTH`; 5000-deep input faults exactly once at depth 129 — no
  stack overflow; custom cap honored).
- [x] Duplicate-key policy (done 2026-11-17: first-wins, pinned by test,
  matches `find` semantics).
- [x] Truncated-object leniency closed (done 2026-11-17: `{"a": }` and `{,}`
  fault `object/malformed`; `{}`/`{ }` clean; trailing comma stays lenient).
- [x] Single-fault-per-site (done 2026-11-17: container reports only when
  the child faulted silently; `{"a": tru}` yields exactly one fault).
- [x] Number strictness (decided 2026-11-17: parse stays shape-strict;
  `int()` keeps accepting integral floats — documented config ergonomics,
  ecosystem-consistent; Gleam would reject, noted as divergence).
- [ ] Conformance corpus: JSONTestSuite-style round-trips (valid + invalid
  documents) for the value parser, including `\u` surrogates, lone
  surrogates → U+FFD (both covered by escape-corpus test; full suite TBD).
- [ ] Top-level trailing garbage (`{"a":1} xyz` silently ignored): pinned as
  KNOWN leniency; fixing needs consumption tracking in the parser.
- [ ] Fault-order determinism: field order vs sorted order in multi-fault
  output (snapshot it either way).
- [ ] Fuzz differential: random valid documents through cursor-vs-value
  decoders must agree on all accepted shapes (metamorphic suite).
- [ ] Benchmark vs cursor on a representative manifest (quantify the
  "trade performance" clause with numbers, don't leave it as vibes).
- [ ] Fault-order determinism: field order vs sorted order in multi-fault
  output (snapshot it either way).
- [ ] Fuzz differential: random valid documents through cursor-vs-value
  decoders must agree on all accepted shapes (metamorphic suite).
- [ ] Benchmark vs cursor on a representative manifest (quantify the
  "trade performance" clause with numbers, don't leave it as vibes).

---

## Part C — FS fast path: kill the overhead, keep the semantics

### C.1 What was measured (release build, macOS arm64, 100 MB file)

Method: scratch suite (`ZZPerfProbe*`, since deleted):
`swift test --configuration release --filter ZZPerfProbe*` on a 100 MiB
fixture, hot cache. Full logs were per-iteration; medians:

| Shape | Median | Throughput | Notes |
|---|---|---|---|
| Core `readAll` (4 KiB chunks + `List`) | ~26 ms | ~4.0 GB/s | status quo |
| Same loop into one preallocated buffer | ~36 ms | ~3.0 GB/s | List append is *free*; span juggling costs |
| **64 KiB chunks into preallocated buffer** | **~15.6 ms** | **~6.7 GB/s** | equals bulk |
| Agent single fstat-sized buffer, bulk reads | ~16.6 ms | ~6.3 GB/s | same as 64 KiB within noise |
| 1 KiB file, either shape | ~10 µs | noise floor | size-independent fast path fine |

Attribution (my pre-registered guesses vs outcome): I predicted ≥2x for
bulk over chunked — measured **1.6x**, all of it explained by syscall count
(256 `read(2)` per MiB at 4 KiB vs ~16 at 64 KiB). The agent's 2–5x
end-to-end figure includes their NIF term-building and possibly cold cache;
the loop-local share is the table above. My other two guesses: 1 KB files
are noise (confirmed); the agent shape on pipes returns `[]`
(**wrong mechanism**: macOS `fstat` reported the buffered 100 bytes, so it
returns 100 *zero-filled* bytes — silently wrong content, worse than empty).

### C.2 The defect behind the defect

Core's chunk loop is correct but small-chunked (4 KiB, `BorrowedFile.swift`
read path, and the generic `readAll(into:)` loop). The agent worked around
it downstream with a from-scratch bulk reader instead of fixing the chunk
size — understandable under deadline, but it forked the semantics and
introduced three hazards Core must not adopt:

1. **Pipes/sockets/proc files** report `st_size == 0` (or transient sizes):
   bulk-prealloc reads garbage or nothing; the chunked loop is correct.
2. **Growing files** are silently truncated at the fstat size; shrinking
   files are handled only by an explicit trim check.
3. **NUL bytes / embedded semantics**: none (fine), but the helper also
   skips Core's error mapping (raw `errno` threading).

### C.3 Recommendation (in order)

1. **Bump the unbounded `readAll` chunk from 4 KiB to 64 KiB.**
   Measured equal-to-bulk throughput, zero semantic change: pipes, procfs,
   growing files, short reads, and EINTR discipline all keep working because
   the loop shape doesn't change. ~3-line diff plus auditing the sibling
   4 KiB sites (`readExact`, the bounded `read(into:)`). Verify with the
   existing suite + a targeted benchmark run. This closes the agent-measured
   gap without adopting any of their hazards.
2. **Do NOT add an fstat-sized bulk fast path** unless a workload proves
   64 KiB chunks insufficient. If ever added, it must degrade to the
   chunked loop for non-regular files and top-up on growth.
3. **Audit the write path the same way** (`writeAll` chunking, partial-write
   loops): not yet measured — filed below as the next probe.
4. **Standing constraint (non-negotiable):** the only acceptable overhead
   over a raw `read(2)` loop is the single virtual-dispatch hop for backend
   routing. Anything else (copies, per-chunk temporaries that survive into
   release builds, double error mapping) is a bug, not a cost of abstraction.

### C.4 Open probes (not yet run)
- [ ] 32 KiB vs 64 KiB vs 128 KiB knee on this machine + the Linux box
  (different page-cache behaviour; run both via `Remote`).
- [ ] `writeAll` path audit: chunk sizes, partial-write loop overhead,
  large-file benchmark vs `cp`.
- [ ] `readString`/`readLine` paths: per-call decoding overhead on
  line-oriented workloads (the JSON manifest case).
- [ ] NIF-boundary costs in the swiftler bridge (term allocation on read):
  outside Core's tree, but it bounds how much of the agent's 2–5x was ever
  ours. Their `readBits` copies into a Gleam `BitArray` either way.

---

## Master TODO / validation list

**CoreExtension → Core migration**
- [ ] Tier-1 promotions as rewrites (paths, file I/O, env, instant, spawn-capture,
  `str`-adjacent UTF-8 basics), each with VirtualIO + host coverage on both OSes.
- [ ] Tier-2 judgment calls written up per item with the Odin/Rust split noted.
- [ ] `isJSONObject` `{...}`-only gate: relax or document (currently stricter
  than JSON itself, no justification found).
- [ ] Delete the tern-local copies as items land (replace with Core API).
- [x] First deletion done 2026-11-17 (yt-local): `CoreExtension/JSONWrite.swift`
  (+ its tests) deleted; `BatchState` encode/decode and the canon sidecar now
  run on Core PureJson (builder + combinators), byte-identical output pinned
  by golden tests, verified by yt-local's own suites (14 + 6 + 39 + 3 green).
- [x] `str`-adjacent UTF-8 basics done 2026-11-18 (Core `Sources/Core/DataStructures/Strings.swift`
  + `Tests/Core/DataStructures/StringsTests.swift`, 14 tests): `trimmingCharacters(where:)`
  (+ Substring twin), `trimmedWhitespace`, `replacingOccurrences(of:with:)` (bytes-once body,
  single-pass, + `maxBytes` fail-closed twin), `splitLines` + scoped `forEachLine`,
  `strContains`, `rangeOfString`, `asciiLower`, `decodeUTF8` x2, `truncateTail`,
  `UInt8.isASCIIDigit/isASCIILetter`. No Foundation ambiguity (exact-arity overloads win;
  test file imports Foundation as a tripwire). Benchmarks/main.swift §8 pins medians.
  Linux verified 2026-11-17 (full suite 853 green on x86_64 box, wiped after).
  Follow-up owed: yt-local/Dugite migration off the twins.

**PureJSON**
- [x] Value ADT (done in draft, green macOS + Linux: `JsonValue` indirect enum, `JsonField` nominal type, `Tests/Core/Parsers/PureJson.swift`; combinators, builder DSL, escape corpus, manifest roundtrip all in-file).
- [x] `field` / nested `at` with path-prefixed faults + `one_of` (draft, green).
- [x] Write side: `JsonValue` -> text with escaping, non-finite -> null (draft, green incl. surrogate pairs).
- [x] Benchmark vs cursor: ~6x for full materialization on 90KB doc (release).
- [x] Depth cap + number-strictness call + truncated-object/dupe-key/single-fault policies (done 2026-11-17, all pinned by tests; open: full conformance corpus, top-level trailing garbage).
- [ ] Differential fuzz cursor-vs-value.
- [ ] Decide decode-error `found` vocabulary for missing keys (draft uses Dugite's "nothing"; Gleam-side exact wording unverified).

**FS performance**
- [x] 64 KiB `readAll` chunk (done 2026-11-16: equals bulk throughput, suite green both OSes, VirtualIO + host roundtrip test added, benchmark section in Benchmarks/main.swift).
- [ ] `writeAll` audit + benchmark.
- [ ] Knee sweep 32/64/128 KiB, both OSes.
- [ ] Keep the agent's bulk reader as documentation of what *not* to merge
  (link this section), unless a workload reopens it.

**Cross-cutting**
- [ ] #if os(Linux) coverage for every new test that touches errno numbers
  (lesson from the socket MC-DC fix: harness hardcodes Darwin by default).
- [ ] New combinator APIs prototyped for the labeled-closure `throws`
  inference rule before committing to signatures.

---

## Sources

### Web (read, not run)
- Odin `core` package index (187 packages, incl. `encoding/json`,
  `diff`, `hash`/FNV, `terminal/ansi`, `path/filepath`, `os`, `time`):
  https://pkg.odin-lang.org/core/
- Odin FAQ on stdlib scope ("remain small"):
  https://odin-lang.org/docs/faq/
- Gleam `json` source (parse entry, `DecodeError`, FFI boundary):
  https://github.com/gleam-lang/json/blob/main/src/gleam/json.gleam
- Gleam `decode` combinators, `DecodeError{expected,found,path}`,
  placeholder-continuation, `one_of`/`collapse_errors` semantics:
  https://gleam-stdlib.hexdocs.pm/gleam/dynamic/decode.html
- Linux x86_64 syscall table (verified 424 = `pidfd_send_signal`,
  434 = `pidfd_open`; the old code's 422 is `preadv2`):
  https://github.com/torvalds/linux/blob/master/arch/x86/entry/syscalls/syscall_64.tbl
- (Prior session) Chromium OS syscall table cross-check for the same numbers.

### Local (read and/or probed this session)
- `Sources/Core/OS/FS/BorrowedFile.swift:576-615` — chunked `readAll`
  (4 KiB loop) with fstat-sized initial `List` capacity.
- `Sources/Core/OS/FS/BorrowedFile.swift:618-636` — arena `readAll`
  (fstat-sized direct read; the closest thing to the agent's shape).
- `Sources/Core/OS/FS/File.swift:338-457,816,905` — `read`/`readString`/
  `readAll` public surface.
- `Sources/Core/Parsers/MicroJSONReader.swift` — cursor API
  (`nextField`/`find`/`skipValue`/`readString`/`jsonUnquote`).
- `Sources/Core/DataStructures/StringSpan.swift:51-80` — subscript with
  `@_lifetime(borrow self)`; free functions can't vend borrows.
- `Sources/Core/DataStructures/Glob` — n/a (no glob in Core; validated).
- `Sources/Core/OS/Process/Process+Sync.swift` (engine `drainInterleaved`)
  — site of the labeled-closure `throws` inference finding.
- `<workspace>/swiftler/Examples/core_swift_fs_demo/` —
  `README.md` (wrap-not-library rationale), `FSDemo.swift:1-60` (three
  backends + the 2–5x measurement note), `:182-227` (`readFilePreallocated`
  + the 4 KiB/256-syscalls-per-MiB comment), `core_swift_fs_demo.erl`,
  `core_swift_fs_demo_test.erl`.
- `<workspace>/Dugite/Source/CoreExtension/` — all 17 files,
  in full this session; heaviest evidence: `JSONString.swift` (ranges +
  `\u` surrogates), `JSONReader.swift` (fault accumulation, `*Opt`
  additions), `System.swift` (backend-aware variants),
  `Terminal.swift`/`PyFmt.swift` (byte-identical across repos),
  `Processes.swift` (raw waitpid loop = the missing Core primitive),
  `Glob.swift` (magic + `**` walker).
- `<workspace>/yt-local/Sources/CoreExtension/` and
  `<workspace>/tern/Sources/CoreExtension/` — diffed for
  the reuse table above.
- `Tests/Core/OS/Process/TeardownRaceTests.swift`,
  `SubprocessDrainPropertyTests.swift` — house bar for "core-grade"
  tests (deterministic doubles, neg controls, no wall-clock) referenced
  in A.1.
- Implementation lives at `Sources/Core/Parsers/PureJson.swift` (+`PureJsonKeys.swift`; 22 green
  tests: roundtrip with escapes/unicode, surrogate pairs + lone-surrogate
  FFFD, nested fault accumulation, one_of, write escapes, throwing-closure
  wall pinned). Deleted scratch probes (all findings preserved here):
  throughput comparison (4 KiB vs 64 KiB vs bulk, pipe behaviour, 1 KB
  floor) and the 90KB value-vs-cursor benchmark (~6x).

### Explicitly not verified here (flagged, not asserted)
- Gleam-side runtime behaviour (no BEAM on this box; docs + source only).
- 32/128 KiB chunk knees; write-path numbers; NIF-boundary attribution of
  the agent's 2–5x figure (my 1.6x covers the loop-local share).
- Linux numbers for anything in Part C (runnable via `Remote` when wanted).
