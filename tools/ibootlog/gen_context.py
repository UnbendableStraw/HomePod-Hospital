#!/usr/bin/env python3
"""gen_context.py - build the INFERRED-FROM-CONTEXT annotation layer for
iBoot release log tags, from real UART captures.

Nothing here is a recovered source string.  Every annotation says only what a
tag reliably sits next to, and how much evidence there is for it.  Rules:
  * a neighbour claim needs the SAME plain-text neighbour on every occurrence
    of the tag, in at least `--min-support` occurrences;
  * boot phase is taken from the position relative to the iBootStage banner.
"""
import re, os, sys, json, argparse, collections

TAG = re.compile(r'^([0-9a-f]{12,16}):(\d+)$')
BANNER = re.compile(r'iBootStage(\d) for ')
STAGE1_HINT = re.compile(r'iBootStage1')

# Device-identifying values are replaced before anything is written, because
# this file is meant to live in a public repository.
REDACT = [
    (re.compile(r'ECID:[0-9A-Fa-f]+'), 'ECID:<ECID>'),
    (re.compile(r'SRNM:\[[^\]]*\]'), 'SRNM:[<SERIAL>]'),
    (re.compile(r'\bSerialNumber[=: ]+\S+'), 'SerialNumber=<SERIAL>'),
    (re.compile(r'\b[A-Z0-9]{10,12}\b(?=\s|$|\])'), '<SERIAL?>'),
    (re.compile(r'\b(?:[0-9A-Fa-f]{2}:){5}[0-9A-Fa-f]{2}\b'), '<MAC>'),
    (re.compile(r'\bUDID[=: ]+\S+'), 'UDID=<UDID>'),
]

def norm(s):
    for rx, rep in REDACT:
        s = rx.sub(rep, s)
    s = re.sub(r'0x[0-9a-f]+', '<hex>', s)
    s = re.sub(r'\b\d{2,}\b', '<n>', s)
    s = re.sub(r'\s+', ' ', s).strip()
    return s

def phases(lines):
    """Label every line with a coarse boot phase, from markers in the log itself.

    A b238a boot prints the per-stage early lines BEFORE any banner, so the
    banner is a separator, not a header: everything before the first
    "iBootStage2 for" banner is stage-1 (LLB) plus iBoot's own early init, and
    everything after it is iBoot proper. Kernel and launchd output is obvious
    from its own prefixes.
    """
    out = []
    stage = 'before the iBootStage2 banner (LLB / early iBoot)'
    for l in lines:
        if BANNER.search(l):
            stage = 'after the iBootStage2 banner (iBoot proper)'
            out.append('the iBootStage2 banner')
            continue
        if re.search(r'^(com\.apple|AppleARM|IOPort|ASPStorage|AppleExternal|'
                     r'IOAccessory|kernel|AppleA7IOP|spaceman_|AssertMacros|'
                     r'IOPCIConfigurator|AppleBCMWLAN)', l):
            stage = 'kernel / userland (after iBoot handed off)'
        out.append(stage)
    return out

def load(path):
    raw = open(path, 'rb').read().decode('latin1')
    lines = [l.strip() for l in re.split(r'[\r\n]+', raw)]
    return [l for l in lines if l]

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('captures', nargs='+')
    ap.add_argument('--min-support', type=int, default=2)
    ap.add_argument('-o', '--out', default='-')
    a = ap.parse_args()

    occ = collections.defaultdict(list)   # tag -> [(capture, i, phase, prev, next)]
    for cap in a.captures:
        lines = load(cap)
        ph = phases(lines)
        name = os.path.basename(cap)
        for i, l in enumerate(lines):
            m = TAG.match(l)
            if not m: continue
            key = '%016x:%s' % (int(m.group(1), 16), m.group(2))
            def near(j, step):
                k = j + step
                while 0 <= k < len(lines) and TAG.match(lines[k]):
                    k += step
                return norm(lines[k]) if 0 <= k < len(lines) else None
            occ[key].append({'capture': name, 'index': i, 'phase': ph[i],
                             'prev_text': near(i, -1), 'next_text': near(i, +1),
                             'prev_tag': lines[i-1] if i and TAG.match(lines[i-1]) else None,
                             'next_tag': lines[i+1] if i + 1 < len(lines) and TAG.match(lines[i+1]) else None})

    ann = {}
    for key, os_ in sorted(occ.items()):
        n = len(os_)
        rec = {'occurrences': n,
               'phases': sorted({o['phase'] for o in os_}),
               'captures': sorted({o['capture'] for o in os_}),
               'evidence': 'INFERRED FROM CONTEXT'}
        for fld, label in (('prev_text', 'always_preceded_by'),
                           ('next_text', 'always_followed_by'),
                           ('prev_tag', 'always_after_tag'),
                           ('next_tag', 'always_before_tag')):
            vals = {o[fld] for o in os_}
            if len(vals) == 1 and None not in vals and n >= a.min_support:
                rec[label] = {'text': vals.pop(), 'support': n}
        # repeats back to back (a tag printed twice in a row = per-item loop)
        rep = sum(1 for o in os_ if o['prev_tag'] == key or o['next_tag'] == key)
        if rep: rec['emitted_consecutively'] = True
        ann[key] = rec

    # which tags are routine (every boot) vs rare
    bycap = collections.defaultdict(set)
    for key, os_ in occ.items():
        for o in os_: bycap[o['capture']].add(key)
    j = {'generator': 'gen_context.py', 'schema': 1,
         'captures': {os.path.basename(c): len(bycap[os.path.basename(c)]) for c in a.captures},
         'annotations': ann}
    out = json.dumps(j, indent=1)
    (print(out) if a.out == '-' else open(a.out, 'w').write(out))
    print('%d distinct tags annotated' % len(ann), file=sys.stderr)

main()
