#!/usr/bin/env python3
# ============================================================================
# Mirage 64 — the data for SPIN3D, the 3D benchmark (sw/tools/make_spin3d_data.py)
# ============================================================================
#   python3 sw/tools/make_spin3d_data.py OUT.inc
#
# Writes a ca65 include file with everything SPIN3D (sw/demos/spin3d.s) looks up
# instead of computing:
#   - the shapes: each one is the CONVEX HULL of a list of points, worked out here
#     exactly (integer arithmetic), so every shape is a proper closed solid: its
#     faces (corners in order, an outward normal), its edges (and the two faces
#     each edge belongs to: hidden lines are the edges of faces facing away)
#   - a sine table (256 steps to a circle, -127..127)
#   - the perspective table: 51200 / z (screen x = 160 + x * 200 / z)
#   - the start of each bitmap row (y x 320)
#   - the color ramps for shaded faces (16 shades each)
#   - the test scenes, CHECKED here: every object stays inside the 320 x 176 picture
#     and far enough in front of the eye, whatever its turn (the program skips
#     anything that doesn't, so a scene that broke the rule would lose objects)
# ============================================================================
import math
import sys
from itertools import combinations

PHI = (1 + 5 ** 0.5) / 2
FOCAL = 200                 # screen x = 160 + x * FOCAL / z
ZNEAR = 200                 # nothing closer (the table can't magnify more than 255/256)
VIEW_W, VIEW_H = 320, 176
MAXR = 100                  # every point within 100 of the middle: rotated, it stays a byte


# ---------------------------------------------------------------- hulls ----
def sub(a, b): return (a[0] - b[0], a[1] - b[1], a[2] - b[2])
def cross(a, b): return (a[1] * b[2] - a[2] * b[1], a[2] * b[0] - a[0] * b[2], a[0] * b[1] - a[1] * b[0])
def dot(a, b): return a[0] * b[0] + a[1] * b[1] + a[2] * b[2]


EPS = 1e-6


def hull(points):
    """Faces of the convex hull: [(unit outward normal, [corner indices in order])].
    Points within EPS of a plane count as on it (the regular solids have
    irrational corners: their faces are only flat to rounding)."""
    pts = [tuple(float(c) for c in p) for p in points]
    planes = []                                         # [unit normal, offset, set of points]
    for i, j, k in combinations(range(len(pts)), 3):
        n = cross(sub(pts[j], pts[i]), sub(pts[k], pts[i]))
        ln = math.sqrt(dot(n, n))
        if ln < EPS:
            continue
        n = (n[0] / ln, n[1] / ln, n[2] / ln)
        side = [dot(n, sub(p, pts[i])) for p in pts]
        if all(s <= EPS for s in side):
            pass
        elif all(s >= -EPS for s in side):
            n = (-n[0], -n[1], -n[2])
        else:
            continue
        off = dot(n, pts[i])
        on = {m for m, p in enumerate(pts) if abs(dot(n, p) - off) <= EPS}
        for pl in planes:
            if dot(pl[0], n) > 1 - 1e-9 and abs(pl[1] - off) <= 1e-6:
                pl[2].update(on)
                break
        else:
            planes.append([n, off, on])
    return [(n, order_face(pts, n, sorted(on))) for n, _, on in planes]


def order_face(pts, n, idx):
    """The face's corners counter-clockwise around its outward normal; points
    inside the face or in the middle of an edge are dropped."""
    ax = max(range(3), key=lambda a: abs(n[a]))            # drop the normal's biggest axis
    u, v = [a for a in range(3) if a != ax]
    p2 = {i: (pts[i][u], pts[i][v]) for i in idx}
    s = sorted(idx, key=lambda i: p2[i])

    def turn(o, a, b):
        return (p2[a][0] - p2[o][0]) * (p2[b][1] - p2[o][1]) - (p2[a][1] - p2[o][1]) * (p2[b][0] - p2[o][0])
    lower, upper = [], []
    for i in s:
        while len(lower) >= 2 and turn(lower[-2], lower[-1], i) <= EPS:
            lower.pop()
        lower.append(i)
    for i in reversed(s):
        while len(upper) >= 2 and turn(upper[-2], upper[-1], i) <= EPS:
            upper.pop()
        upper.append(i)
    ring = lower[:-1] + upper[:-1]
    a, b, c = (pts[ring[0]], pts[ring[1]], pts[ring[2]])
    if dot(cross(sub(b, a), sub(c, a)), n) < 0:
        ring.reverse()
    return ring


def make_shape(name, points, scale_to=MAXR):
    """Scale the points so the farthest is scale_to from the middle; hull them
    exactly; then round the corners to whole numbers (bytes)."""
    far = max(math.sqrt(dot(p, p)) for p in points)
    exact = [tuple(c * scale_to / far for c in p) for p in points]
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
    edge_list = [(min(e), max(e), fs[0], fs[1]) for e, fs in edges.items()]
    for v in verts:
        assert math.sqrt(dot(v, v)) <= MAXR + 0.5, (name, v)
    normals = [tuple(int(round(127 * c)) for c in n) for n, _ in faces]
    assert len(verts) - len(edge_list) + len(faces) == 2, name        # Euler: a closed solid
    return dict(name=name, verts=verts, faces=[f for _, f in faces], normals=normals, edges=edge_list,
                radius=max(math.sqrt(dot(v, v)) for v in verts))


def cube():
    return [(x, y, z) for x in (-1, 1) for y in (-1, 1) for z in (-1, 1)]


def octahedron():
    return [(1, 0, 0), (-1, 0, 0), (0, 1, 0), (0, -1, 0), (0, 0, 1), (0, 0, -1)]


def icosahedron():
    p = []
    for a in (-1, 1):
        for b in (-PHI, PHI):
            p += [(0, a, b), (a, b, 0), (b, 0, a)]
    return p


def dodecahedron():
    p = [(x, y, z) for x in (-1, 1) for y in (-1, 1) for z in (-1, 1)]
    for a in (-1 / PHI, 1 / PHI):
        for b in (-PHI, PHI):
            p += [(0, a, b), (a, b, 0), (b, 0, a)]
    return p


def cuboctahedron():
    p = []
    for a in (-1, 1):
        for b in (-1, 1):
            p += [(a, b, 0), (a, 0, b), (0, a, b)]
    return p


def ship():
    """An original design: a flat arrowhead fighter with a raised canopy, swept wings
    and a wide square tail. (x: wing to wing, y: up, z: forward.)"""
    return [
        (0, 2, 100),                        # nose
        (14, 9, 66), (-14, 9, 66),          # top of the nose
        (16, -7, 62), (-16, -7, 62),        # underneath it
        (0, 27, 22),                        # top of the canopy
        (9, 22, 8), (-9, 22, 8),            # canopy, behind
        (98, -5, -42), (-98, -5, -42),      # wing tips
        (72, 6, -58), (-72, 6, -58),        # wing roots, behind, top
        (70, -10, -58), (-70, -10, -58),    # ... underneath
        (32, 22, -62), (-32, 22, -62),      # the tail: top corners
        (34, -16, -62), (-34, -16, -62),    # bottom corners
        (0, -20, 14),                       # keel
    ]


SHAPES = [
    make_shape('cube', cube(), scale_to=90),
    make_shape('octahedron', octahedron()),
    make_shape('icosahedron', icosahedron()),
    make_shape('dodecahedron', dodecahedron()),
    make_shape('cuboctahedron', cuboctahedron()),
    make_shape('ship', ship()),
]
SHAPE_ID = {s['name']: i for i, s in enumerate(SHAPES)}

# ---------------------------------------------------------------- colors ----
# Ramps: palette entries 32 + 16 x hue + shade (shade 0 dark .. 15 bright).
HUES = [
    ('white', (1.00, 1.00, 1.00)),
    ('red', (1.00, 0.35, 0.20)),
    ('green', (0.35, 1.00, 0.40)),
    ('blue', (0.35, 0.60, 1.00)),
    ('gold', (1.00, 0.80, 0.25)),
    ('violet', (0.85, 0.45, 1.00)),
    ('cyan', (0.30, 0.95, 0.95)),
]
HUE = {name: i for i, (name, _) in enumerate(HUES)}
PAL_FIRST = 32


def palette_bytes():
    out = []
    for _, (r, g, b) in HUES:
        for s in range(16):
            k = 0.10 + 0.90 * s / 15
            R, G, B = (min(15, int(round(15 * c * k))) for c in (r, g, b))
            out += [G << 4 | B, R]
    return out


# ---------------------------------------------------------------- scenes ----
# An object: a shape, a hue, a place, a turn and a spin; optionally a ring it
# travels around (radius, where on it): x = ox + R cos, z = oz + R sin.
def obj(shape, hue, ox=0, oy=0, oz=400, ring=0, phase=0, ang=(0, 0, 0), spin=(1, 2, 1)):
    return dict(shape=SHAPE_ID[shape], hue=HUE[hue], ox=ox, oy=oy, oz=oz, ring=ring, phase=phase & 255,
                ang=ang, spin=spin)


def ring_of(n, shapes, hues, r, oz, oy=0, spin=(2, 3, 1)):
    return [obj(shapes[i % len(shapes)], hues[i % len(hues)], oy=oy, oz=oz, ring=r, phase=i * 256 // n,
                ang=(i * 37, i * 71, i * 13), spin=(spin[0] + i % 2, spin[1], spin[2] + i % 3)) for i in range(n)]


CUBE_HUES = ['white', 'cyan', 'gold', 'green', 'violet', 'red', 'blue', 'white']
SOLIDS = ['cube', 'octahedron', 'icosahedron', 'dodecahedron', 'cuboctahedron']
SCENES = [
    ('ONE CUBE, WIREFRAME', 0, 0, [obj('cube', 'white', oz=330, spin=(2, 3, 1))]),
    ('EIGHT CUBES, WIREFRAME', 0, 1, ring_of(8, ['cube'], CUBE_HUES, 260, 650)),
    ('SIXTEEN CUBES, WIREFRAME', 0, 1, ring_of(8, ['cube'], CUBE_HUES, 200, 700, oy=-80)
        + ring_of(8, ['cube'], CUBE_HUES[::-1], 200, 700, oy=80)),
    ('ONE SHIP, WIREFRAME', 0, 0, [obj('ship', 'white', oz=345, ang=(20, 0, 0), spin=(1, 3, 2))]),
    ('FOUR SHIPS, WIREFRAME', 0, 0, [
        obj('ship', 'white', ox=-130, oy=40, oz=520, ang=(10, 40, 0), spin=(1, 2, 1)),
        obj('ship', 'cyan', ox=150, oy=-30, oz=600, ang=(60, 200, 30), spin=(2, -1, 1)),
        obj('ship', 'gold', ox=0, oy=0, oz=380, ang=(0, 128, 0), spin=(1, 2, 3)),
        obj('ship', 'green', ox=-40, oy=60, oz=900, ang=(90, 10, 60), spin=(-2, 1, 2))]),
    ('ONE CUBE, SOLID', 1, 0, [obj('cube', 'blue', oz=330, spin=(2, 3, 1))]),
    ('FIVE SOLIDS', 1, 1, [obj(s, h, oz=640, ring=240, phase=i * 256 // 5, ang=(i * 50, i * 30, 0),
                               spin=(2, 1 + i % 2, 1)) for i, (s, h) in enumerate(zip(
                                   SOLIDS, ['blue', 'red', 'green', 'gold', 'violet']))]),
    ('ONE SHIP, SOLID', 1, 0, [obj('ship', 'cyan', oz=345, ang=(20, 0, 0), spin=(1, 3, 2))]),
    ('FOUR SHIPS, SOLID', 1, 0, [
        obj('ship', 'white', ox=-130, oy=40, oz=520, ang=(10, 40, 0), spin=(1, 2, 1)),
        obj('ship', 'cyan', ox=150, oy=-30, oz=600, ang=(60, 200, 30), spin=(2, -1, 1)),
        obj('ship', 'gold', ox=0, oy=0, oz=380, ang=(0, 128, 0), spin=(1, 2, 3)),
        obj('ship', 'green', ox=-40, oy=60, oz=900, ang=(90, 10, 60), spin=(-2, 1, 2))]),
]


def check_scene(name, objs):
    """Every object, at every place on its ring, whatever its turn (a ball of its
    radius), must project inside the picture and stay beyond ZNEAR."""
    for o in objs:
        rad = SHAPES[o['shape']]['radius'] + 2          # (rounding of the turned points)
        for ph in range(256):
            a = 2 * math.pi * ph / 256
            x = o['ox'] + o['ring'] * math.cos(a)
            z = o['oz'] + o['ring'] * math.sin(a)
            y = o['oy']
            zn = z - rad
            assert zn >= ZNEAR + 4, (name, 'too close', zn)
            assert z + rad < 1020, (name, 'too far')
            for sx in (x - rad, x + rad):
                px = 160 + sx * FOCAL / zn if sx > 0 else 160 + sx * FOCAL / zn
                assert 1 <= px <= VIEW_W - 2, (name, 'off the side', px)
            for sy in (y - rad, y + rad):
                py = 88 - sy * FOCAL / zn
                assert 1 <= py <= VIEW_H - 2, (name, 'off the top/bottom', py)


# ---------------------------------------------------------------- output ----
def b(v): return v & 255


def rows(label, values, per=16):
    out = [f'{label}:']
    for i in range(0, len(values), per):
        out.append('        .byte ' + ', '.join(f'${b(v):02X}' for v in values[i:i + per]))
    return out


def main():
    out = ['; Generated by sw/tools/make_spin3d_data.py: do not edit.', '']
    out += [f'FOCAL = {FOCAL}', f'ZNEAR = {ZNEAR}', f'PAL_FIRST = {PAL_FIRST}', f'NSHAPES = {len(SHAPES)}',
            f'NSCENES = {len(SCENES)}', f'NHUES = {len(HUES)}', '']
    sin = [int(round(127 * math.sin(2 * math.pi * i / 256))) for i in range(256 + 64)]
    out += rows('SINT', sin)                              # cos(i) = SINT + 64
    rt = [min(255, int(round(FOCAL * 256 / (2 * i)))) if i else 255 for i in range(512)]
    out += rows('RT0', rt[:256]) + rows('RT1', rt[256:])
    out += rows('YLO', [y * 320 & 255 for y in range(VIEW_H)])
    out += rows('YHI', [y * 320 >> 8 for y in range(VIEW_H)])
    out += rows('PALDATA', palette_bytes())
    sq = [i * i // 4 for i in range(512)]
    sq2 = [sq[abs(i - 255)] for i in range(512)]
    out += rows('SQ1L_D', [v & 255 for v in sq]) + rows('SQ1H_D', [v >> 8 for v in sq])
    out += rows('SQ2L_D', [v & 255 for v in sq2]) + rows('SQ2H_D', [v >> 8 for v in sq2])
    out += rows('F525L', [k * 525 & 255 for k in range(64)]) + rows('F525H', [k * 525 >> 8 for k in range(64)])
    out.append(f'PALBYTES = {len(HUES) * 32}')

    # Shapes
    for si, s in enumerate(SHAPES):
        p = f'S{si}'
        out.append(f'; ---- shape {si}: {s["name"]}: {len(s["verts"])} points, {len(s["edges"])} edges, '
                   f'{len(s["faces"])} faces')
        out += rows(p + 'VX', [v[0] for v in s['verts']])
        out += rows(p + 'VY', [v[1] for v in s['verts']])
        out += rows(p + 'VZ', [v[2] for v in s['verts']])
        out += rows(p + 'NX', [n[0] for n in s['normals']])
        out += rows(p + 'NY', [n[1] for n in s['normals']])
        out += rows(p + 'NZ', [n[2] for n in s['normals']])
        flat, offs = [], []
        for f in s['faces']:
            offs.append(len(flat))
            flat += [len(f)] + f                         # count, then the corners
        assert len(flat) < 256
        out += rows(p + 'FOFF', offs)
        out += rows(p + 'FIDX', flat)
        out += rows(p + 'E0', [e[0] for e in s['edges']])
        out += rows(p + 'E1', [e[1] for e in s['edges']])
        out += rows(p + 'EF0', [e[2] for e in s['edges']])
        out += rows(p + 'EF1', [e[3] for e in s['edges']])
    for field in ('VX', 'VY', 'VZ', 'NX', 'NY', 'NZ', 'FOFF', 'FIDX', 'E0', 'E1', 'EF0', 'EF1'):
        out.append(f'SH_{field}_L: .byte ' + ', '.join(f'<S{i}{field}' for i in range(len(SHAPES))))
        out.append(f'SH_{field}_H: .byte ' + ', '.join(f'>S{i}{field}' for i in range(len(SHAPES))))
    out.append('SH_NV: .byte ' + ', '.join(str(len(s['verts'])) for s in SHAPES))
    out.append('SH_NF: .byte ' + ', '.join(str(len(s['faces'])) for s in SHAPES))
    out.append('SH_NE: .byte ' + ', '.join(str(len(s['edges'])) for s in SHAPES))
    out.append('')

    # Scenes: name, mode (0 lines, 1 solid), ring speed, objects; totals for the screen
    for k, (name, mode, rspeed, objs) in enumerate(SCENES):
        check_scene(name, objs)
        assert len(objs) <= 16
        nv = sum(len(SHAPES[o['shape']]['verts']) for o in objs)
        ne = sum(len(SHAPES[o['shape']]['edges']) for o in objs)
        nf = sum(len(SHAPES[o['shape']]['faces']) for o in objs)
        assert nv <= 255 and nf <= 255, name
        out.append(f'SC{k}NAME: .byte "{name}", 0')
        out.append(f'SC{k}OBJ:')
        for o in objs:
            out.append('        .byte {}, {}, {}, {}'.format(o['shape'], o['hue'], o['ring'] // 4, o['phase'])
                       + ', <{0}, >{0}, <{1}, >{1}, <{2}, >{2}'.format(o['ox'], o['oy'], o['oz'])
                       + ', {}, {}, {}, {}, {}, {}'.format(*[b(a) for a in o['ang']], *[b(s) for s in o['spin']]))
        out.append(f'SC{k}INFO: .word {nv}, {ne}, {nf}')
    out.append('OBJ_BYTES = 16')
    out.append('SC_NAME_L: .byte ' + ', '.join(f'<SC{k}NAME' for k in range(len(SCENES))))
    out.append('SC_NAME_H: .byte ' + ', '.join(f'>SC{k}NAME' for k in range(len(SCENES))))
    out.append('SC_OBJ_L: .byte ' + ', '.join(f'<SC{k}OBJ' for k in range(len(SCENES))))
    out.append('SC_OBJ_H: .byte ' + ', '.join(f'>SC{k}OBJ' for k in range(len(SCENES))))
    out.append('SC_INFO_L: .byte ' + ', '.join(f'<SC{k}INFO' for k in range(len(SCENES))))
    out.append('SC_INFO_H: .byte ' + ', '.join(f'>SC{k}INFO' for k in range(len(SCENES))))
    out.append('SC_MODE: .byte ' + ', '.join(str(m) for _, m, _, _ in SCENES))
    out.append('SC_RSPEED: .byte ' + ', '.join(str(r) for _, _, r, _ in SCENES))
    out.append('SC_NOBJ: .byte ' + ', '.join(str(len(o)) for _, _, _, o in SCENES))
    open(sys.argv[1], 'w').write('\n'.join(out) + '\n')
    for s in SHAPES:
        print(f'  {s["name"]:14} {len(s["verts"]):3} points {len(s["edges"]):3} edges {len(s["faces"]):3} faces')


if __name__ == '__main__':
    main()
