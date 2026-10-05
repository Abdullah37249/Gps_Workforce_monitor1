#!/usr/bin/env python3
"""Request field check: keys the app sends in each POST/PUT body vs. the zod schema of that route.
Unknown keys are dropped by zod (the value is lost); required keys missing make a 400."""
import re, glob, os, sys
APP = sys.argv[1] if len(sys.argv) > 1 else 'pkg81/lib'
API = '/home/meta/work-force/apps/api/src/mobile'

def block(src, i, o='{', c='}'):
    d = 0
    for j in range(i, len(src)):
        if src[j] == o: d += 1
        elif src[j] == c:
            d -= 1
            if d == 0: return src[i:j+1]
    return src[i:]

def top_keys(obj):
    """top-level keys of a JS/Dart object literal body."""
    inner, keys, d, cur = obj[1:-1], {}, 0, ''
    parts, buf = [], ''
    for ch in inner:
        if ch in '({[': d += 1
        if ch in ')}]': d -= 1
        if ch == ',' and d == 0: parts.append(buf); buf = ''
        else: buf += ch
    parts.append(buf)
    for p in parts:
        m = re.match(r"\s*(?:\.\.\.\s*)?'?\"?([A-Za-z_][A-Za-z0-9_]*)'?\"?\s*:\s*(.*)", p, re.S)
        if m: keys[m.group(1)] = m.group(2).strip()
        elif re.fullmatch(r"\s*([A-Za-z_]\w*)\s*", p): keys[p.strip()] = p.strip()   # shorthand {at, lat}
        elif p.strip().startswith('if ') or p.strip().startswith('if('):
            m2 = re.search(r"'([A-Za-z_]+)'\s*:", p)
            if m2: keys[m2.group(1)] = 'conditional'
    return keys

# ── zod schemas ──
schemas, routes = {}, {}
for f in glob.glob(API + '/*.controller.ts') + glob.glob(os.path.dirname(API) + '/field-ops/mobile-*.controller.ts') + glob.glob(os.path.dirname(API) + '/crm/mobile-*.controller.ts'):   # v10.8
    src = open(f).read()
    for m in re.finditer(r"const (\w+) = (?:(\w+)\.(extend|omit)\(|z\.object\()", src):
        name = m.group(1)
        body = block(src, src.index('{', m.end() - 1))
        keys = {k: ('opt' if re.search(r"\.(optional|nullish|default)\(|^text\(", v) else 'req') for k, v in top_keys(body).items()}
        base = m.group(2)
        if base and base in schemas:
            merged = dict(schemas[base])
            if m.group(3) == 'omit':
                for k in keys: merged.pop(k, None)
                keys = merged
            else: merged.update(keys); keys = merged
        schemas[name] = keys
    for m in re.finditer(r"const (\w+) = (\w+);", src):
        if m.group(2) in schemas: schemas[m.group(1)] = schemas[m.group(2)]
    for cm in re.finditer(r"@Controller\('(mobile[^']*)'\)(.*?)(?=@Controller\(|\Z)", src, re.S):
        base = '/' + cm.group(1)[len('mobile'):].lstrip('/')
        for rm in re.finditer(r"@(Post|Put)\((?:'([^']*)')?\)[^\n]*\n\s*(?:@[^\n]*\n\s*)*(?:async )?\w+\(([^\n]*(?:\n[^\n]*){0,3})", cm.group(2)):
            path = (base.rstrip('/') + '/' + (rm.group(2) or '')).replace('//', '/')
            path = re.sub(r":\w+", ':x', path).rstrip('/')
            sig = rm.group(3)
            bm = re.search(r"@Body\(new ZodPipe\((\w+)\)\)", sig)
            if bm: routes[(rm.group(1).upper(), path)] = bm.group(1)
            else:
                im = re.search(r"@Body\(new ZodPipe\(z\.object\(", sig)
                if im:
                    j = cm.group(2).index('z.object(', cm.group(2).index(rm.group(0)))
                    obj = block(cm.group(2), cm.group(2).index('{', j))
                    k = f'inline:{path}'
                    schemas[k] = {kk: ('opt' if re.search(r"\.(optional|nullish|default)\(|^text\(", v) else 'req') for kk, v in top_keys(obj).items()}
                    routes[(rm.group(1).upper(), path)] = k

# ── app bodies ──
issues = []
for f in glob.glob(APP + '/**/*.dart', recursive=True):
    if any(s in f for s in ('ShopsVisits', 'TimeKeeper')): continue
    src = open(f, encoding='utf-8', errors='ignore').read()
    for m in re.finditer(r"\b(?:WfApi\.|_)?(post|put)\(\s*'(/[^']*)'\s*,\s*\{", src):
        meth, path = m.group(1).upper(), re.sub(r"\$\{[^}]*\}|\$\w+", ':x', m.group(2)).split('?')[0].rstrip('/')
        body = block(src, m.end() - 1)
        sent = top_keys(body)
        if '...await stamp()' in body: sent.update({'at': 1, 'tz': 1, 'tzOffsetMin': 1})   # WfApi.stamp()
        key = routes.get((meth, path))
        line = src[:m.start()].count('\n') + 1
        where = f"{os.path.relpath(f, APP)}:{line}"
        if not key:
            issues.append((meth, path, where, 'no zod schema found (check by hand)', '')); continue
        sch = schemas.get(key)
        if sch is None:
            issues.append((meth, path, where, 'schema not parsed: '+key, '')); continue
        extra = [k for k in sent if k not in sch]
        missing = [k for k, r in sch.items() if r == 'req' and k not in sent]
        issues.append((meth, path, where, 'OK' if not extra and not missing else 'MISMATCH',
                       (f"unknown: {extra} " if extra else '') + (f"missing required: {missing}" if missing else '')))
for i in sorted(issues, key=lambda x: x[1]): print(' | '.join(i))
print(f"\n{sum(1 for i in issues if i[3]=='MISMATCH')} mismatches in {len(issues)} bodies")
