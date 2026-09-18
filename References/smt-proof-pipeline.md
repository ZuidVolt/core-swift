# The SMT Proof Pipeline: From Unproven Assumption to Hardened Algorithm

## Main conclusion

**SMT proofs earn their keep not by confirming correct code, but by running an adversarial loop against it.** The pipeline below converted ~11 weeks of OS surface into 51 machine-checked proofs, 5 fixed latent traps, 3 fail-fast preconditions, and 1 validated-sound gate — at ~10s solver time per full run. The unit of progress is not "a proof"; it is a **verdict**: SAT witness → fix the code; UNSAT → keep the proof; needs-induction → runtime check instead.

Replicate the phases in order. Skip none. The experimental rounds (Phase 5) are the pipeline, not an optional extra — every bug we fixed came from a probe, never from a proof we set out to write.

## 1. The phases

### Phase 0 — Map the module

Read every file in the target directory. For each, record: key types/functions, all integer/bit/bounds logic, and every implicit contract (backend return ranges, non-nil bases, `fd >= 0`, non-overflow). Quote `file:line` for anything SMT-shaped (pure logic over integers/bits). Output: an inventory, not code. Our IO map covered 13 files and yielded ~40 candidates before any proving began.

### Phase 1 — Survey tests into three buckets

Categorize existing coverage, per area, into:

1. **Property-based generative fuzz** (`Gen` + `propertyCheck`).
2. **Unit + integration** (deterministic cases, real-fd/host interop, fault injection).
3. **Memory proofs** (`MemoryLayout` zero-heap, `weak == nil`, `descriptors.isEmpty`, failing/counting allocators — plus ASan/TSan if present).

Build the coverage matrix. The gaps dictate where SMT goes: our Net/Process buckets were strong, IO had zero Pipe/Reactor fuzz and no real-fd interop — so IO became the proving target. SMT complements testing; it never replaces bucket 2.

### Phase 2 — Purity assessment (the import rule)

**Import Core into Proofs only if algorithmically pure** (deterministic, no syscalls, no globals, no threads/async). Our verdict: the buffer/index/mask *formulas* are pure, the *modules* are not (`CoreCxx`, `Foundation`, `Darwin`/`Glibc`, `Allocator.default`, `IO.Backend.host` all ride along with `import Core`). Therefore: **mirror formulas, don't import modules** — until a `CorePure` target split makes import honest. A path dependency may return only with a correspondence assertion (a proof consuming a Core symbol), never blanket.

### Phase 3 — Write the first mirrored proofs

Pick the densest pure logic (cursors, masks, growth). Mirror the exact source lines in the file header (`// :63`, `// :166-181`). One fresh solver per case; one `proofContext()` per subgoal group at most. Keep bounds explicit and state the **exactness argument**: unsigned-64 wrap coincides with the trap-free `Int` domain exactly while values stay below 2^64 — every bounded proof must say why its bounds keep it there.

### Phase 4 — Grow the DSL on evidence, never on speculation

New abstractions require ≥2 (ideally 3) call sites. Ours, in order of appearance: `have`/`byContra`/`refute`/`proveSat` (Lean core), unsigned `>= <= > <` + `%` + `~ << >>` (Z3's defaults are signed — shadowing them was the first soundness fix), `minIs`/`maxIs` (relational specs, uniquely determining on total orders), `implies`/`iff`, `bool`/`i64max`/`u64half` constructors, `BufferWindow`, `proveFlagTable`, `subproof`, `errnoIs*` predicates, `proveAccumulationFirewall` lemma. Rules: no new operators (precedence-group pitfalls), concrete overloads per width (`U64`/`U32`), every helper documents exactly what it asserts.

### Phase 5 — Experimental spike rounds (the bug finder)

Write **scratch suites** (`SpikeVerification`, deleted after the run) mixing:

- **Keep-probes**: coverage-gap theorems you expect to hold (flag tables, codecs, clamps, gates).
- **Drop-probes**: properties you suspect are unprovable — overflow reachability, induction-shaped invariants. A SAT witness here is a *success*: it kills a bad proof before it calcifies and usually indicts the code.
- **Limit-probes**: exact bounds (mtime `tv_sec ≤ 9_223_372_035`), edge enumerations (`flags & 3 == 3`), crossed negatives (Darwin-54-on-Linux).

Run filtered (`--filter Spike`), record timings, verdict each probe the same day. Our two rounds: 12 probes, 331ms + 279ms solver time, 3 traps found, 1 gate validated, 2 proofs killed.

### Phase 6 — Implement fixes, promote keepers

Fixes first (checked arithmetic, saturation, formula rewrites), then rewrite the affected proofs against the **new** formulas — stronger theorems, weaker preconditions (our `consume` proof dropped its `amt ≤ 2^40` bound entirely after the fix). Promote keepers into permanent file-per-domain suites; delete scratch. Re-run: full proofs + affected unit tests + `swift-format lint` + `git diff --check`.

### Phase 7 — Dedup and re-verify

Grep for the duplication the new proofs introduced (sub-context blocks, hand-written bound exprs, disjoint loops, preamble chains, repeated table formulas) and factor them into the DSL (Phase 4 rules). Re-run everything: theorems and messages must be identical, timings within variance.

## 2. The verdict pattern (the core decision procedure)

| Solver result | Verdict | Example from our runs |
|---|---|---|
| UNSAT (goal holds) | **KEEP** — promote to permanent suite | Seek EINVAL gate soundness (41ms): no arithmetic evades the check; algorithm validated, no code change |
| SAT witness against the code | **IMPROVE** — fix code, then prove the fix | `IO.copy` accumulator (13ms witness) → `addingReportingOverflow`; mtime bound (194ms) → saturation; `consume` clamp → rewritten formula |
| SAT witness in mock-only code | **DROP + note the class** | `writev` total: same accumulator class, unreachable magnitudes in a mock — no proof, no fix, one-line class note |
| Needs induction / unbounded loop invariant | **Runtime check, not SMT** | Multi-step totals: single-step firewall (`proveAccumulationFirewall`) + throwing guard in code |
| Vacuous restatement of its own spec | **Don't run it** | `Duration` clamp shape, 64-bit narrowing identities — triaged out analytically |
| Concrete tables, codecs, disjointness | **KEEP, nearly free** | Errno non-aliasing (18ms), status codec (5ms), flag tables (~5ms each) |

## 3. SMT modeling rules (bought with timings)

- **Bound everything, justify the bound.** `2^20` for line buffers (above 65_536 default, far from wrap), `2^40` for cursors (growth-proof convention), `2^31`/`Int32` ceilings where the implementation uses `Int32`. Each header states the exactness argument.
- **Never a symbolic divisor in `%`/`/`**: `val % (1<<k)` with symbolic `k` cost 84,747ms; splitting the finite domain `4...16` into 13 concrete solvers cost 98ms total. Finite domains split; they don't symbolize (Lean's `interval_cases`, same idea).
- **Skolemize, don't quantify**: fresh `index` + `have(index < remaining)` instead of `∀i`. No quantifiers appear anywhere in the 51 proofs.
- **Fresh solver per subgoal** (`subproof`): no push/pop discipline across theorems, no cross-talk, per-proof timings stay meaningful.
- **Concrete values for tables** (errno rows, flag bits, opcodes): ~5ms each, zero flakiness.
- **Match the implementation width**: `bv32` for `UInt32 rawValue` masks (the only suite that type-matches exactly), `bv64` for `Int`-modeled arithmetic.
- **Unsigned everywhere; encode signed paths explicitly**: non-negative `Int64` as `≤ Int64.max`, negative as high-bit-set (`> Int64.max`). Both `consume` paths are proved this way.
- ** measured cost model**: pure conjunctions ~10–20ms; `minIs`/`maxIs` disjunctive specs ~1s per check; concrete reasoning ~5ms; 64-bit constant multiplication ~200ms. Budget the suite accordingly (ours: ~10s for 51).
- **Model wrap to *over-approximate* trapping code**: UNSAT in wrap semantics implies safety under trapping semantics (seek gate). State the direction every time.

## 4. What the DSL looks like when done

`Proofs/SwiftZ3+Extensions.swift` is the skill's standard library: constructors (`bv64`/`bv32`/`bool`/`i64max`/`u64half`), Lean core (`have`/`byContra`/`refute`/`proveSat`), unsigned operators, relational specs (`minIs`/`maxIs`), connectives (`implies`/`iff`), fixtures (`BufferWindow`, `proveFlagTable`, `subproof`), domain predicates (`errnoIs*`), and lemmas (`proveAccumulationFirewall`). A new module's proofs should be ~80% calls into this file. If a third similar block appears, it becomes a helper; if a helper has one caller, inline it back.

## 5. Runbook for the next module (e.g. Net or FS)

1. Phase 0 map + Phase 1 matrix (half a day). 2. Phase 2 purity verdict in writing. 3. Three seed proofs on the densest logic. 4. One spike round: ≥2 keep-probes, ≥1 drop-probe, ≥1 limit-probe. 5. Verdicts same-day; fixes before promotions. 6. Full run must stay green: `just proofs` (51 and counting), affected unit tests, lint, `diff --check`. 7. Re-spike quarterly — both our rounds cost <1s of solver time and found real traps.

## 6. Evidence log (this pipeline's yield)

- Fixed: `consume` overflow-before-clamp, `IO.copy` accumulator, 2× `readAll` accumulators, mtime overflow ×2 platforms (saturation), `maxLineLength` overshoot characterized as gate-pair.
- Preconditioned: `Reactor.poll` count, `ReactorDriver` count, `accept` narrowing.
- Validated sound (no change): seek EINVAL gate, `writeAll` offset, `remaining -= n` loops, `readAll(InlineByteBuffer)` capacity bound, `flock` contended-nonblock path (corrected an earlier misreading by re-reading source — always verify).
- Killed as proofs: `IO.copy`-style multi-step totals without guards, `writev` mock total, vacuous clamp/narrowing restatements.
- Timing scars that became rules: 84s symbolic-`urem` → finite-domain split; per-proof ms output that exonerated LE32 (6ms) and convicted masking.
