#!/usr/bin/env python3
"""App ↔ server contract check (v8.1; v10.0 adds src/field-ops/mobile-*.controller.ts; v10.8 src/crm/mobile-*.controller.ts
and the offline-queue calls submitQueued / _submit).
Extracts every (method, path) the Flutter app calls on /api/v1/mobile and every
route of apps/api/src/mobile/*.controller.ts, then compares them."""
import re, glob, os, sys, json
APP = sys.argv[1] if len(sys.argv) > 1 else 'pkg81/lib'
API = '/home/meta/work-force/apps/api/src/mobile'
SKIP = ('ShopsVisits', 'TimeKeeper')   # hidden modules: no server calls (v10.8: the old Visit List is gone)

# ── app side ──────────────────────────────────────────────────────────────
calls = []
def norm(p):
    p = p.split('?')[0].split('${_q(')[0]
    p = re.sub(r"\$\{[^}]*\}|\$[A-Za-z_][A-Za-z_0-9]*", ':x', p)
    p = re.sub(r"/:x(?=[^/]|$)", '/:x', p)
    return p.rstrip('/') or '/'
pat = [
  (re.compile(r"\b(?:WfApi\.)?(get|post|put)\(\s*'(/[^']*)'"), None),
  (re.compile(r"\b_(get|post|put)\(\s*'(/[^']*)'"), None),
  (re.compile(r"\bdownload\(\s*'(/[^']*)'"), 'GET'),
  (re.compile(r"\b_multipart\(\s*'(/[^']*)'"), 'POST'),
  (re.compile(r"MultipartRequest\('(POST|PUT)',\s*Uri\.parse\('\$\{(?:WfApi\.base|base)\}(/[^']*)'"), None),
  (re.compile(r"http\.(get|post|put)\(\s*Uri\.parse\('\$\{?(?:WfApi\.base|base|WfAuth\.baseUrl|_base)\}?(/[^']*)'"), None),
  (re.compile(r"_send\('(GET|POST|PUT)',\s*'(/[^']*)'"), None),
  (re.compile(r"Uri\.parse\('\$\{?(?:WfApi\.base|WfAuth\.baseUrl|baseUrl)\}?(/[^'$]*)"), 'ANY'),
  # v10.8: requests that go through the offline queue (sent with POST)
  (re.compile(r"\b(?:submitQueued|_submit)\(\s*'[^']*',\s*'(/[^']*)'"), 'POST'),
  (re.compile(r"final path = '(/crm/[^']*)'"), 'POST'),
  (re.compile(r"\b_cached\(\s*'(/[^']*)'"), 'GET'),   # v10.8: CRM lists kept for offline picking
]
for f in glob.glob(APP + '/**/*.dart', recursive=True):
    if any(s in f for s in SKIP): continue
    for n, line in enumerate(open(f, encoding='utf-8', errors='ignore'), 1):
        if line.strip().startswith('//'): continue
        for rx, fixed in pat:
            for m in rx.finditer(line):
                g = m.groups()
                meth, path = (fixed, g[0]) if fixed else (g[0].upper(), g[1])
                if '/api/v1' in path or not path.startswith('/'): continue
                calls.append((meth, norm(path), os.path.relpath(f, APP) + ':' + str(n)))

# ── server side ───────────────────────────────────────────────────────────
routes = []
for f in glob.glob(API + '/*.controller.ts') + glob.glob(os.path.dirname(API) + '/field-ops/mobile-*.controller.ts') + glob.glob(os.path.dirname(API) + '/crm/mobile-*.controller.ts'):
    src = open(f).read()
    for cm in re.finditer(r"@Controller\('(mobile[^']*)'\)(.*?)(?=@Controller\(|\Z)", src, re.S):
        base = '/' + cm.group(1)[len('mobile'):].lstrip('/')
        for rm in re.finditer(r"@(Get|Post|Put|Delete)\((?:'([^']*)')?\)", cm.group(2)):
            sub = rm.group(2) or ''
            p = (base.rstrip('/') + ('/' + sub if sub else '')).replace('//', '/')
            p = re.sub(r":[A-Za-z]+(\.png)?", r":x\1", p) or '/'
            routes.append((rm.group(1).upper(), p.rstrip('/') or '/', os.path.basename(f)))

def match(meth, path):
    for rm, rp, rf in routes:
        if meth not in ('ANY', rm): continue
        rx = '^' + re.escape(rp).replace(':x', '[^/]+') + '$'
        if re.match(rx, path.replace(':x', 'X')): return rm + ' ' + rp
    return None

seen = {}
for meth, path, where in calls:
    seen.setdefault((meth, path), []).append(where)
rows, bad = [], 0
for (meth, path), wh in sorted(seen.items(), key=lambda x: x[0][1]):
    r = match(meth, path)
    if not r: bad += 1
    rows.append((meth, path, r or 'MISSING', wh[0] + (f' (+{len(wh)-1})' if len(wh) > 1 else '')))
used = {r for *_, r, _ in rows}
unused = sorted({f'{m} {p}' for m, p, _ in routes} - used)
if '--json' in sys.argv:
    print(json.dumps({'rows': rows, 'unused': unused}, indent=1)); sys.exit(0)
for r in rows: print(' | '.join(r))
print(f'\n{len(rows)} app calls, {bad} without a server route; {len(routes)} server routes, {len(unused)} not used by the app:')
for u in unused: print('  unused:', u)
sys.exit(1 if bad else 0)
