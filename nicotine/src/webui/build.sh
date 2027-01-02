#!/bin/sh
# build.sh [OUT]: puts these files together into the one page the HomePod serves (/www/index.html in the skeleton).
set -e
cd "$(dirname "$0")"
python3 - "${1:-index.html}" <<'P'
import sys
r = lambda n: open(n, encoding='utf-8').read()
js = '\n'.join(r(n) for n in ('core.js', 'eqmath.js', 'glow.js', 'lights.js', 'views.js', 'settings.js', 'app.js'))
open(sys.argv[1], 'w', encoding='utf-8').write(r('page.html').replace('/*CSS*/', r('style.css')).replace('/*JS*/', js))
P
