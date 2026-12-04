#!/usr/bin/env python3
# ============================================================================
# Mirage 64 — prof_lines.py: the profile by chip and by signal (make prof)
# ============================================================================
#   prof_lines.py BINARY samples.txt [N]
# Like prof_report.py, but finer: each sampled address goes through addr2line to
# its line of Verilator's generated C++, and that line (or the nearest one above
# it that names a signal) says which chip, and which register or wire, the time
# went to. (Verilator mixes several chips' code in one function; lines don't mix.)
# ============================================================================
import collections, re, subprocess, sys

binary, samples_path = sys.argv[1], sys.argv[2]
top_n = int(sys.argv[3]) if len(sys.argv) > 3 else 40
syms = {}
for line in subprocess.run(["nm", "--defined-only", binary], capture_output=True, text=True).stdout.splitlines():
    parts = line.split(" ", 2)
    if len(parts) == 3 and "SaveSamples" in parts[2]:
        anchor_sym = int(parts[0], 16)
words = open(samples_path).read().split()
bias = int(words[1], 16) - anchor_sym
addrs = [int(h, 16) - bias for h in words[2:]]
uniq = sorted(set(addrs))
out = subprocess.run(["addr2line", "-e", binary] + [hex(a) for a in uniq], capture_output=True, text=True).stdout.split("\n")
where = dict(zip(uniq, out))

files = {}
def source_line(loc):
    m = re.match(r"(.*):(\d+)", loc)
    if not m:
        return None, None
    path, n = m.group(1), int(m.group(2))
    if path not in files:
        try:
            files[path] = open(path).read().split("\n")
        except OSError:
            files[path] = None
    return files[path], n

def classify(loc):
    lines, n = source_line(loc)
    if not lines or "/Vsystem_top" not in loc:
        f = re.sub(r".*/", "", loc.split(":")[0]) or "?"
        return f"(C++: {f})", ""
    for k in range(n - 1, max(0, n - 40), -1):
        sig = re.findall(r"system_top__DOT__([a-z0-9_]+?)__DOT__([a-zA-Z0-9_]+)", lines[k])
        if sig:
            chip, var = sig[0]
            var = re.sub(r"__DOT__.*", "", var)
            return chip, var
        top = re.findall(r"system_top__DOT__([a-z0-9_]+)", lines[k])
        if top:
            return "system_top", top[0]
    return "(Verilator)", ""

by_chip, by_sig = collections.Counter(), collections.Counter()
for a in addrs:
    chip, var = classify(where.get(a, "?"))
    by_chip[chip] += 1
    by_sig[f"{chip}.{var}" if var else chip] += 1
total = len(addrs)
print(f"{total} samples\nBy chip:")
for k, c in by_chip.most_common(25):
    print(f"{100.0 * c / total:6.2f}%  {k}")
print("\nBy signal (the nearest one named):")
for k, c in by_sig.most_common(top_n):
    print(f"{100.0 * c / total:6.2f}%  {k}")
