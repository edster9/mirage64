// ============================================================================
// Mirage 64 — the Schematic tab (sim/common/schematic.h)
// ============================================================================
// A live drawing of the computer: chips, buses, connectors. The drawing itself
// (build/gen/schematic_data.h) is GENERATED from the Verilog by
// sw/tools/make_schematic.py, so it always matches the hardware; these are the
// shapes of its tables, and the functions the lab bench calls.
// ============================================================================
#pragma once

#include <cstdint>
#include <vector>

namespace sch {

enum Side { kLeft = 0, kRight = 1, kTop = 2, kBottom = 3, kBusName = 4 };
enum BoxKind { kChip = 0, kConnector = 1, kPlanned = 2 };
enum SegKind { kWire = 0, kBusLine = 1, kBusStub = 2, kPlannedStub = 3 };
// Box::activity: 0..15 = the address decoder's "who answers" code (rd_src),
// 16 = video memory requests, 17 = the CPU itself, -1 = none.
enum { kActVram = 16, kActCpu = 17, kActivities = 18 };

struct Net { const char* name; int width; };
struct Box {
    int kind;
    const char* id;          // instance name in system_top.v (chips)
    const char* module;      // Verilog module
    const char* title;
    const char* subtitle;
    const char* info;        // description for the tooltip
    const char* file;        // Verilog source file
    float x, y, w, h, hdr;   // grid units
    int activity;
    const char* click;       // "memory:0xA000", "tab:4", "window:NAME" or nullptr
    const char* range;       // the addresses it answers, e.g. "$A000-$BFFF" (or nullptr)
};
struct Pin {
    int box;
    const char* name;        // Verilog port name
    const char* label;       // what's written inside the box
    bool output;
    int side;
    float ex, ey;            // where the pin meets the box edge
    float tx, ty;            // the pin's outer end (wires/labels attach here)
    int net, lo, width;      // connected to bits lo..lo+width-1 of net (-1 = constant)
    int konst;               // constant value (-1 = not a constant)
    const char* tip;
};
struct Seg { int net, lo, width; float x0, y0, x1, y1; int kind; };
struct Dot { float x, y; int net; };
struct Label { int net, lo, width; float x, y; int side; const char* text; };
struct Bus {
    const char* label;
    const char* prefix;
    float x0, x1, y;
    int net;                 // the main net (for highlighting)
    int sel, a, b;           // shown value: sel ? a : b (sel = -1: just a)
    int width;
};
struct TitleBlock { float x, y; const char* title; const char* built_on; const char* note; const char* rev; };

}  // namespace sch

// The panel's name (also its key in the saved layout).
inline constexpr const char* kSchematicWindow = "Schematic";

class Machine;
struct UiControls;
struct UiSnapshot;

// The values of every net on the motherboard, read from the simulation
// (called when the snapshot is filled).
void SampleSchematic(const Machine& m, std::vector<uint32_t>& net_values);
// The Schematic panel.
void DrawSchematicPanel(UiControls& c, const UiSnapshot& s);
// Developer option (--ui-schematic): show the panel over the whole window.
void SchematicDevFullWindow(bool on);
