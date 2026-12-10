#!/usr/bin/env python3
"""List every CPACR_EL1 access and every TTBR1_EL1 write in a raw arm64 Image, by symbol.
KPP (XNU's EL3 monitor) punishes any CPACR access except `msr cpacr_el1, x0`, and needs
TTBR1_EL1 to keep XNU's value once kpp_takeover() has run."""
import bisect, struct, sys
img = open(sys.argv[1], "rb").read()
syms = []
for line in open(sys.argv[2]):
    p = line.split()
    if len(p) == 3 and p[1] in "tTwW":
        syms.append((int(p[0], 16), p[2]))
syms.sort(); addrs = [a for a, _ in syms]
text = [a for a, n in syms if n == "_text"]
base = text[0] if text else 0xffff800080000000
def name(off):
    i = bisect.bisect_right(addrs, base + off) - 1
    return "%s+%#x" % (syms[i][1], base + off - syms[i][0]) if i >= 0 else "?"
magic = struct.unpack_from("<I", img, 0x38)[0]
isz = struct.unpack_from("<Q", img, 0x10)[0]
print("Image %d bytes, magic %#x %s, image_size %#x" % (len(img), magic, "OK" if magic == 0x644d5241 else "BAD", isz))
n = len(img) // 4
w = struct.unpack("<%dI" % n, img[:n * 4])
bad = 0
OK_CPACR = ("__kpp_shim_idmap", "kpp_fpsimd_enable")
EL2_ONLY = ("__finalise_el2", "init_el2", "cpu_do_suspend", "cpu_do_resume", "__cpu_suspend", "el2_setup")
for i, x in enumerate(w):
    m = x & 0xffffffe0
    if m in (0xd5381040, 0xd5181040, 0xd53d1040, 0xd51d1040):
        what = ("mrs" if x & 0x200000 else "msr") + " cpacr r%d" % (x & 31)
        nm = name(i * 4)
        good = (x == 0xd5181040 and nm.startswith(OK_CPACR)) or nm.startswith(EL2_ONLY)
        bad += 0 if good else 1
        print("  CPACR %#9x %08x %-16s %-34s %s" % (i * 4, x, what, nm, "ok" if good else "<-- REVIEW"))
    if m == 0xd5182020:
        print("  TTBR1 %#9x %08x msr ttbr1 r%-6d %s" % (i * 4, x, x & 31, name(i * 4)))
print("CPACR accesses needing review: %d" % bad)
