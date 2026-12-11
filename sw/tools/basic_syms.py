#!/usr/bin/env python3
# ============================================================================
# Mirage 64 — BASIC's routines and variables for extensions (sw/tools/basic_syms.py)
# ============================================================================
#   python3 sw/tools/basic_syms.py build/sw/rom.lbl OUT.inc
#
# The graphics BASIC (sw/engine/gbasic.s) calls BASIC's own routines (evaluate an
# expression, check for a comma, print a character ...). Their addresses come
# from the ROM's label file, so the extension always matches the ROM it is built
# with; a name missing from the ROM stops the build.
# ============================================================================
import sys

NAMES = ["CHRGET", "FRMNUM", "AYINT", "GIVAYF", "CHKCOM", "PARCHK", "SYNERR", "IQERR", "OUTDO",
         "STROUT", "CLEARC", "GETBYT", "MEMSIZ", "FRETOP", "FAC", "INPUTBUFFER",
         "FRMEVL", "FRESTR", "INDEX", "dos_error",     # (Day 9: SAMPLE "FILE", a DOS error)
         "scr_row", "scr_col", "scr_cols"]             # (Day 9: LOCATE: the kernel's cursor)

labels = {}
for line in open(sys.argv[1]):
    parts = line.split()
    if len(parts) == 3 and parts[0] == "al":
        labels[parts[2].lstrip(".")] = int(parts[1], 16)
out = ["; BASIC's routines and variables, from build/sw/rom.lbl (sw/tools/basic_syms.py)"]
for n in NAMES:
    if n not in labels:
        sys.exit(f"basic_syms: {n} is not in {sys.argv[1]}")
    out.append(f"{n} = ${labels[n]:04X}")
out += ["CHRGOT = CHRGET + 6            ; (Microsoft's CHRGET: INC TXTPTR / BNE / INC TXTPTR+1 / CHRGOT: LDA TXTPTR)",
        "TXTPTR = CHRGET + 7",
        "FAC_LAST = FAC + 4             ; (9-digit floats: 5 bytes)",
        "INPUTBUFFERX = INPUTBUFFER & $FF00"]
open(sys.argv[2], "w").write("\n".join(out) + "\n")
