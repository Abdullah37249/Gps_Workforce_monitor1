#!/usr/bin/env python3
"""Response field check: every map key the app reads in code that uses our server
(files calling WfSelf / WfTasks / WfApi / WfConfig) vs. every field name the mobile
API can produce (SQL aliases, object keys and returned fields in src/mobile, src/tasks,
and the payroll/gps/tracking services they call). Keys the app reads that the server
never produces are listed — a wrong key means an always-empty value on screen."""
import re, glob, os, sys
APP = sys.argv[1] if len(sys.argv) > 1 else 'pkg81/lib'
SRC = '/home/meta/work-force/apps/api/src'
produced = set()
for f in glob.glob(SRC + '/**/*.ts', recursive=True):
    if '.spec.' in f: continue
    t = open(f).read()
    produced |= set(re.findall(r'\bAS "?([a-zA-Z_][a-zA-Z0-9_]*)"?', t))
    produced |= set(re.findall(r"[{,]\s*([a-zA-Z_][a-zA-Z0-9_]*)\s*:", t))
    produced |= set(re.findall(r"(?<=[{,])\s*([a-zA-Z_][a-zA-Z0-9_]*)\s*(?=[,}])", t))
    produced |= set(re.findall(r"\b(?:e|t|x|r|c|s|m|d|l|p|a|v)\.([a-z_][a-z0-9_]*)\b", t))  # selected columns
    produced |= set(re.findall(r"\b([a-z][a-z0-9_]+)\b", ' '.join(re.findall(r"SELECT (.*?) FROM", t, re.S))))
# keys the app writes itself (local maps, SQLite rows, prefs blobs, legacy adapters) are not server reads
written = set()
for f in glob.glob(APP + '/**/*.dart', recursive=True):
    written |= set(re.findall(r"'([a-zA-Z_][a-zA-Z0-9_]*)'\s*:", open(f, encoding='utf-8', errors='ignore').read()))
    written |= set(re.findall(r"\[\s*'([a-zA-Z_][a-zA-Z0-9_]*)'\s*\]\s*=[^=]", open(f, encoding='utf-8', errors='ignore').read()))
USES = re.compile(r"\bWf(Self|Tasks|Api|Config|Geo|Maps)\b")
out = {}
for f in glob.glob(APP + '/**/*.dart', recursive=True):
    if any(s in f for s in ('Visit List', 'ShopsVisits', 'TimeKeeper')): continue
    t = open(f, encoding='utf-8', errors='ignore').read()
    if not USES.search(t): continue
    for n, line in enumerate(t.split('\n'), 1):
        if line.strip().startswith('//'): continue
        for k in re.findall(r"\[\s*'([a-zA-Z_][a-zA-Z0-9_]*)'\s*\]", line):
            if k.isupper() or k.startswith('_'): continue           # old ORDS keys in legacy adapters / local maps
            if k not in produced and k not in written: out.setdefault(k, []).append(f"{os.path.relpath(f, APP)}:{n}")
for k, w in sorted(out.items()): print(f"{k:28} {w[0]}{'  (+%d)' % (len(w)-1) if len(w) > 1 else ''}")
print(f"\n{len(out)} keys read by the app that the server never produces")
