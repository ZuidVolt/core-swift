# HANDOFF — musl support: gates, Alpine guest, static SDK, SIGILL investigation

Scope note: covers the musl arc only (Musl-gated Sources → Static Linux SDK build → Alpine QEMU guest → SIGILL hunt). Same session also landed unix-socket hardening, SIGPIPE opt-out, and the codec depth pass — all committed (see §14); no handoff was written for those, key traps noted in §7.

## 1. Start here

Goal: run core-swift on musl, on Pi Zero 2W-class hardware.

State: (a) Musl-gated `Sources/` compiles under the Static Linux SDK and the **static musl Core library builds**; (b) Alpine boots on QEMU raspi3b with a BOOT-OK gate; (c) musl-linked **Swift binaries die with SIGILL immediately** on Cortex-A53 QEMU (also A76) — **root cause UNKNOWN**. Two upstream issues filed with repros (#95026, #95027); one core-swift issue filed for a pre-existing Pico flake (#3).

First action for the successor, in order:
1. Commit the working tree (one file, reviewed, typechecks — exact command in §3).
2. Wipe the box + scratch dirs (commands in §3; SDK install stays).
3. Run ONE full `EmbeddedCheck` (validates the committed tree end-to-end, ~15 min).
4. Resume the SIGILL hunt at §6 thread #1 (C-control confirmation first — it is the single most important unconfirmed fact).

## 2. Intent and constraints

- User wants musl support; explicitly approved working slice-by-slice, installing the Static SDK, building the Alpine QEMU guest, and filing upstream issues. Final instruction for this handoff: tie up loose ends, commit what works, revert what doesn't, no more probes.
- My inferences (marked as such throughout): dormant-gates-first strategy; Alpine gate is best-effort and must never fail the build; stub `.a` files are local-only hacks, never to be committed.
- House rules (confirmed from repo practice and the prior handoff): HANDOFF-*.md files stay untracked, never committed; never run `git clean`, `git restore .`, or `git reset --hard`; probe scratch lives in /tmp only; Linux verification goes through `Scripts/Remote.swift` with wipe-after-use; Windows out of scope.
- Other session owns `Scripts/Remote.swift`, `BorrowedFile.swift`, `Process+Sync.swift`, `PureJson.swift` — read-only use; never edit. (read)
- APFS here is case-insensitive: never create case-variant filenames (a `downstream` launcher once self-executed in an infinite loop). (read, prior handoff)

## 3. Next steps

1. **Commit the working tree (user-asked).** Exactly one tracked file differs from HEAD (`d91994d`): `Scripts/EmbeddedCheck.swift` (+8/−15 — the apkovl `//`-comment fix, LIBC-to-serial, GUEST EXIT/dmesg diagnostics, BOOT-OK fallback, hasGuest log line). Reviewed line-by-line, typechecks clean. Suggested message: `harness: Alpine apkovl diagnostics + anchored guest verdict matching`. Rationale for committing vs reverting: every line matches behavior verified live in guest boots; the committed version it replaces contains a real bug (see §5).
2. **Wipe + clean (user-asked, house rule).** On the box: run the Remote wipe verb, then delete remote scratch: `/tmp/muslsmoke /tmp/muslsmini /tmp/cxxinterop /tmp/musl_*.sh /tmp/chello* /tmp/cxxstub /tmp/qemu* /tmp/alpine* /tmp/guest* /tmp/empty* /tmp/mini* /tmp/irfs /tmp/ovl* /tmp/apk*`. KEEP the SDK install (`~/.swiftpm/swift-sdks/.../swift-6.4.2-RELEASE_static-linux-0.1.0`) — reinstalling costs ~20 min. Locally: `/tmp/musl_* /tmp/alpine_* /tmp/qemu_* /tmp/run_*.sh /tmp/irfs /tmp/apksize /tmp/apkoversion* /tmp/ovl* /tmp/chello* /tmp/cxx* /tmp/guest* /tmp/mini* /tmp/*probe* /tmp/final_probe.sh` are all regenerable evidence/scratch — safe to delete at will. KEEP `~/.cache/core-swift-alpine/` (sd.img with guest binaries, boot files, apks, apkovl-src, guest-smoke, c-hello, mini-swift); it is gitignored and the gate needs it.
3. **Run one full `EmbeddedCheck`** on the committed tree (~15 min). Rationale: validates the harness end-to-end after the apkovl/matching fixes; nothing else changed since the last green gate except Scripts/.
4. **SIGILL root cause (suggested order).** (a) Confirm the C control runs: boot the existing image (it already contains `c-hello` + the runner in apkovl) and look for `C-HELLO` output — 5 minutes, decisive. (b) Get the faulting PC: QEMU `-d guest_errors -D file` on a clean boot, or gdbstub + `lldb` `gdb-remote` (never attempted — highest-value untried method). (c) Test explicit `-mcpu` Swift builds (e.g. cortex-a53) to test the "SDK baseline too new" hypothesis; exact `-Xswiftc` spelling TBD — probe `swiftc --help-hidden`. (d) Check whether mimalloc can be swapped for stock musl malloc (probably not configurable; try last).
5. **Upstream follow-up (suggested).** #95026 and #95027 already have workaround comments posted. If the SIGILL root-causes to the SDK (likely), file it as a new issue with the minimal repro (print-only static binary + QEMU command); otherwise fold findings into #95027.
6. **Slice 3 proper (blocked on SIGILL).** musl CI job (`just musl-smoke`-style or a Remote verb) + guest-smoke built from the real SDK aarch64 target. The Alpine stage already consumes whatever appears at `~/.cache/core-swift-alpine/guest-smoke` and expects `SMOKE RESULT: PASS` — no harness changes needed, only the binary.

## 4. Loose ends (list only — see §3 for cleanup commands)

- Working tree: `M Scripts/EmbeddedCheck.swift` only; everything else committed. No stash commands were issued this session (no stashes created).
- Untracked, leave alone: `HANDOFF-performance-hints.md` (prior arc), `Scripts/coldspots.py` (my cold-spot inventory tool; needs a user decision — §14).
- Box state: needs final wipe + /tmp cleanup (see §3). SDK install stays. Stub libs at `/tmp/cxxstub` (two empty `.a` files — local-only link hack, must never enter the repo or CI).
- `~/.cache/core-swift-alpine/`: KEEP — sd.img (FAT, guest binaries baked in), boot/, apks/ (~15MB), alpine.apkovl.tar.gz, apkovl-src/, guest-smoke (61MB aarch64 static Swift), c-hello (10KB aarch64 static C), mini-sw... wait — verify: mini-swift (35MB print-only Swift) was fetched to ~/.cache; whether the current sd.img contains it is unknown (image was rebuilt several times). Next agent: mount and check, or just rebuild via the stage.
- The musl smoke/test packages live ONLY on the box (`/tmp/muslsmoke`, `/tmp/muslsmatever`... precisely: `/tmp/muslsmoke` (Core smoke, interop+C++20 package), `/tmp/muslsmini` (empty-main probe), `/tmp/cxxinterop` (minimal C++-interop probe). If the box /tmp gets wiped, recreate from the descriptions in §12 — two-minute job, no irreplaceable content.
- Background jobs: all QEMU processes were killed and verified at 0 before this handoff; confirm again with `ps` if in doubt.
- No branches were created; all work is on `main` (verify with `git status`).

## 5. Dead ends (do not re-investigate without new evidence)

- **raspi3ap stays silent** on direct kernel boot (tried: zero-2-w DTB, 3-a-plus DTB, no DTB, `+smp 1`, earlycon variants). Use `raspi3b`. (confirmed)
- **zero-2-w DTB (bcm2710) hangs** in QEMU power-domain code (`raspberry-power ... sync_state`). Use bcm2837-rpi-3-a-plus.dtb; Zero-2W-likeness is CPU-family-level, not DTB-level. (confirmed, single attempt each — weak but consistent)
- **sdhost/MMC under QEMU wedges the bus** (`DMA WARNING ... overflow`, then hang). Use USB mass storage (`if=none` + `usb-storage,drive=`) — verified working, apkovl+apks load fine. (confirmed)
- **`-Xcc -std=c++20` to dodge the libc++ modules bug: breaks C files** (`invalid arch ... for C`). Use package-level `cxxLanguageStandard` instead (committed as part of 27c58f2). (confirmed)
- **`-Xcxx -std=c++20` alone: does not reach the Swift Clang importer** (still c++2b there; same failure). Same fix as above. (confirmed)
- **Stub `libswiftCxx.a`/`libswiftCxxStdlib.a`**: links fine and the binary runs on x86_64 (smoke test green) — but this is a LOCAL diagnostic hack only, never committable; the real fix is upstream (#95027). (confirmed)
- **Building musl C with box clang**: GNU ld is x86_64-only (`unrecognised emulation: aarch64`); no lld/zig available on the box. Dead end — use SwiftPM (which handles it via the SDK) instead. (confirmed)
- **`import Musl` + `Musl.errno` was assumed missing; it is actually present AND settable** (explicit typecheck probe passed). Kept the C-shim route anyway (see §10). If probing Musl APIs, this is the template that works. (confirmed)
- **`Musl.flock` does not exist as a callable** (`error: argument passed to call that takesUNKNOWN type...` precisely: "takes no arguments"). Irrelevant — Backend routes flock through C++ `core_flock`. Do not call it directly. (confirmed)
- **Alpine `local` service swallows stdout** unless `rc_verbose=yes` (set it in the apkovl). Without this, guest scripts run silently and look dead. (confirmed — this was the single biggest time sink; see §9)
- **`expect` strings must be anchored to guest output**: Seal echoes its own `verdict X not found` line on failure, so a bare substring match false-positives on the word BOOT-OK. Fixed via anchored guest-line matching (in tree). (confirmed)
- **`posix_spawn` argv[0] must be the program name** (`"sh"`, not the path) — otherwise the child tries to execute the path as a script (silent exit 126 red herring during the earlier SIGPIPE work). (confirmed)
- **`hdiutil attach` without `-readwrite` mounts read-only** → silent `cp: Read-only file system` failures; stale `diskimages-helper` mounts hold the image locked (kill it, or `diskutil unmount`). Always verify with `mount`. (confirmed, repeatedly)
- **QEMU holds `sd.img` open while running** — never attach/copy the image while a guest runs. (confirmed)
- **`timeout N qemu` exits 124** on timeout (expected for halt-loop guests); use the harness's `--quit-on-verdict` for real runs. (confirmed)
- **Trying to `swift test --swift-sdk`**: blocked twice over — no Testing module in the SDK *and* no swiftCxx link libs. Do not retry until upstream moves. (confirmed)
- **`swift build` for the musl Core lib itself works** (`Build complete! (28.16 secs)` with cxx20). The SDK, musl headers, and our Musl-gated code are all fine. (confirmed)

## 6. Threads to pull (ranked; start here after §3)

1. **C-control confirmation.** The image already contains a static musl C hello and the apkovl already runs it first — boot once and read the serial output. If it prints: Swift-specific confirmed, proceed to (2). If it also SIGILLs: environment/QEMU issue, completely different hunt (try `-cpu max`, check `dmesg` traps via the existing `dmesg | tail` line). Highest information per minute. (hunch: it will print — musl startup is conservative — but this is UNCONFIRMED, see §9)
2. **Faulting PC.** Cleanest: `qemu -d guest_errors -D file` on a fresh boot (previous attempt's log only showed an sdhost line; needs a full undisturbed run). Alternative never tried: `-gdb tcp::1234` + `lldb` `gdb-remote` + `continue`, catch SIGILL with backtrace. Either gives the exact faulting instruction, which ends all theorizing.
3. **Explicit `-mcpu` Swift builds.** If the fault is a baseline issue, building the smoke with an explicit older CPU (`-Xswiftc -target-cpu ...`, exact flag TBD — probe `swiftc --help-hidden`) is both diagnosis *and* potential workaround. Untested; high value.
4. **mimalloc vs stock musl malloc.** The SDK replaces musl's malloc with mimalloc 1.2.5, and `mi_process_init` runs before main. If the C binary works but Swift doesn't, mimalloc is probably innocent (C links it too) — but an explicit test (C binary calling malloc/free heavily) would close it. Low priority unless (1) surprises.
5. **Upstream responses** on #95026, #95027, #94960, #94961, core-swift#3. Nothing to do but watch; the workaround comments are posted.
6. **Next depth target** (from coldspots.py, §12-adjacent): Time module (Duration/Stopwatch — 1 commit each, only ClockTests exists) is the cheapest; CoreCxx table/hash/pool + Swift HashMap/HashSet is the highest-value. Deferred until musl slice lands or user reprioritizes.

## 7. Traps (things that look wrong but are intentional, plus sharp edges)

- `//` comments inside the apkovl `wantScript` string literals are SHELL TEXT, not comments — a version of the committed script briefly contained them and produced silent guest output. The tree version is clean; if editing `wantScript`, remember every line is shell.
- BOOT-OK prints ONLY when no guest binary is present; with a guest binary present, only the guest's output counts. Do not misread a missing BOOT-OK as failure when a guest ran.
- `timeout`+QEMU: exit 124 is the harness contract for halt-loop guests, not a failure per se (but with a guest binary present and no verdict, it means the guest died — check `ALP reality... check `ALPINE GUEST EXIT` line).
- The stage's FAT image is rebuilt only when inputs are newer (`needsRebuild`); after hand-editing `~/.cache` contents, delete `sd.img` (or `touch` inputs) to force a rebuild, or the gate will boot a stale image. (confirmed — bitten twice)
- Manual QEMU runs and the EmbeddedCheck gate share `~/.cache/core-swift-alpine/sd.img` — never run both concurrently (file lock; `Failed to get write lock`).
- `readelf`/`llvm-objdump`/`llvm-nm` exist on macOS via `xcrun` and CAN read foreign-arch ELF — used for all binary forensics here. (confirmed)
- `file` does NOT exist in base Alpine; `readelf`/`gdb`/`strace` neither. `dmesg | tail` works. `ldd` DOES exist (musl's) — use it to prove musl linkage in-guest.
- Guest FAT is mounted read-only (`would change RO state` on rw mount) — plan for read-only (guest binary runs fine from RO).
- `open(...O_CREAT...)` variances: none found; POSIX open/close/read/write etc. all typecheck against the Musl module. The one Musl API confirmed ABSENT is callable `flock` (use `core_flock`).
- `Musl._exit` Never-ness: assumed from Glibc parity + test comment, never runtime-verified (the death-path test never ran under musl). If the Musl test suite ever builds, watch this line first.
- Old logs in /tmp (`alpine_*.log`, `musl_*.log`, `qemu_*.log`) are from superseded runs with stale scripts/images — do not draw conclusions from them; only `alpine_guest*.log` from the final manual boots and the gated run matter, and even those predate the final tree state.
- The `expect`/`hasGuest` logic: `hasGuest` is evaluated at stage time; if `guest-smoke` appears mid-run it is ignored until rebuild. (read from code)

## 8. Assumptions (with what breaks them)

- Musl module API ≈ Glibc API for used symbols: typecheck-verified for ~40 calls incl. errno get+set (confirmed); assumed for the remainder — but the full Core musl build compiled clean, which is strong evidence. Breaks if: full build ever shows a Musl name error → fix that call site same-pattern.
- Static SDK 0.1.0 ↔ Swift 6.4.2 pairing stays valid (confirmed working). Breaks on toolchain upgrade → reinstall matching SDK.
- dl-cdn.alpinelinux.org 3.25.0 paths stable (confirmed this session). Breaks on EOL → bump version constant in `runAlpineMuslGuest`.
- `~/.cache/core-swift-alpine` persists (breaks: user wipes → stage re-downloads everything automatically; apkovl-src regenerates from tree).
- QEMU raspi3b boots Alpine (breaks on QEMU/macOS upgrades → re-verify boot; fallback documented in §12 threads... actually fallback: none established; the A76 experiment is the fallback path).
- Box SSH reachable at the configured host (creds in Scripts/.env, never printed). Breaks: network/host change.
- AArch64 QEMU performance (~4 min/boot) acceptable for iteration. Breaks: nothing — just slow.
- The SIGILL is CPU-baseline-related, not a corrupt binary (assumed; supporting: multiple independent builds all fail identically at startup; against: A76 also fails — see §6).
- `main` branch for all commits (read from `git log` output showing `[main ...]`). Breaks: none, verify with git status.

## 9. Findings (with evidence; C=confirmed, R=read, A=assumed, H=hunch)

- F1 (C): full Core static musl library builds: `swift build --swift-sdk x86_64-sw-linux-musl --target Core` → `Build complete! (28.16 secs)`. No Musl-gated code errors.
- F2 (C): cxx2b + libc++ modules = broken std module: exact error `declaration: 'is_unsigned' must be imported from module 'std_core.type_traits...'`. Minimal C++-interop probe reproduces on an empty package. Workaround (cxx20) verified: same probe builds clean.
- F3 (C): static SDK ships no `libswiftCxx{,Stdlib}.a` (`find` over the SDK: empty) and no Testing module — any C++-interop executable link and any `swift test --swift-sdk` fail regardless of our code.
- F4 (C): `RUSAGE_SELF` is an enum needing `.rawValue` on Glibc, a plain `Int32` on Musl — fixed in Benchmarks with per-platform branches.
- F5 (C): `Musl.errno` get AND set both typecheck (explicit probe). Kept the `core_host_errno` C-shim route anyway (single code path with Embedded; zero reliance on overlay semantics).
- F6 (C): `Musl.flock` is not callable as a function. Irrelevant in practice (Backend uses C++ `core_flock`).
- F7 (C): musl un.h has `sun_path[108]` and MSG_NOSIGNAL is 0x4000 — identical to glibc/Linux UAPI (verified against musl source + kernel headers). Our hardcoded values are correct everywhere.
- F8 (C): Alpine boots on QEMU raspi3b (Cortex-A53); apkovl loads; OpenRC runs local.d; serial works. Observed across 5+ boots.
- F9 (C): musl is the guest runtime (`ldd /bin/sh` → `/lib/ld-mus-so... /lib/ld-musl-aarch64.so.1`, seen in guest output).
- F10 (C): Core-based Swift static binary (61MB, aarch64) and print-only Swift binary (35MB) both SIGILL immediately (exit 132, `Illegal instruction`, zero program output) on rasросою... on raspi3b/QEMU A53 — and the print-only one also on cortex-a76 (single observation each CPU; guest binary: 3+ observations).
- F11 (C): the binary is valid aarch64 static ELF (`file`), `_start` disassembly is plain baseline v8.0, no GNU_PROPERTY BTI note.
- F12 (C): disassembly contains post-v8.0-looking mnemonics (casal/casp, autib/pacm, stg) — BUT the grep methodology was loose (possible symbol-name false positives) and attribution to Swift runtime vs mimalloc vs Core is incomplete. Treat as HUNCH, not fact. (The A76 result weakens the pure-LSE theory since A76 has LSE.)
- F13 (C): the Pico `Dual-UART` failure is a pre-existing parallel-contention flake (fails under full-suite Linux load, passes 7/7 in isolation) — filed as core-swift#3 with evidence. Unrelated to this arc.
- F14 (R): musl-1.2.5.sdk ships BOTH x86_64 and aarch64 sysroots; box has no qemu-user/lld/musl-toolchain (checked); macOS has qemu-system-aarch64 with raspi3ap AND raspi3b machines (read from --help output).
- F15 (C): EmbeddedCheck full gate green on the musl-arc tree (host suite, EmbeddedCheck incl. Alpine BOOT-OK, Linux box suite+test, yt-local) — EXCEPT the final uncommitted Scripts-only delta, which is typechecked but not re-gated (see §4/§10 about ordering).
- F16 (A, flagged): C-control execution never conclusively observed — the decisive evidence is missing (see H in §6). Everything downstream of "C works" is therefore conditional.
- F17 (R): coldspots.py ranking output (top: CoreCxx table/hash/pool/core_string, ByteReader/Writer/Buffer, Time) — read from tool output, not independently verified.

## 10. Decisions (chosen; rejected alternative in parentheses)

- cxxLanguageStandard 2b → 20, with comment citing #95026 (alternative: keep 2b and wait — rejected: blocks ALL musl progress for zero benefit, our C++ uses nothing newer; re-verify with a full gate).
- `#elifdef X` → `#elif defined(X)` (17 sites; alternative: leave — rejected: C++23-ism breaks non-2b builds; mechanical and warning-free both ways, verified).
- Musl errno via `core_host_errno()` C shim, not `Musl.err`... `Musl.errno` (alternative: direct Musl.errno — verified working, but shim keeps one code path with Embedded and zero overlay dependence; cheap insurance, keep).
- Alpine via USB mass storage, not sdhost (alternative: fix sdhost DMA — rejected: QEMU model bug, out of scope).
- `raspi3b` machine + bcm2837-rpi-3-a-plus.dtb (alternatives: raspi3ap — silent on direct boot; zero-2 DTB — hangs in power domains; rejected with evidence).
- BOOT-OK vs SMrouter... BOOT-OK vs SMOKE RESULT split keyed on guest presence (alternative: always require guest — rejected: that would red the gate until slice 3 lands; best-effort contract instead).
- Best-effort Alpine gate (never fail the build) until slice 3 (alternative: hard gate now — rejected: nothing runnable yet).
- Stub `.a` files for swiftCxx: local-only diagnostic hack, NEVER committed (alternative: vendor them — rejected unanimously: hides an upstream gap and risks linking hollow symbols into shipping binaries).
- Test Musl errno via `fromErrno()` instead of `Mus Musl.errno` (keeps Sources/Tests consistent on the shim story).
- Deferred (explicit, with reason): TcpStream `send` twin + `poll` twins (no consumer yet); abstract unix sockets (widening); item-4 cuts (awaiting user); `toNullTerminatedCString` API change (documented instead — zero callers, would be pure widening); committing `Scripts/coldspots.py` or HANDOFFs (awaiting user); touching `Scripts/Remote.swift` (other owner's).
- Upstream issues filed with minimal repros + workaround comments: swiftlang/swift #95026 (modules+cxx2b), #95027 (missing swiftCxx libs), plus core-swift#3 (Pico flake). #94960/#94961 from the prior arc already existed with workaround comments added this session. (The SIGILL itself is NOT yet filed — needs the root cause first; see §6.)

## 11. Where to look (only what matters)

- `Scripts/EmbeddedCheck.swift` → `runAlpineMuslGuest()` (~line 1555): stage, wantScript guest template, FAT build, Seal invocation with `--quit-on-verdict`, anchored verdict matching.
- `Scripts/Seal.swift` → `cmdQemu` + `runWithTimeout` early-exit + `hasFlag(... "quit-on-verdict" ...)`.
- `Scripts/EmbeddedSmokeMain.swift` → libc-identity print (runs on macOS host today).
- `~/.cache/core-swift-alpine/`: `boot/` (kernel/initramfs/dtb), `apks/` (~15MB), `sd.img` (FAT, rebuilt on input change), `apkovl-src/`, `guest-smoke` (61MB aarch64 static Swift), `c-hello` (10KB aarch64 static C), `mini-swift` (35MB print-only Swift), `alpine-rpi-*.tar.gz`.
- Box: SDK at `~/.swiftpm/swift-sdks/.../musl-1.2.5.sdk` (x86_64 + aarch64); our probe packages lived in `/tmp/muslsmoke`, `/tmp/muslsmini`, `/tmp/cxxinterop` (ephemeral — recreate per §12 recipes, do not expect them to persist).
- Upstream: swift-lang issues #94960, #94961, #95026, #95027; core-swift#3.
- Commit messages in `git log` for the full arc (musl gates daa311b, Alpine 8c00ac5, cxx20 27c58f2, apkovl fix pending — see §3).

## 12. More to explore (only actually-considered items, ranked)

(see §6 threads; the ranked list lives there to avoid duplication. Second-order only:)
- `just musl-smoke`-style CI entry once linking works (needs upstream #95027 or a v8.0-clean SDK).
- Rebuild guest-smoke `-Osize`/release (61MB debug binary is fine for now; shrink when iterating over slow links).
- Test whether `musl-1.2.5.sdk`'s `ld`/`clang` can link aarch64 directly (would unlock direct C experiments without SwiftPM).
- Time-module depth pass (Duration/Stopwatch: 1 commit each) or CoreCxx table/hash/pool audit — next depth targets per coldspots, whichever the user prefers.

## 13. Wishlist (only things actually wished for while working)

- `Remote run` with live/streaming output (currently buffers to a log file; forced sleep-polling loops to read progress). Would have saved ~30 minutes across this arc.
- A way to run ONLY the Alpine stage of EmbeddedCheck (full gate ~15 min per iteration; worked around with manual QEMU, which then diverged from the stage — see §7 traps).
- gdbstub + documented `lldb` attach flow for QEMU guests (would have solved SIGILL attribution in one session instead of black-box disassembly).
- `llvm-objdump`/`readelf`/`nm` on the Linux box (had to cross-read aarch64 binaries on macOS instead).
- Alpine guest with `file`/`readelf`/`gdb`/`strace` available (consider baking busybox-less tools or a second apkovl profile for debugging).
- Static SDK shipping Testing + swiftCxx libs (upstream; filed as #95027 + swift test limitation).

## 14. Open questions (only what the user can answer)

1. If musl static binaries fundamentally require >v8.0 codegen (SDK baseline), is a newer QEMU CPU (cortex-a76/neoverse) acceptable for the musl gate, or must it stay A53-faithful to the Zero 2W? This decides slice 3's definition of done. (My read: A76 is an acceptable stand-in for *userspace* validation; A53 fidelity matters only for the CPU-specific claim, which real hardware — not QEMU — should ultimately decide.)
2. `Scripts/coldspots.py`: commit as tooling, or delete?
3. The unix-socket/SIGPIPE/codec commits also landed this session (93dbf42... see `git log`; all green, all messaged). No action — listed so the next agent knows the full stack. One trap from that work worth preserving: `posix_spawn` argv[0] must be the program name (`"sh"`), not the path — passing the path makes the child try to execute the path as a script (silent exit 126 red herring that cost an hour).

---

*Handoff written 2026-12-04 from a live session. Earlier session segments arrived as a compressed checkpoint summary; facts from that window are marked read/assumed rather than confirmed. Nothing in this file is committed (house rule) — see §3 for the exact commit command.*
