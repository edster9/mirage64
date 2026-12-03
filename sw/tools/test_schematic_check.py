#!/usr/bin/env python3
# ============================================================================
# Mirage 64 — does the schematic generator stop the build when it should?
# ============================================================================
#   test_schematic_check.py NETLIST.json LAYOUT.toml
#
# Feeds make_schematic.py deliberately broken layouts and checks that each one
# FAILS with a message that says what to fix. (The good layout must pass.)
# ============================================================================
import os
import subprocess
import sys
import tempfile

netlist, layout = sys.argv[1:3]
good = open(layout).read()
here = os.path.dirname(os.path.abspath(__file__))
failures = 0


def run(text):
    with tempfile.TemporaryDirectory() as d:
        lay = os.path.join(d, "layout.toml")
        open(lay, "w").write(text)
        r = subprocess.run([sys.executable, os.path.join(here, "make_schematic.py"), netlist, lay,
                            os.path.join(d, "out.h")], capture_output=True, text=True)
        return r.returncode, r.stdout + r.stderr


def check(ok, what):
    global failures
    print(f"  {'ok  ' if ok else 'FAIL'}  {what}")
    failures += 0 if ok else 1


def without_section(text, name):
    i = text.index(f"[{name}]")
    j = text.find("\n[", i + 1)
    return text[:i] + (text[j + 1:] if j >= 0 else "")


print("Schematic generator checks:")
rc, out = run(good)
check(rc == 0, "the real layout matches the Verilog")

rc, out = run(without_section(good, "chip.keyboard"))
check(rc != 0 and 'chip "keyboard"' in out and "isn't on the schematic" in out,
      "a chip missing from the layout stops the build (\"the chip \\\"keyboard\\\" isn't on the schematic yet\")")

rc, out = run(good.replace('[chip.vram]', '[chip.vram2]'))
check(rc != 0 and "no chip \"vram2\"" in out, "a layout chip that isn't in the Verilog stops the build")

rc, out = run(good.replace('bottom = ["uart_rx", "uart_tx", "uart_rts_n"]', 'bottom = ["uart_rx", "uart_tx"]'))
check(rc != 0 and '"uart_rts_n" isn\'t on any connector' in out, "a board port on no connector stops the build")

rc, out = run(good.replace('left   = ["clk", "reset", "en", "we", "re", "re_addr"]',
                           'left   = ["clk", "reset", "en", "we", "rd", "re_addr"]'))
check(rc != 0 and 'no pin "rd"' in out, "a pin name that the module doesn't have stops the build")

print("FAIL (%d)" % failures if failures else "PASS")
sys.exit(1 if failures else 0)
