#!/usr/bin/env python3
# ============================================================================
# Mirage 64 — CIRCUIT CHASE's data: the maze, tiles, sprites, palette (sw/tools/make_chase_data.py)
# ============================================================================
#   python3 sw/tools/make_chase_data.py build/games/chase_data.inc
#
# Our own maze-chase game (sw/games/chase.s): BLIP, a spark, runs the traces of a
# circuit board eating energy dots, chased by four GLITCHES. Everything here is
# made by this script: the maze (designed for this game, checked: every dot
# reachable, no dead ends), the board's tiles (a green board with copper traces,
# drawn from each wall cell's neighbours), the sprites (drawn with code), the
# palette (4 bits a channel: 0000RRRR GGGGBBBB).
# ============================================================================
import math
import sys

# ---- The maze: the left half and the centre column, mirrored ----------------------
#   #  wall      .  a dot       o  a debug chip (power)    -  the gate of home
#   H  home (the glitches')     t  the tunnel (wraps round, no dots)
#   P  BLIP's start             (space) outside the board
LEFT = [
    "##############",
    "#......#.....#",
    "#o##.#.#.###.#",
    "#.##.#...###..",
    "#....###.#....",
    "####.....#.###",
    "   #.###.#.###",
    "####.#........",
    "   #.#.######-",
    "####.#.#HHHHHH",
    "tttt...#HHHHHH",
    "####.#.#######",
    "#....#........",
    "#.##.#.###.#.#",
    "#.##.#.###.#..",
    "#o.....#......",
    "###.#.##.###.#",
    "#...#....###.#",
    "#.#.#.##.....P",
    "#.....#..#.#.#",
    "#.###.#.##.#..",
    "#............#",
    "##############",
]
ROWS = [l + l[:13][::-1] for l in LEFT]
W, H = len(ROWS[0]), len(ROWS)

# cell codes for the game
C_PATH, C_WALL, C_DOT, C_POWER, C_GATE, C_HOME, C_TUNNEL, C_VOID = range(8)
CODE = {'.': C_DOT, 'o': C_POWER, '#': C_WALL, '-': C_GATE, 'H': C_HOME, 't': C_TUNNEL, ' ': C_VOID, 'P': C_PATH}


def check():
    start = [(y, x) for y, r in enumerate(ROWS) for x, c in enumerate(r) if c == 'P']
    assert len(start) == 1, "one start"
    walk = lambda c: c not in '# -H'
    seen, q = {start[0]}, [start[0]]
    while q:
        y, x = q.pop()
        for dy, dx in ((0, 1), (0, -1), (1, 0), (-1, 0)):
            ny, nx = y + dy, (x + dx) % W
            if 0 <= ny < H and (ny, nx) not in seen and walk(ROWS[ny][nx]):
                seen.add((ny, nx))
                q.append((ny, nx))
    dots = [(y, x) for y, r in enumerate(ROWS) for x, c in enumerate(r) if c in '.o']
    assert all(d in seen for d in dots), "every dot reachable"
    return start[0], len(dots)


# ---- Tiles: 8 x 8, 4 bits a pixel (32 bytes), palette offset 1 (entries 16..31) ------------
T_EMPTY, T_DOT, T_POWER, T_GATE, T_WALL0 = 0, 1, 2, 3, 16      # walls: 16 + the neighbour mask
# colors (in the tiles' 16): 1 the board, 2 a copper trace, 3 the board's edge, 4 a dot,
# 5 a chip's body, 6 its legs, 7 the gate, 8 the chip's label
def tile_bytes(px):
    out = []
    for y in range(8):
        for x in range(0, 8, 2):
            out.append(px[y][x] << 4 | px[y][x + 1])
    return out


def wall_tile(mask):                     # mask: bit 0 N, 1 E, 2 S, 3 W = a wall there
    px = [[1] * 8 for _ in range(8)]
    n, e, s, w = (mask >> 0) & 1, (mask >> 1) & 1, (mask >> 2) & 1, (mask >> 3) & 1
    # the edges facing a corridor: a lighter line
    for i in range(8):
        if not n: px[0][i] = 3
        if not s: px[7][i] = 3
        if not w: px[i][0] = 3
        if not e: px[i][7] = 3
    # copper traces along the middle, towards the neighbouring walls
    for i in range(3, 5):
        if n:
            for y in range(0, 5): px[y][i] = 2
        if s:
            for y in range(3, 8): px[y][i] = 2
        if w:
            for x in range(0, 5): px[i][x] = 2
        if e:
            for x in range(3, 8): px[i][x] = 2
    if mask not in (0b0101, 0b1010):     # (straight pieces: no pad)
        for y in range(2, 6):            # a pad where a trace ends or branches
            for x in range(2, 6):
                px[y][x] = 2
        if bin(mask).count('1') <= 1:
            px[3][3] = px[3][4] = px[4][3] = px[4][4] = 1       # (a hole in an end pad)
    return tile_bytes(px)


def tiles():
    t = [[0] * 32 for _ in range(32)]
    dot = [[0] * 8 for _ in range(8)]
    for y in (3, 4):
        for x in (3, 4):
            dot[y][x] = 4
    t[T_DOT] = tile_bytes(dot)
    chip = [[0] * 8 for _ in range(8)]
    for y in range(1, 7):
        for x in range(1, 7):
            chip[y][x] = 5
    for i in (2, 4):                     # legs on all four sides
        chip[0][i] = chip[0][i + 1] = 6
        chip[7][i] = chip[7][i + 1] = 6
        chip[i][0] = chip[i + 1][0] = 6
        chip[i][7] = chip[i + 1][7] = 6
    chip[3][3] = chip[3][4] = chip[4][3] = 8
    t[T_POWER] = tile_bytes(chip)
    gate = [[0] * 8 for _ in range(8)]
    for x in range(8):
        gate[3][x] = gate[4][x] = 7
    t[T_GATE] = tile_bytes(gate)
    for m in range(16):
        t[T_WALL0 + m] = wall_tile(m)
    return t


def map_tiles():
    out = []
    iswall = lambda y, x: 0 <= y < H and 0 <= x < W and ROWS[y][x] == '#'
    for y in range(H):
        for x in range(W):
            c = ROWS[y][x]
            if c == '#':
                m = iswall(y - 1, x) | iswall(y, x + 1) << 1 | iswall(y + 1, x) << 2 | iswall(y, x - 1) << 3
                out.append(T_WALL0 + m)
            elif c == '.':
                out.append(T_DOT)
            elif c == 'o':
                out.append(T_POWER)
            elif c == '-':
                out.append(T_GATE)
            else:
                out.append(T_EMPTY)
    return out


# ---- Sprites: 16 x 16, 4 bits a pixel (128 bytes) ----------------------------------------
def spr_bytes(px):
    out = []
    for y in range(16):
        for x in range(0, 16, 2):
            out.append(px[y][x] << 4 | px[y][x + 1])
    return out


def blank():
    return [[0] * 16 for _ in range(16)]


def blip(frame):                         # a spark: a glowing core, four rays turning
    px = blank()
    for y in range(16):
        for x in range(16):
            d = math.hypot(x - 7.5, y - 7.5)
            if d < 2.2: px[y][x] = 2     # white-hot middle
            elif d < 3.6: px[y][x] = 1   # yellow
            elif d < 4.6: px[y][x] = 3   # orange glow
    a0 = frame * math.pi / 6
    for k in range(4):
        a = a0 + k * math.pi / 2
        for r in [4.5 + i * 0.5 for i in range(6)]:
            x, y = int(round(7.5 + r * math.cos(a))), int(round(7.5 + r * math.sin(a)))
            if 0 <= x < 16 and 0 <= y < 16:
                px[y][x] = 1 if r < 6.5 else 3
    return px


def burst(frame):                        # BLIP fizzling out: a ring of sparks growing
    px = blank()
    r = 2 + frame * 1.6
    for k in range(12):
        a = k * math.pi / 6 + frame * 0.3
        x, y = int(round(7.5 + r * math.cos(a))), int(round(7.5 + r * math.sin(a)))
        if 0 <= x < 16 and 0 <= y < 16:
            px[y][x] = 2 if frame < 2 else 3
    return px


GLITCH = [                               # a bug: a shell (1), its seam (2), legs (3), eyes (4 white, 5 pupil)
    "................",
    ".....111111.....",
    "...1111111111...",
    "..111111111111..",
    "..1144111441111.",
    ".11144511445111.",
    ".11144511445111.",
    ".11111111111111.",
    ".11111122111111.",
    ".11111122111111.",
    ".11111122111111.",
    "..111112211111..",
    "...1111111111...",
    "................",
    "................",
    "................",
]
LEGS = [["..3..3....3..3..", ".3..3......3..3."],
        [".3..3......3..3.", "..3..3....3..3.."]]


def glitch(frame, eyes_only=False):
    px = blank()
    for y, row in enumerate(GLITCH):
        for x, c in enumerate(row):
            v = 0 if c == '.' else int(c)
            if eyes_only and v not in (4, 5):
                v = 0
            px[y][x] = v
    if not eyes_only:
        for i, row in enumerate(LEGS[frame]):
            for x, c in enumerate(row):
                if c == '3':
                    px[13 + i][x] = 3
    return px


SPRITES = [("blip0", blip(0)), ("blip1", blip(1)), ("blip2", blip(2)),
           ("glitch0", glitch(0)), ("glitch1", glitch(1)), ("eyes", glitch(0, True)),
           ("burst0", burst(0)), ("burst1", burst(1)), ("burst2", burst(2)), ("burst3", burst(3))]


# ---- The palette: (R, G, B) 0..15 ----------------------------------------------------------
def rgb(r, g, b):
    return [(g << 4) | b, r]


PAL_TILES = [(0, 0, 0), (0, 4, 2), (12, 9, 3), (2, 9, 4), (15, 15, 11), (1, 1, 2), (10, 10, 11),
             (15, 6, 12), (15, 15, 15)] + [(0, 0, 0)] * 7          # entries 16..31
SPRITE_PALS = {                          # palette offset: colors 1..5 (shell, seam, legs, eye, pupil)
    4: [(15, 14, 4), (15, 15, 15), (15, 8, 1), (0, 0, 0), (0, 0, 0)],      # BLIP: yellow, white, orange
    5: [(15, 2, 2), (8, 0, 0), (12, 2, 2), (15, 15, 15), (1, 2, 12)],      # CRASH: red
    6: [(15, 6, 12), (9, 2, 7), (13, 5, 10), (15, 15, 15), (1, 2, 12)],    # LAG: pink
    7: [(2, 12, 15), (0, 6, 9), (2, 10, 13), (15, 15, 15), (1, 2, 12)],    # LOOP: cyan
    8: [(15, 9, 2), (9, 5, 0), (13, 8, 2), (15, 15, 15), (1, 2, 12)],      # STUCK: orange
    9: [(2, 13, 3), (0, 7, 1), (1, 10, 2), (15, 15, 15), (12, 2, 2)],      # debugged: green
    10: [(15, 15, 15), (12, 12, 12), (14, 14, 14), (15, 6, 6), (12, 2, 2)],  # running out: white
}


def main():
    start, ndots = check()
    t = tiles()
    out = ["; CIRCUIT CHASE's data (made by sw/tools/make_chase_data.py: don't edit)",
           f"MAZE_W = {W}", f"MAZE_H = {H}", f"START_X = {start[1]}", f"START_Y = {start[0]}",
           f"NDOTS = {ndots}"]
    for name, val in (("C_PATH", C_PATH), ("C_WALL", C_WALL), ("C_DOT", C_DOT), ("C_POWER", C_POWER),
                      ("C_GATE", C_GATE), ("C_HOME", C_HOME), ("C_TUNNEL", C_TUNNEL), ("C_VOID", C_VOID),
                      ("T_EMPTY", T_EMPTY), ("T_DOT", T_DOT), ("T_POWER", T_POWER), ("T_GATE", T_GATE)):
        out.append(f"{name} = {val}")

    def table(label, data, per=27):
        out.append(f"{label}:")
        for i in range(0, len(data), per):
            out.append("        .byte " + ", ".join(f"${v:02X}" for v in data[i:i + per]))

    table("maze_init", [CODE[c] for r in ROWS for c in r])
    # The way home for a caught glitch's eyes: from every corridor cell, the direction of
    # the shortest path to the cell above the gate (13, 7) (a breadth-first search back from
    # it); the gate and the cell above it: down. (0 R, 1 L, 2 D, 3 U)
    ex, ey = 13, 7
    dist = {(ey, ex): 0}
    q = [(ey, ex)]
    walk = lambda c: c not in '# -H'
    while q:
        y, x = q.pop(0)
        for dy, dx in ((0, 1), (0, -1), (1, 0), (-1, 0)):
            ny, nx = y + dy, (x + dx) % W
            if 0 <= ny < H and (ny, nx) not in dist and walk(ROWS[ny][nx]):
                dist[(ny, nx)] = dist[(y, x)] + 1
                q.append((ny, nx))
    home = []
    for y in range(H):
        for x in range(W):
            d = 2
            if (y, x) in dist and (y, x) != (ey, ex):
                for k, (dy, dx) in enumerate(((0, 1), (0, -1), (1, 0), (-1, 0))):
                    n = (y + dy, (x + dx) % W)
                    if n in dist and dist[n] == dist[(y, x)] - 1:
                        d = k
                        break
            home.append(d)
    table("home_dir", home)
    table("maze_tiles", map_tiles())
    table("tile_data", [b for tile in t for b in tile], 16)
    out.append("tile_end:")
    pal = []
    for c in PAL_TILES:
        pal += rgb(*c)
    table("pal_tiles", pal, 16)
    out.append("pal_sprites:                    ; offsets 4..10: 16 entries each (0, then 5 colors, then 0s)")
    for off in range(4, 11):
        p = rgb(0, 0, 0)
        for c in SPRITE_PALS[off]:
            p += rgb(*c)
        p += rgb(0, 0, 0) * 10
        out.append("        .byte " + ", ".join(f"${v:02X}" for v in p))
    # The start jingle (an original little tune): the lead in 8-frame steps, the bass under it.
    # SID frequency = Hz x 2^24 / 985,248 (the C64 clock).
    def f(note):
        names = {'C': -9, 'D': -7, 'E': -5, 'F': -4, 'G': -2, 'A': 0, 'B': 2}
        n = names[note[0]] + (1 if '#' in note else 0) + 12 * (int(note[-1]) - 4)
        hz = 440 * 2 ** (n / 12)
        return round(hz * 16777216 / 985248)
    lead = [("E5", 8), ("G5", 8), ("B5", 8), ("E6", 8), ("D6", 8), ("B5", 8), ("G5", 8), ("B5", 8),
            ("C6", 8), ("A5", 8), ("F#5", 8), ("A5", 8), ("B5", 8), ("G#5", 8), ("B5", 24)]
    bass = [("E3", 32), ("G3", 32), ("A3", 32), ("B2", 32)]
    for label, seq in (("jingle_lead", lead), ("jingle_bass", bass)):
        out.append(f"{label}:                   ; frequency (2 bytes), frames; 0 frames = the end")
        for note, frames in seq:
            v = f(note)
            out.append(f"        .byte ${v & 255:02X}, ${v >> 8:02X}, {frames}    ; {note}")
        out.append("        .byte 0, 0, 0")
    out.append("sprite_data:")
    for name, px in SPRITES:
        out.append(f"spr_{name}:")
        data = spr_bytes(px)
        for i in range(0, 128, 16):
            out.append("        .byte " + ", ".join(f"${v:02X}" for v in data[i:i + 16]))
    out.append("sprite_end:")
    open(sys.argv[1], "w").write("\n".join(out) + "\n")
    print(f"{sys.argv[1]}: maze {W} x {H}, {ndots} dots, {len(SPRITES)} sprite images")


if __name__ == "__main__":
    main()
