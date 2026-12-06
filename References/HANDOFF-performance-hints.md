# HANDOFF — PerformanceHints adoption + downstream CI gate

Scope note: the first ~2/3 of this session arrived as a compressed summary.
Items marked (confirmed) were directly observed this turn (commands I ran:
`git log/status/diff`, `grep`, `sed`, ` swift build/test --filter`,
`./Scripts/Downstream` runs). Numbers and earlier-turn events marked
(reported) come from that transcript; treat them as one level weaker.

## 1. Start here

core-swift is a small, dense, stdlib-grade Swift library: embedded-safe
(Embedded Swift; no Foundation, no Unicode tables, no `Character`
iteration in `Sources/`), dual APIs everywhere it matters (owned-`String`
for scripting, `StringSpan`/byte/closure forms for constrained
contexts), hard `treatWarningsAsErrors`. Nine local projects depend on
its `Core` product: Dugite (254k LOC), Aside (69k), Vigil (21k),
yt-local (18k), Perch (12.6k), Brim (12.3k), Vex (9.8k),
CompTimeCPP (7.4k), Tern (7.3k).

This round, in order: (a) adopted Swift's `PerformanceHints` warning
group as a build error (212 unique diagnostics across 52 files: 122
`UntypedThrows`, 65 `ReturnTypeImplicitCopy`, 25 `ExistentialType`;
fixed what was fixable, accepted the rest with scoped `@diagnose`
carrying a reason); (b) built a self-compiling Swift downstream gate
(`Scripts/Downstream.swift`, run as `just downstream`, task-group
parallel, `.env`-configured) and used it to build+test every dependent;
(c) proved the two downstream failures are pre-existing and NOT caused
by this work (git-stash-then-rebuild in both cases).

Committed as f96e3db (typed throws), f326e7e (`toResult` generic +
`PureJsonKeys` inout), 0cab9f1 (@diagnose accepts), b52bda7 (flip +
tooling) on top of 22b2b54. Tree is clean except untracked
`HANDOFF-*.md`. yt-local at `a487070`, clean.

First action for a successor: nothing is blocking. Optional, in order:
file the Swift type-checker crash (reproducer below); tell the Dugite
owner their `split` call needs restructuring (or leave it — their repo,
their call); consider the Builder-vs-Foundation render differential and
NO_COLOR helper (both suggestion-only); run `just downstream` any time
(knowingly red until Aside's stale test is fixed downstream).

## 2. Intent and constraints (user-stated; mine marked)

- User wants stdlib-grade rigor (Rust/Go/Odin bar), embedded-safe,
  dual APIs, no Foundation in `Sources/`, `treatWarningsAsErrors` on,
  no silent truncation, no macros/derive (compile-time cost, premature
  API freeze).
- User explicitly approved this round: PerformanceHints adoption with
  `@diagnose` accepts, the Downstream tool with task groups + `.env`
  config, the 4-commit plan, and committing. (confirmed)
- User explicitly deferred the item-4 second-round cuts (`tap`,
  `tapError`, `toOutcome`, `toAccumulatedResult`, `orThrowAll`,
  `toTuple`, `unpack`, `mapFaults`, `tryMap`, maybe
  `Outcome.recover`): proposed only, zero production callers each —
  do NOT delete unilaterally.
- No TUI/multibar/CliParse in this arc (deferred by user).
- House rules I followed (inference from standing practice, confirmed
  by a clean tree): HANDOFF files untracked, never committed; never
  `git clean` / `git checkout .`; probe scratch files deleted after
  use; `/tmp` logs are ephemeral; Linux verification via
  `Scripts/Remote.swift` with wipe-after-use; Windows out of scope;
  `swift test --filter` matches type names, never `@Suite` titles.

## 3. Next steps (in order)

1. (suggestion only) File a Swift compiler bug: explicitly-typed
   closure over `split` results crashes the type checker ("failed to
   produce diagnostic"). Reproducer: in Dugite
   `Source/EmbedTool/main.swift:258`, replace `.map(String.init)`
   with `.map { (s: Substring) -> String in String(s) }` under
   Swift 6.4.2 + Xcode-beta SDK (macosx27.2). No workaround needed on
   our side. (confirmed crash, cause unproven — hunch: new
   `String.init` overload set defeats inference; see §6)
2. (downstream, not ours) Dugite `EmbedTool/main.swift:258` needs
   restructuring by its owner (see §9 Dugite entry). (confirmed)
3. (downstream, not ours) Aside's `servedPageTests` has 1 stale
   expectation: source hardcodes `'unsafe-eval'` in the CSP policy,
   the test expects the policy without it. One-line test fix on their
   side. (confirmed by reading both files; failure reproduced)
4. (suggestion only) Builder-vs-Foundation render differential — the
   last untested URL surface. (my inference from coverage gaps)
5. (suggestion only) `NO_COLOR`/`TERM=dumb` resolver honoring the
   no-color.org rules (present+nonempty disables color; color only,
   not styling; config/CLI override). Spec verified at no-color.org.
6. (suggestion only) Item-4 cuts when the user approves; each is a
   one-commit deletion with suite+smoke.
7. (suggestion only) `host()` single-lock simplification: an
   explicitly-typed `throws(E)` closure DOES propagate through
   `Mutex.withLock` (verified compiling in a scratch test, since
   deleted), so the double-checked locking in
   `ReactorDriver.host()` could collapse to a single locked
   construction with an annotated closure. Cosmetic; do not touch
   working code without a reason. (confirmed compiles; untested at
   runtime — hunch it is behavior-identical)

## 4. Loose ends (verified present; do not clean up now)

- `/tmp/*.log`, `/tmp/classify_ph.py`, `/tmp/phprobe*`,
  `/tmp/gittest*.swift`, `/tmp/probe_*.swift` — outside both repos,
  harmless; delete freely. (confirmed present)
- Dug-lite: `downstream_check.py` (my first Python draft of the gate)
  was deleted after the Swift port proved itself — do not resurrect;
  two sources of truth is worse than one. (confirmed deleted)
- No `downstream` lowercase launcher remains; the binary is
  `Scripts/Downstream` (gitignored build artifact, rebuilds
  automatically). (confirmed)
- yt-local at `a487070`, clean; its full suite (247+23) was re-run
  green against the new Core this round. (reported)
- No stashes (`git stash list` empty), no branches. (confirmed)
- `Scripts/.env` (real: box address + key + downstream repo list)
  is gitignored — never print or commit it; `.env.example` carries
  placeholders only. (confirmed)
- Dugite `.build/` was wiped by the tool then partially rebuilt
  during verification; leave it. (confirmed)

## 5. Dead ends (do not re-investigate without new reason)

- `throws(CancellationError)` on `Clock.sleep`: compiler rejects —
  stdlib `Task.sleep` is untyped, and `as!` would be a trap. Accepted
  with `@diagnose` + reason instead; `Backend.waitForExit` inherits
  the same fate transitively. (confirmed)
- `-Xswiftc -no-warnings-as-errors` to silence the group during
  inventory: breaks the build invocation (flag-ordering fragility).
  Use a temporary `Package.swift` lift (comment out
  `treatAllWarnings`, revert after) instead. (confirmed)
- Counting diagnostics under warnings-as-errors: abort-early
  compilation yields partial, nondeterministic inventories (I
  measured 40, then 7, on identical input). Canonical method:
  lift warnings, force full rebuild, dedupe exact lines. (confirmed)
- Doubled `-Wwarning` flags duplicate diagnostics — dedupe by exact
  line in any classifier. (confirmed)
- Shape A (`throws(E)` func) works, but Shape B (keep `rethrows`,
  type only the closure) chosen everywhere: smaller diff, preserves
  `rethrows` semantics incl. `Never` inference (non-throwing
  call sites need no `try` — verified by full suite + 8 downstream
  builds). (confirmed)
- Fixing `PureJsonKeys.asciiLowerWordBytes/asciiCapitalizeWordBytes`
  to inout: done, real (if small) win, zero API surface (private
  helpers, 3 call sites). (confirmed)
- `decodeScalars` left as-is: caller needs two owned arrays; no
  cross-call reuse to amortize, so inout would save nothing.
  (confirmed by reading call site)
- Dugite fix attempts, all failed (temp edits, all reverted; tree
  untouched): bare `as Character` doesn't fix; explicit
  `(s: Substring) -> String` closure crashes the checker;
  `"\($0)"` hits `appendInterpolation` ambiguity;
  `.description` still fails at `split`. (confirmed)
- Aside fix NOT attempted (their repo, their one-line test fix).
  (decision, not a dead end technically — listed here so nobody
  re-derives it)
- Tried keeping `rethrows` untyped + suppressing: rejected — fixing
  is cheap and strictly better. (decision)
- `downstream` lowercase launcher deleted: on this
  case-insensitive APFS volume `downstream` and `Downstream`
  collide; the first version exec'd itself in an infinite loop
  (two runaway processes, ~4 CPU-minutes, killed). Binary MUST be
  `Scripts/Downstream`, invoked via `just downstream`.
  (confirmed — check `ps` for strays if a run hangs)

## 6. Threads to pull (hunch unless noted)

- The Dugite ambiguity deserves a minimal repro (10-line file,
  `map(String.init)` over `split`, with and without explicit
  closure types) to file upstream and to bisect when the ambiguity
  appeared (older toolchain?). Likelihood of mattering to us: low
  (not our code); to Swift: medium — a crash is a crash. Start:
  `/tmp` scratch only, never in-repo. (hunch)
- `toResult<E>` genericization: only tests consume it today;
  downstream adopters get better errors free. Watch for anyone
  relying on the old `Result<Wrapped, any Error>` spelling.
  (confirmed no in-repo callers outside tests)
- PureJsonKeys inout is a template: private helpers with
  caller-owned buffers. `decodeScalars` is the deliberate
  counter-example (no reuse case). (confirmed)
- `withBlockingIO`'s explicitly-typed throwing closure is the
  pattern for any future stdlib-`rethrows`-through-generic case:
  unannotated multi-statement closures infer `throws(any Error)`
  and fail conversion; annotate the closure type. (confirmed)
- The 143==143 `#expect` macro bug (Testing 2401): `Int32(...)`
  wrap is immune — never "simplify" those call sites.
  (read from prior handoff; still present in tree)
- Eighth-block glyph eyeballing + `isTerminal`-true pty test:
  still open, still non-gating. (read from prior handoff)

## 7. Traps (all confirmed this session unless noted)

- Case-insensitive APFS: never create case-variant filenames.
  (`downstream` vs `Downstream` self-exec loop; see §5.)
- `swift test --filter` matches type names, never `@Suite` titles
  (re-verified: filter `"Terminal Width"` runs nothing).
- EmbeddedCheck musl line red = environmental (no musl stdlib in
  toolchain), non-blocking; `CHECK-EXIT:0` is green.
- `git stash` to prove pre-existing downstream failures, then
  immediately `git stash pop` in the same command — I did this
  twice (Dugite, Aside); both popped clean. Never leave a stash
  behind.
- Scalar count (`unicodeScalars.count`) vs `String.count`
  (graphemes): `editDistance` counts scalars; combining marks make
  scalar count exceed `.count`. Any future width/distance property
  must pick one unit deliberately. (re-verified at runtime)
- Foundation `range(of: "")` is nil AND `contains("")` is false on
  this toolchain (NSString: NSNotFound + false). The old handoff
  claim "contains is true" is wrong here; ours returns
  `start..<start` deliberately. (re-verified at runtime)
- `@diagnose` needs `reason:` (house rule, not compiler rule);
  subgroup-scoped (`ExistentialType`, not just `PerformanceHints`);
  inert until the group is enabled — which is why accepts could
  land before the flip safely.
- `Mutex.withLock` does NOT propagate typed throws on 6.4.2
  (boxes to `any Error`); construct outside the lock
  (double-checked) or annotate the closure type explicitly.
  (confirmed both halves via scratch tests, since deleted)
- My line-number-based batch edits drift after insertions — always
  work in descending line order or re-grep anchors; verify every
  batch with `git diff` before moving on. (confirmed the hard way,
  once)
- The edit tool fails exact-match on invisible whitespace/unicode
  — fall back to python/sed and re-read the hunk. (confirmed)
- Background jobs report via notifications; sleep-polling wastes
  context and races the harness. Fire-and-wait instead. (confirmed)
- `.env` real file has credentials — never `cat` it into chat.
  (confirmed present, contents intentionally unquoted here)

## 8. Assumptions (labeled)

- Committed diff == verified diff: I diffed file lists
  (22b2b54..HEAD vs the pre-commit backup) — exact match modulo
  the new Downstream.swift, and `Scripts/Downstream.swift` content
  was reviewed post-move. Rebuilding the binary is deterministic
  (`just downstream` does it). (confirmed)
- 931 tests + 28 (second bundle) green on the final tree;
  EmbeddedCheck green incl. QEMU; Linux box build+test green and
  wiped; yt-local 247+23 green; 8/9 downstream repos build+test
  green. (confirmed this turn unless marked reported)
- Linux box + toolchains unchanged since verification — re-run
  `Remote check` before any Linux-dependent change. (assumed)
- Dugite/Aside failures are pre-existing AND unrelated to Core:
  proven by stash-then-rebuild (identical failure without our
  changes), plus mechanism analysis (stdlib overloads / internal
  test-vs-source mismatch). No Core-side action exists. (confirmed)
- `just downstream` default gate excludes Dugite by PiotrKowalskiissue
  (documented in `.env`); re-add it once its owner fixes the split
  ambiguity. (decision, recorded in `.env`)
- muslProbe benign; toolchain Swift 6.4.2-RELEASE + Xcode-beta
  SDK (macosx27.2). (confirmed)

## 9. Findings (with evidence; copy commands verbatim to recheck)

- 212 unique diagnostics / 52 files: `UntypedThrows` 122 /
  `ReturnTypeImplicitCopy` 65 / `ExistentialType` 25. Method:
  `-Wwarning PerformanceHints` + warnings-as-errors lifted +
  `touch all Sources` + `sort -u` on ANSI-stripped
  `file:line:col: severity [group::subgroup]` lines. Subgroup
  names confirmed against the toolchain's own
  `usr/share/doc/swift/diagnostics/performance-hints.md`
  (exactly these three; group off by default). (confirmed)
- `swiftc` needs `-parse-as-library` alongside `@main` in a
  single-file script build; without it:
  `'main' attribute cannot be used in a module that contains
  top-level code`. (confirmed)
- `String(format: "%-28s"...)` with Swift objects segfaults
  (SIGSEGV in `__CFStringAppendFormatCore`, confirmed via
  `.ips` crash log); `%@` is mandatory, including the header
  literal (which crashed identically). (confirmed)
- Relative `currentDirectoryURL` silently breaks
  `Process(...).run()`-adjacent path handling: absolutize
  `DOWNSTREAM_ROOT`/repo dirs before use (the tool fell back to
  mtime dates until fixed; now shows real `git log` dates).
  (confirmed)
- Task-group parallelism verified live: 17 concurrent
  `swift`/frontend processes during the 3-repo batch.
  (confirmed via `ps`)
- `just downstream --top 3` output matches the retired Python
  tool byte-for-byte on LOC/file counts (Dugite 254868/799,
  Aside 69419/440, Vigil 21139/111). (confirmed)
- `rethrows` + typed `throws(E)` closure compiles and silences
  the group; `Never` inference holds (non-throwing call sites
  unchanged). ~90 sites converted this way. (confirmed)
- `eraseToAnyError`'s existential is the contract — keep.
  `toResult(error:)` genericizes cleanly; the one test using it
  got a *stronger* assertion (`==` not `is`). (confirmed)
- Aside failure, exact: `servedPageTests/.../43` expects
  `"script-src 'self' 'nonce-n..."` but source builds
  `"...'unsafe-eval'..."` — the source comment even documents
  *why* unsafe-eval was added; the test wasn't updated. (read)
- Dugite failure, exact:
  `EmbedTool/main.swift:258:37 ambiguous use of
  split(separator:maxSplits:omittingEmptySubsequences:)` between
  stdlib `Sequence.split` and `Collection.split` on a `String`
  receiver; pinning `[Substring]` moves the error to ambiguous
  `String.init`. (confirmed)
- `Scripts/Remote.swift` `.env` discovery (repo-relative, then
  argv[0]-adjacent) and `KEY=value` parsing (comments, quotes,
  first-`=` split) were copied as the Downstream convention.
  (read)

## 10. Decisions (chosen; rejected alternative in parentheses)

- Shape B (keep `rethrows`, type only the closure) over Shape A
  (`throws(E)` funcs): smaller diff, preserves rethrows
  semantics. (confirmed compiling)
- Accept-don't-fix list (~80 sites, each with `reason:`):
  own-error accessors, heterogeneous async, result-builder
  protocol methods, load-bearing existentials, cold snapshot
  getters. (Alternative — force-typing everything — rejected:
  impossible without traps or redesigns; see Clock.sleep dead
  end.)
- Clock.sleep stays untyped (stdlib boundary); `as!` narrowing
  explicitly rejected as worse than the per-throw box.
- `toResult<E>` genericized (strict improvement, zero callers
  outside tests); `eraseToAnyError` kept (erasure is the point).
- PureJsonKeys inout twins (real, small win, zero API surface);
  `decodeScalars` left alone (no reuse case).
- Dugite excluded from the default gate with an explanatory
  comment; Aside stays IN (its failure is a real, if unrelated,
  red — the gate must report it, and it does).
- 4-commit split (mechanical / precision / accepts / flip+tooling)
  over one squash: bisectable, each green. (Alternative single
  commit rejected: unreviewable at 200+ lines across 57 files.)
- Python gate deleted after Swift port proved itself (identical
  inventory output); no two sources of truth.
- No commit of HANDOFF files, ever. Nothing to commit now: tree
  matches HEAD except untracked HANDOFFs.

## 11. Where to look (only what matters)

- Enforcement point: `Package.swift` `coreSettings` —
  `.treatWarning("PerformanceHints", as: .error)` next to the
  `EmbeddedRestrictions` one.
- Canonical threaded-through example: `ByteSpan.withUnsafeBufferPointer`
  (`<R, E: Error>`, `throws(E)`, `rethrows` kept).
- Canonical accept: `File.withLock` (own errors) and
  `ReactorDriver` waker tables (existential by necessity).
- The one behavioral test change:
  `Tests/Core/ErrorHandling/OutcomeUnitTests.swift`
  (`is ParseFault` → `== .missingSemicolon`).
- Gate: `Scripts/Downstream.swift` (task-group + `SlotPool`
  bounded parallelism, `.env`-driven), `just downstream`,
  `Scripts/.env` (real config, gitignored),
  `Scripts/.env.example` (placeholders).
- Repro commands: full flagged build
  `touch Sources -R... ` — precisely:
  `find Sources Tests -name '*.swift' -exec touch {} + && swift build`
  (exit 0 = clean); downstream gate `just downstream`
  (build+test each listed repo); Linux via
  `Scripts/Remote.swift` verbs (`check/sync/build/test`, then
  `wipe --force`); box credentials live in `Scripts/.env`,
  never in chat or code.

## 12. More to explore (only actually-considered items, ranked)

1. File the Swift type-checker crash (reproducer in §6) — only
   item that could unblock Dugite without a rewrite.
2. Minimal Dugite-split repro to bisect when the ambiguity
   appeared (older toolchain?) — cheap, upstream-useful.
3. Builder-vs-Foundation render differential (last untested URL
   surface).
4. `NO_COLOR`/`TERM=dumb` resolver per no-color.org rules.
5. Item-4 cuts when the user approves (zero-caller list in §2).
6. `host()` single-lock simplification (annotated-closure form
   verified compiling; cosmetic).

## 13. Wishlist

- A `just downstream` CI mode that reports per-repo timing (the
  batch logs interleave; per-repo durations would expose the
  long pole — likely Aside's tests). Would have saved manual
  `ps`-watching. (real need, hit twice)
- `swift build` gaining a `--force-rebuild --as-warnings` style
  flag combo so inventory builds don't require temp
  `Package.swift` edits. (real need, hit once)
- An upstream table of which stdlib APIs are (un)typed-throws
  (`Task.sleep`!). Would have saved the Clock.sleep round-trip.
  (real need, hit once)

## 14. Open questions (for the user; my default in brackets)

- Dugite: report upstream as toolchain bug, or leave entirely to
  its owner? [Report it — you have the reproducer; it's cheap and
  the crash is unambiguous.]
- Aside: same question, though theirs is a plain stale test, no
  compiler involvement. [Tell them; one-line fix on their side.]
- Should `just downstream` become a scheduled job (nightly cron)?
  The tool supports it as-is (`--timeout`, exit codes 0/1/2).
  [Yes — that's what the exit-code contract is for.]
- Anything to do about the 4 known pre-existing test issues?
  [No — out of scope this round; they predate it.]
