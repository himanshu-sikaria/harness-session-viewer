#!/usr/bin/env python3
"""Processor use of Loose Ends and its web processes. Usage: scripts/measure.py [seconds, default 30]"""
import ctypes, subprocess, sys, time
seconds = int(sys.argv[1]) if len(sys.argv) > 1 else 30
lib = ctypes.CDLL(None)
def ps(*a): return subprocess.run(["ps", *a], capture_output=True, text=True).stdout.splitlines()
app = next((int(l.split()[0]) for l in ps("-axo", "pid=,comm=") if l.endswith("/MacOS/LooseEnds")), None)
if not app: sys.exit("Loose Ends isn't running")
def pids(): return {p: n for p, n in ((int(l.split(None, 1)[0]), l.rsplit("/", 1)[-1]) for l in ps("-axo", "pid=,comm=")) if p == app or ("WebKit" in n and lib.responsibility_get_pid_responsible_for_pid(p) == app)}
def used():
    out = {}
    for p, n in pids().items():
        row = ps("-o", "cputime=,rss=", "-p", str(p))
        if row:
            t, rss = row[0].split(); m, s = t.rsplit(":", 1); h = m.split(":"); out[p] = (n, sum(int(x) * 60 ** (i + 1) for i, x in enumerate(reversed(h))) + float(s), int(rss) // 1024)
    return out
first = before = used(); begin = then = time.time(); peak = 0
while time.time() - begin < seconds:
    time.sleep(min(5, seconds)); now, t = used(), time.time()
    peak = max(peak, sum(now[p][1] - before[p][1] for p in now if p in before) / (t - then) * 100); before, then = now, t
for p, (n, c, mb) in before.items():
    if p in first: print(f"{n.replace('com.apple.', ''):24} {(c - first[p][1]) / (then - begin) * 100:5.1f}%  {mb} MB")
print(f"{'All':24} {sum(c - first[p][1] for p, (n, c, mb) in before.items() if p in first) / (then - begin) * 100:5.1f}%  highest {peak:.1f}%")
