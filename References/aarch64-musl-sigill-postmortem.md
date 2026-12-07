# Post-mortem: Swift static-musl aarch64 SIGILL before `main` on ARMv8.0 (QEMU raspi3b / Cortex-A53)

Date: 2026-12-06
Status: Root-caused to SDK-prebuilt mimalloc LSE atomics (evidence below).
Not fixable in our code. Upstream SDK issue text ready (see §7); no workaround
landed yet. Guest verdicts since 2026-12-04 were all produced on this basis.

## Summary

Every Swift static-musl aarch64 binary we link against Static SDK 0.1.0 dies
with `Illegal instruction` (exit 132) before executing a single program
instruction on ARMv8.0 CPUs without LSE (QEMU `raspi3b` / Cortex-A53 r0p3 —
the Pi Zero 2W class). A static musl C hello runs fine (exit 0) in the same
guest, same boot. The faulting instruction is `ldaddal` inside mimalloc's
`_mi_options_init`, reached during startup init before `main`. The SDK builds
mimalloc with ARMv8.1 LSE atomics unconditionally; there is no HWCAP guard on
that path (unlike compiler-rt's outline-atomics helpers, which check first
and are safe). (mimalloc ships inside the musl-1.2.5 sysroot; "1.2.5" is the
musl release, not the mimalloc version.)

## Observed evidence

- **Boots (Alpine 3.25.0 aarch64 guest, QEMU raspi3b/Cortex-A53, USB mass
  storage):** `c-hello → EXIT 0`; `mini-swift` (print-only Swift, 35 MB) →
  `Illegal instruction`, exit 132; `core-guest-smoke`/`downstream-a`
  (Core-based Swift, 49–61 MB) → exit 132. Zero program output in all Swift
  cases, across 10+ boots and three independently linked binaries.
  (`/tmp/qemu_max.log`, `/tmp/ec_a1_gate.log`, gate logs.)
- **Instruction scan (mnemonic-column only, symbol-attributed; no loose
  greps):** 949,544 insns in mini-swift; **320 LSE**, all in `mi_*` symbols
  (`mi_stats_merge_from` 65, `mi_process_init` 7, …) plus HWCAP-guarded
  compiler-rt `__aarch64_*` helpers; **MTE 1** (dead libunwind path),
  **PAC 9** (hint space, NOP without the feature — innocent), **BTI 0**,
  `_start` clean baseline v8.0, all `mrs` targets EL0-legal.
  (`/tmp/scan_mini_full.txt`, `/tmp/scan_empty.txt`, `/tmp/scan.py`.)
- **Fault PC (QEMU `-d int`, monitor-gated window around the guest deaths):**
  10 UNDEF exceptions; 8 are kernel-emulated-and-skipped PIE probes
  (ELR `0x7f…`, return = ELR+4 — unrelated userspace feature probing).
  The 2 with **no return** are the killers: `ELR=0x7673a4` (mini-swift) and
  `ELR=0xb764a8` (downstream-a, same death signature). `0x7673a4` is
  `f8e80128  ldaddal x8, x8, [x9]` = `_mi_options_init+0x18`.
  (`/tmp/qemu_int_detail.log`, 51 MB.)
- **CPU identification:** guest kernel logs `Booting Linux on physical CPU
  0x0 [0x410fd034]` = Cortex-A53 r0p3 = ARMv8.0, no LSE by definition.
  (`/tmp/qemu_max.log` head.)
- **GDB attempts (documented so nobody repeats them):** `continue` under the
  QEMU gdbstub never reports guest-internal SIGILLs — the guest kernel
  delivers SIGILL to the process itself, invisible to the stub. A hardware
  breakpoint at the suspect `casal` never hit because death occurs earlier
  (`_mi_options_init`, found only afterwards via `-d int`). GDB is the wrong
  tool for guest-internal death; `-d int` with a gated window is the right
  one. (`/tmp/lldb_brk.log`, `/tmp/gdb_hunt*.sh` — superseded.)
- **Init order (`.init_array`, 10 entries):** `init_have_lse_atomics`
  (compiler-rt HWCAP probe) runs first, then `mi_process_attach` → … The
  guarded helpers are safe; mimalloc's own init path is not.
- **Void experiments (do not cite as evidence):** `-M raspi3b -cpu max`
  is silently ignored — MIDR stays `0x410fd034`, so the run still tested
  A53. The Dec-04 cortex-a76 single observation predates this finding and
  used the same board override; treat as void.

## Environment matrix tested

| Guest CPU (actual, via MIDR) | Binary | Runtime init | Result |
|---|---|---|---|
| QEMU cortex-a53 (r0p3, v8.0, no LSE) | C static musl (10 KB) | musl startup | exit 0 |
| same | Swift print-only (35 MB) | mimalloc `_mi_options_init` | **SIGILL exit 132, PC `ldaddal`** |
| same | Swift Core-based (49–61 MB) | same | **SIGILL exit 132** |
| same (empty `main`, 35 MB) | Swift empty | same (inferred — same libs) | not booted (link-verified only) |
| QEMU `-cpu max` on raspi3b | — | — | void (board forces A53; MIDR unchanged) |
| Real Pi Zero 2W hardware | — | — | not available; predicted identical (A53, v8.0) |

Toolchain: Swift 6.4.2 + Static SDK 0.1.0 (musl 1.2.5) on CachyOS x86_64;
guest Alpine 3.25.0 aarch64; host QEMU on macOS.

## What we already ruled out

- **Our code (Core, Sources/):** the empty binary (no Core dependency beyond
  the Swift runtime) dies identically; LSE scan attributes nothing to
  Swift-runtime-named, Core-named, or musl-loader symbols.
- **Compiler-rt `__aarch64_cas*` helpers:** HWCAP-gated with LL/SC fallback;
  safe on v8.0 by construction (and empirically not the fault PC).
- **PAC / MTE / BTI / privileged registers:** hint-space NOPs, one dead-path
  `stg`, zero BTI, all `mrs` targets EL0-legal.
- **`-Xcc` / `-std` / our harness flags:** the fault is in SDK-prebuilt
  objects, unaffected by our compile flags (verified via `-std` A/B run that
  reproduced the rv64 failure identically — different issue, already fixed).
- **QEMU machine model weirdness (as cause):** the UNDEF ESR
  (`0x0/0x2000000`), the exact `ldaddal` encoding, and the v8.0 MIDR form a
  closed loop with no machine-model dependence.

## Mechanism (closed chain)

SDK links mimalloc as a `mimalloc.o` *member of musl's own `libc.a`*
(`mimalloc.o:(.text+0x6d0) in archive …/usr/lib/libc.a`, per the duplicate-
symbol diagnostics; a granular 16-member `libmimalloc.a` also ships in the
sysroot but is not what the Swift link pulls). No `--whole-archive` or
`--start-group` appears anywhere on the link, so the member must be getting
pulled by an ordinary undefined reference — which reference is still open
(see §6). Swift runtime references only plain `malloc`/`free`/`calloc`/
`realloc`/`posix_memalign`/`malloc_usable_size` (verified: zero `mi_*`
undefined refs in `libswiftCore.a`) and defines zero `mi_*` symbols —
interposition is purely link-level, via mimalloc's `alloc-override.c` unit
inside that member → the bundled mimalloc emits unconditional LSE on
AArch64 → first process allocation triggers lazy mimalloc init reaching
`_mi_options_init` → `ldaddal` → UNDEFINED on v8.0 → guest kernel SIGILL →
exit 132 before `main`. Within `libmimalloc.a` (same objects), the only
`.init_array` section lives in `prim.c.o`; `mi_process_init` itself sits in
`init.c.o`.

## Workaround options (userspace, no upstream fix)

Ranked; all uncommitted, none implemented yet:

1. **User-supplied `malloc` family (ATTEMPTED — blocked at link, two
   variants):** (a) a musl-only CoreCxx TU forwarding to musl's strong
   `__libc_*` twins; (b) a self-contained segregated-fit allocator over
   `mmap` (no musl-malloc references at all, 16-byte payloads, `atfork`
   guards). Both build clean everywhere, but every musl static link fails
   with `ld.lld: error: duplicate symbol` for the covered symbols. The
   conflicting definitions live in `mimalloc.o`, itself a *member of musl's
   own `libc.a`* (`mimalloc.o:(…) in archive …/usr/lib/libc.a`), which also
   carries an `.init_array` section. No `--whole-archive`/`--start-group`
   appears on the link, yet the member is pulled despite zero `mi_*`
   undefined refs in Swift's runtime libs and full malloc-family coverage
   by our TU; the `--reproduce` link dump shows why the naive shadow
   cannot work (single `mim Werder` member, no selectivity to exploit).
   TU kept out of the tree (it cannot link as designed).
2. **Vendor-built mimicro... (REPLACED — see 2b).**
2b. **Baseline mimalloc member swap in the SDK sysroot (CURRENT PLAN):**
   compile upstream mimalloc sources (`src/static.c` amalgamation) with
   `-march=armv8-a` (no LSE — verified no inline-asm LSE in mimalloc
   sources; all atomics are C11 lowered by the compiler), and `ar r` the
   resulting object over the SDK's `mimalloc.o` member (backed up first,
   version-pinned, checksummed). Same symbols, same behavior, no LSE.
3. **`--wrap=malloc` interposition:** elegant but likely pulls the same
   member that registers the ctor (unverified) — check before considering.
4. **Binary patching (`casal`→LL/SC):** diagnostic-only, never shippable.
5. **Document A53 exclusion / gate on LSE CPU:** interim honesty, kills the
   stated Pi Zero 2W goal — acceptable only as a stopgap with (1) in flight.
6. **QEMU `-M virt` + LSE CPU for CI:** tests the software stack, not the Pi
   CPU; needs a virt kernel+initramfs assembly (no aarch64 virt release
   image exists — netboot tarball is the only in-tree source).

## Next diagnostic step when revisiting

Two facts would close the remaining gaps: (a) the shadow-build proof —
a musl-only TU as in option 1, then `nm` (expect zero `mi_`) plus an A53
guest boot (expect program output, exit 0); if link order defeats it, fall
to option 2; (b) a clean LSE-CPU execution (proves no second LSE blocker
hides behind the first — needs the virt-kernel assembly from option 6, or
real Zero 2W hardware, which remains the ground truth).

## Reproduction appendix

```sh
# 1. On the Linux box (Swift 6.4.2 + Static SDK 0.1.0), build any Swift exe:
swift build --swift-sdk swift-6.4.2-RELEASE_static-linux-0.1.0 \
  --triple aarch64-swift-linux-musl
# 2. Confirm LSE in the binary (mnemonic column only, attributed):
llvm-objdump -d BINARY | grep -E 'casal|ldaddal' | head   # expect mi_* hits
# 3. Boot Alpine 3.25.0 aarch64 on QEMU raspi3b with the binary on USB FAT,
#    run it: expect `Illegal instruction`, exit 132, no output.
# 4. Fault PC: add `-monitor unix:/tmp/qmon,server,nowait -d int -D LOG`;
#    after userspace is up: `echo "log int" | nc -U /tmp/qmon`; after the
#    death: `log none`; the UNDEF block with no following "Exception return"
#    is the killer — ELR is the faulting PC.
```

*Handoff note: earlier session segments arrived as compressed summaries;
facts from those windows are marked read/assumed rather than confirmed
where the log trailers above do not cover them. Nothing in `References/`
is committed (house rule) — see `git status`.*
