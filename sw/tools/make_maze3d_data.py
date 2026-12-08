#!/usr/bin/env python3
# ============================================================================
# Mirage 64 — the data for MAZE3D, a first-person maze (sw/tools/make_maze3d_data.py)
# ============================================================================
#   python3 sw/tools/make_maze3d_data.py OUT.inc
#
# Writes a ca65 include file with what MAZE3D (sw/demos/maze3d.s) looks up:
#   - the maze: 16 x 16 cells, 0 = floor, 1 = brick wall, 2 = stone wall
#   - the wall textures: 64 x 64, 16 colors (palette entries 3..14), drawn here
#     from simple rules (bricks and mortar, stone blocks), each in a lit and a
#     shaded version (walls facing east-west are drawn darker, as Wolfenstein
#     3D did: it makes corners readable). Stored column by column, each texel
#     as a byte with the color in both halves (one byte = two pixels on the
#     4-bit screen: a 2-pixel-wide column)
#   - the tables: sine (1024 steps to a circle), the step between grid lines
#     along a ray (1/|cos|), each column's angle across the 60-degree view and
#     its fisheye correction, wall height for a distance, row addresses
#   - the palette, and the tour: a walk through the maze as turn/walk commands
# ============================================================================
import math
import random
import sys

ANG = 1024                  # angle units in a circle
COLS = 160                  # rays (each a 2-pixel column)
VIEW_H = 176
FOV = 60.0                  # degrees across the view
WALL_K = 160                # a wall 1 cell away is 160 pixels tall

MAZE = [
    "1111111111111111",
    "1..............1",
    "1.22222.111111.1",
    "1.2...2......1.1",
    "1.2.2.2222.1.1.1",
    "1...2......1...1",
    "1.222.11111111.1",
    "1.2..........1.1",
    "1.2.11112222.1.1",
    "1.2.1......2.1.1",
    "1...1.2222.2...1",
    "1.111.2..2.2.111",
    "1.....2..2.....1",
    "1.11112..222.1.1",
    "1............1.1",
    "1111111111111111",
]
START = (1.5, 1.5, 0)       # x, y (cells), heading (angle units: 0 = east, 256 = south)
GOALS = [(14, 1), (14, 5), (8, 3), (3, 3), (1, 14), (12, 14), (14, 12), (10, 9), (1, 9), (1, 1)]   # the tour visits these cells
# Palette: index -> (r, g, b) 0..15 (the bitmap's palette offset puts them at 32..47)
LIGHT = [(11, 11, 10), (9, 3, 2), (12, 4, 3), (14, 7, 5), (5, 6, 9), (8, 9, 12)]
PALETTE = [(0, 0, 0), (3, 3, 4), (6, 5, 4)] + LIGHT + [tuple(int(c * 0.6) for c in col) for col in LIGHT] + [(15, 15, 15)]
CEIL, FLOOR = 1, 2


def brick(u, v, rnd):
    row = v // 8
    off = 8 if row % 2 else 0
    if v % 8 == 7 or (u + off) % 16 == 15:
        return 0                                         # mortar
    shade = (hash((row, (u + off) // 16)) % 3)
    n = rnd.random()
    return 1 + min(2, max(0, shade + (1 if n > 0.9 else -1 if n < 0.1 else 0)))


def stone(u, v, rnd):
    by, bx = v // 16, (u + (16 if (v // 16) % 2 else 0)) // 32
    lu, lv = (u + (16 if (v // 16) % 2 else 0)) % 32, v % 16
    if lv == 0 or lu == 0:
        return 0                                         # the joint
    if lv == 1 or lu == 1:
        return 5                                         # light edge
    if lv == 15 or lu == 31:
        return 4                                         # shadow edge
    return 5 if rnd.random() > 0.7 else 4


def texture(kind, shaded):
    rnd = random.Random(kind)
    out = []
    for u in range(64):                                  # column by column
        for v in range(64):
            c = (brick if kind == 1 else stone)(u, v, rnd)
            idx = 3 + c + (6 if shaded else 0)
            out.append(idx << 4 | idx)
    return out


def rows(label, values, per=16, fmt='${:02X}'):
    out = [f'{label}:']
    for i in range(0, len(values), per):
        out.append('        .byte ' + ', '.join(fmt.format(v & 255) for v in values[i:i + per]))
    return out


def words(label, values, per=12):
    out = [f'{label}:']
    for i in range(0, len(values), per):
        out.append('        .word ' + ', '.join(f'${v & 0xFFFF:04X}' for v in values[i:i + per]))
    return out


def path(a, b):
    """The shortest way from cell a to cell b (breadth-first search), as a list of cells."""
    from collections import deque
    prev = {a: None}
    q = deque([a])
    while q:
        c = q.popleft()
        if c == b:
            break
        for dx, dy in ((1, 0), (-1, 0), (0, 1), (0, -1)):
            n = (c[0] + dx, c[1] + dy)
            if MAZE[n[1]][n[0]] == '.' and n not in prev:
                prev[n] = c
                q.append(n)
    out = [b]
    while out[-1] != a:
        out.append(prev[out[-1]])
    return out[::-1]


def tour_points():
    """Cell centers where the tour turns: the paths between the goals, straight runs merged."""
    cells = [(int(START[0]), int(START[1]))]
    for g in GOALS:
        cells += path(cells[-1], g)[1:]
    pts = [cells[0]]
    for i in range(1, len(cells) - 1):
        d1 = (cells[i][0] - cells[i - 1][0], cells[i][1] - cells[i - 1][1])
        d2 = (cells[i + 1][0] - cells[i][0], cells[i + 1][1] - cells[i][1])
        if d1 != d2:
            pts.append(cells[i])
    pts.append(cells[-1])
    return [(x + 0.5, y + 0.5) for x, y in pts]


TOUR = None


def tour_commands():
    """Turn to face each next point, then walk to it: (0, angle delta) / (1, distance in 1/256 cells)."""
    global TOUR
    TOUR = tour_points()
    cmds = []
    x, y, a = START
    for tx, ty in TOUR[1:]:
        want = int(round(math.atan2(ty - y, tx - x) / (2 * math.pi) * ANG)) % ANG
        d = (want - a + ANG // 2) % ANG - ANG // 2
        if d:
            cmds.append((0, d))
        a = want
        dist = int(round(math.hypot(tx - x, ty - y) * 256))
        cmds.append((1, dist))
        x, y = tx, ty
    return cmds


def main():
    assert all(len(r) == 16 for r in MAZE) and len(MAZE) == 16
    for gx, gy in GOALS:
        assert MAZE[gy][gx] == '.', (gx, gy)
    out = ['; Generated by sw/tools/make_maze3d_data.py: do not edit.', '']
    out += [f'CEIL = {CEIL}', f'FLOOR = {FLOOR}',
            f'START_X = {int(START[0] * 256)}', f'START_Y = {int(START[1] * 256)}', f'START_A = {START[2]}', '']
    cells = [0 if ch == '.' else int(ch) for r in MAZE for ch in r]
    out += rows('MAP', cells)
    # sine: 1024 + 256 (cos = SIN + 256), -127..127, low and high halves of the index in two tables
    sn = [int(round(127 * math.sin(2 * math.pi * i / ANG))) for i in range(ANG + ANG // 4)]
    out += rows('SINT', sn)
    # 1/|cos a| in 8.8 cells (clamped: a nearly parallel ray never needs more than 32 cells)
    dd = []
    for i in range(ANG):
        c = abs(math.cos(2 * math.pi * i / ANG))
        dd.append(min(8192, int(round(256 / c))) if c > 1e-9 else 8192)
    out += rows('DDL', [v & 255 for v in dd]) + rows('DDH', [v >> 8 for v in dd])
    # each column's angle (from the middle) and cos of it (x 256, for the fisheye correction)
    half = math.tan(math.radians(FOV / 2))
    ca, cc = [], []
    for c in range(COLS):
        t = ((c + 0.5) - COLS / 2) / (COLS / 2) * half
        ang = math.atan(t)
        ca.append(int(round(ang / (2 * math.pi) * ANG)) & 0xFFFF)
        cc.append(min(255, int(round(256 * math.cos(ang)))))
    out += rows('CANGL', [v & 255 for v in ca]) + rows('CANGH', [v >> 8 for v in ca]) + rows('CCOS', cc)
    # wall height for a perpendicular distance, indexed by distance in 1/64 cells (0..1023)
    ht = [min(4095, int(round(WALL_K * 64 / i))) if i else 4095 for i in range(1024)]
    out += rows('HTL', [v & 255 for v in ht]) + rows('HTH', [v >> 8 for v in ht])
    # texels a row (8.8) for each height: 64 texels over h rows, never past the last
    dv = [min(65535, 64 * 256 // max(1, h)) for h in ht]
    out += rows('DVTL', [v & 255 for v in dv]) + rows('DVTH', [v >> 8 for v in dv])
    sq = [i * i // 4 for i in range(512)]
    sq2 = [sq[abs(i - 255)] for i in range(512)]
    out += rows('SQ1L_D', [v & 255 for v in sq]) + rows('SQ1H_D', [v >> 8 for v in sq])
    out += rows('SQ2L_D', [v & 255 for v in sq2]) + rows('SQ2H_D', [v >> 8 for v in sq2])
    out += rows('F525L', [k * 525 & 255 for k in range(64)]) + rows('F525H', [k * 525 >> 8 for k in range(64)])
    out += rows('ROWL', [y * 160 & 255 for y in range(VIEW_H)]) + rows('ROWH', [y * 160 >> 8 for y in range(VIEW_H)])
    pal = []
    for r, g, b in PALETTE:
        pal += [g << 4 | b, r]
    out += rows('PALDATA', pal)
    out.append(f'PALBYTES = {len(pal)}')
    cmds = tour_commands()
    out += rows('TOURK', [k for k, _ in cmds]) + rows('TOURL', [v & 255 for _, v in cmds]) + \
        rows('TOURH', [(v >> 8) & 255 for _, v in cmds])
    out.append(f'TOUR_N = {len(cmds)}')
    # textures: 1 brick, 2 stone; lit and shaded; 4 KB each
    for kind in (1, 2):
        for shaded in (0, 1):
            out += rows(f'TEX{kind}{"D" if shaded else "L"}', texture(kind, shaded), per=32)
    out.append('TEXL_L: .byte <TEX1L, <TEX2L')
    out.append('TEXL_H: .byte >TEX1L, >TEX2L')
    out.append('TEXD_L: .byte <TEX1D, <TEX2D')
    out.append('TEXD_H: .byte >TEX1D, >TEX2D')
    open(sys.argv[1], 'w').write('\n'.join(out) + '\n')
    print(f'  maze 16x16, {sum(1 for v in cells if v)} wall cells; tour: {len(cmds)} commands')


if __name__ == '__main__':
    main()
