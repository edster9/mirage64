// ============================================================================
// Mirage 64 — the Schematic tab (sim/common/schematic.cpp)
// ============================================================================
// Draws build/gen/schematic_data.h (generated from the Verilog) with live values:
//
//   wires      bright green = 1, dark green = 0; multi-bit wires in blue
//   buses      gold, with the value they carry this CPU cycle
//   chips      glow by how often the CPU addresses them (running), or get a
//              bright outline when the address decoder is selecting them (paused)
//   hover      what a chip/pin/net is, and its value; the whole net lights up
//   click      a chip opens its tool (memory viewer at its address, video tab, ...)
//   drag/wheel pan and zoom
// ============================================================================
#include "schematic.h"
#include "build_profile.h"

#include <algorithm>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <iterator>
#include <string>

#include "imgui.h"
#include "imgui_internal.h"
#include "schematic_data.h"
#include "ui.h"

using namespace sch;

static bool g_dev_full = false;
void SchematicDevFullWindow(bool on) { g_dev_full = on; }

void SampleSchematic(const Machine& m, std::vector<uint32_t>& v) {
    v.resize(std::size(kNets));
    SampleNets(m.Root(), v.data());
}

namespace {

constexpr int kNumBoxes = int(std::size(kBoxes));

// ---- Colours ------------------------------------------------------------------
const ImU32 kBg = IM_COL32(22, 26, 36, 255);
const ImU32 kGridDot = IM_COL32(40, 46, 60, 255);
const ImU32 kChipFill = IM_COL32(36, 43, 58, 255);
const ImU32 kChipEdge = IM_COL32(170, 180, 200, 255);
const ImU32 kConnFill = IM_COL32(44, 40, 34, 255);
const ImU32 kConnEdge = IM_COL32(200, 170, 120, 255);
const ImU32 kPlannedCol = IM_COL32(110, 118, 135, 255);
const ImU32 kText = IM_COL32(225, 230, 240, 255);
const ImU32 kTextDim = IM_COL32(140, 150, 170, 255);
const ImU32 kWire = IM_COL32(120, 170, 210, 255);    // no live value / multi-bit
const ImU32 kHigh = IM_COL32(90, 255, 110, 255);     // logic 1
const ImU32 kLow = IM_COL32(40, 110, 60, 255);       // logic 0
const ImU32 kBusCol = IM_COL32(230, 180, 70, 255);
const ImU32 kGlow = IM_COL32(150, 105, 30, 255);
const ImU32 kSelected = IM_COL32(255, 220, 90, 255);
const ImU32 kHover = IM_COL32(255, 255, 255, 255);

ImU32 Mix(ImU32 a, ImU32 b, float t) {
    t = std::clamp(t, 0.0f, 1.0f);
    auto ch = [&](int shift) {
        const float x = float((a >> shift) & 255), y = float((b >> shift) & 255);
        return ImU32(x + (y - x) * t) << shift;
    };
    return ch(0) | ch(8) | ch(16) | (a & 0xFF000000u);
}

// ---- View state ---------------------------------------------------------------------
struct View {
    ImVec2 origin{0, 0};       // world point at the canvas' top-left
    float scale = 8;           // pixels per grid unit
    bool fit = true;           // fit the whole sheet on the next frame
    bool user_moved = false;   // until the user pans/zooms, keep fitting when the panel resizes
    ImVec2 last_size{0, 0};
    ImVec2 canvas_min{0, 0};
    ImVec2 W(float x, float y) const { return ImVec2(canvas_min.x + (x - origin.x) * scale, canvas_min.y + (y - origin.y) * scale); }
    ImVec2 ToWorld(ImVec2 p) const { return ImVec2((p.x - canvas_min.x) / scale + origin.x, (p.y - canvas_min.y) / scale + origin.y); }
};
View g_view;

// Activity glow, smoothed: one value per box.
float g_glow[kNumBoxes] = {};
uint64_t g_prev_act[16] = {}, g_prev_vram = 0, g_prev_cycles = 0, g_prev_cpu = 0;

// ---- Live values ------------------------------------------------------------------
const UiSnapshot* g_s = nullptr;
bool g_live = false;
int g_hover_net = -1;

uint32_t Mask(int w) { return w >= 32 ? ~0u : (1u << w) - 1u; }
bool HaveValues() { return g_live && g_s && g_s->net_values.size() == std::size(kNets); }
uint32_t NetVal(int net, int lo, int width) {
    if (net < 0 || !HaveValues()) return 0;
    return (g_s->net_values[size_t(net)] >> lo) & Mask(width);
}
ImU32 NetColour(int net, int lo, int width) {
    if (net < 0) return kWire;
    ImU32 c = kWire;
    if (HaveValues() && width == 1) c = NetVal(net, lo, 1) ? kHigh : kLow;
    if (net == g_hover_net) c = Mix(c, kHover, 0.6f);
    return c;
}
std::string Hex(uint32_t v, int width) {
    char buf[16];
    if (width == 1) std::snprintf(buf, sizeof buf, "%u", v);
    else std::snprintf(buf, sizeof buf, "$%0*X", (width + 3) / 4, v);
    return buf;
}

// ---- Drawing helpers ------------------------------------------------------------------
ImFont* g_font = nullptr;
ImDrawList* g_dl = nullptr;

void Text(float x, float y, float size_units, ImU32 col, const char* text, float align_x = 0.0f) {
    const float px = size_units * g_view.scale;
    if (px < 5.0f) return;                    // too small to read: skip (and stay fast)
    const ImVec2 sz = g_font->CalcTextSizeA(px, FLT_MAX, 0, text);
    ImVec2 p = g_view.W(x, y);
    p.x -= sz.x * align_x;
    g_dl->AddText(g_font, px, p, col, text);
}
float TextWidthUnits(const char* text, float size_units) {
    return g_font->CalcTextSizeA(size_units * 10.0f, FLT_MAX, 0, text).x / 10.0f;
}
void Line(float x0, float y0, float x1, float y1, ImU32 col, float thick_units) {
    g_dl->AddLine(g_view.W(x0, y0), g_view.W(x1, y1), col, std::max(1.0f, thick_units * g_view.scale));
}
void DashedLine(float x0, float y0, float x1, float y1, ImU32 col, float thick_units) {
    const float len = std::hypot(x1 - x0, y1 - y0);
    const float dash = 0.8f;
    for (float t = 0; t < len; t += dash * 2) {
        const float t1 = std::min(len, t + dash);
        Line(x0 + (x1 - x0) * t / len, y0 + (y1 - y0) * t / len, x0 + (x1 - x0) * t1 / len, y0 + (y1 - y0) * t1 / len,
             col, thick_units);
    }
}
void DashedRect(float x, float y, float w, float h, ImU32 col) {
    DashedLine(x, y, x + w, y, col, 0.12f);
    DashedLine(x + w, y, x + w, y + h, col, 0.12f);
    DashedLine(x + w, y + h, x, y + h, col, 0.12f);
    DashedLine(x, y + h, x, y, col, 0.12f);
}

float DistToSeg(ImVec2 p, float x0, float y0, float x1, float y1) {
    const float dx = x1 - x0, dy = y1 - y0;
    const float l2 = dx * dx + dy * dy;
    float t = l2 > 0 ? ((p.x - x0) * dx + (p.y - y0) * dy) / l2 : 0;
    t = std::clamp(t, 0.0f, 1.0f);
    return std::hypot(p.x - (x0 + t * dx), p.y - (y0 + t * dy));
}

// A net label (flag) at a pin's end, pointing away from the chip. Returns its rectangle.
ImRect LabelRect(const Label& l) {
    const float size = 1.1f, tw = TextWidthUnits(l.text, size), pad = 0.35f, hh = 0.8f;
    switch (l.side) {
        case kLeft: return ImRect(l.x - 0.2f - tw - 2 * pad, l.y - hh, l.x - 0.2f, l.y + hh);
        case kRight: return ImRect(l.x + 0.2f, l.y - hh, l.x + 0.2f + tw + 2 * pad, l.y + hh);
        case kTop: return ImRect(l.x - tw / 2 - pad, l.y - 0.2f - 2 * hh, l.x + tw / 2 + pad, l.y - 0.2f);
        default: return ImRect(l.x - tw / 2 - pad, l.y + 0.2f, l.x + tw / 2 + pad, l.y + 0.2f + 2 * hh);
    }
}

void DrawGround(float x, float y, int side, uint32_t value, int width) {
    // Tied to a constant: the classic ground symbol for 0, a bar for 1.
    const float dx = side == kLeft ? -1.f : side == kRight ? 1.f : 0.f;
    const float x0 = x + dx * 0.6f;
    Line(x, y, x0, y, kTextDim, 0.1f);
    if (width == 1 && value == 0) {
        Line(x0, y, x0, y + 0.8f, kTextDim, 0.1f);
        Line(x0 - 0.8f, y + 0.8f, x0 + 0.8f, y + 0.8f, kTextDim, 0.12f);
        Line(x0 - 0.5f, y + 1.2f, x0 + 0.5f, y + 1.2f, kTextDim, 0.12f);
        Line(x0 - 0.2f, y + 1.6f, x0 + 0.2f, y + 1.6f, kTextDim, 0.12f);
    } else {
        Text(x0 + dx * 0.3f, y - 0.6f, 1.0f, kTextDim, Hex(value, width).c_str(), dx < 0 ? 1.0f : 0.0f);
    }
}

// Sheet bounds, for "Fit".
ImRect SheetBounds() {
    ImRect r(ImVec2(1e9f, 1e9f), ImVec2(-1e9f, -1e9f));
    for (const Box& b : kBoxes) {
        r.Add(ImVec2(b.x - 12, b.y - 4));
        r.Add(ImVec2(b.x + b.w + 12, b.y + b.h + 4));
    }
    for (const Bus& b : kBuses) r.Add(ImVec2(b.x1 + 2, b.y));
    r.Add(ImVec2(kTitle.x + 64, kTitle.y + 16));
    return r;
}

void Activate(const char* click, UiControls& c) {
    if (!click) return;
    if (std::strncmp(click, "memory:", 7) == 0) {
        c.mem_addr = uint16_t(std::strtoul(click + 7, nullptr, 0));
        SelectToolsTab(0);
        ImGui::SetWindowFocus("Tools");
    } else if (std::strncmp(click, "tab:", 4) == 0) {
        SelectToolsTab(std::atoi(click + 4));
        ImGui::SetWindowFocus("Tools");
    } else if (std::strncmp(click, "window:", 7) == 0) {
        ImGui::SetWindowFocus(click + 7);
    }
}

}  // namespace

// ===========================================================================
// The panel
// ===========================================================================
void DrawSchematicPanel(UiControls& c, const UiSnapshot& s) {
    if (!c.show_schematic) return;
    // First time ever (nothing saved for this panel): join the CPU/board tabs.
    if (ImGuiWindow* cpu = ImGui::FindWindowByName("6502 CPU"); cpu && cpu->DockId)
        ImGui::SetNextWindowDockID(cpu->DockId, ImGuiCond_FirstUseEver);
    ImGui::SetNextWindowSize(ImVec2(900, 600), ImGuiCond_FirstUseEver);
    if (g_dev_full) {                             // developer option: the whole window (screenshots)
        const ImGuiViewport* vp = ImGui::GetMainViewport();
        ImGui::SetNextWindowDockID(0, ImGuiCond_Always);
        ImGui::SetNextWindowPos(vp->WorkPos, ImGuiCond_Always);
        ImGui::SetNextWindowSize(vp->WorkSize, ImGuiCond_Always);
        ImGui::SetNextWindowFocus();
    }
    if (!ImGui::Begin(kSchematicWindow, &c.show_schematic)) {
        ImGui::End();
        return;
    }
    g_s = &s;
    g_live = c.sch_live;
    g_font = UiVectorFont();

    // ---- Toolbar --------------------------------------------------------------------
    if (ImGui::Button("Fit")) {
        g_view.fit = true;
        g_view.user_moved = false;
    }
    ImGui::SameLine();
    const bool zoom_out = ImGui::Button("-");
    ImGui::SameLine();
    const bool zoom_in = ImGui::Button("+");
    ImGui::SameLine();
    ImGui::Text("%3.0f%%", g_view.scale * 10.0f);
    ImGui::SameLine();
    ImGui::Checkbox("Live values", &c.sch_live);
    ImGui::SameLine();
    ImGui::Checkbox("Activity", &c.sch_activity);
    ImGui::SameLine();
    ImGui::Checkbox("Planned chips", &c.sch_planned);
    ImGui::SameLine();
    ImGui::TextDisabled("(?)");
    if (ImGui::IsItemHovered())
        ImGui::SetTooltip(
            "The Mirage 64's circuit, drawn from its Verilog.\n\n"
            "Drag: move around   Wheel: zoom   Hover: details   Click a chip: open its tool\n\n"
            "Wires: bright green = 1, dark green = 0, blue = several bits (hover for the value)\n"
            "Buses: the value they carry this CPU cycle\n"
            "Running: chips glow by how often the CPU uses them\n"
            "Paused: the chip the address decoder is selecting is outlined in gold\n"
            "Dashed: chips of later phases");

    // ---- Canvas -----------------------------------------------------------------------
    const ImVec2 cmin = ImGui::GetCursorScreenPos();
    const ImVec2 csize = ImMax(ImGui::GetContentRegionAvail(), ImVec2(50, 50));
    const ImVec2 cmax(cmin.x + csize.x, cmin.y + csize.y);
    ImGui::InvisibleButton("##sheet", csize, ImGuiButtonFlags_MouseButtonLeft | ImGuiButtonFlags_MouseButtonRight);
    const bool hovered = ImGui::IsItemHovered();
    const bool released = ImGui::IsItemDeactivated();   // mouse let go (a click, or the end of a drag)
    const bool active = ImGui::IsItemActive();
    g_view.canvas_min = cmin;

    if (!g_view.user_moved && (std::fabs(csize.x - g_view.last_size.x) > 1 || std::fabs(csize.y - g_view.last_size.y) > 1))
        g_view.fit = true;
    g_view.last_size = csize;
    if (g_view.fit) {
        const ImRect b = SheetBounds();
        g_view.scale = std::min(csize.x / b.GetWidth(), csize.y / b.GetHeight());
        g_view.origin = ImVec2(b.Min.x - (csize.x / g_view.scale - b.GetWidth()) / 2,
                               b.Min.y - (csize.y / g_view.scale - b.GetHeight()) / 2);
        g_view.fit = false;
    }
    auto zoom_at = [&](ImVec2 screen_pt, float factor) {
        const ImVec2 w = g_view.ToWorld(screen_pt);
        g_view.scale = std::clamp(g_view.scale * factor, 1.5f, 60.0f);
        g_view.origin = ImVec2(w.x - (screen_pt.x - cmin.x) / g_view.scale, w.y - (screen_pt.y - cmin.y) / g_view.scale);
    };
    const ImVec2 centre(cmin.x + csize.x / 2, cmin.y + csize.y / 2);
    ImGuiIO& io = ImGui::GetIO();
    if (zoom_in || zoom_out || (hovered && io.MouseWheel != 0)) g_view.user_moved = true;
    if (zoom_in) zoom_at(centre, 1.25f);
    if (zoom_out) zoom_at(centre, 0.8f);
    if (hovered && io.MouseWheel != 0) zoom_at(io.MousePos, std::pow(1.15f, io.MouseWheel));
    bool dragged = false;
    for (int btn : {0, 1}) {
        if (active && ImGui::IsMouseDragging(btn, 2.0f)) {
            g_view.origin.x -= io.MouseDelta.x / g_view.scale;
            g_view.origin.y -= io.MouseDelta.y / g_view.scale;
            dragged = true;
        }
    }
    static bool s_was_dragged = false;
    if (dragged) s_was_dragged = g_view.user_moved = true;

    // ---- Activity: fraction of CPU cycles each chip was selected since last time ----
    if (s.cycles != g_prev_cycles) {
        const double dcpu = double(s.cpu_cycles - g_prev_cpu);
        const double dclk = double(s.cycles - g_prev_cycles);
        for (int i = 0; i < kNumBoxes; ++i) {
            const int a = kBoxes[i].activity;
            double rate = 0;
            if (a >= 0 && a < 16 && dcpu > 0) rate = double(s.chip_activity[a] - g_prev_act[a]) / dcpu;
            else if (a == kActVram && dclk > 0) rate = double(s.vram_busy - g_prev_vram) / dclk;
            else if (a == kActCpu && dclk > 0) rate = dcpu / dclk * 4;   // (3.15 MHz = every 8th clock)
            const float target = float(std::sqrt(std::clamp(rate, 0.0, 1.0)));   // sqrt: rare use still shows
            g_glow[i] += (target - g_glow[i]) * 0.3f;
        }
        std::copy(std::begin(s.chip_activity), std::end(s.chip_activity), g_prev_act);
        g_prev_vram = s.vram_busy;
        g_prev_cycles = s.cycles;
        g_prev_cpu = s.cpu_cycles;
    } else if (!c.running) {
        for (float& g : g_glow) g *= 0.9f;
    }

    // ---- Hover: which net / pin / box is under the mouse ---------------------------------
    const ImVec2 mw = g_view.ToWorld(io.MousePos);
    int hover_pin = -1, hover_box = -1, hover_label = -1, hover_bus = -1;
    g_hover_net = -1;
    if (hovered) {
        const float tol = std::max(0.5f, 5.0f / g_view.scale);
        for (int i = 0; i < int(std::size(kPins)) && hover_pin < 0; ++i) {
            const Pin& p = kPins[i];
            if (!c.sch_planned && kBoxes[p.box].kind == sch::kPlanned) continue;
            if (DistToSeg(mw, p.ex, p.ey, p.tx, p.ty) < tol) hover_pin = i;
        }
        for (int i = 0; i < int(std::size(kLabels)) && hover_label < 0 && hover_pin < 0; ++i)
            if (kLabels[i].net >= 0 && LabelRect(kLabels[i]).Contains(mw)) hover_label = i;
        for (int i = 0; i < int(std::size(kBuses)) && hover_pin < 0 && hover_label < 0; ++i)
            if (DistToSeg(mw, kBuses[i].x0, kBuses[i].y, kBuses[i].x1, kBuses[i].y) < tol) hover_bus = i;
        if (hover_pin < 0 && hover_label < 0 && hover_bus < 0)
            for (const Seg& sg : kSegs)
                if (sg.net >= 0 && DistToSeg(mw, sg.x0, sg.y0, sg.x1, sg.y1) < tol) g_hover_net = sg.net;
        for (int i = 0; i < kNumBoxes && hover_pin < 0 && hover_label < 0 && hover_bus < 0 && g_hover_net < 0; ++i) {
            const Box& b = kBoxes[i];
            if (b.kind == sch::kPlanned && !c.sch_planned) continue;
            if (mw.x >= b.x && mw.x <= b.x + b.w && mw.y >= b.y && mw.y <= b.y + b.h) hover_box = i;
        }
        if (hover_pin >= 0) g_hover_net = kPins[hover_pin].net;
        if (hover_label >= 0) g_hover_net = kLabels[hover_label].net;
        if (hover_bus >= 0) g_hover_net = kBuses[hover_bus].net;
    }

    // ---- Draw -----------------------------------------------------------------------------
    g_dl = ImGui::GetWindowDrawList();
    g_dl->PushClipRect(cmin, cmax, true);
    g_dl->AddRectFilled(cmin, cmax, kBg);
    if (g_view.scale >= 6) {                      // a faint grid every 10 units
        const ImVec2 w0 = g_view.ToWorld(cmin), w1 = g_view.ToWorld(cmax);
        for (float x = std::floor(w0.x / 10) * 10; x <= w1.x; x += 10)
            for (float y = std::floor(w0.y / 10) * 10; y <= w1.y; y += 10)
                g_dl->AddRectFilled(g_view.W(x, y), ImVec2(g_view.W(x, y).x + 2, g_view.W(x, y).y + 2), kGridDot);
    }

    // Which chip is the address decoder selecting right now? (code = its rd_src output)
    int selected_code = -1;
    if (HaveValues() && !c.running) {
        for (int i = 0; i < int(std::size(kNets)); ++i)
            if (std::strcmp(kNets[i].name, "rd_src") == 0) selected_code = int(s.net_values[size_t(i)]);
    }

    // Wires and bus stubs
    for (const Seg& sg : kSegs) {
        if (sg.kind == sch::kPlannedStub) {
            if (c.sch_planned) DashedLine(sg.x0, sg.y0, sg.x1, sg.y1, kPlannedCol, 0.12f);
            continue;
        }
        const bool hl = sg.net >= 0 && sg.net == g_hover_net;
        const ImU32 col = sg.kind == kBusStub ? (hl ? Mix(kBusCol, kHover, 0.5f) : kBusCol) : NetColour(sg.net, sg.lo, sg.width);
        const float thick = (sg.kind == kBusStub || sg.width > 1 ? 0.28f : 0.14f) * (hl ? 1.6f : 1.0f);
        Line(sg.x0, sg.y0, sg.x1, sg.y1, col, thick);
    }
    // Buses
    for (int i = 0; i < int(std::size(kBuses)); ++i) {
        const Bus& b = kBuses[i];
        const bool hl = b.net == g_hover_net;
        Line(b.x0, b.y, b.x1, b.y, hl ? Mix(kBusCol, kHover, 0.5f) : kBusCol, hl ? 0.8f : 0.55f);
        std::string text = std::string(b.label) + "  " + b.prefix + "0-" + b.prefix + std::to_string(b.width - 1);
        if (HaveValues() && b.a >= 0) {
            const bool sel = b.sel >= 0 && NetVal(b.sel, 0, 1);
            const int net = b.sel >= 0 ? (sel ? b.a : b.b) : b.a;
            text += " = " + Hex(NetVal(net, 0, b.width), b.width);
            if (b.sel >= 0) text += sel ? "  (CPU writes)" : "  (CPU reads)";
        }
        Text(b.x1 - 1, b.y - 1.7f, 1.3f, kBusCol, text.c_str(), 1.0f);
    }
    for (const Dot& d : kDots) {
        const ImVec2 p = g_view.W(d.x, d.y);
        g_dl->AddCircleFilled(p, std::max(2.0f, 0.45f * g_view.scale), kBusCol);
    }

    // Boxes
    for (int i = 0; i < kNumBoxes; ++i) {
        const Box& b = kBoxes[i];
        if (b.kind == sch::kPlanned && !c.sch_planned) continue;
        const ImVec2 p0 = g_view.W(b.x, b.y), p1 = g_view.W(b.x + b.w, b.y + b.h);
        const float round = b.kind == kConnector ? 0.8f * g_view.scale : 0.2f * g_view.scale;
        if (b.kind == sch::kPlanned || !build::Fitted(b.id)) {
            DashedRect(b.x, b.y, b.w, b.h, kPlannedCol);   // (also: a chip this build left out)
        } else {
            ImU32 fill = b.kind == kConnector ? kConnFill : kChipFill;
            if (c.sch_activity && b.activity >= 0) fill = Mix(fill, kGlow, g_glow[i]);
            g_dl->AddRectFilled(p0, p1, fill, round);
            ImU32 edge = b.kind == kConnector ? kConnEdge : kChipEdge;
            float thick = 0.15f;
            if (selected_code >= 0 && b.activity == selected_code) { edge = kSelected; thick = 0.4f; }
            if (i == hover_box) edge = Mix(edge, kHover, 0.6f);
            g_dl->AddRect(p0, p1, edge, round, 0, std::max(1.0f, thick * g_view.scale));
        }
        const float ty = b.y + (b.hdr - 4) + 0.5f;
        const bool absent = b.kind == sch::kPlanned || !build::Fitted(b.id);
        const ImU32 tcol = absent ? kPlannedCol : kText;
        Text(b.x + b.w / 2, ty, 1.45f, tcol, b.title, 0.5f);
        if (b.kind != sch::kPlanned && !build::Fitted(b.id))
            Text(b.x + b.w / 2, ty + 1.75f, 1.05f, kPlannedCol, "not fitted in this build", 0.5f);
        else if (b.subtitle) Text(b.x + b.w / 2, ty + 1.75f, 1.05f, absent ? kPlannedCol : kTextDim, b.subtitle, 0.5f);
    }

    // Pins
    for (int i = 0; i < int(std::size(kPins)); ++i) {
        const Pin& p = kPins[i];
        const bool hl = p.net >= 0 && p.net == g_hover_net;
        ImU32 col = p.konst >= 0 ? kTextDim : NetColour(p.net, p.lo, p.width);
        Line(p.ex, p.ey, p.tx, p.ty, col, (p.width > 1 ? 0.28f : 0.14f) * (hl || i == hover_pin ? 1.6f : 1.0f));
        const float sz = 1.15f;
        const ImU32 lcol = i == hover_pin ? kHover : kText;
        switch (p.side) {
            case kLeft: Text(p.ex + 0.5f, p.ey - sz / 2 - 0.05f, sz, lcol, p.label); break;
            case kRight: Text(p.ex - 0.5f, p.ey - sz / 2 - 0.05f, sz, lcol, p.label, 1.0f); break;
            case kTop: Text(p.ex, p.ey + 0.3f, sz, lcol, p.label, 0.5f); break;
            default: Text(p.ex, p.ey - 0.3f - sz, sz, lcol, p.label, 0.5f); break;
        }
        if (p.konst >= 0) DrawGround(p.tx, p.ty, p.side, uint32_t(p.konst), p.width);
    }

    // Net labels (and the "A0-A12" notes on bus stubs)
    for (int i = 0; i < int(std::size(kLabels)); ++i) {
        const Label& l = kLabels[i];
        if (l.side == kBusName) {
            Text(l.x, l.y - 0.55f, 1.0f, Mix(kBusCol, kTextDim, 0.3f), l.text);
            continue;
        }
        const ImRect r = LabelRect(l);
        const ImU32 col = NetColour(l.net, l.lo, l.width);
        const bool hl = l.net == g_hover_net;
        g_dl->AddRectFilled(g_view.W(r.Min.x, r.Min.y), g_view.W(r.Max.x, r.Max.y), Mix(kBg, col, hl ? 0.35f : 0.15f),
                            0.3f * g_view.scale);
        g_dl->AddRect(g_view.W(r.Min.x, r.Min.y), g_view.W(r.Max.x, r.Max.y), col, 0.3f * g_view.scale, 0,
                      std::max(1.0f, 0.08f * g_view.scale));
        Text((r.Min.x + r.Max.x) / 2, r.Min.y + 0.25f, 1.1f, hl ? kHover : Mix(col, kText, 0.5f), l.text, 0.5f);
    }

    // Title block
    {
        const TitleBlock& t = kTitle;
        const float w = 66, h = 12;
        g_dl->AddRect(g_view.W(t.x, t.y), g_view.W(t.x + w, t.y + h), kChipEdge, 0, 0, std::max(1.0f, 0.12f * g_view.scale));
        Line(t.x, t.y + 3.6f, t.x + w, t.y + 3.6f, kChipEdge, 0.08f);
        Text(t.x + 1, t.y + 0.8f, 1.8f, kText, t.title);
        Text(t.x + 1, t.y + 4.4f, 1.15f, kText, t.built_on);
        Text(t.x + 1, t.y + 6.4f, 1.0f, kTextDim, t.note);
        Text(t.x + 1, t.y + 8.6f, 1.15f, kTextDim, t.rev);
    }
    g_dl->PopClipRect();

    // ---- Tooltips and clicks --------------------------------------------------------------
    if (hover_pin >= 0) {
        const Pin& p = kPins[hover_pin];
        const Box& b = kBoxes[p.box];
        ImGui::BeginTooltip();
        ImGui::Text("%s.%s", b.id, p.name);
        ImGui::TextDisabled("%s, %d bit%s", b.kind == kConnector ? (p.output ? "into the board" : "out of the board")
                                                                 : (p.output ? "output" : "input"),
                            p.width, p.width == 1 ? "" : "s");
        if (p.tip) ImGui::TextUnformatted(p.tip);
        if (p.konst >= 0) {
            ImGui::Text("tied to %s (not used yet)", p.konst == 0 ? "0 (ground)" : Hex(uint32_t(p.konst), p.width).c_str());
        } else if (p.net >= 0) {
            const Net& n = kNets[p.net];
            if (p.width == n.width) ImGui::Text("net %s", n.name);
            else ImGui::Text("net %s[%d:%d]", n.name, p.lo + p.width - 1, p.lo);
            if (HaveValues()) ImGui::Text("value %s", Hex(NetVal(p.net, p.lo, p.width), p.width).c_str());
        }
        ImGui::EndTooltip();
    } else if (g_hover_net >= 0) {
        const Net& n = kNets[g_hover_net];
        ImGui::BeginTooltip();
        ImGui::Text("net %s  (%d bit%s)", n.name, n.width, n.width == 1 ? "" : "s");
        if (HaveValues()) ImGui::Text("value %s", Hex(NetVal(g_hover_net, 0, n.width), n.width).c_str());
        ImGui::TextDisabled("every pin and label with this name is connected");
        ImGui::EndTooltip();
    } else if (hover_box >= 0) {
        const Box& b = kBoxes[hover_box];
        ImGui::BeginTooltip();
        ImGui::TextUnformatted(b.title);
        if (b.kind == sch::kPlanned) ImGui::TextDisabled("planned: not built yet");
        else if (!build::Fitted(b.id)) ImGui::TextColored(ImVec4(1, 0.7f, 0.3f, 1), "left out of this simulation build (make run PROFILE=... / NO=...)");
        else if (!std::strcmp(b.id, "video") && (!build::kSprites || !build::kLayer0))
            ImGui::TextColored(ImVec4(1, 0.7f, 0.3f, 1), "this simulation build: %s%s", build::kSprites ? "" : "no sprites ",
                               build::kLayer0 ? "" : "no layer 0");
        else if (b.module) ImGui::TextDisabled("module %s, instance %s  (%s)", b.module, b.id, b.file ? b.file : "");
        if (b.range) ImGui::Text("addresses %s", b.range);
        else ImGui::TextDisabled("connector: the edge of the board");
        if (b.info) {
            ImGui::Separator();
            ImGui::TextUnformatted(b.info);
        }
        if (b.activity >= 0 && b.activity < 16 && c.running)
            ImGui::Text("busy: %.0f%% of CPU cycles", double(g_glow[hover_box] * g_glow[hover_box]) * 100);
        if (b.click) ImGui::TextDisabled("click to open its tool");
        ImGui::EndTooltip();
    }
    if (released) {
        if (!s_was_dragged && hover_box >= 0) Activate(kBoxes[hover_box].click, c);
        s_was_dragged = false;
    }
    ImGui::End();
}
