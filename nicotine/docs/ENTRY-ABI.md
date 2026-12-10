# Stage-2 entry ABI (T7000 / B238a)

Measured 2026-11-23 by dumping and disassembling the SecureROM and three
firmware generations (iBoot-5540 / 17M61, iBoot-11881 / 22K557,
iBoot-13822 / 23J362). Not inferred, not assumed. This file is the reference;
nothing in Nicotine may contradict it.

## What this covers

The **stage-1 to stage-2** boundary: LLB (or iBSS) handing control to iBoot
(or iBEC). That is the boundary a Nicotine payload would land on if it were
ever installed in the stage-2 slot.

It does **not** cover the boundary Nicotine's shipped payload actually lands
on today: `RestoreKernelCache_m1n1-linux.img4` is loaded by stage 2 and
entered with `bootx`, one stage later. m1n1's `cur_boot_args` comes from
*that* boundary, where a boot-args pointer is passed; the measurements below
say nothing about it, and are not a reason to change m1n1's use of it. Nobody
has measured the `bootx` entry state on this board.

## The trampoline

The LLB copies a ~0x940-byte trampoline into the SRAM page at `0x1801FF000`
and enters it at `0x1801FF790`. It sets `SCTLR_EL1 = 0`, does `smc #0` to
reach EL3, sets `SCTLR_EL3 = 0`, cleans and invalidates the D-cache by
set/way, zeroes x1-x29, SP, TTBR0, VBAR, ELR and SPSR for all ELs, then
`ret`s into the image.

## Entry state

| | |
|---|---|
| `CurrentEL` | `0x0c` (EL3) |
| MMU | **off** — flat physical addressing, nothing read-only |
| `SCTLR_EL1` | `0x30d50800` (M=0, C=0, I=0) |
| `TTBR0_EL1`, `TTBR1_EL1` | `0` |
| `TCR_EL1` | `0x180000000` (reset value) |
| `VBAR_EL1` | `0` |
| `x0` | `0` |
| x1-x29 | `0` |
| `SP` | `0` — **no usable stack** |
| `ELR`, `SPSR` | `0` |
| `pc` | the image base |

**Nothing is passed across the boundary.** No structure pointer, no boot-args
block, no magic value, no version field. Stage 2 cannot learn anything about
its caller from its registers or from memory handed to it. The real
inter-stage channel is PMGR scratch, not registers.

So stage-2 code must not expect EL1 or EL2, must not expect the MMU or caches
on, must not expect a valid SP (set one up before using the stack), and must
not read a device tree, boot-args block, magic or version field out of x0.

## Link base: read it from the image

Stage 2 is position-independent and relocates itself to its link address. The
image carries that address as a literal:

| generation | offsets | observed |
|---|---|---|
| 18.3 and later (iBoot-11881, iBoot-13822) | `[0x300]` = base, `[0x308]` = base + file size | `0x870000000` (22K557, 23J362) |
| 13.4.8 (iBoot-5540) | `[0x318]` = base, `[0x320]` = base + file size | `0x830000000` (17M61) |

The base moved between generations, and the LLB's *staging* address
(`0x8_3EC00000` for 5540, `0x8_7EC00000` for 11881) is not the base. An
earlier analysis solved the base statistically from a pointer histogram and
came out 0x20000 high. Read the literal.

## Three things not to do

1. **Do not read the ROM aperture, and never read `0x200000900` in ROM
   context.** The aperture is closed before any loaded code runs
   (`[0x2_00000900] |= 1`, executed from an SRAM trampoline, then read back or
   `wfe` forever). Reading it there hangs the pod; only a power cycle recovers
   it. The production lock `[0x2_0E02A004] |= 0x80000000` is likewise set
   unconditionally after the verdict.
2. **Do not hardcode a stage-2 base.** `0x830000000`, `0x870000000` and
   anything offset from them are per-generation facts, not constants.
3. **Do not mix stages.** Ship complete, matched sets only. The ROM latches
   the verified stage-1 manifest digest into PMGR and stage 1 enforces it
   against stage 2, so a 17M61 LLB with a 22K557 stage 2 is rejected by
   hardware before our code sees the CPU. The same applies to the pair the app
   builds: iBSS and iBEC must always come from one build
   (`ReleaseIBootBuilder` stages both and installs them together for exactly
   this reason).

## Untethered boot

Closed on retail hardware: CPFM:03, intact certificate chain, digest pinning.
Nicotine stays checkm8-tethered. Do not design around a hypothetical untether.

A cold **flash** boot checks no nonce, so any complete, self-consistent signed
set boots from flash indefinitely — that is a different statement and it still
holds.
