#!/usr/bin/env python3
# ============================================================================
# Mirage 64 — STARLANE's data (sw/tools/make_starlane_data.py)
# ============================================================================
#   python3 sw/tools/make_starlane_data.py OUT.inc
#
# Writes a ca65 include file with everything STARLANE (sw/games/starlane.s) looks
# up instead of computing:
#   - the ships and the station: our own designs, each the CONVEX HULL of a list of
#     points (the hull code is SPIN3D's: sw/tools/make_spin3d_data.py), so every
#     shape is a closed solid whose faces go round their outward normals; corners
#     in world units (a fighter is about 100 long, the station 600 across)
#   - decals: flat faces drawn on top of a hull face (the station's docking slot)
#   - the color ramps for shaded faces (16 shades each), and the cockpit's colors
#   - the cockpit's own characters: gauge bars and the scanner's ellipse
#   - the sprites: the scanner's dots and stalks, the crosshair
#   - the start of each bitmap row (y x 320), the sticks' response curve
# ============================================================================
import math
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from make_spin3d_data import hull, dot, cross, sub   # noqa: E402

VIEW_W, VIEW_H = 320, 176


# ---------------------------------------------------------------- shapes ----
# Model axes: x = side (right wing), y = roof (up), z = nose (forward).
def jackal():
    """A pirate fighter: a narrow dart with a raised spine and forward-swept
    wing roots. About 110 long."""
    return [
        (0, 0, 62),                         # nose
        (0, 13, 8),                         # spine
        (0, -9, 14),                        # keel
        (46, -3, -30), (-46, -3, -30),      # wing tips
        (15, 9, -42), (-15, 9, -42),        # tail, top
        (15, -7, -44), (-15, -7, -44),      # tail, bottom
    ]


def manta():
    """A heavier pirate: a wide flat ray with a hump, two tail booms."""
    return [
        (0, 3, 52),                         # nose
        (0, 15, -2),                        # hump
        (0, -10, 0),                        # belly
        (68, -2, -18), (-68, -2, -18),      # wing tips
        (30, 7, -40), (-30, 7, -40),        # booms, top
        (30, -7, -40), (-30, -7, -40),      # booms, bottom
        (12, 4, -46), (-12, 4, -46),        # between the booms
    ]


def station():
    """The station: a hexagonal drum, its axis along the nose; the docking slot
    is a decal on the front face. 600 across, 260 deep."""
    pts = []
    for z in (130, -130):
        for k in range(6):
            a = math.radians(60 * k + 30)
            pts.append((300 * math.cos(a), 300 * math.sin(a), z))
    # (the slot: a decal, added after the hull, below)
    return pts


def make_shape(name, points, hue, decals=(), engine=None, radius=None):
    """Hull the points exactly; round the corners to whole world units.
    decals: [(corner points, hue or -1 for dark)] laid on a hull face (drawn after it).
    engine: faces whose normal points this way (z < -0.9) glow (a fixed bright color)."""
    exact = [tuple(float(c) for c in p) for p in points]
    faces = hull(exact)
    used = sorted({i for _, f in faces for i in f})
    remap = {old: new for new, old in enumerate(used)}
    verts = [tuple(int(round(c)) for c in exact[i]) for i in used]
    faces = [(n, [remap[i] for i in f]) for n, f in faces]
    edges = {}
    for fi, (_, f) in enumerate(faces):
        for a, b in zip(f, f[1:] + f[:1]):
            edges.setdefault(frozenset((a, b)), []).append(fi)
    for e, fs in edges.items():
        assert len(fs) == 2, (name, e, fs)
    assert len(verts) - len(edges) + len(faces) == 2, name        # Euler: a closed solid
    out_faces = []
    for n, f in faces:
        kind = 0                                                   # 0 shaded, 1 glow, 2 dark
        if engine is not None and n[2] < -0.9:
            kind = 1
        out_faces.append(dict(n=n, idx=f, hue=hue, kind=kind))
    for corners, dhue in decals:
        base = len(verts)
        verts += [tuple(int(round(c)) for c in p) for p in corners]
        idx = list(range(base, base + len(corners)))
        a, b, c = (verts[i] for i in idx[:3])
        n = cross(sub(b, a), sub(c, a))
        ln = math.sqrt(dot(n, n))
        n = (n[0] / ln, n[1] / ln, n[2] / ln)
        out_faces.append(dict(n=n, idx=idx, hue=max(dhue, 0), kind=2 if dhue < 0 else 0))
    r = max(math.sqrt(dot(v, v)) for v in verts)
    assert len(verts) <= 32 and len(out_faces) <= 32, name
    for f in out_faces:
        assert len(f['idx']) <= 8, name
    return dict(name=name, verts=verts, faces=out_faces, radius=int(math.ceil(r)))


def kestrel():
    """Your ship: a broad, flat wedge with a raised cockpit and two engine pods
    at the back. About 130 long."""
    return [
        (0, 2, 70),                         # nose
        (22, 10, 20), (-22, 10, 20),        # cockpit, front
        (16, 16, -16), (-16, 16, -16),      # cockpit, back
        (64, -2, -40), (-64, -2, -40),      # wing tips
        (40, 10, -58), (-40, 10, -58),      # engine pods, top
        (40, -10, -58), (-40, -10, -58),    # engine pods, bottom
        (18, -10, 30), (-18, -10, 30),      # belly, front
    ]


def canister():
    """A cargo canister: a six-sided drum, 34 long."""
    pts = []
    for z in (17, -17):
        for k in range(6):
            a = math.radians(60 * k)
            pts.append((13 * math.cos(a), 13 * math.sin(a), z))
    return pts


SLOT = [(-70, -28, 131), (70, -28, 131), (70, 28, 131), (-70, 28, 131)]   # (z: just in front)

HUES = [                                    # ramps: palette entries 32 + 16 x hue + shade
    ('steel', (0.80, 0.84, 0.92)),
    ('red', (1.00, 0.30, 0.22)),
    ('green', (0.35, 1.00, 0.40)),
    ('blue', (0.40, 0.62, 1.00)),
    ('gold', (1.00, 0.80, 0.25)),
    ('violet', (0.82, 0.45, 1.00)),
    ('cyan', (0.30, 0.95, 0.95)),
    ('ember', (1.00, 0.55, 0.12)),          # engines, explosions
]
HUE = {name: i for i, (name, _) in enumerate(HUES)}
PAL_FIRST = 32

SHAPES = [
    make_shape('jackal', jackal(), HUE['red'], engine=True),
    make_shape('manta', manta(), HUE['violet'], engine=True),
    make_shape('station', station(), HUE['steel'], decals=[(SLOT, -1)]),
    make_shape('kestrel', kestrel(), HUE['blue'], engine=True),
    make_shape('canister', canister(), HUE['gold']),
]
SHAPE_ID = {s['name']: i for i, s in enumerate(SHAPES)}


def palette_bytes():
    out = []
    for _, (r, g, b) in HUES:
        for s in range(16):
            k = 0.08 + 0.92 * s / 15
            R, G, B = (min(15, int(round(15 * c * k))) for c in (r, g, b))
            out += [G << 4 | B, R]
    return out


# The cockpit's text colors: a few of entries 1..15 changed while STARLANE runs
# (the palette is saved and put back when it leaves). Entry 9: the panel (opaque,
# entry 0 is see-through); 10: dim lines; the rest stay the C64's.
COCKPIT_PAL = {9: (1, 1, 2), 10: (3, 4, 6)}

# ---------------------------------------------------------------- the cockpit's characters ----
# 40-column text: a character is 8 pixels wide and 8 tall on the 320 x 240 screen,
# but has 16 rows of its own (each half a pixel tall). We redefine characters
# CH_FIRST.. while the game runs (and put the old ones back when it leaves).
CH_FIRST = 192
SC_COL, SC_ROW, SC_W, SC_H = 13, 23, 14, 7          # the scanner: text cells
SC_CX = SC_COL * 8 + SC_W * 4                       # its middle, in screen pixels
SC_CY = SC_ROW * 8 + SC_H * 4
SC_A, SC_B = 52, 22                                 # the ellipse's half axes (pixels)


def glyph_bars():
    """Gauge bars: character k has k of 8 columns filled (k = 0..8); then a thin
    line along the top of a cell (the cockpit's edge)."""
    out = []
    for k in range(9):
        row = (0xFF00 >> k) & 0xFF
        out.append([0, 0, 0, 0] + [row] * 8 + [0, 0, 0, 0])
    out.append([0xFF, 0xFF] + [0] * 14)
    return out


def scanner_cells():
    """The scanner's frame: an ellipse, its axes dotted, the view's edges (90
    degrees) as two lines; drawn at the characters' own resolution (8 x 16 a cell),
    cut into cells. Returns (glyphs, map: SC_H rows of SC_W glyph numbers)."""
    W, H = SC_W * 8, SC_H * 16
    img = [[0] * W for _ in range(H)]
    cx, cy = W / 2 - 0.5, H / 2 - 0.5
    a, b = SC_A, SC_B * 2
    for t in range(2000):
        th = 2 * math.pi * t / 2000
        x, y = cx + a * math.cos(th), cy + b * math.sin(th)
        img[int(round(y))][int(round(x))] = 1
    for x in range(W):                               # the axes, dotted
        if x % 4 == 0 and abs(x - cx) < a:
            img[int(cy)][x] = 1
    for y in range(H):
        if y % 6 == 0 and abs(y - cy) < b:
            img[y][int(cx)] = 1
    for s in (-1, 1):                                # the view's edges: |x| = z, forward is up
        for d in range(0, 400):
            x = cx + s * d * 0.25
            y = cy - d * 0.25 * (b / a)
            if ((x - cx) / a) ** 2 + ((y - cy) / b) ** 2 >= 1:
                break
            if d % 3 == 0:
                img[int(round(y))][int(round(x))] = 1
    glyphs, cmap = [], []
    for r in range(SC_H):
        row = []
        for c in range(SC_W):
            g = []
            for yy in range(16):
                bits = 0
                for xx in range(8):
                    bits = bits << 1 | img[r * 16 + yy][c * 8 + xx]
                g.append(bits)
            if g not in glyphs:
                glyphs.append(g)
            row.append(glyphs.index(g))
        cmap.append(row)
    return glyphs, cmap


# ---------------------------------------------------------------- sprites ----
# 4 bits a pixel; color = the sprite's palette offset x 16 + pixel. Pixel 15 is
# the brightest shade of a ramp: offset 2 + hue picks the ramp.
SPR_VRAM = 0x1D800                                   # (2 KB free above the second picture)


def sprite_bytes(rows):
    out = []
    for row in rows:
        for x in range(0, len(row), 2):
            out.append(row[x] << 4 | row[x + 1])
    return out


def stalk(k):
    """8 x 16: a line k pixels tall at the bottom of column 1 (k = 0..15)."""
    return [[15 if (x == 1 and y >= 16 - k) else 0 for x in range(8)] for y in range(16)]


def dot_img():
    return [[15 if (x < 3 and y < 2) else 0 for x in range(8)] for y in range(8)]


def crosshair():
    img = [[0] * 16 for _ in range(16)]
    for i in range(16):
        if i < 6 or i > 9:
            img[7][i] = img[i][7] = 15
    return img


SPR_IMAGES = [('stalk%d' % k, sprite_bytes(stalk(k))) for k in range(16)]
SPR_IMAGES += [('dot', sprite_bytes(dot_img())), ('cross', sprite_bytes(crosshair()))]


# ---------------------------------------------------------------- the sticks ----
def stick_curve():
    """|stick - 128| (0..127) -> a turn rate 0..STICK_MAX: a dead zone, then a curve
    (fine aiming near the middle, a fast turn at the edge)."""
    DEAD, MAX = 18, 64
    out = []
    for d in range(128):
        if d <= DEAD:
            out.append(0)
        else:
            t = (d - DEAD) / (127 - DEAD)
            out.append(max(1, int(round(MAX * (0.25 * t + 0.75 * t * t)))))
    return out




# ---------------------------------------------------------------- the market ----
# Ten goods of our own. Prices in tenths of a credit (shown 12.5), kept as BCD
# (the 6502's decimal mode adds and subtracts them digit by digit). For now one
# station, an industrial one: four sets of prices, one picked at each docking.
GOODS = [  # name, base price (tenths), how much an industrial economy changes it (-: cheaper)
    ('FOOD', 52, 0.35), ('WATER', 31, 0.25), ('MEDICINE', 186, 0.10), ('ORE', 70, -0.30),
    ('ALLOYS', 118, -0.25), ('MACHINERY', 290, -0.20), ('CIRCUITS', 462, -0.15),
    ('LUXURIES', 705, 0.10), ('CRYSTALS', 538, 0.05), ('RELICS', 1240, 0.0),
]
EQUIP = [('FUEL SCOOP', 2000), ('DOCKING COMPUTER', 5000)]       # tenths
BOUNTY = {'jackal': 250, 'manta': 500}                            # tenths


def bcd(v, nbytes=2):
    out = []
    for _ in range(nbytes):
        out.append((v % 10) | ((v // 10) % 10) << 4)
        v //= 100
    return out


def price_sets():
    import random
    rng = random.Random(7)
    sets = []
    for k in range(4):
        row = []
        for name, base, ind in GOODS:
            p = base * (1 + ind) * (1 + rng.uniform(-0.08, 0.08))
            row.append(max(1, int(round(p))))
        sets.append(row)
    return sets

# ---------------------------------------------------------------- the title theme ----
# Our own tune (A minor, about 128 beats a minute): a sixteenth note = TICK frames.
# Three voices: the lead (pulse), the bass (saw), an arpeggio (thin pulse) on the chords.
# A voice is a list of (note, sixteenths); note 0 = a rest; 255 ends it (and it starts again).
TICK = 7
NOTE_NAMES = ['C', 'C#', 'D', 'D#', 'E', 'F', 'F#', 'G', 'G#', 'A', 'A#', 'B']


def note(name):
    """'A4' -> 1 + 12 x 4 + 9 (note 0 is the rest)."""
    oct_ = int(name[-1])
    return 1 + 12 * oct_ + NOTE_NAMES.index(name[:-1])


def sid_freq(n):
    """The SID's frequency register for note n (1 = C0), PAL clock."""
    hz = 440.0 * 2 ** ((n - 1 - 57) / 12)
    return min(65535, int(round(hz * 16777216 / 985248)))


LEAD_A = 'E5:8 D5:4 C5:4 | A4:12 C5:4 | G4:8 E5:8 | D5:16'
LEAD_B = 'E5:4 A5:4 G5:4 E5:4 | F5:8 E5:4 C5:4 | D5:8 B4:4 G4:4 | G#4:8 B4:8'
CHORDS_A = [('A', 'C', 'E'), ('F', 'A', 'C'), ('C', 'E', 'G'), ('G', 'B', 'D')]
CHORDS_B = [('A', 'C', 'E'), ('F', 'A', 'C'), ('G', 'B', 'D'), ('E', 'G#', 'B')]


def lead(text):
    out = []
    for tok in text.replace('|', ' ').split():
        n, d = tok.split(':')
        out.append((note(n), int(d)))
    return out


def bass(chords):
    out = []
    for r, _, f in chords:
        out += [(note(r + '2'), 4), (note(r + '3'), 2), (note(r + '2'), 2), (note(f + '2'), 4), (note(r + '3'), 4)]
    return out


def arp(chords):
    out = []
    for r, t, f in chords:
        tones = [note(r + '4'), note(t + '4'), note(f + '4'), note(r + '5')]
        tones = [x if x >= tones[0] else x + 12 for x in tones]
        seq = tones + tones[::-1]
        out += [(x, 1) for x in seq + seq]
    return out


VOICES = [lead(LEAD_A) + lead(LEAD_B), bass(CHORDS_A) + bass(CHORDS_B), arp(CHORDS_A) + arp(CHORDS_B)]
for v in VOICES:
    assert sum(d for _, d in v) == 128, sum(d for _, d in v)
MUS_WAVE = [0x40, 0x20, 0x40]           # pulse, saw, pulse (the gate bit added when a note starts)
MUS_AD = [0x0A, 0x08, 0x02]
MUS_SR = [0xA9, 0x86, 0x52]
MUS_PW = [0x0600, 0x0800, 0x0200]

# ---------------------------------------------------------------- output ----
def b(v): return v & 255


def rows(label, values, per=16):
    out = [f'{label}:']
    for i in range(0, len(values), per):
        out.append('        .byte ' + ', '.join(f'${b(v):02X}' for v in values[i:i + per]))
    if not values:
        out.append('        ; (none)')
    return out


def words(label, values, per=8):
    out = [f'{label}:']
    for i in range(0, len(values), per):
        out.append('        .word ' + ', '.join(f'${v & 0xFFFF:04X}' for v in values[i:i + per]))
    return out


def main():
    out = ['; STARLANE data: made by sw/tools/make_starlane_data.py (do not edit)']
    out += [f'PAL_FIRST = {PAL_FIRST}', f'NSHAPES = {len(SHAPES)}', f'CH_FIRST = {CH_FIRST}',
            f'SC_COL = {SC_COL}', f'SC_ROW = {SC_ROW}', f'SC_W = {SC_W}', f'SC_H = {SC_H}',
            f'SC_CX = {SC_CX}', f'SC_CY = {SC_CY}', f'SC_A = {SC_A}', f'SC_B = {SC_B}',
            f'SPR_VRAM = ${SPR_VRAM:05X}']
    for name, i in HUE.items():
        out.append(f'HUE_{name.upper()} = {i}')
    for s in SHAPES:
        out.append(f'SH_{s["name"].upper()} = {SHAPE_ID[s["name"]]}')
    # per shape: counts, radius, and pointers to its lists
    out += rows('SH_NV', [len(s['verts']) for s in SHAPES])
    out += rows('SH_NF', [len(s['faces']) for s in SHAPES])
    out += rows('SH_RAD_L', [s['radius'] & 255 for s in SHAPES])
    out += rows('SH_RAD_H', [s['radius'] >> 8 for s in SHAPES])
    for f in ('VX', 'VY', 'VZ', 'FN', 'FH', 'FI'):
        out.append(f'SH_{f}_L: .byte ' + ', '.join(f'<{s["name"]}_{f.lower()}' for s in SHAPES))
        out.append(f'SH_{f}_H: .byte ' + ', '.join(f'>{s["name"]}_{f.lower()}' for s in SHAPES))
    for s in SHAPES:
        nm = s['name']
        # corners: world units, 16 bits (low bytes, then high bytes: two lists each)
        for axis, f in enumerate(('vx', 'vy', 'vz')):
            vals = [v[axis] for v in s['verts']]
            out += rows(f'{nm}_{f}', [v & 255 for v in vals] + [(v >> 8) & 255 for v in vals])
        # faces: normals (3 bytes, 127 = 1.0) ...
        fn = []
        for f in s['faces']:
            fn += [int(round(127 * c)) for c in f['n']]
        out += rows(f'{nm}_fn', fn)
        # ... hue | kind << 4 ...
        out += rows(f'{nm}_fh', [f['hue'] | f['kind'] << 4 for f in s['faces']])
        # ... and corners: count, then indices
        fi = []
        for f in s['faces']:
            fi += [len(f['idx'])] + f['idx']
        out += rows(f'{nm}_fi', fi)
    out += rows('YLO', [y * 320 & 255 for y in range(VIEW_H)])
    out += rows('YHI', [y * 320 >> 8 for y in range(VIEW_H)])
    out += rows('PALDATA', palette_bytes())
    out.append(f'PALBYTES = {len(palette_bytes())}')
    cp = []
    for e, (r, g, bb) in COCKPIT_PAL.items():
        cp += [e, g << 4 | bb, r]
    out += rows('COCKPIT_PAL', cp + [255])
    glyphs = glyph_bars()
    out.append(f'CH_BAR = {CH_FIRST}')
    out.append(f'CH_LINE = {CH_FIRST + 9}')
    sc_glyphs, sc_map = scanner_cells()
    out.append(f'CH_SCAN = {CH_FIRST + len(glyphs)}')
    glyphs += sc_glyphs
    assert CH_FIRST + len(glyphs) <= 256, len(glyphs)
    out.append(f'NGLYPHS = {len(glyphs)}')
    out += rows('GLYPHS', [v for g in glyphs for v in g])
    out += rows('SCANMAP', [CH_FIRST + 10 + g for r in sc_map for g in r])
    addr = SPR_VRAM
    allb = []
    for name, data in SPR_IMAGES:
        assert addr % 32 == 0
        out.append(f'SPRI_{name.upper()} = ${addr:05X}')
        allb += data
        addr += len(data)
    assert addr <= 0x1E000, hex(addr)
    out.append(f'SPRBYTES = {len(allb)}')
    out += rows('SPRDATA', allb)
    out += rows('STICK', stick_curve())
    out.append(f'NGOODS = {len(GOODS)}')
    for i, (name, _, _) in enumerate(GOODS):
        out.append(f'g_name{i}: .byte "{name}", 0')
    out.append('GOOD_L: .byte ' + ', '.join(f'<g_name{i}' for i in range(len(GOODS))))
    out.append('GOOD_H: .byte ' + ', '.join(f'>g_name{i}' for i in range(len(GOODS))))
    ps = price_sets()
    out += rows('PRICE_L', [bcd(p)[0] for row in ps for p in row])    # set k: entries k x NGOODS ..
    out += rows('PRICE_H', [bcd(p)[1] for row in ps for p in row])
    out.append(f'NEQUIP = {len(EQUIP)}')
    for i, (name, _) in enumerate(EQUIP):
        out.append(f'e_name{i}: .byte "{name}", 0')
    out.append('EQUIP_NL: .byte ' + ', '.join(f'<e_name{i}' for i in range(len(EQUIP))))
    out.append('EQUIP_NH: .byte ' + ', '.join(f'>e_name{i}' for i in range(len(EQUIP))))
    out += rows('EQUIP_PL', [bcd(p)[0] for _, p in EQUIP]) + rows('EQUIP_PH', [bcd(p)[1] for _, p in EQUIP])
    out += rows('BOUNTY_L', [bcd(BOUNTY.get(sh['name'], 0))[0] for sh in SHAPES])
    out += rows('BOUNTY_H', [bcd(BOUNTY.get(sh['name'], 0))[1] for sh in SHAPES])
    out.append(f'TICK = {TICK}')
    out += rows('FREQ_L', [sid_freq(n) & 255 for n in range(96)])
    out += rows('FREQ_H', [sid_freq(n) >> 8 for n in range(96)])
    for i, v in enumerate(VOICES):
        out += rows(f'MUS_V{i}', [b for n, d in v for b in (n, d)] + [255])
    out += rows('MUS_WAVE', MUS_WAVE) + rows('MUS_AD', MUS_AD) + rows('MUS_SR', MUS_SR)
    out += rows('MUS_PWL', [p & 255 for p in MUS_PW]) + rows('MUS_PWH', [p >> 8 for p in MUS_PW])
    with open(sys.argv[1], 'w') as f:
        f.write('\n'.join(out) + '\n')
    for s in SHAPES:
        print(f'  {s["name"]}: {len(s["verts"])} corners, {len(s["faces"])} faces, radius {s["radius"]}')
    print(f'  {len(glyphs)} characters, {len(allb)} bytes of sprites')


if __name__ == '__main__':
    main()
