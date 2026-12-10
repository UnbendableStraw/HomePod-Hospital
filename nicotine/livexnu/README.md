# Nicotine, live-XNU variant (`livexnu/`)

Linux for the 1st-gen HomePod (A8 / T7000, b238a), **started out of a running XNU** and coexisting
with XNU's EL3 monitor. This is a separate kernel from the tethered Nicotine in `../` — the two are
kept apart on purpose:

| | tethered Nicotine (`../`, `../kernel/`) | live-XNU Nicotine (this folder) |
|---|---|---|
| How Linux starts | iBoot loads m1n1 + Linux in place of the restore kernel (checkm8 tether, via the app) | XNU boots first; a loader running inside it parks the second core and hands the CPU to m1n1 → Linux |
| XNU's EL3 monitor (KPP) | never armed | **armed for the whole Linux session** — the kernel has to satisfy it |
| Kernel | `../kernel/linux-homepod.patch` + `../kernel/config` (48-bit VA) | the same base and patch **plus** `0001-homepod-kpp.patch` and `config.fragment` (39-bit VA) |
| Image | `../prebuilt/Image.gz` | raw `Image` (not gzip), built by `build.sh` |
| Status | the shipping payload | research: works tethered (2026-12-09); no hostless entry yet |

Nothing in this folder is used by `scripts/build-app.sh` or the payload builder.

## Files

- `0001-homepod-kpp.patch` — applied after `../kernel/linux-homepod.patch`. New
  `arch/arm64/kernel/kpp.c`, `kpp_shim.S`, `include/asm/kpp.h`; small changes to `proc.S`,
  `context.c`, `fpsimd.c`, `setup.c`, `cpufeature.c`. GPL-2.0, like the kernel.
- `config.fragment` — `CONFIG_ARM64_VA_BITS_39=y` on top of `../kernel/config`. Required (below).
- `build.sh` — fetches the base commit, applies both patches, builds, checks. Linux host; on a Mac,
  an OrbStack Ubuntu machine: `orb -m kbuild bash .../nicotine/livexnu/build.sh NAME`.
- `check_image.py` — lists every `CPACR_EL1` access and `TTBR1_EL1` write in an Image by symbol;
  `build.sh` refuses an Image with a CPACR access outside the shim.
- `bootargs-b238a-13.4.8-ramdisk.txt` — the command line that works on the bench (see "Values").

## What KPP requires, and how the patch meets it

KPP (`kpp-13.4.8-b238`) traps every `CPACR_EL1` access to EL3. Measured from its code (research log
`new comms.md`, C-R644–C-R655):

1. **Only `msr cpacr_el1, x0` is accepted.** Any read, or any other register, sets a sticky
   "punished" flag. → No CPACR access anywhere but the shim; no read-modify-write; `__cpu_setup`
   no longer zeroes CPACR.
2. **An accepted write unlocks FP until the next IRQ**, whose EL3 handler relocks it (EL0 FP traps
   again) **and records the current `TTBR1_EL1`**. → `do_fpsimd_acc` re-enables FP through the shim
   instead of `BUG()`; at ~400 interrupts/s that is hundreds of shim calls per second under FP load.
3. **On some traps it checks `SCTLR_EL1`, `TCR_EL1`, `VBAR_EL1` against XNU's locked values, and
   `TTBR1_EL1` against both the recorded value and XNU's.** → Linux runs on **XNU's TTBR1 value for
   good**: its kernel root table *is* the page XNU's TTBR1 points at (XNU's slots kept, Linux's
   added; `kpp_drop=` hands over a slot both want). `TCR.A1 = 0` with ASIDs in TTBR0, so nothing
   writes TTBR1 again; KPTI off. The shim shows XNU's SCTLR/TCR/VBAR for the one trapping
   instruction, from an identity map valid under both TCRs.
4. **It walks XNU's kernel page tables** from that root and **hashes XNU's kernel pages**. → XNU's
   kernelcache stays out of Linux's memory (the loader starts Linux's memory above it) and
   `kpp_keep=` reserves XNU's page-table pages.
5. **Its hashing uses NEON and does not preserve the lower ELs' SIMD registers.** → The shim saves
   and restores v0–v31, FPSR and FPCR around the trap. (Without this, FP-heavy code computes wrong
   answers — measured.)
6. **39-bit VA is required**, not cosmetic: with 48-bit VA Linux reads the shared root page as an L0
   table while XNU (38-bit) reads it as L1, so Linux sees XNU's slots one level off — leaf entries for
   XNU's device mappings look like table pointers — which produced an L2C SError in PCIe space. With
   39-bit both read it as L1. MAIR index 1 is set to Normal non-cacheable to match XNU's use of it.

Without `kpp=` on the command line none of the takeover happens and the CPACR write is the bare
x0 form — useful as a control (it boots, then is punished at the first register check).

## Command line

```
kpp=<sctlr>,<tcr>,<ttbr1>,<vbar>   XNU's EL1 values, hex (from the loader or a probe)
kpp_keep=<pa>+<len>[,...]          XNU page-table pages to leave alone, hex
kpp_drop=<slot>[,...]              XNU root slots Linux may take (slot 0 = Linux's linear map)
```
plus `nokaslr arm64.nokpti`. `/sys/module/homepod_kpp/parameters/cpacr_writes` counts shim calls.

## Values (bench, 2026-12-09)

Measured on audioOS 13.4.8's **SSH-ramdisk** kernel on one pod (probe `mmregs`, job 2177):
SCTLR `34d4593d`, TCR `22a51a251a`, TTBR1 `812dfd000`, VBAR `ffffffe000000000`; XNU's bootstrap
page tables `0x812dfd000..0x812e39fff`; XNU uses root slots 0, 0x80, 0xc0–0xef. **These are not
universal**: another XNU build, or the installed audioOS kernel rather than the ramdisk's, needs them
measured again (the plan is for the loader to read them itself just before the hand-off).

## Result

Job 2188 (kernel `#5`): busybox shell, USB ACM + NCM (`telnet 172.16.42.1`), interrupts flowing at
~400/s, and three 20-million-iteration floating-point runs all exact, across **21,665** monitor
round trips with no punishment. Stable when left up.

## Not in this folder

The loader side — the program that runs inside XNU, parks the other core and stages m1n1 + DTB +
initramfs + this Image (`boot3`), the m1n1 build it hands off to, and the bench job recipe — lives in
the research tree (`homepod/multipod/route2/`, `runner/staged/k5kpp.job`). It is bench tooling that
depends on kernel read/write primitives, not part of the redistributable kit.
