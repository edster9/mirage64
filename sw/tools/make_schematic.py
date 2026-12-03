#!/usr/bin/env python3
# ============================================================================
# Mirage 64 — make_schematic.py: the Schematic tab's drawing, from the Verilog
# ============================================================================
#   make_schematic.py NETLIST.json LAYOUT.toml OUT.h
#
# NETLIST.json : Yosys's description of the design (`write_json`): every module
#                with its ports, and system_top's chips (cells) and nets.
# LAYOUT.toml  : rtl/schematic.toml — where each chip goes, titles, descriptions.
# OUT.h        : C++ tables for sim/common/schematic.cpp (pins, wires, labels,
#                and a function that reads every net's value from the simulation).
#
# The rule that keeps the schematic honest: every chip and every port of
# system_top must have a place in the layout, and everything the layout names
# must exist in the Verilog. Otherwise: a clear error, and the build stops.
# ============================================================================
import datetime
import json
import subprocess
import sys
import tomllib

PIN_PITCH = 2.0      # rows of side pins
TOP_PITCH = 5.0      # top/bottom pins
STUB = 2.0           # pin line length outside the box
TOP_MODULE = "system_top"

errors = []


def fail(msg):
    errors.append(msg)


def base_module_name(cell_type):
    # Yosys names parameterized copies "$paramod$<hash>\rom" or "$paramod\rom\ADDR_BITS=...".
    if cell_type.startswith("$paramod$"):
        return cell_type.split("\\", 1)[1]
    if cell_type.startswith("$paramod\\"):
        return cell_type.split("\\")[1]
    return cell_type


def f(v):
    """A C++ float literal."""
    return f"{float(v)!r}f"


def c_str(s):
    if s is None:
        return "nullptr"
    return '"' + s.replace("\\", "\\\\").replace('"', '\\"').replace("\n", "\\n") + '"'


def main():
    netlist_path, layout_path, out_path = sys.argv[1:4]
    nl = json.load(open(netlist_path))
    layout = tomllib.load(open(layout_path, "rb"))
    modules = nl["modules"]
    top = modules[TOP_MODULE]

    # ---- Nets of the motherboard: bit number -> (net name, bit index) --------
    bus_nets = set()
    for b in layout.get("bus", {}).values():
        bus_nets.update(b["nets"])
    ports = top["ports"]
    nets = []               # [name, width, is_port]
    net_index = {}
    bit_owner = {}
    names = sorted(top["netnames"].items(), key=lambda kv: (kv[0] not in bus_nets, kv[0] not in ports, kv[0]))
    for name, info in names:
        if info.get("hide_name"):
            continue
        net_index[name] = len(nets)
        nets.append([name, len(info["bits"]), name in ports])
        for i, bit in enumerate(info["bits"]):
            if isinstance(bit, int) and bit not in bit_owner:
                bit_owner[bit] = (name, i)

    def resolve(bits, where):
        """A pin's bits -> (net, lo, width, const). const = value if all constant, else None."""
        if all(isinstance(b, str) for b in bits):
            v = 0
            for i, b in enumerate(bits):
                v |= (1 if b == "1" else 0) << i
            return -1, 0, len(bits), v
        owners = [bit_owner.get(b) for b in bits]
        if None in owners or len({o[0] for o in owners}) != 1:
            fail(f"{where}: connected to an expression, not one net — give it a named wire in system_top.v")
            return -1, 0, len(bits), None
        name = owners[0][0]
        idx = [o[1] for o in owners]
        if idx != list(range(idx[0], idx[0] + len(idx))):
            fail(f"{where}: connected to scattered bits of {name}")
        return net_index[name], idx[0], len(bits), None

    # ---- Check: chips and connectors in the Verilog <-> the layout ----------
    cells = top["cells"]
    chips_layout = layout.get("chip", {})
    conns_layout = layout.get("connector", {})
    for inst in cells:
        if inst not in chips_layout:
            fail(f'the chip "{inst}" ({base_module_name(cells[inst]["type"])}) isn\'t on the schematic yet: '
                 f"add a [chip.{inst}] section to {layout_path}")
    for inst in chips_layout:
        if inst not in cells:
            fail(f'[chip.{inst}] in {layout_path}: there is no chip "{inst}" in system_top.v '
                 f"(renamed or removed? planned chips go under [planned.*])")
    placed_ports = {}
    for cid, c in conns_layout.items():
        for side in ("left", "right", "top", "bottom"):
            for p in c.get(side, []):
                if p and p not in ports:
                    fail(f"[connector.{cid}]: system_top.v has no port \"{p}\"")
                placed_ports[p] = cid
    for p in ports:
        if p not in placed_ports:
            fail(f'the board port "{p}" isn\'t on any connector: add it to a [connector.*] in {layout_path}')

    # ---- Boxes and pins --------------------------------------------------------
    boxes, pins = [], []
    pin_by_name = {}        # "box.pin" -> pin index

    def place_box(kind, bid, spec, port_list, module=None, file=None, extra=None):
        """port_list: [(name, is_output, bits)] in declaration order."""
        x, y = spec["at"]
        w = spec.get("w", 16)
        pitch = spec.get("pitch", TOP_PITCH)     # spacing of top/bottom pins
        sides = {s: list(spec.get(s, [])) for s in ("left", "right", "top", "bottom")}
        merges = spec.get("merge", {})
        known = {p[0] for p in port_list}
        merged_pins = set()
        for side, m in merges.items():
            for p in m["pins"]:
                merged_pins.add(p)
                if p not in known:
                    fail(f"[{kind}.{bid}] merge: no pin \"{p}\"")
        listed = set()
        for side, lst in sides.items():
            for p in lst:
                if p and p not in known:
                    fail(f'[{kind}.{bid}] {side}: the module has no pin "{p}" (pins: {", ".join(sorted(known))})')
                listed.add(p)
        for name, out, _ in port_list:          # unlisted pins: inputs left, outputs right
            if name not in listed and name not in merged_pins:
                sides["right" if out else "left"].append(name)
        for side, m in merges.items():
            sides[side].append("@merge")

        hdr = 4 + (2 if sides["top"] else 0)
        rows = max(len(sides["left"]), len(sides["right"]), 1 if not (sides["top"] or sides["bottom"]) else 0)
        h = spec.get("h", hdr + PIN_PITCH * rows + (2 if sides["bottom"] else 0) + (1 if rows else 2))
        box = dict(kind=kind, id=bid, module=module, file=file, title=spec.get("title", bid),
                   subtitle=spec.get("subtitle"), info=spec.get("info"), x=x, y=y, w=w, h=h,
                   activity=spec.get("activity"), click=spec.get("click"), hdr=hdr,
                   range=spec.get("range"))
        if extra:
            box.update(extra)
        bi = len(boxes)
        boxes.append(box)
        alias = spec.get("alias", {})
        ports_by_name = {p[0]: p for p in port_list}
        for side, lst in sides.items():
            for i, name in enumerate(lst):
                if not name:
                    continue
                if side == "left":
                    ex, ey, tx, ty = x, y + hdr + 1 + PIN_PITCH * i, x - STUB, y + hdr + 1 + PIN_PITCH * i
                elif side == "right":
                    ex, ey, tx, ty = x + w, y + hdr + 1 + PIN_PITCH * i, x + w + STUB, y + hdr + 1 + PIN_PITCH * i
                elif side == "top":
                    ex, ey, tx, ty = x + 3 + pitch * i, y, x + 3 + pitch * i, y - STUB
                else:
                    ex, ey, tx, ty = x + 3 + pitch * i, y + h, x + 3 + pitch * i, y + h + STUB
                if name != "@merge" and name not in ports_by_name:
                    continue                    # (already reported: no such pin)
                if name == "@merge":
                    m = merges[side]
                    members = [ports_by_name[p] for p in m["pins"] if p in ports_by_name]
                    net, lo, width, k = resolve(members[0][2], f"{bid}.{members[0][0]}")
                    pin = dict(box=bi, name="+".join(m["pins"]), label=m["label"], out=False, side=side,
                               ex=ex, ey=ey, tx=tx, ty=ty, net=net, lo=lo, width=width, konst=k,
                               tip=f"{len(members)} inputs, one per chip: " + ", ".join(m["pins"]),
                               merged=[resolve(p[2], f"{bid}.{p[0]}") for p in members])
                else:
                    _, out, bits = ports_by_name[name]
                    net, lo, width, k = resolve(bits, f"{bid}.{name}")
                    label = alias.get(name, name)
                    # Side pins show their width ("speed[1:0]"); top/bottom pins are short
                    # on space, and on a bus the stub says which lines they use anyway.
                    if width > 1 and name not in alias and side in ("left", "right"):
                        label += f"[{width - 1}:0]"
                    pin = dict(box=bi, name=name, label=label, out=out, side=side, ex=ex, ey=ey, tx=tx, ty=ty,
                               net=net, lo=lo, width=width, konst=k, tip=None, merged=None)
                pin_by_name[f"{bid}.{pin['name']}"] = len(pins)
                pins.append(pin)

    for inst, spec in chips_layout.items():
        if inst not in cells:
            continue
        cell = cells[inst]
        mod_name = base_module_name(cell["type"])
        mod = modules[cell["type"]]
        src = mod.get("attributes", {}).get("src", "")
        file = src.split(":")[0] if src else None
        if file and "/rtl/" in file:
            file = "rtl/" + file.split("/rtl/", 1)[1]
        port_list = [(p, info["direction"] == "output", cell["connections"][p]) for p, info in mod["ports"].items()]
        place_box("chip", inst, spec, port_list, module=mod_name, file=file)

    for cid, spec in conns_layout.items():
        # A connector's pins are the board's ports. Seen from the board, an input port is
        # driven BY the connector (an output of the connector box).
        port_list = [(p, ports[p]["direction"] == "input", ports[p]["bits"]) for p in ports if placed_ports.get(p) == cid]
        place_box("connector", cid, spec, port_list)

    for pid, spec in layout.get("planned", {}).items():
        place_box("planned", pid, spec, [], extra=dict(stubs=spec.get("stubs", "bottom")))

    # ---- Wiring ------------------------------------------------------------------
    segs, dots, labels, texts, buses = [], [], [], [], []
    endpoints = {}          # net -> [pin index]
    for i, p in enumerate(pins):
        for (net, lo, width, k) in (p["merged"] or [(p["net"], p["lo"], p["width"], p["konst"])]):
            if net >= 0:
                endpoints.setdefault(net, []).append(i)

    # Buses
    bus_of_net = {}
    for bid, b in layout.get("bus", {}).items():
        start = pin_by_name.get(b["start"])
        if start is None:
            fail(f"[bus.{bid}] start: no pin {b['start']}")
            continue
        sp = pins[start]
        y = sp["ty"]
        for n in b["nets"]:
            if n not in net_index:
                fail(f"[bus.{bid}]: no net \"{n}\" in system_top.v")
            else:
                bus_of_net[net_index[n]] = len(buses)
        value = b.get("value", [b["nets"][0]])
        if len(value) == 1:
            sel, va, vb = -1, net_index.get(value[0], -1), -1
        else:
            sel, va, vb = (net_index.get(v, -1) for v in value)
        width = nets[net_index[b["nets"][0]]][1] if b["nets"][0] in net_index else 8
        buses.append(dict(label=b["label"], prefix=b.get("prefix", ""), x0=sp["tx"], x1=b["x1"], y=y,
                          sel=sel, a=va, b=vb, width=width, net=net_index.get(b["nets"][0], -1)))

    def bus_stub(p, bus_i, net, lo, width):
        bus = buses[bus_i]
        if abs(p["ty"] - bus["y"]) < 1e-6 and p["side"] in ("left", "right"):
            return                                  # the pin the bus starts from
        if p["side"] not in ("top", "bottom"):
            fail(f"{boxes[p['box']]['id']}.{p['name']}: a pin on a bus must be on the top or bottom side")
            return
        segs.append(dict(net=net, lo=lo, width=width, x0=p["tx"], y0=p["ty"], x1=p["tx"], y1=bus["y"], kind=2))
        dots.append(dict(x=p["tx"], y=bus["y"], net=net))
        # Which lines of the bus this pin uses: "A0-A12"
        pre = bus["prefix"]
        if p["merged"]:
            text = f"{pre}0-{pre}{width - 1}"
        else:
            text = f"{pre}{lo}" if width == 1 else f"{pre}{lo}-{pre}{lo + width - 1}"
        ty = (p["ty"] + bus["y"]) / 2
        labels.append(dict(net=-1, lo=0, width=0, x=p["tx"] + 0.4, y=ty, side="busname", text=text))

    routes = layout.get("wires", {}).get("route", {})
    wire_nets = set(layout.get("wires", {}).get("nets", []))
    for n in wire_nets:
        if n not in net_index:
            fail(f"[wires]: no net \"{n}\" in system_top.v")

    def route(a, b, hint):
        ax, ay, bx, by = a["tx"], a["ty"], b["tx"], b["ty"]
        ha, hb = a["side"] in ("left", "right"), b["side"] in ("left", "right")
        if ax == bx or ay == by:
            return [(ax, ay), (bx, by)]
        if ha and hb:
            xm = hint.get("via_x", (ax + bx) / 2)
            return [(ax, ay), (xm, ay), (xm, by), (bx, by)]
        if not ha and not hb:
            ym = hint.get("via_y", (ay + by) / 2)
            return [(ax, ay), (ax, ym), (bx, ym), (bx, by)]
        if ha:
            return [(ax, ay), (bx, ay), (bx, by)]
        return [(ax, ay), (ax, by), (bx, by)]

    for net, eps in endpoints.items():
        name = nets[net][0]
        if net in bus_of_net:
            for i in eps:
                p = pins[i]
                for (n2, lo, width, _) in (p["merged"] or [(p["net"], p["lo"], p["width"], None)]):
                    if n2 == net:
                        bus_stub(p, bus_of_net[net], net, lo, width)
                        break
            continue
        if name in wire_nets and len(eps) >= 2:
            # Drive from the pin that outputs onto the net.
            drivers = [i for i in eps if pins[i]["out"]] or eps[:1]
            d = drivers[0]
            for i in eps:
                if i == d:
                    continue
                pts = route(pins[d], pins[i], routes.get(name, {}))
                for (x0, y0), (x1, y1) in zip(pts, pts[1:]):
                    segs.append(dict(net=net, lo=0, width=nets[net][1], x0=x0, y0=y0, x1=x1, y1=y1, kind=0))
            continue
        for i in eps:                               # everything else: a name label at each pin
            p = pins[i]
            labels.append(dict(net=net, lo=p["lo"], width=p["width"], x=p["tx"], y=p["ty"], side=p["side"], text=name))

    # Planned chips: dashed stubs to the buses
    for bi, b in enumerate(boxes):
        if b["kind"] != "planned" or not buses:
            continue
        for k, bus in enumerate(buses[:2]):
            x = b["x"] + 4 + 5 * k
            y0 = b["y"] + b["h"] if b["stubs"] == "bottom" else b["y"]
            segs.append(dict(net=-1, lo=0, width=0, x0=x, y0=y0, x1=x, y1=bus["y"], kind=3))

    # Title block
    sheet = layout.get("sheet", {})
    try:
        rev = subprocess.run(["git", "describe", "--always", "--dirty"], capture_output=True, text=True,
                             check=True).stdout.strip()
    except Exception:
        rev = "?"
    tb = sheet.get("title_at", [0, 0])
    title_block = dict(x=tb[0], y=tb[1], title=sheet.get("title", ""), built_on=sheet.get("built_on", ""),
                       note=sheet.get("note", ""), rev=f"rev {rev} · {datetime.date.today().isoformat()}")

    if errors:
        print("make_schematic: the schematic doesn't match the hardware:", file=sys.stderr)
        for e in errors:
            print("  - " + e, file=sys.stderr)
        sys.exit(1)

    # ---- Write the C++ tables ------------------------------------------------------
    side_code = {"left": 0, "right": 1, "top": 2, "bottom": 3, "busname": 4}
    kind_code = {"chip": 0, "connector": 1, "planned": 2}

    def activity_code(a):
        if not a:
            return -1
        if a.startswith("src:"):
            return int(a[4:])
        return {"vram": 16, "cpu": 17}[a]

    o = []
    o.append("// GENERATED by sw/tools/make_schematic.py from the Verilog + rtl/schematic.toml. Do not edit.")
    o.append("#pragma once")
    o.append('#include "Vsystem_top___024root.h"')
    o.append('#include "schematic.h"')
    o.append("namespace sch {")
    o.append("static const Net kNets[] = {")
    for name, width, is_port in nets:
        o.append(f"    {{{c_str(name)}, {width}}},")
    o.append("};")
    o.append("static void SampleNets(const Vsystem_top___024root* r, uint32_t* v) {")
    for i, (name, width, is_port) in enumerate(nets):
        # (rtl/mirage64.vlt makes every system_top net readable, ports included.)
        o.append(f"    v[{i}] = uint32_t(r->{TOP_MODULE}__DOT__{name});")
    o.append("}")
    o.append("static const Box kBoxes[] = {")
    for b in boxes:
        o.append(f"    {{{kind_code[b['kind']]}, {c_str(b['id'])}, {c_str(b['module'])}, {c_str(b['title'])}, "
                 f"{c_str(b['subtitle'])}, {c_str(b['info'])}, {c_str(b['file'])}, {f(b['x'])}, {f(b['y'])}, "
                 f"{f(b['w'])}, {f(b['h'])}, {f(b['hdr'])}, {activity_code(b['activity'])}, {c_str(b['click'])}, "
                 f"{c_str(b['range'])}}},")
    o.append("};")
    o.append("static const Pin kPins[] = {")
    for p in pins:
        k = -1 if p["konst"] is None else p["konst"]
        o.append(f"    {{{p['box']}, {c_str(p['name'])}, {c_str(p['label'])}, {str(p['out']).lower()}, "
                 f"{side_code[p['side']]}, {f(p['ex'])}, {f(p['ey'])}, {f(p['tx'])}, {f(p['ty'])}, {p['net']}, {p['lo']}, "
                 f"{p['width']}, {k}, {c_str(p['tip'])}}},")
    o.append("};")
    o.append("static const Seg kSegs[] = {")
    for s in segs:
        o.append(f"    {{{s['net']}, {s['lo']}, {s['width']}, {f(s['x0'])}, {f(s['y0'])}, {f(s['x1'])}, {f(s['y1'])}, {s['kind']}}},")
    o.append("};")
    o.append("static const Dot kDots[] = {")
    for d in dots:
        o.append(f"    {{{f(d['x'])}, {f(d['y'])}, {d['net']}}},")
    o.append("};")
    o.append("static const Label kLabels[] = {")
    for l in labels:
        o.append(f"    {{{l['net']}, {l['lo']}, {l['width']}, {f(l['x'])}, {f(l['y'])}, {side_code[l['side']]}, {c_str(l['text'])}}},")
    o.append("};")
    o.append("static const Bus kBuses[] = {")
    for b in buses:
        o.append(f"    {{{c_str(b['label'])}, {c_str(b['prefix'])}, {f(b['x0'])}, {f(b['x1'])}, {f(b['y'])}, {b['net']}, "
                 f"{b['sel']}, {b['a']}, {b['b']}, {b['width']}}},")
    o.append("};")
    t = title_block
    o.append(f"static const TitleBlock kTitle = {{{f(t['x'])}, {f(t['y'])}, {c_str(t['title'])}, {c_str(t['built_on'])}, "
             f"{c_str(t['note'])}, {c_str(t['rev'])}}};")
    o.append("}  // namespace sch")
    open(out_path, "w").write("\n".join(o) + "\n")
    n_chips = sum(1 for b in boxes if b["kind"] == "chip")
    print(f"Schematic: {n_chips} chips, {len(pins)} pins, {len(nets)} nets -> {out_path}")


if __name__ == "__main__":
    main()
