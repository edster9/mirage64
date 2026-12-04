#!/usr/bin/env python3
# ============================================================================
# Mirage 64 — prof_report.py: where the simulation spends its time (make prof)
# ============================================================================
#   prof_report.py BINARY samples.txt MDIR [N]
# samples.txt: the instruction addresses the sampling profiler noted
# (sim/test/bench_main.cpp, SAMPLE_PROFILE). Each is looked up in the binary's
# symbol table (nm). Verilator's functions are named after nothing useful
# (_nba_sequent__TOP__12), so for each one the script reads its generated C++ in
# MDIR and says which chips' signals it uses most: that's where the time goes.
# ============================================================================
import bisect, collections, glob, re, subprocess, sys

binary, samples_path, mdir = sys.argv[1:4]
top_n = int(sys.argv[4]) if len(sys.argv) > 4 else 40
syms = []
for line in subprocess.run(["nm", "--defined-only", binary], capture_output=True, text=True).stdout.splitlines():
    parts = line.split(" ", 2)
    if len(parts) == 3 and parts[1] in "tTwW":
        syms.append((int(parts[0], 16), parts[2]))
syms.sort()
addrs = [a for a, _ in syms]
anchor_sym = next(a for a, n in syms if "SaveSamples" in n)
words = open(samples_path).read().split()
bias = int(words[1], 16) - anchor_sym
counts = collections.Counter()
for h in words[2:]:
    i = bisect.bisect_right(addrs, int(h, 16) - bias) - 1
    counts[syms[i][1] if i >= 0 else "?"] += 1
total = sum(counts.values())

# The generated functions' bodies: which chips' signals each one uses
bodies = {}
for path in glob.glob(f"{mdir}/*.cpp"):
    text = open(path).read()
    for m in re.finditer(r"\nvoid (Vsystem_top___024root___\w+)\([^)]*\) \{(.*?)\n\}", text, re.S):
        bodies[m.group(1)] = m.group(2)

def plain(sym):
    m = re.search(r"(Vsystem_top___024root___\w+)", sym)
    if m:
        return re.sub(r"P\d+Vsystem_top___024root$", "", m.group(1))   # (the mangled parameter list)
    d = subprocess.run(["c++filt", sym], capture_output=True, text=True).stdout.strip()
    return re.sub(r"\(.*", "", d)

def chips(sym):
    body = bodies.get(plain(sym), "")
    c = collections.Counter(re.findall(r"system_top__DOT__(\w+?)__DOT__", body))
    if not c:
        c = collections.Counter(re.findall(r"system_top__DOT__([a-z0-9_]+)", body))
    return [k for k, _ in c.most_common(3)]

print(f"{total} samples")
by_chip = collections.Counter()
for name, c in counts.most_common():
    who = chips(name)
    by_chip[who[0] if who else plain(name).replace("Vsystem_top___024root___", "")[:40]] += c
for name, c in counts.most_common(top_n):
    print(f"{100.0 * c / total:6.2f}%  {plain(name).replace('Vsystem_top___024root___', ''):44s} {', '.join(chips(name))}")
print("\nBy the chip each function touches most:")
for k, c in by_chip.most_common(25):
    print(f"{100.0 * c / total:6.2f}%  {k}")
