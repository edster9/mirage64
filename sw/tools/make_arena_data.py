#!/usr/bin/env python3
# ============================================================================
# Mirage 64 — ARENA's data (sw/tools/make_arena_data.py)
# ============================================================================
#   make_arena_data.py build/demos/arena_data.inc
#
# Everything ARENA (sw/demos/arena.s) draws, made here, in code:
#   - the palette: 16 colors (the bitmap's palette offset puts them at 32..47);
#     color 0 is the see-through one in the objects
#   - the sheet: 16 x 16 images, 4 bits a pixel (8 bytes a row, 128 an image,
#     the left pixel in the high half of a byte): floor and wall tiles, the
#     player, a creature (two steps of its walk), a gem
#   - the arena's map: 20 x 11 tiles (320 x 176 pixels)
#   - the stretch table: for each size, the width (bytes) and height (rows) on
#     the screen and the source's steps in 16.8 fixed point
#   - small tables: rows x 160, frames x 525 (the clock), a few angles
# ============================================================================
import math
import sys

T = 16                                   # tile and object size (pixels)
COLS, ROWS = 20, 11                      # the map, in tiles: 320 x 176

# index -> (r, g, b) 0..15
PALETTE = [
    (0, 0, 0),        # 0  see-through (objects); black
    (2, 2, 3),        # 1  floor, dark
    (3, 3, 5),        # 2  floor
    (4, 4, 6),        # 3  floor, light
    (3, 2, 2),        # 4  wall, dark
    (7, 4, 3),        # 5  wall
    (11, 7, 4),       # 6  wall, light
    (2, 10, 12),      # 7  player
    (9, 15, 15),      # 8  player, light
    (12, 2, 3),       # 9  creature
    (6, 1, 2),        # 10 creature, dark
    (15, 15, 13),     # 11 eyes
    (15, 12, 1),      # 12 gem
    (15, 15, 9),      # 13 gem, light
    (1, 1, 1),        # 14 outlines
    (15, 15, 15),     # 15 white
]


def blank():
    return [[0] * T for _ in range(T)]


def floor_tile(variant):
    img = blank()
    for y in range(T):
        for x in range(T):
            n = (x * 7 + y * 13 + (x * y) % 5 + variant * 3) % 11
            img[y][x] = 2 if n < 7 else (1 if n < 9 else 3)
            if x == 0 or y == 0:
                img[y][x] = 1                      # grout lines
    return img


def wall_tile():
    img = blank()
    for y in range(T):
        for x in range(T):
            img[y][x] = 5
            if x <= 1 or y <= 1:
                img[y][x] = 6                      # light from the top left
            if x >= T - 2 or y >= T - 2:
                img[y][x] = 4
            if 5 <= x <= 10 and 5 <= y <= 10 and (x + y) % 3 == 0:
                img[y][x] = 6
    return img


def disc(img, cx, cy, r, color):
    for y in range(T):
        for x in range(T):
            if (x + 0.5 - cx) ** 2 + (y + 0.5 - cy) ** 2 <= r * r:
                img[y][x] = color


def player():                                  # a round craft, its nose to the right
    img = blank()
    disc(img, 7.5, 8, 6.5, 14)
    disc(img, 7.5, 8, 5.5, 7)
    disc(img, 6, 6.5, 2.5, 8)
    for y in range(6, 10):
        for x in range(12, 16):
            if abs(y - 7.5) <= (15 - x) * 0.7:
                img[y][x] = 8                      # the nose: mirrored, it points left
    return img


def creature(step):                            # a blob on legs, looking right
    img = blank()
    disc(img, 8, 7, 6, 14)
    disc(img, 8, 7, 5, 9)
    disc(img, 6, 9, 3, 10)
    for x0 in (4, 8, 11):                      # legs, swapping between the two steps
        dx = (1 if (x0 // 4 + step) % 2 else -1)
        for y in range(12, 16):
            img[y][max(0, min(T - 1, x0 + (dx if y > 13 else 0)))] = 10
    disc(img, 11, 5.5, 2, 11)                  # the eye: on the right side
    img[5][12] = 14
    return img


def gem():
    img = blank()
    for y in range(2, 14):
        w = 6 - abs(y - 7.5)
        for x in range(T):
            d = abs(x + 0.5 - 8)
            if d <= w:
                img[y][x] = 13 if (x < 8 and y < 8) else 12
            elif d <= w + 1:
                img[y][x] = 14
    return img


def packed(img):                               # 4 bits a pixel, the left one high
    return [img[y][x] << 4 | img[y][x + 1] for y in range(T) for x in range(0, T, 2)]


# the sheet: image numbers (128 bytes each)
SHEET = [floor_tile(0), floor_tile(1), wall_tile(), player(), creature(0), creature(1), gem()]
IMG_FLOOR0, IMG_FLOOR1, IMG_WALL, IMG_PLAYER, IMG_CREA0, IMG_CREA1, IMG_GEM = range(7)


def arena_map():
    m = [[IMG_FLOOR0 if (x + y) % 3 else IMG_FLOOR1 for x in range(COLS)] for y in range(ROWS)]
    for x in range(COLS):
        m[0][x] = m[ROWS - 1][x] = IMG_WALL
    for y in range(ROWS):
        m[y][0] = m[y][COLS - 1] = IMG_WALL
    for (x, y) in [(5, 3), (6, 3), (13, 3), (14, 3), (5, 7), (6, 7), (13, 7), (14, 7), (9, 5), (10, 5)]:
        m[y][x] = IMG_WALL                     # a few blocks to walk around
    return m


def rows(label, values, per=16):
    out = [f'{label}:']
    for i in range(0, len(values), per):
        out.append('        .byte ' + ', '.join('${:02X}'.format(v & 255) for v in values[i:i + per]))
    return out


def main():
    out = ['; ARENA data: made by sw/tools/make_arena_data.py (do not edit)']
    pal = []
    for r, g, b in PALETTE:
        pal += [g << 4 | b, r]
    out += rows('PALDATA', pal)
    out.append(f'PALBYTES = {len(pal)}')
    sheet = []
    for img in SHEET:
        sheet += packed(img)
    out += rows('SHEETDATA', sheet)
    out.append(f'SHEETBYTES = {len(sheet)}')
    for name, n in [('IMG_FLOOR0', IMG_FLOOR0), ('IMG_FLOOR1', IMG_FLOOR1), ('IMG_WALL', IMG_WALL), ('IMG_PLAYER', IMG_PLAYER),
                    ('IMG_CREA0', IMG_CREA0), ('IMG_CREA1', IMG_CREA1), ('IMG_GEM', IMG_GEM)]:
        out.append(f'{name} = {n}')
    m = arena_map()
    out += rows('MAP', [v for row in m for v in row], per=COLS)
    # walls, one bit a tile: is (col, row) free to stand on? (1 = wall)
    out += rows('SOLID', [1 if v == IMG_WALL else 0 for row in m for v in row], per=COLS)
    # the stretch table: sizes 8..32 pixels square (4..16 bytes x 8..32 rows), in steps of 2
    sizes = list(range(8, 33, 2))
    zw = [s // 2 for s in sizes]
    zh = sizes
    sstep = [round(8 * 256 / w) for w in zw]                 # source bytes a destination byte (16.8)
    # source rows a destination row (16 / h): the whole rows x 8 bytes go in SROW (its middle
    # byte), the fraction (x 256) in SRFRAC: the blitter adds it up and moves 8 bytes more
    # (SRSTRIDE) each time it passes a whole row
    whole = [16 // h for h in zh]
    frac = [min(255, round((16 / h - 16 // h) * 256)) for h in zh]
    out += rows('ZW', zw) + rows('ZH', zh)
    out += rows('ZSSL', [v & 255 for v in sstep]) + rows('ZSSH', [v >> 8 for v in sstep])
    out += rows('ZSRM', [w * 8 for w in whole]) + rows('ZRF', frac)
    out.append(f'ZN = {len(sizes)}')
    out.append(f'ZNORMAL = {sizes.index(16)}')               # the size an object normally has
    # rows x 160, frames x 525 (the clock: frame mod 64 x 525 + line)
    out += rows('ROWL', [y * 160 & 255 for y in range(176)]) + rows('ROWH', [y * 160 >> 8 for y in range(176)])
    out += rows('F525L', [k * 525 & 255 for k in range(64)]) + rows('F525H', [k * 525 >> 8 for k in range(64)])
    # 16 directions: speed x 64 (signed), for creatures wandering
    out += rows('DIRX', [round(math.cos(i * math.pi / 8) * 64) & 255 for i in range(16)])
    out += rows('DIRY', [round(math.sin(i * math.pi / 8) * 64) & 255 for i in range(16)])
    open(sys.argv[1], 'w').write('\n'.join(out) + '\n')


if __name__ == '__main__':
    main()
