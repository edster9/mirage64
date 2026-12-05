#!/usr/bin/env python3
# ============================================================================
# Mirage 64 — power-on contents of the video chip's memories
# (sw/tools/make_video_data.py)
# ============================================================================
# Writes three $readmemh files (one hex byte per line):
#
#   font.hex        4096 bytes: 256 characters x 16 rows of 8 pixels (bit 7 = left)
#   palette_lo.hex   256 bytes: green (high nibble) + blue (low nibble) of each color
#   palette_hi.hex   256 bytes: red (low nibble) of each color
#   palette.hex      256 x 13 bits: RRRR 0 GGGGBBBB (red from bit 9: a block RAM's second
#                    byte lane), what the video chip loads at power-on
#
# The font: the 256 characters are in the order of the IBM PC's "code page 437"
# (ASCII + box drawing, blocks, card suits, Greek letters ...), the classic
# set for text-mode graphics. The glyphs come from u_vga16 by Dmitry
# Bolkhovityanov (MIT-style license, third_party/fonts/u_vga16/LICENSE.txt),
# a faithful re-creation of the VGA text font, in its "FullGreek" console
# build (the one with real double-line box drawing). The few characters it
# lacks are composed from relatives (å from ä ...) or drawn by hand below.
#
#   python3 sw/tools/make_video_data.py <font.psf.gz> <output directory>
# ============================================================================
import gzip
import os
import struct
import sys

# ---- Code page 437: which character each code 0..255 shows -------------------
LOW = "\u0000☺☻♥♦♣♠•◘○◙♂♀♪♫☼►◄↕‼¶§▬↨↑↓→←∟↔▲▼"   # codes 0..31 as PC pictures


def cp437(code):
    if code < 32:
        return LOW[code]
    if code == 127:
        return "⌂"
    return bytes([code]).decode("cp437")


# ---- Glyphs the font doesn't have: 16 bytes each, top row first -------------------
def rows(*b):
    return bytes(b) + bytes(16 - len(b))

HAND = {
    "☺": rows(0x00, 0x00, 0x7E, 0x81, 0xA5, 0x81, 0x81, 0xBD, 0x99, 0x81, 0x81, 0x7E),
    "☻": rows(0x00, 0x00, 0x7E, 0xFF, 0xDB, 0xFF, 0xFF, 0xC3, 0xE7, 0xFF, 0xFF, 0x7E),
    "♥": rows(0x00, 0x00, 0x00, 0x00, 0x6C, 0xFE, 0xFE, 0xFE, 0xFE, 0x7C, 0x38, 0x10),
    "♣": rows(0x00, 0x00, 0x00, 0x18, 0x3C, 0x3C, 0xE7, 0xE7, 0xE7, 0x18, 0x18, 0x3C),
    "♠": rows(0x00, 0x00, 0x00, 0x18, 0x3C, 0x7E, 0xFF, 0xFF, 0x7E, 0x18, 0x18, 0x3C),
    "◘": bytes([0xFF] * 6 + [0xE7, 0xC3, 0xC3, 0xE7] + [0xFF] * 6),
    "○": rows(0x00, 0x00, 0x00, 0x00, 0x00, 0x3C, 0x66, 0x42, 0x42, 0x66, 0x3C),
    "◙": bytes([0xFF] * 5 + [0xC3, 0x99, 0xBD, 0xBD, 0x99, 0xC3] + [0xFF] * 5),
    "♂": rows(0x00, 0x00, 0x1E, 0x0E, 0x1A, 0x32, 0x78, 0xCC, 0xCC, 0xCC, 0xCC, 0x78),
    "♀": rows(0x00, 0x00, 0x3C, 0x66, 0x66, 0x66, 0x66, 0x3C, 0x18, 0x7E, 0x18, 0x18),
    "♪": rows(0x00, 0x00, 0x3F, 0x33, 0x3F, 0x30, 0x30, 0x30, 0x30, 0x70, 0xF0, 0xE0),
    "♫": rows(0x00, 0x00, 0x7F, 0x63, 0x7F, 0x63, 0x63, 0x63, 0x63, 0x67, 0xE7, 0xE6, 0xC0),
    "☼": rows(0x00, 0x00, 0x00, 0x18, 0x18, 0xDB, 0x3C, 0xE7, 0x3C, 0xDB, 0x18, 0x18),
    "►": rows(0x00, 0x80, 0xC0, 0xE0, 0xF0, 0xF8, 0xFE, 0xF8, 0xF0, 0xE0, 0xC0, 0x80),
    "◄": rows(0x00, 0x02, 0x06, 0x0E, 0x1E, 0x3E, 0xFE, 0x3E, 0x1E, 0x0E, 0x06, 0x02),
    "↕": rows(0x00, 0x00, 0x18, 0x3C, 0x7E, 0x18, 0x18, 0x18, 0x7E, 0x3C, 0x18),
    "▬": rows(0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0xFE, 0xFE, 0xFE, 0xFE),
    "↨": rows(0x00, 0x00, 0x18, 0x3C, 0x7E, 0x18, 0x18, 0x18, 0x7E, 0x3C, 0x18, 0x7E),
    "∟": rows(0x00, 0x00, 0x00, 0x00, 0x00, 0xC0, 0xC0, 0xC0, 0xFE),
    "↔": rows(0x00, 0x00, 0x00, 0x00, 0x00, 0x28, 0x6C, 0xFE, 0x6C, 0x28),
    "⌂": rows(0x00, 0x00, 0x00, 0x00, 0x10, 0x38, 0x6C, 0xC6, 0xC6, 0xC6, 0xFE),
    # Block elements: exact geometric shapes.
    "▀": bytes([0xFF] * 8 + [0x00] * 8),
    "▄": bytes([0x00] * 8 + [0xFF] * 8),
    "▌": bytes([0xF0] * 16),
    "▐": bytes([0x0F] * 16),
    "▓": bytes([0xDD, 0x77] * 8),
}


def load_psf(path):
    """A Linux console font: glyph bitmaps + a table of which Unicode characters each one shows."""
    d = gzip.open(path).read()
    table = {}
    if d[:2] == b"\x36\x04":                                     # PSF version 1
        mode, height = d[2], d[3]
        n = 512 if mode & 1 else 256
        glyphs = [d[4 + i * height: 4 + (i + 1) * height] for i in range(n)]
        p, g = 4 + n * height, 0
        while mode & 2 and p + 1 < len(d) and g < n:
            v = struct.unpack_from("<H", d, p)[0]
            p += 2
            if v == 0xFFFF:
                g += 1
            elif v != 0xFFFE:
                table.setdefault(chr(v), g)
        return height, glyphs, table
    _, _, hsize, _, n, gsize, height, _ = struct.unpack_from("<8I", d, 0)   # PSF version 2
    glyphs = [d[hsize + i * gsize: hsize + (i + 1) * gsize] for i in range(n)]
    for g, entry in enumerate(d[hsize + n * gsize:].split(b"\xff")[:n]):
        for ch in entry.split(b"\xfe")[0].decode("utf-8", "ignore"):
            table.setdefault(ch, g)
    return height, glyphs, table


# ---- The default palette (entries are 12-bit RGB: 4 bits per color) ----------------
# 0-15: our text colors, in the familiar C64 order, with our own (softer) values.
BASE16 = [
    0x000, 0xFFF, 0xA33, 0x7DD, 0x94B, 0x5B4, 0x33A, 0xEE7,   # black white red cyan purple green blue yellow
    0xC72, 0x740, 0xE77, 0x444, 0x888, 0x9F8, 0x88F, 0xBBB,   # orange brown lt.red dk.grey grey lt.green lt.blue lt.grey
]


def palette():
    pal = list(BASE16)
    pal += [(v << 8) | (v << 4) | v for v in range(16)]          # 16-31: 16 greys
    levels = [0, 3, 6, 9, 12, 15]                                  # 32-247: a 6x6x6 color cube
    pal += [(r << 8) | (g << 4) | b for r in levels for g in levels for b in levels]
    pal += [0x000] * (256 - len(pal))                              # 248-255: black (free for programs)
    return pal


def mirror(glyph):
    # Flip left-right within the 7 columns VGA letters use (column 8 is spacing).
    return bytes(int(f"{b >> 1:07b}"[::-1], 2) << 1 for b in glyph)


def with_ring(glyph):
    # Replace the accent (the block of rows at the top, above the first empty
    # row) with a small ring: a with umlaut -> a with ring.
    first = next(i for i in range(16) if glyph[i])
    rows = []
    for i in range(first, 16):
        if not glyph[i]:
            break
        rows.append(i)
    out = bytearray(glyph)
    ring = {1: [0x38], 2: [0x38, 0x38], 3: [0x38, 0x6C, 0x38]}.get(len(rows), [0x38, 0x6C, 0x38])
    for i, r in zip(rows, ring):
        out[i] = r
    return bytes(out)


def compose(ch, glyph_of):
    # Accented letters this font lacks, made from ones it has.
    if ch == "ì": return mirror(glyph_of("í"))
    if ch == "ò": return mirror(glyph_of("ó"))
    if ch == "å": return with_ring(glyph_of("ä"))
    if ch == "Å": return with_ring(glyph_of("Ä"))
    return None


def main():
    psf, out = sys.argv[1], sys.argv[2]
    os.makedirs(out, exist_ok=True)
    height, glyphs, table = load_psf(psf)
    assert height == 16, "need an 8x16 font"
    font, missing = bytearray(), []
    glyph_of = lambda c: glyphs[table[c]]
    for code in range(256):
        ch = cp437(code)
        if ch in table:
            font += glyphs[table[ch]]
        elif ch in HAND:
            font += HAND[ch]
        elif compose(ch, glyph_of):
            font += compose(ch, glyph_of)
        else:
            font += bytes(16)
            if code:
                missing.append(code)
    with open(os.path.join(out, "font.hex"), "w") as f:
        f.writelines(f"{b:02x}\n" for b in font)
    pal = palette()
    with open(os.path.join(out, "palette_lo.hex"), "w") as f:
        f.writelines(f"{c & 0xFF:02x}\n" for c in pal)               # GGGGBBBB
    with open(os.path.join(out, "palette_hi.hex"), "w") as f:
        f.writelines(f"{c >> 8:02x}\n" for c in pal)                 # 0000RRRR
    with open(os.path.join(out, "palette.hex"), "w") as f:
        f.writelines(f"{((c >> 8) << 9) | (c & 0xFF):04x}\n" for c in pal)   # RRRR 0 GGGGBBBB
    print(f"video data: font {len(font)} bytes ({len(missing)} blank: {missing}), palette {len(pal)} colors -> {out}")


if __name__ == "__main__":
    main()
