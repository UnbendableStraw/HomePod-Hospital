#!/usr/bin/env python3
"""gen_tagtable.py - generate the iBoot release-log tag table for `ibootlog`,
by static analysis of a decrypted iBoot-family image.

    pip install capstone
    ./gen_tagtable.py /path/to/iBoot.dec /path/to/LLB.dec \
        --name iBoot-5540.140.12 --name LLB-5540.140.12 \
        --base 830000000 -o table.json

You supply the image.  Nothing Apple-made is written out: the result is a list
of (file id, source line, address, kind) tuples produced by this analysis.

Run `ibootlog --explain` for the scheme this recovers and its honest limits -
in particular, the id identifies a source FILE but the path-to-id function has
NOT been recovered, so no filename is ever produced.

Coverage on iBoot-5540.140.12 / LLB-5540.140.12 (b238a, audioOS 13.4.8):
    iBoot  88 file ids, 689 tag:line pairs, 451/479 emitter sites resolved
    LLB    57 file ids, 330 tag:line pairs, 200/212 emitter sites resolved
An unresolved emitter site is one where the file id reaches the print through
a path this scanner does not follow; it is reported, never guessed at.
"""
import sys, os, json, struct, argparse, collections
from capstone import Cs, CS_ARCH_ARM64, CS_MODE_LITTLE_ENDIAN

M64 = (1 << 64) - 1
TAGFMT_KIND = {'%llx:%d\n': 'log', '%llx:%d': 'panic'}


def sx(v, b):
    return v - (1 << b) if v & (1 << (b - 1)) else v


class Image:
    def __init__(self, path):
        self.path = path
        self.data = open(path, 'rb').read()
        self.n = len(self.data) // 4
        self.w = struct.unpack_from('<%dI' % self.n, self.data, 0)

    def cstr(self, off, maxlen=48):
        if not (0 <= off < len(self.data)):
            return None
        e = self.data.find(b'\x00', off, off + maxlen)
        if e < 0:
            return None
        try:
            return self.data[off:e].decode('ascii')
        except UnicodeDecodeError:
            return None


# --------------------------------------------------------------- raw decode
def movz(x):
    if (x & 0x7F800000) != 0x52800000: return None
    return (x >> 5) & 0xFFFF, (x >> 21) & 3, x & 31, (x >> 31) & 1
def movk(x):
    if (x & 0x7F800000) != 0x72800000: return None
    return (x >> 5) & 0xFFFF, (x >> 21) & 3, x & 31, (x >> 31) & 1
def stp_sp(x):
    if (x & 0xFFC00000) != 0xA9000000: return None
    if ((x >> 5) & 31) != 31: return None
    return x & 31, (x >> 10) & 31, sx((x >> 15) & 0x7F, 7) * 8
def str_sp(x):
    """-> (Rt, byte_offset) for STR Xt, [SP, #imm] (unsigned offset form)."""
    if (x & 0xFFC00000) != 0xF9000000: return None
    if ((x >> 5) & 31) != 31: return None
    return x & 31, ((x >> 10) & 0xFFF) * 8
def is_ret(x):  return (x & 0xFFFFFC1F) == 0xD65F0000
def bl_off(x):  return sx(x & 0x3FFFFFF, 26) * 4 if (x & 0xFC000000) == 0x94000000 else None
def b_off(x):   return sx(x & 0x3FFFFFF, 26) * 4 if (x & 0xFC000000) == 0x14000000 else None
def adr_off(x):
    if (x & 0x9F000000) != 0x10000000: return None
    return sx((((x >> 5) & 0x7FFFF) << 2) | ((x >> 29) & 3), 21)


def is_plausible_tag(v):
    """A file id as Apple emits it: 64-bit literal, top nibble always clear."""
    return (1 << 44) <= v <= 0x0FFFFFFFFFFFFFFF


# ------------------------------------------------------- register liveness
def build_writes(img):
    """index -> set of 0..30 GPRs written, via capstone. 31 = sp/zr ignored."""
    md = Cs(CS_ARCH_ARM64, CS_MODE_LITTLE_ENDIAN)
    md.detail = True
    writes = [frozenset()] * img.n
    name2n = {}
    for i in range(31):
        name2n['x%d' % i] = i
        name2n['w%d' % i] = i
    off = 0
    total = img.n * 4
    while off < total:
        progressed = False
        for ins in md.disasm(img.data[off:], off):
            progressed = True
            i = ins.address // 4
            if i >= img.n:
                break
            try:
                _, regs_w = ins.regs_access()
            except Exception:
                regs_w = ()
            s = set()
            for r in regs_w:
                n = name2n.get(ins.reg_name(r) or '')
                if n is not None:
                    s.add(n)
            if s:
                writes[i] = frozenset(s)
            off = ins.address + 4
        if not progressed:
            # undecodable word: assume it clobbers nothing and step over it
            off += 4
    return writes


# --------------------------------------------------------------- the passes
def find_chains(img):
    """[(index_of_first_insn, index_after_last, reg, value)] for movz/movk runs."""
    out = []
    for i in range(img.n):
        m = movz(img.w[i])
        if not m:
            continue
        imm, hw, rd, sf = m
        if not sf or rd == 31:
            continue
        val = imm << (16 * hw)
        j = i + 1
        shifts = {hw}
        while j < img.n:
            mk = movk(img.w[j])
            if not mk or mk[2] != rd or not mk[3] or mk[1] in shifts:
                break
            shifts.add(mk[1])
            val |= mk[0] << (16 * mk[1])
            j += 1
        val &= M64
        if is_plausible_tag(val):
            out.append((i, j, rd, val))
    return out


def find_thunks(img, chains):
    """thunk_byte_off -> {'hash','line_reg','shape'}"""
    th = {}
    for i, j, rd, val in chains:
        if j < img.n:
            ms = stp_sp(img.w[j])
            if ms and ms[0] == rd and j + 1 < img.n and is_ret(img.w[j + 1]):
                th[i * 4] = {'hash': val, 'line_reg': ms[1], 'ret_reg': None,
                             'shape': 'stp-thunk'}
                continue
            if is_ret(img.w[j]):
                th[i * 4] = {'hash': val, 'line_reg': None, 'ret_reg': rd,
                             'shape': 'ret-thunk'}
    return th


def tagfmt_sites(img):
    """index of `adr xN, <tag format string>` -> kind"""
    out = {}
    for i in range(img.n):
        o = adr_off(img.w[i])
        if o is None:
            continue
        s = img.cstr(i * 4 + o)
        if not s or '%llx:%d' not in s:
            continue
        out[i] = TAGFMT_KIND.get(s, 'assert' if 'ASSERT' in s else 'other')
    return out


def nearest_fmt(sites, i, span=8):
    for q in range(i, min(i + span, max(sites) + 1 if sites else i)):
        if q in sites:
            return sites[q]
    return None


def line_of(img, idx, reg, back=24):
    """Nearest preceding `movz Wreg/Xreg, #imm` (hw=0) -> __LINE__."""
    for j in range(idx - 1, max(idx - back, -1), -1):
        m = movz(img.w[j])
        if m and m[2] == reg and m[1] == 0:
            return m[0]
        mk = movk(img.w[j])
        if mk and mk[2] == reg:
            return None
    return None


def tailmerge_lines(img, btargets, anchor, reg):
    """Lines reaching `anchor`: fall-through plus `movz w8,#L ; b anchor` stubs."""
    out = []
    v = line_of(img, anchor, reg)
    if v is not None:
        out.append(v)
    for t in range(max(anchor - 2, 0), anchor + 1):
        for b in btargets.get(t, ()):
            v = line_of(img, b, reg)
            if v is not None:
                out.append(v)
    return out


def scan(path, image_name=None, base=None, verbose=False):
    img = Image(path)
    chains = find_chains(img)
    thunks = find_thunks(img, chains)
    sites = tagfmt_sites(img)
    writes = build_writes(img)
    btargets = collections.defaultdict(list)
    for i in range(img.n):
        o = b_off(img.w[i])
        if o is not None:
            btargets[i + o // 4].append(i)

    recs = {}

    covered = set()

    def add(h, line, kind, i, how):
        r = recs.setdefault((h, line), {'hash': '%016x' % h, 'line': line,
                                        'kinds': set(), 'how': set(), 'sites': set()})
        r['kinds'].add(kind)
        r['how'].add(how)
        r['sites'].add(('0x%x' % (base + i * 4)) if base else ('+0x%x' % (i * 4)))
        for q in range(i, i + 7):
            if q in sites:
                covered.add(q)
                break

    # (1) per-TU thunk call sites:  movz w8,#LINE ; bl thunk ; adr x0,fmt ; bl printf
    thunk_site = set()
    for i in range(img.n):
        o = bl_off(img.w[i])
        if o is None:
            continue
        t = i * 4 + o
        if t not in thunks:
            continue
        kind = nearest_fmt(sites, i + 1, 6)
        if kind is None:
            continue
        thunk_site.add(i)
        info = thunks[t]
        lr = info['line_reg'] if info['line_reg'] is not None else 8
        for ln in tailmerge_lines(img, btargets, i, lr) or [None]:
            add(info['hash'], ln, kind, i, info['shape'])

    # (2) inline / register-held varargs:  stp Xa, Xb, [sp,#imm] where Xa holds
    #     the 60-bit file id and Xb the __LINE__.  Resolve Xa by walking back to
    #     its dominating movz/movk chain (the constant is set once per function
    #     and may be held in a callee-saved register across many prints).
    chain_end = {}
    for ci, cj, crd, cval in chains:
        chain_end.setdefault(cj - 1, {})[crd] = cval

    def back_tag(k, ra, window=6000):
        """Dominating definition of the file id held in Xra at index k.

        Two producers: an inline movz/movk chain, or a `bl` to a per-TU
        "ret-thunk" (movz/movk chain ; ret) that leaves the id in Xra - the
        compiler then re-uses that register for every tag print in the
        function, which is why a purely local backward scan is not enough.
        """
        for j in range(k - 1, max(k - window, -1), -1):
            d = chain_end.get(j)
            if d and ra in d:
                return d[ra]
            o = bl_off(img.w[j])
            if o is not None:
                t = thunks.get(j * 4 + o)
                if t and t.get('ret_reg') == ra:
                    return t['hash']
            if ra in writes[j]:
                return None
        return None

    for k in range(img.n):
        ms = stp_sp(img.w[k])
        if not ms:
            continue
        ra, rb, _ = ms
        if ra == 31 or rb == 31:
            continue
        lines = tailmerge_lines(img, btargets, k, rb)
        if not lines:
            continue
        val = back_tag(k, ra)
        if val is None or not is_plausible_tag(val):
            continue
        kind = nearest_fmt(sites, k + 1, 6) or 'log?'
        for ln in lines:
            add(val, ln, kind, k, 'inline')

    # (3) varargs written with two separate stores, and the format string
    #     hoisted into a register:
    #         str Xa, [sp]        ; file id   -> vararg slot 0
    #         mov w8, #LINE
    #         str X8, [sp, #8]    ; __LINE__  -> vararg slot 1
    #         mov x0, x19         ; format string already in a register
    #         bl  printf
    for k in range(img.n):
        ms = str_sp(img.w[k])
        if not ms or ms[1] != 0 or ms[0] == 31:
            continue
        val = back_tag(k, ms[0])
        if val is None or not is_plausible_tag(val):
            continue
        for q in range(k + 1, min(k + 7, img.n)):
            m2 = str_sp(img.w[q])
            if not m2 or m2[1] != 8:
                continue
            for ln in tailmerge_lines(img, btargets, q, m2[0]) or []:
                add(val, ln, nearest_fmt(sites, q + 1, 6) or 'log?', k, 'str-pair')
            break

    unresolved = sorted('+0x%x' % (i * 4) for i in sites if i not in covered)

    for r in recs.values():
        r['kinds'] = sorted(r['kinds'])
        r['how'] = sorted(r['how'])
        r['sites'] = sorted(r['sites'])

    files = collections.Counter()
    for (h, l) in recs:
        files['%016x' % h] += 1
    return {
        'image': image_name or os.path.basename(path),
        'bytes': len(img.data),
        'base': ('0x%x' % base) if base else None,
        'file_ids': dict(sorted(files.items())),
        'tags': sorted((r for r in recs.values() if r['line'] is not None),
                       key=lambda r: (r['hash'], r['line'])),
        'tags_no_line': sorted((r for r in recs.values() if r['line'] is None),
                               key=lambda r: r['hash']),
        'emitter_sites_total': len(sites),
        'emitter_sites_unresolved': unresolved,
    }


if __name__ == '__main__':
    ap = argparse.ArgumentParser()
    ap.add_argument('images', nargs='+')
    ap.add_argument('--name', action='append', default=[])
    ap.add_argument('--base', action='append', default=[])
    ap.add_argument('-o', '--out', default='-')
    a = ap.parse_args()
    res = []
    for k, p in enumerate(a.images):
        r = scan(p, a.name[k] if k < len(a.name) else None,
                 int(a.base[k], 16) if k < len(a.base) else None)
        res.append(r)
        print('%-26s %4d file-ids %5d tags  emitter sites %d (%d unresolved)'
              % (r['image'], len(r['file_ids']), len(r['tags']),
                 r['emitter_sites_total'], len(r['emitter_sites_unresolved'])),
              file=sys.stderr)
    j = json.dumps({'generator': 'gen_tagtable.py', 'schema': 2, 'images': res}, indent=1)
    (print(j) if a.out == '-' else open(a.out, 'w').write(j))
