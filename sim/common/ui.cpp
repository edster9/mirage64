// ============================================================================
// Mirage 64 — lab bench panels (sim/common/ui.cpp)
// ============================================================================
#include "ui.h"
#include "build_profile.h"

#include "audio_out.h"
#include "wav.h"
#include "schematic.h"

#include "imgui_internal.h"   // docking internals: DockBuilder, dock nodes (to size docked panels)

#include <SDL.h>
#include <set>
#include <cctype>
#include <cstdlib>
#include <filesystem>

#include "programs.h"

#include <algorithm>
#include <cmath>
#include <cstdio>
#include <cstring>
#include <string>
#include <vector>

static const char* kPatternNames[8] = {
    "Color bars", "Gradient (16 steps)", "Checkerboard", "Border + cross",
    "Animated", "Solid red", "Solid green", "Solid blue",
};

static const ImVec4 kGreen(0.3f, 1.0f, 0.4f, 1), kGold(1.0f, 0.8f, 0.3f, 1), kCyan(0.4f, 0.85f, 1.0f, 1),
    kRed(1.0f, 0.4f, 0.35f, 1);

// Sizes in this file are written for 100% interface size; Px() scales them
// with the current font size (View > Interface size).
static float Px(float v) { return v * ImGui::GetFontSize() / 13.0f; }

// Panel names. They are also the keys under which the layout file remembers
// each panel's place, so renaming one forgets where it was.
static const char* const kMonitorWin = "VGA monitor";
static const char* const kTerminalWin = "Serial terminal";
static const char* const kBoardWin = "Mirage 64 board";
static const char* const kCpuWin = "6502 CPU";
static const char* const kToolsWin = "Tools";

// ===========================================================================
// Look and size: fonts, style, interface scale
// ===========================================================================
static ImFont* g_font_bitmap = nullptr;   // ProggyClean: pixel-perfect at exactly 13 px (100%)
static ImFont* g_font_vector = nullptr;   // ProggyForever: its scalable twin, crisp at any size
ImFont* UiVectorFont() { return g_font_vector ? g_font_vector : ImGui::GetFont(); }
static ImGuiStyle g_base_style;           // the style at 100%, before scaling
static float g_applied_scale = 0;

void InitUiStyle() {
    ImGuiIO& io = ImGui::GetIO();
    io.ConfigFlags |= ImGuiConfigFlags_DockingEnable;   // panels can snap together and fill the window
    ImGui::StyleColorsDark();
    g_base_style = ImGui::GetStyle();
    g_font_bitmap = io.Fonts->AddFontDefaultBitmap();
    g_font_vector = io.Fonts->AddFontDefaultVector();
}

void ApplyUiScale(float scale) {
    if (scale == g_applied_scale) return;
    g_applied_scale = scale;
    ImGuiStyle& st = ImGui::GetStyle();
    st = g_base_style;
    st.ScaleAllSizes(scale);              // paddings, spacing, scrollbar width ...
    st.FontScaleMain = scale;             // ... and text, rasterized at the new size (no blur)
    ImGui::GetIO().FontDefault = (scale == 1.0f) ? g_font_bitmap : g_font_vector;
}

float SuggestedUiScale(int display_h) {
    // 1080-line screens: 100%. Taller (high-resolution laptop) screens: bigger, in 25% steps.
    const float s = std::round(float(display_h) / 1080.0f * 4.0f) / 4.0f;
    return std::clamp(s, 1.0f, 2.5f);
}

// ===========================================================================
// Remembering settings: an extra section in Dear ImGui's layout file
// ===========================================================================
// Dear ImGui already saves where every panel is (and how they're docked) in
// its .ini file. We add a [Mirage64][Settings] section with our own choices.
static UiControls* g_set_controls = nullptr;
static WindowPlacement* g_set_window = nullptr;

static void* SettingsReadOpen(ImGuiContext*, ImGuiSettingsHandler*, const char* name) {
    return std::strcmp(name, "Settings") == 0 ? g_set_controls : nullptr;
}

static void SettingsReadLine(ImGuiContext*, ImGuiSettingsHandler*, void*, const char* line) {
    UiControls& c = *g_set_controls;
    WindowPlacement& w = *g_set_window;
    int i = 0;
    float f = 0;
    if (std::sscanf(line, "VideoScale=%d", &i) == 1) c.video_scale = std::clamp(i, 0, 3);
    else if (std::sscanf(line, "UiScale=%f", &f) == 1) c.ui_scale = std::clamp(f, 0.75f, 3.0f);
    else if (std::sscanf(line, "Throttle=%d", &i) == 1) c.throttle = i != 0;
    else if (std::sscanf(line, "ShowLiveFrame=%d", &i) == 1) c.show_live_frame = i != 0;
    else if (std::sscanf(line, "FlowControl=%d", &i) == 1) c.serial_flow_control = i != 0;
    else if (std::sscanf(line, "LaSpan=%d", &i) == 1) c.la_span = std::clamp(i, 16, 16384);
    else if (std::sscanf(line, "ShowMonitor=%d", &i) == 1) c.show_monitor = i != 0;
    else if (std::sscanf(line, "ShowTerminal=%d", &i) == 1) c.show_terminal = i != 0;
    else if (std::sscanf(line, "ShowBoard=%d", &i) == 1) c.show_board = i != 0;
    else if (std::sscanf(line, "ShowCpu=%d", &i) == 1) c.show_cpu = i != 0;
    else if (std::sscanf(line, "ShowTools=%d", &i) == 1) c.show_tools = i != 0;
    else if (std::sscanf(line, "ShowSchematic=%d", &i) == 1) c.show_schematic = i != 0;
    else if (std::sscanf(line, "ComputerView=%d", &i) == 1) c.computer_view = i != 0;
    else if (std::sscanf(line, "SchLive=%d", &i) == 1) c.sch_live = i != 0;
    else if (std::sscanf(line, "SchPlanned=%d", &i) == 1) c.sch_planned = i != 0;
    else if (std::sscanf(line, "SchActivity=%d", &i) == 1) c.sch_activity = i != 0;
    else if (std::sscanf(line, "WindowX=%d", &i) == 1) w.x = i;
    else if (std::sscanf(line, "WindowY=%d", &i) == 1) w.y = i;
    else if (std::sscanf(line, "WindowW=%d", &i) == 1) { w.w = i; w.valid = true; }
    else if (std::sscanf(line, "WindowH=%d", &i) == 1) w.h = i;
    else if (std::sscanf(line, "WindowMaximized=%d", &i) == 1) w.maximized = i != 0;
}

static void SettingsWriteAll(ImGuiContext*, ImGuiSettingsHandler* h, ImGuiTextBuffer* buf) {
    const UiControls& c = *g_set_controls;
    const WindowPlacement& w = *g_set_window;
    buf->appendf("[%s][Settings]\n", h->TypeName);
    buf->appendf("VideoScale=%d\nUiScale=%.2f\nThrottle=%d\nShowLiveFrame=%d\nFlowControl=%d\nLaSpan=%d\n",
                 c.video_scale, c.ui_scale, c.throttle, c.show_live_frame, c.serial_flow_control, c.la_span);
    buf->appendf("ShowMonitor=%d\nShowTerminal=%d\nShowBoard=%d\nShowCpu=%d\nShowTools=%d\n", c.show_monitor,
                 c.show_terminal, c.show_board, c.show_cpu, c.show_tools);
    buf->appendf("ShowSchematic=%d\nSchLive=%d\nSchPlanned=%d\nSchActivity=%d\nComputerView=%d\n", c.show_schematic,
                 c.sch_live, c.sch_planned, c.sch_activity, c.computer_view);
    if (w.valid)
        buf->appendf("WindowX=%d\nWindowY=%d\nWindowW=%d\nWindowH=%d\nWindowMaximized=%d\n", w.x, w.y, w.w, w.h,
                     w.maximized);
    buf->append("\n");
}

void InstallSettingsHandler(UiControls* c, WindowPlacement* w) {
    g_set_controls = c;
    g_set_window = w;
    ImGuiSettingsHandler h;
    h.TypeName = "Mirage64";
    h.TypeHash = ImHashStr("Mirage64");
    h.ReadOpenFn = SettingsReadOpen;
    h.ReadLineFn = SettingsReadLine;
    h.WriteAllFn = SettingsWriteAll;
    ImGui::AddSettingsHandler(&h);
}

// Dear ImGui notices when a panel moves and saves a few seconds later. It can't
// see our own settings change, so compare them each frame and tell it.
static void NoteSettingsChanges(const UiControls& c) {
    static std::string last;
    const WindowPlacement& w = *g_set_window;
    char now[200];
    std::snprintf(now, sizeof now, "%d %.2f %d %d %d %d %d%d%d%d%d%d %d%d%d%d %d %d %d %d %d", c.video_scale,
                  c.ui_scale, c.throttle, c.show_live_frame, c.serial_flow_control, c.la_span, c.show_monitor,
                  c.show_terminal, c.show_board, c.show_cpu, c.show_tools, c.show_schematic, c.sch_live, c.sch_planned,
                  c.sch_activity, c.computer_view, w.x, w.y, w.w, w.h, w.maximized);
    if (last != now) {
        if (!last.empty()) ImGui::MarkIniSettingsDirty();
        last = now;
    }
}

// ===========================================================================
// Main menu + the dock space (the panels' arrangement inside the window)
// ===========================================================================
static void BuildDefaultLayout(ImGuiID dock_id) {
    // ┌──────────────────────────┬─────────────────────┐
    // │ VGA monitor              │ Serial terminal     │
    // │ (sized to the picture)   │                     │
    // │                          ├─────────────────────┤
    // ├──────────────────────────┤ 6502 CPU | Board    │  (tabs)
    // │ Tools                    │                     │
    // └──────────────────────────┴─────────────────────┘
    const ImGuiViewport* vp = ImGui::GetMainViewport();
    ImGui::DockBuilderRemoveNode(dock_id);
    ImGui::DockBuilderAddNode(dock_id, ImGuiDockNodeFlags_DockSpace);
    ImGui::DockBuilderSetNodeSize(dock_id, vp->WorkSize);
    ImGuiID left, right, monitor, tools, terminal, lower_right;
    ImGui::DockBuilderSplitNode(dock_id, ImGuiDir_Left, 0.56f, &left, &right);
    ImGui::DockBuilderSplitNode(left, ImGuiDir_Up, 0.72f, &monitor, &tools);
    ImGui::DockBuilderSplitNode(right, ImGuiDir_Up, 0.50f, &terminal, &lower_right);
    ImGui::DockBuilderDockWindow(kMonitorWin, monitor);
    ImGui::DockBuilderDockWindow(kToolsWin, tools);
    ImGui::DockBuilderDockWindow(kTerminalWin, terminal);
    ImGui::DockBuilderDockWindow(kCpuWin, lower_right);
    ImGui::DockBuilderDockWindow(kBoardWin, lower_right);
    ImGui::DockBuilderDockWindow(kSchematicWindow, lower_right);
    ImGui::DockBuilderFinish(dock_id);
}

static const char* const kScaleNames[4] = {"Fit", "1x", "2x", "3x"};

static void FileMenu(UiControls& c);
static const char* CurrentStatus();
static void DoPaste(UiControls& c);

void DrawMainMenuAndDockspace(UiControls& c) {
    if (ImGui::BeginMainMenuBar()) {
        if (ImGui::BeginMenu("File")) {
            FileMenu(c);
            ImGui::EndMenu();
        }
        if (ImGui::BeginMenu("View")) {
            if (ImGui::MenuItem("Computer view", nullptr, false)) c.computer_view = true;
            ImGui::Separator();
            ImGui::MenuItem(kMonitorWin, nullptr, &c.show_monitor);
            ImGui::MenuItem(kTerminalWin, nullptr, &c.show_terminal);
            ImGui::MenuItem(kBoardWin, nullptr, &c.show_board);
            ImGui::MenuItem(kCpuWin, nullptr, &c.show_cpu);
            ImGui::MenuItem(kSchematicWindow, nullptr, &c.show_schematic);
            ImGui::MenuItem(kToolsWin, nullptr, &c.show_tools);
            ImGui::Separator();
            if (ImGui::BeginMenu("Interface size")) {
                for (float sz : {1.0f, 1.25f, 1.5f, 1.75f, 2.0f, 2.5f}) {
                    char label[16];
                    std::snprintf(label, sizeof label, "%.0f%%", sz * 100);
                    if (ImGui::MenuItem(label, nullptr, c.ui_scale == sz)) c.ui_scale = sz;
                }
                ImGui::EndMenu();
            }
            ImGui::Separator();
            if (ImGui::MenuItem("Reset layout")) c.reset_layout = true;
            ImGui::EndMenu();
        }
        if (ImGui::BeginMenu("Video")) {
            for (int k : {1, 2, 3, 0}) {
                if (ImGui::MenuItem(kScaleNames[k], nullptr, c.video_scale == k)) {
                    c.video_scale = k;
                    c.fit_monitor_request = (k != 0);
                }
            }
            ImGui::EndMenu();
        }
        if (const char* msg = CurrentStatus()) {
            ImGui::SameLine(0, Px(30));
            ImGui::TextColored(kGold, "%s", msg);
        }
        ImGui::EndMainMenuBar();
    }

    // The dock space covers the whole window below the menu. First run (nothing
    // saved yet) or View > Reset layout: build the default arrangement.
    const ImGuiID dock_id = ImGui::GetID("Mirage64Dock");
    if (c.reset_layout || ImGui::DockBuilderGetNode(dock_id) == nullptr) {
        BuildDefaultLayout(dock_id);
        c.show_monitor = c.show_terminal = c.show_board = c.show_cpu = c.show_tools = c.show_schematic = true;
        c.reset_layout = false;
        c.fit_monitor_request = c.video_scale != 0;
    }
    ImGui::DockSpaceOverViewport(dock_id, ImGui::GetMainViewport());
    NoteSettingsChanges(c);
}

// Make a panel a given size. Floating: just resize it. Docked: its size is set
// by the splitters of the dock tree, so ask each level up the tree to give
// this branch the wanted size along that level's split direction (once; the
// user can drag the splitters afterwards as usual).
static void ResizePanel(ImGuiWindow* win, ImVec2 want) {
    ImGuiDockNode* node = win->DockNode;
    if (!node) {
        ImGui::SetWindowSize(win, want);
        return;
    }
    want.x += node->Size.x - win->Size.x;          // + the node's tab bar
    want.y += node->Size.y - win->Size.y;
    for (ImGuiDockNode* n = node; n->ParentNode; n = n->ParentNode) {
        ImGuiDockNode* parent = n->ParentNode;
        const int axis = parent->SplitAxis;        // 0 = side by side, 1 = stacked
        n->Size[axis] = n->SizeRef[axis] = want[axis];
        n->WantLockSizeOnce = true;
        ImVec2 next = parent->Size;                // the parent must match us across the split
        next[1 - axis] = want[1 - axis];
        want = next;
    }
}

static void DrawLedDot(bool on, ImU32 lit = IM_COL32(255, 60, 40, 255), float r = 9.0f) {
    r = Px(r);
    ImDrawList* dl = ImGui::GetWindowDrawList();
    ImVec2 p = ImGui::GetCursorScreenPos();
    ImVec2 c(p.x + r + 2, p.y + r + 2);
    const ImU32 dark = IM_COL32(((lit >> IM_COL32_R_SHIFT) & 0xFF) / 4, ((lit >> IM_COL32_G_SHIFT) & 0xFF) / 4,
                                ((lit >> IM_COL32_B_SHIFT) & 0xFF) / 4, 255);
    if (on) dl->AddCircleFilled(c, r + 4, (lit & 0x00FFFFFF) | 0x3C000000);   // glow
    dl->AddCircleFilled(c, r, on ? lit : dark);
    dl->AddCircle(c, r, IM_COL32(20, 20, 20, 255), 0, 2.0f);
    ImGui::Dummy(ImVec2(2 * r + 4, 2 * r + 4));
}

// ===========================================================================
// Shared helpers (used by both front-ends)
// ===========================================================================
void LoadSymbols(Symbols& syms, const std::string& rom_lbl, const std::string& inc_file) {
    if (!syms.LoadViceLabels(rom_lbl)) std::fprintf(stderr, "note: no labels file %s\n", rom_lbl.c_str());
    if (!syms.LoadIncludeEquates(inc_file)) std::fprintf(stderr, "note: no include file %s\n", inc_file.c_str());
}

// The keyboard as gamepad 1 (F9 switches): key (SDL scancode = USB HID usage) -> button bit
static int PadBit(int code) {
    switch (code) {
        case SDL_SCANCODE_UP: return 4;         case SDL_SCANCODE_RIGHT: return 5;
        case SDL_SCANCODE_DOWN: return 6;       case SDL_SCANCODE_LEFT: return 7;
        case SDL_SCANCODE_RETURN: return 3;     // START
        case SDL_SCANCODE_RSHIFT: return 0;     // SELECT
        case SDL_SCANCODE_Z: return 14;         // CROSS
        case SDL_SCANCODE_X: return 13;         // CIRCLE
        case SDL_SCANCODE_A: return 15;         // SQUARE
        case SDL_SCANCODE_S: return 12;         // TRIANGLE
        case SDL_SCANCODE_Q: return 10;         // L1
        case SDL_SCANCODE_W: return 11;         // R1
        case SDL_SCANCODE_1: return 8;          // L2
        case SDL_SCANCODE_2: return 9;          // R2
        default: return -1;
    }
}

void ForwardKeyEvent(const SDL_Event& ev, UiControls& c) {
    static std::set<uint8_t> held;
    if (!c.keyboard_capture) {             // lost focus: let go of everything
        for (uint8_t k : held) c.key_events.emplace_back(k, false);
        held.clear();
        c.pad_held[0] = 0;
        return;
    }
    if ((ev.type != SDL_KEYDOWN && ev.type != SDL_KEYUP) || ev.key.repeat) return;   // (the chip repeats)
    const int code = ev.key.keysym.scancode;   // SDL scancode = USB HID usage ID
    if (code == SDL_SCANCODE_F9) {             // F9: the keyboard plays gamepad 1, or types again
        if (ev.type == SDL_KEYDOWN) {
            c.pad_keys = !c.pad_keys;
            c.pad_held[0] = 0;
        }
        return;
    }
    const bool down = ev.type == SDL_KEYDOWN;
    // A key goes UP where it went down: the mode may have changed while it was held (F9, or a
    // program that started reading the pads: Enter on RUN "GAMES/PATROL"). Else the Mirage 64's
    // keyboard would never hear Enter let go, and repeat it.
    if (!down && code > 0 && code <= 255 && held.count(uint8_t(code))) {
        held.erase(uint8_t(code));
        c.key_events.emplace_back(uint8_t(code), false);
        return;
    }
    if (PadBit(code) >= 0 && (c.pad_keys || !down)) {   // a gamepad key: to pad 1, not to the keyboard
        const uint16_t bit = uint16_t(1u << PadBit(code));
        if (down) c.pad_held[0] |= bit;
        else c.pad_held[0] &= uint16_t(~bit);
        return;
    }
    // Ctrl+V pastes your PC's clipboard (typed in over serial) instead of reaching the Mirage 64.
    if (code == SDL_SCANCODE_V && (ev.key.keysym.mod & KMOD_CTRL)) {
        if (ev.type == SDL_KEYDOWN) DoPaste(c);
        return;
    }
    if (code <= 0 || code > 255) return;
    if (down) held.insert(uint8_t(code));
    else held.erase(uint8_t(code));
    c.key_events.emplace_back(uint8_t(code), down);
}

StopEvent ApplyRequests(Machine& m, UiControls& c) {
    for (const auto& [code, down] : c.key_events) m.Key(code, down);
    for (int p = 0; p < 2; ++p) m.Pads().buttons[p] = uint16_t(c.pad_held[p] | c.pad_click[p]);
    c.key_events.clear();
    for (const auto& [addr, value] : c.pokes) m.Poke(addr, value);
    c.pokes.clear();
    m.Serial().flow_control = c.serial_flow_control;
    if (!c.serial_in.empty()) m.Serial().Send(c.serial_in);   // sent bit by bit as the clock runs
    c.serial_in.clear();

    StopEvent ev;
    bool stepped = false;
    // Paused, the machine rests on a clock where the CPU's bus cycle is complete
    // (see Machine::SettleToCpuEdge) — unless the user is stepping single clocks.
    static bool clock_view = false;
    if (c.running || c.step_cpu || c.step_instr || c.step_over || c.step_out) clock_view = false;
    if (c.step_clocks) { m.Run(c.step_clocks); stepped = true; clock_view = true; }
    for (int i = 0; i < c.step_cpu; ++i) { m.StepCpuCycle(); stepped = true; }
    for (int i = 0; i < c.step_instr; ++i) { m.StepInstruction(); stepped = true; }
    for (int i = 0; i < c.step_over && ev.kind <= StopEvent::StepDone; ++i) ev = m.StepOver(c.stops);
    for (int i = 0; i < c.step_out && ev.kind <= StopEvent::StepDone; ++i) ev = m.StepOut(c.stops);
    if (stepped && ev.kind == StopEvent::None) {
        ev.kind = StopEvent::StepDone;
        ev.pc = m.InstrPc();
    }
    c.step_clocks = 0;
    c.step_cpu = c.step_instr = c.step_over = c.step_out = 0;
    if (!c.running && !clock_view) m.SettleToCpuEdge();
    return ev;
}

StopEvent RunMachine(Machine& m, const UiControls& c, uint64_t clocks) {
    m.Analyzer().enabled = c.la_enabled;
    if (c.stops.Empty()) {
        m.Run(clocks);
        return StopEvent{};
    }
    return m.RunWithStops(clocks, c.stops);
}

void FillSnapshot(const Machine& m, const UiControls& c, UiSnapshot& s, const Symbols* syms) {
    s.cycles = m.Cycles();
    s.led = m.Led();
    s.leds = m.Leds();
    s.monitor = m.Monitor().Status();
    s.beam_x = m.Monitor().BeamColumn();
    s.beam_y = m.Monitor().BeamRow();
    s.cpu = m.Cpu();
    s.cpu_cycles = m.CpuCycles();
    s.cpu_speed = m.CpuSpeed();
    s.instructions = m.Instructions();
    s.instr_pc = m.InstrPc();
    s.last_bus = m.LastBus();
    s.uart = ReadUart(m);
    for (int i = 0; i < 64; ++i) s.video_regs[i] = ReadVideoRegister(m, i);
    {
        const auto* root = m.Root();
        s.video_raster = root->system_top__DOT__video__DOT__raster;
        s.irq_line = root->system_top__DOT__cpu_irq;
        s.irq_timer = root->system_top__DOT__timer_irq;
        s.irq_video = root->system_top__DOT__video_irq;
        s.cinv = uint16_t(m.Peek(0x0314) | m.Peek(0x0315) << 8);
        s.cbinv = uint16_t(m.Peek(0x0316) | m.Peek(0x0317) << 8);
    }
    for (int i = 0; i < 256; ++i)
        s.palette[i] = uint16_t((PeekVram(m, 0x1F001 + 2 * uint32_t(i)) & 15) << 8 | PeekVram(m, 0x1F000 + 2 * uint32_t(i)));
    for (int i = 0; i < 4096; ++i) s.font[i] = PeekVram(m, 0x1E000 + uint32_t(i));
    s.pad_read[0] = uint16_t(m.Peek(0xD700) | m.Peek(0xD701) << 8);
    s.pad_read[1] = uint16_t(m.Peek(0xD702) | m.Peek(0xD703) << 8);
    s.pad_present = m.Peek(0xD704);
    for (int i = 0; i < 512; ++i) s.sprite_attr[i] = PeekVram(m, 0x1F800 + uint32_t(i));
    for (int n = 0; n < 64; ++n) {                          // the images of the sprites that are on
        const uint8_t* b = s.sprite_attr + n * 8;
        s.sprite_image[n].clear();
        if (!(b[6] & 0x0C)) continue;
        const uint32_t image = uint32_t(b[1] & 15) << 13 | uint32_t(b[0]) << 5;
        const size_t bytes = size_t(8 << (b[7] >> 4 & 3)) * size_t(8 << (b[7] >> 6)) / ((b[1] & 0x80) ? 1 : 2);
        const auto& vram = m.Root()->system_top__DOT__vram__DOT__mem;
        for (size_t i = 0; i < bytes; ++i) s.sprite_image[n].push_back(vram[(image + i) & 0x1FFFF]);
    }
    SampleSchematic(m, s.net_values);
    for (int i = 0; i < 16; ++i) s.chip_activity[i] = m.ChipActivity(i);
    s.vram_busy = m.VramBusy();
    s.sid = ReadSid(m);
    s.timer = ReadTimer(m);
    s.bank = m.Peek(0xD604);
    s.serial_sent = m.Serial().bytes_sent;
    s.serial_received = m.Serial().bytes_received;
    s.serial_errors = m.Serial().framing_errors;
    s.serial_queued = m.Serial().Queued();
    s.serial_paused = m.Serial().Paused();

    s.mem_base = c.mem_addr & 0xFFF0;
    for (int i = 0; i < 256; ++i) s.mem[i] = m.Peek(uint16_t(s.mem_base + i));

    const PeekFn peek = [&m](uint16_t a) { return m.Peek(a); };
    s.disasm.clear();
    uint16_t a = s.instr_pc;
    for (int i = 0; i < 16; ++i) {
        s.disasm.push_back(Disassemble(a, peek, syms));
        a = uint16_t(a + s.disasm.back().length);
    }

    s.history = m.History(64);
    s.history_text.clear();
    for (const InstrRecord& h : s.history) s.history_text.push_back(Disassemble(h.pc, peek, syms).text);

    // Logic analyzer window: `span` samples ending `offset` clocks before the newest.
    const LogicAnalyzer& la = m.Analyzer();
    s.la_stored = la.Size();
    s.la_newest_clock = m.Cycles();
    s.la.clear();
    const size_t span = std::min<size_t>(size_t(std::max(c.la_span, 1)), s.la_stored);
    const size_t offset = std::min<size_t>(size_t(std::max(c.la_offset, 0)), s.la_stored - span);
    for (size_t i = span; i > 0; --i) s.la.push_back(la.Ago(offset + i - 1));
}

// ===========================================================================
// Board panel
// ===========================================================================
// A PS2 pad, drawn at `o` in units of `u` pixels: 22 x 10 units (plus 1.4 above for the key names).
// Its buttons light up as the chip read them (`lit`); with `keys`, each button's key is written beside it.
// Returns the buttons the mouse holds down (if `mouse` and the window is hovered).
static uint16_t DrawPadPicture(ImDrawList* dl, ImVec2 o, float u, uint16_t lit, const char* title, bool keys,
                               bool mouse) {
    if (keys) o.y += u * 1.4f;                    // (room for the shoulder buttons' keys)
    dl->AddRectFilled(ImVec2(o.x, o.y + u * 1.5f), ImVec2(o.x + u * 22, o.y + u * 10), IM_COL32(70, 72, 80, 255), u * 3);
    const ImVec2 ts = ImGui::CalcTextSize(title);
    dl->AddText(ImVec2(o.x + u * 11 - ts.x / 2, o.y + u * 2.0f), IM_COL32(200, 200, 210, 255), title);
    struct Btn { int bit; float x, y, w, h; int shape; };   // shape: 0 rect, 1 circle, 2-5 triangle/circle/cross/square
    static const Btn kBtns[] = {
        {4, 4.0f, 3.6f, 1.6f, 1.8f, 0},  {6, 4.0f, 7.0f, 1.6f, 1.8f, 0},     // UP, DOWN
        {7, 2.2f, 5.3f, 1.8f, 1.6f, 0},  {5, 5.6f, 5.3f, 1.8f, 1.6f, 0},     // LEFT, RIGHT
        {0, 8.6f, 6.0f, 1.8f, 0.8f, 0},  {3, 11.4f, 6.0f, 1.8f, 0.8f, 0},    // SELECT, START
        {12, 17.0f, 3.6f, 1.8f, 1.8f, 2}, {13, 18.9f, 5.3f, 1.8f, 1.8f, 3},  // TRIANGLE, CIRCLE
        {14, 17.0f, 7.0f, 1.8f, 1.8f, 4}, {15, 15.1f, 5.3f, 1.8f, 1.8f, 5},  // CROSS, SQUARE
        {10, 2.0f, 0.4f, 3.6f, 0.9f, 0},  {8, 6.0f, 0.4f, 2.4f, 0.9f, 0},    // L1, L2
        {11, 16.4f, 0.4f, 3.6f, 0.9f, 0}, {9, 13.6f, 0.4f, 2.4f, 0.9f, 0},   // R1, R2
    };
    const ImVec2 mpos = ImGui::GetIO().MousePos;
    const bool mouse_down = mouse && ImGui::IsMouseDown(0) && ImGui::IsWindowHovered();
    uint16_t clicked = 0;
    for (const Btn& b : kBtns) {
        const ImVec2 a(o.x + b.x * u, o.y + b.y * u), z(a.x + b.w * u, a.y + b.h * u);
        const bool on = (lit >> b.bit) & 1;
        if (mouse_down && mpos.x >= a.x && mpos.x < z.x && mpos.y >= a.y && mpos.y < z.y) clicked |= uint16_t(1u << b.bit);
        const ImU32 col = on ? IM_COL32(255, 210, 60, 255)
                             : b.y < 1.5f ? IM_COL32(95, 97, 106, 255)      // (the shoulders: above the body)
                                          : IM_COL32(40, 40, 46, 255);
        const ImU32 sym = on ? IM_COL32(40, 30, 0, 255) : IM_COL32(170, 170, 185, 255);
        const ImVec2 m((a.x + z.x) / 2, (a.y + z.y) / 2);
        const float r = b.w * u / 2;
        if (b.shape == 0) {
            dl->AddRectFilled(a, z, col, u * 0.25f);
        } else {
            dl->AddCircleFilled(m, r, col);
            const float k = r * 0.45f;
            if (b.shape == 2) dl->AddTriangle(ImVec2(m.x, m.y - k), ImVec2(m.x - k, m.y + k * 0.7f), ImVec2(m.x + k, m.y + k * 0.7f), sym, 1.5f);
            if (b.shape == 3) dl->AddCircle(m, k, sym, 12, 1.5f);
            if (b.shape == 4) {
                dl->AddLine(ImVec2(m.x - k, m.y - k), ImVec2(m.x + k, m.y + k), sym, 1.5f);
                dl->AddLine(ImVec2(m.x - k, m.y + k), ImVec2(m.x + k, m.y - k), sym, 1.5f);
            }
            if (b.shape == 5) dl->AddRect(ImVec2(m.x - k, m.y - k), ImVec2(m.x + k, m.y + k), sym, 0, 0, 1.5f);
        }
    }
    if (keys) {                                    // the keyboard's keys for pad 1 (PadBit), beside the buttons
        struct Key { int bit; const char* name; float x, y; bool centred; };
        static const Key kKeys[] = {
            {4, "arrows", 4.8f, 8.95f, true},
            {0, "R-Shift", 9.5f, 7.0f, true},   {3, "Enter", 12.3f, 8.2f, true},
            {12, "S", 19.0f, 3.7f, false},      {13, "X", 20.85f, 5.55f, false},
            {14, "Z", 19.0f, 7.4f, false},      {15, "A", 14.2f, 5.55f, false},
            {10, "Q", 3.8f, -1.3f, true},       {8, "1", 7.2f, -1.3f, true},
            {9, "2", 14.8f, -1.3f, true},       {11, "W", 18.2f, -1.3f, true},
        };
        for (const Key& k : kKeys) {
            const bool on = k.bit == 4 ? (lit & 0xF0) != 0 : ((lit >> k.bit) & 1);
            const float w = k.centred ? ImGui::CalcTextSize(k.name).x / 2 : 0;
            dl->AddText(ImVec2(o.x + k.x * u - w, o.y + k.y * u),
                        on ? IM_COL32(255, 210, 60, 255) : IM_COL32(225, 225, 235, 255), k.name);
        }
    }
    return clicked;
}

// The board panel's pads: hold a button with the mouse.
static void DrawGamepad(int p, UiControls& c, const UiSnapshot& s) {
    const float u = Px(10);                       // layout unit
    const bool present = (s.pad_present >> p) & 1;
    const uint16_t lit = s.pad_read[p];
    char label[40];
    std::snprintf(label, sizeof label, "PAD %d%s", p + 1, present ? "" : "  (not answering)");
    c.pad_click[p] = DrawPadPicture(ImGui::GetWindowDrawList(), ImGui::GetCursorScreenPos(), u, lit, label, false, true);
    ImGui::Dummy(ImVec2(u * 22, u * 10));
    ImGui::TextDisabled("$%04X%s", lit, (p == 0 && c.pad_keys) ? "   keyboard: on" : "");
}

void DrawBoardPanel(UiControls& c, const UiSnapshot& s) {
    if (!c.show_board) return;
    ImGui::SetNextWindowSize(ImVec2(Px(340), Px(440)), ImGuiCond_FirstUseEver);   // (when floating)
    if (!ImGui::Begin(kBoardWin, &c.show_board)) {
        ImGui::End();
        return;
    }

    ImGui::SeparatorText("LEDs");
    DrawLedDot(s.led);
    ImGui::SameLine();
    ImGui::AlignTextToFramePadding();
    ImGui::TextUnformatted("heartbeat");
    for (int bit = 7; bit >= 0; --bit) {          // the 8 LEDs at $D600, bit 7 on the left
        DrawLedDot((s.leds >> bit) & 1, IM_COL32(60, 220, 90, 255), 8.0f);
        ImGui::SameLine(0, 2);
    }
    ImGui::NewLine();
    ImGui::Text("$D600 = $%02X  (%d)", s.leds, s.leds);

    ImGui::SeparatorText("Switches");
    for (int bit = 2; bit >= 0; --bit) {
        bool on = (c.switches >> bit) & 1;
        char label[8];
        std::snprintf(label, sizeof label, "SW%d", bit);
        if (ImGui::Checkbox(label, &on)) c.switches ^= (1 << bit);
        if (bit) ImGui::SameLine();
    }
    ImGui::TextDisabled("video: %s", kPatternNames[c.switches & 7]);

    ImGui::SeparatorText("Gamepads ($D700)");
    if (ImGui::Checkbox("Keyboard plays pad 1 (F9)", &c.pad_keys)) c.pad_held[0] = 0;
    if (ImGui::IsItemHovered())
        ImGui::SetTooltip("arrows: D-pad   Z: cross   X: circle   A: square   S: triangle\n"
                          "Enter: START   right Shift: SELECT   Q/W: L1/R1   1/2: L2/R2\n"
                          "(those keys then go to the pad, not to the Mirage 64's keyboard)");
    for (int p = 0; p < 2; ++p) DrawGamepad(p, c, s);

    ImGui::SeparatorText("Clock");
    ImGui::Checkbox("Running", &c.running);
    ImGui::SameLine();
    if (ImGui::Button("Reset")) c.reset_pressed = true;
    ImGui::SameLine();
    ImGui::Checkbox("Throttle", &c.throttle);
    ImGui::BeginDisabled(c.running);
    if (ImGui::Button("Step clock")) c.step_clocks += 1;
    ImGui::SameLine();
    if (ImGui::Button("Step line")) c.step_clocks += 800;
    ImGui::SameLine();
    if (ImGui::Button("Step frame")) c.step_clocks += kClocksPerFrame;
    ImGui::EndDisabled();
    ImGui::Checkbox("Show frame in progress when paused", &c.show_live_frame);

    ImGui::SeparatorText("Simulation");
    if (build::kFull) ImGui::TextDisabled("Build: the whole machine");
    else ImGui::TextColored(ImVec4(1, 0.7f, 0.3f, 1), "Build: left out: %s", build::LeftOut().c_str());
    if (ImGui::IsItemHovered())
        ImGui::SetTooltip("make run PROFILE=lean     (no sound, sprites, layer 0, gamepads: faster)\n"
                          "make run NO=\"sound pads\"  (any of: sound sprites layer0 pads)\nmake run              (everything)");
    ImGui::Text("Master clock: %.2f MHz", s.speed_hz / 1e6);
    char pct[48];
    std::snprintf(pct, sizeof pct, "%.0f%% of real hardware", 100.0 * s.speed_hz / kClockHz);
    ImGui::ProgressBar(float(std::min(1.0, s.speed_hz / kClockHz)), ImVec2(-1, 0), pct);
    ImGui::Text("Clock       : %llu", (unsigned long long)s.cycles);
    ImGui::Text("Sim time    : %.3f s", s.cycles / kClockHz);
    ImGui::Text("Video frames: %llu", (unsigned long long)s.monitor.frames);
    ImGui::End();
}

// ===========================================================================
// CPU panel
// ===========================================================================
static bool HasBreakpoint(const UiControls& c, uint16_t a) {
    return std::find(c.stops.breakpoints.begin(), c.stops.breakpoints.end(), a) != c.stops.breakpoints.end();
}

static void ToggleBreakpoint(UiControls& c, uint16_t a) {
    auto& bps = c.stops.breakpoints;
    auto it = std::find(bps.begin(), bps.end(), a);
    if (it == bps.end()) bps.push_back(a);
    else bps.erase(it);
}

void DrawCpuPanel(UiControls& c, const UiSnapshot& s, const Symbols* syms) {
    if (!c.show_cpu) return;
    ImGui::SetNextWindowSize(ImVec2(Px(340), Px(700)), ImGuiCond_FirstUseEver);
    if (!ImGui::Begin(kCpuWin, &c.show_cpu)) {
        ImGui::End();
        return;
    }
    const CpuState& r = s.cpu;

    ImGui::SeparatorText("Registers");
    ImGui::Text("A  $%02X    X  $%02X    Y  $%02X", r.a, r.x, r.y);
    ImGui::Text("SP $%02X    (stack top $01%02X)", r.s, r.s);
    ImGui::Text("P  $%02X  ", r.p);
    const char* names = "NV-BDIZC";
    for (int bit = 7; bit >= 0; --bit) {
        ImGui::SameLine(0, 4);
        bool on = (r.p >> bit) & 1;
        if (bit == 5 || bit == 4) ImGui::TextDisabled("%c", names[7 - bit]);
        else if (on) ImGui::TextColored(kGreen, "%c", names[7 - bit]);
        else ImGui::TextDisabled("%c", names[7 - bit] + 32);   // lowercase = clear
    }
    ImGui::TextDisabled("Instruction at $%04X   (core PC $%04X, state %d)", s.instr_pc, r.pc, r.state);
    ImGui::TextDisabled("Last bus cycle: %s $%04X  $%02X", s.last_bus.write ? "WRITE" : "read ",
                        s.last_bus.addr, s.last_bus.data);

    // ---- Interrupts (Phase 10) ----
    ImGui::SeparatorText("Interrupts");
    if (s.irq_line) {
        ImGui::TextColored(kRed, "IRQ line: REQUESTED by%s%s", s.irq_timer ? " timer" : "", s.irq_video ? " video" : "");
    } else {
        ImGui::TextDisabled("IRQ line: quiet");
    }
    if (r.p & 0x04) ImGui::TextDisabled("I flag set: the CPU ignores requests (SEI, or inside a handler)");
    else ImGui::Text("I flag clear: the CPU accepts requests");
    auto vec = [&](const char* name, uint16_t a) {
        const std::string sym = syms ? syms->Name(a) : std::string();
        ImGui::Text("%s -> $%04X %s", name, a, sym.c_str());
    };
    vec("CINV  ($0314, IRQ)", s.cinv);
    vec("CBINV ($0316, BRK)", s.cbinv);

    ImGui::SeparatorText("Step");
    ImGui::BeginDisabled(c.running);
    if (ImGui::Button("Cycle")) c.step_cpu += 1;
    ImGui::SameLine();
    if (ImGui::Button("Instruction")) c.step_instr += 1;
    ImGui::SameLine();
    if (ImGui::Button("Over")) c.step_over += 1;
    ImGui::SameLine();
    if (ImGui::Button("Out")) c.step_out += 1;
    ImGui::EndDisabled();
    if (s.last_stop.kind != StopEvent::None) {
        const bool hit = s.last_stop.kind != StopEvent::StepDone;
        ImGui::TextColored(hit ? kRed : kGreen, "%s", s.last_stop.Describe().c_str());
    }

    ImGui::SeparatorText("Clock");
    ImGui::Text("SPEED = %d -> %.2f MHz (hardware)", s.cpu_speed, kCpuHz[s.cpu_speed & 3] / 1e6);
    ImGui::Text("Simulated     %.2f MHz", s.cpu_hz / 1e6);
    ImGui::Text("CPU cycles    %llu", (unsigned long long)s.cpu_cycles);
    ImGui::Text("Instructions  %llu", (unsigned long long)s.instructions);

    // ---- Code: click a line to toggle a breakpoint ----------------------------
    ImGui::SeparatorText("Code  (click a line = breakpoint)");
    for (size_t i = 0; i < s.disasm.size(); ++i) {
        const DisasmLine& d = s.disasm[i];
        if (syms && !syms->Name(d.addr).empty() && syms->Name(d.addr)[0] != '@')
            ImGui::TextColored(kGold, "%s:", syms->Name(d.addr).c_str());
        char bytes[12];
        if (d.length == 1) std::snprintf(bytes, sizeof bytes, "%02X", d.bytes[0]);
        else if (d.length == 2) std::snprintf(bytes, sizeof bytes, "%02X %02X", d.bytes[0], d.bytes[1]);
        else std::snprintf(bytes, sizeof bytes, "%02X %02X %02X", d.bytes[0], d.bytes[1], d.bytes[2]);
        const bool current = (i == 0), bp = HasBreakpoint(c, d.addr);
        char line[96];
        std::snprintf(line, sizeof line, "%s %04X  %-8s  %s##%zu", bp ? "*" : (current ? ">" : " "), d.addr, bytes,
                      d.text.c_str(), i);
        ImGui::PushStyleColor(ImGuiCol_Text, bp ? kRed : current ? kGreen : ImVec4(0.85f, 0.85f, 0.85f, 1));
        if (ImGui::Selectable(line, false)) ToggleBreakpoint(c, d.addr);
        ImGui::PopStyleColor();
    }
    ImGui::TextDisabled("> executing now   * breakpoint");
    ImGui::End();
}

// ===========================================================================
// Tools: Memory | History | Logic analyzer | Breakpoints
// ===========================================================================
static void DrawMemoryTab(UiControls& c, const UiSnapshot& s) {
    uint16_t addr = c.mem_addr;
    const uint16_t step = 16, step_fast = 256;
    ImGui::SetNextItemWidth(Px(110));
    if (ImGui::InputScalar("##addr", ImGuiDataType_U16, &addr, &step, &step_fast, "%04X",
                           ImGuiInputTextFlags_CharsHexadecimal))
        c.mem_addr = std::min<uint16_t>(addr, 0xFF00);
    struct Jump { const char* label; uint16_t a; };
    static const Jump jumps[] = {{"Zero page", 0x0000}, {"Stack", 0x0100}, {"$0200", 0x0200},
                                 {"BASIC $0400", 0x0400}, {"BASIC ROM $A000", 0xA000},
                                 {"I/O $D100", 0xD100}, {"ROM $E000", 0xE000}, {"Vectors", 0xFF00}};
    for (const Jump& j : jumps) {
        ImGui::SameLine();
        if (ImGui::SmallButton(j.label)) c.mem_addr = j.a;
    }
    ImGui::TextDisabled("Click a byte to change it (debug back door).  green = changed  blue = I/O register");

    static uint8_t prev[256];
    static uint16_t prev_base = 0xFFFF;
    static uint16_t edit_addr = 0;
    static uint8_t edit_value = 0;
    const bool same_page = (prev_base == s.mem_base);

    for (int row = 0; row < 16; ++row) {
        const uint16_t a = uint16_t(s.mem_base + row * 16);
        ImGui::Text("%04X:", a);
        for (int col = 0; col < 16; ++col) {
            const int i = row * 16 + col;
            const uint16_t ba = uint16_t(a + col);
            ImGui::SameLine(0, col == 8 ? 12 : 6);
            const bool io = (ba & 0xF000) == 0xD000;
            if (io) ImGui::TextColored(kCyan, "%02X", s.mem[i]);
            else if (same_page && prev[i] != s.mem[i]) ImGui::TextColored(kGreen, "%02X", s.mem[i]);
            else ImGui::Text("%02X", s.mem[i]);
            if (ImGui::IsItemClicked() && !io) {
                edit_addr = ba;
                edit_value = s.mem[i];
                ImGui::OpenPopup("poke");
            }
        }
        char ascii[17];
        for (int col = 0; col < 16; ++col) {
            const uint8_t b = s.mem[row * 16 + col];
            ascii[col] = (b >= 32 && b < 127) ? char(b) : '.';
        }
        ascii[16] = 0;
        ImGui::SameLine(0, 16);
        ImGui::TextDisabled("%s", ascii);
    }
    std::memcpy(prev, s.mem, 256);
    prev_base = s.mem_base;

    if (ImGui::BeginPopup("poke")) {
        ImGui::Text("Write to $%04X%s", edit_addr, edit_addr >= 0xE000 ? "  (patches the ROM chip!)" : "");
        ImGui::SetNextItemWidth(Px(60));
        if (ImGui::IsWindowAppearing()) ImGui::SetKeyboardFocusHere();
        if (ImGui::InputScalar("##val", ImGuiDataType_U8, &edit_value, nullptr, nullptr, "%02X",
                               ImGuiInputTextFlags_CharsHexadecimal | ImGuiInputTextFlags_EnterReturnsTrue)) {
            c.pokes.push_back({edit_addr, edit_value});
            ImGui::CloseCurrentPopup();
        }
        ImGui::SameLine();
        ImGui::TextDisabled("Enter = write, Esc = cancel");
        ImGui::EndPopup();
    }
}

static void DrawHistoryTab(const UiSnapshot& s) {
    ImGui::TextDisabled("The last %zu instructions, oldest first. Registers as each instruction STARTED.",
                        s.history.size());
    if (ImGui::BeginTable("hist", 8, ImGuiTableFlags_ScrollY | ImGuiTableFlags_RowBg | ImGuiTableFlags_SizingFixedFit,
                          ImVec2(0, ImGui::GetContentRegionAvail().y))) {
        ImGui::TableSetupScrollFreeze(0, 1);
        for (const char* h : {"CPU cycle", "Addr", "Instruction", "A", "X", "Y", "SP", "P"}) ImGui::TableSetupColumn(h);
        ImGui::TableHeadersRow();
        for (size_t i = 0; i < s.history.size(); ++i) {
            const InstrRecord& h = s.history[i];
            const ImVec4 col = (i + 1 == s.history.size()) ? kGreen : ImVec4(1, 1, 1, 1);
            ImGui::TableNextRow();
            ImGui::TableNextColumn(); ImGui::Text("%llu", (unsigned long long)h.cpu_cycle);
            ImGui::TableNextColumn(); ImGui::TextColored(col, "%04X", h.pc);
            ImGui::TableNextColumn(); ImGui::TextColored(col, "%s", s.history_text[i].c_str());
            ImGui::TableNextColumn(); ImGui::Text("%02X", h.a);
            ImGui::TableNextColumn(); ImGui::Text("%02X", h.x);
            ImGui::TableNextColumn(); ImGui::Text("%02X", h.y);
            ImGui::TableNextColumn(); ImGui::Text("%02X", h.s);
            ImGui::TableNextColumn(); ImGui::Text("%02X", h.p);
        }
        if (ImGui::GetScrollY() >= ImGui::GetScrollMaxY() - 30) ImGui::SetScrollHereY(1.0f);   // follow newest
        ImGui::EndTable();
    }
}

// ---- Logic analyzer -------------------------------------------------------------
static void DrawLogicAnalyzerTab(UiControls& c, const UiSnapshot& s) {
    ImGui::Checkbox("Record", &c.la_enabled);
    ImGui::SameLine();
    ImGui::SetNextItemWidth(Px(220));
    ImGui::SliderInt("##zoom", &c.la_span, 16, 16384, "zoom: %d clocks", ImGuiSliderFlags_Logarithmic);
    ImGui::SameLine();
    const int max_offset = int(s.la_stored > size_t(c.la_span) ? s.la_stored - size_t(c.la_span) : 0);
    ImGui::SetNextItemWidth(Px(220));
    ImGui::SliderInt("##back", &c.la_offset, 0, std::max(max_offset, 0), "back: %d clocks");
    c.la_offset = std::clamp(c.la_offset, 0, std::max(max_offset, 0));
    ImGui::SameLine();
    if (ImGui::Button("Newest")) c.la_offset = 0;

    const size_t n = s.la.size();
    if (n < 2) {
        ImGui::TextDisabled(c.la_enabled ? "Waiting for samples..." : "Recording is off.");
        return;
    }
    const uint64_t last_clock = s.la_newest_clock - uint64_t(c.la_offset);
    const uint64_t first_clock = last_clock - (n - 1);
    ImGui::TextDisabled("Clocks %llu .. %llu   (%zu stored = the last %.1f ms of hardware time)",
                        (unsigned long long)first_clock, (unsigned long long)last_clock, s.la_stored,
                        s.la_stored / kClockHz * 1000);

    // ---- Signal rows ----
    enum RowKind { DIGITAL, BUS8, BUS16, STATE, COLOR, CLOCK };
    struct Row { const char* name; RowKind kind; uint8_t flag; };
    static const Row rows[] = {
        {"clk", CLOCK, 0},            {"reset", DIGITAL, LA_RESET}, {"cpu_ce", DIGITAL, LA_CE},
        {"cpu_we", DIGITAL, LA_WE},   {"addr", BUS16, 0},           {"din", BUS8, 0},
        {"dout", BUS8, 1},            {"cpu state", STATE, 0},      {"hsync", DIGITAL, LA_HSYNC},
        {"vsync", DIGITAL, LA_VSYNC}, {"rgb", COLOR, 0},         {"uart_tx", DIGITAL, LA_UART_TX},
        {"uart_rx", DIGITAL, LA_UART_RX},
    };
    constexpr size_t kRows = sizeof rows / sizeof rows[0];
    const float label_w = Px(80), row_h = Px(18), pad = Px(3);
    ImDrawList* dl = ImGui::GetWindowDrawList();
    const ImVec2 origin = ImGui::GetCursorScreenPos();
    const float width = std::max(Px(100), ImGui::GetContentRegionAvail().x - label_w - Px(8));
    const float x0 = origin.x + label_w;
    const float px = width / float(n);              // pixels per sample
    auto X = [&](size_t i) { return x0 + float(i) * px; };
    const ImU32 col_line = IM_COL32(120, 230, 120, 255), col_bus = IM_COL32(120, 190, 255, 255),
                col_text = IM_COL32(230, 230, 230, 255), col_grid = IM_COL32(60, 60, 70, 255);

    auto value_of = [](const LaSample& sm, const Row& r) -> unsigned {
        switch (r.kind) {
            case DIGITAL: return (sm.flags & r.flag) ? 1u : 0u;
            case BUS16:   return sm.addr;
            case BUS8:    return r.flag ? sm.dout : sm.din;
            case STATE:   return sm.state;
            case COLOR:   return sm.rgb;
            default:      return 0;
        }
    };

    for (size_t ri = 0; ri < kRows; ++ri) {
        const Row& r = rows[ri];
        const float y = origin.y + float(ri) * row_h, yt = y + pad, yb = y + row_h - pad;
        dl->AddText(ImVec2(origin.x, y + 1), col_text, r.name);
        dl->AddLine(ImVec2(x0, y + row_h), ImVec2(x0 + width, y + row_h), col_grid);

        if (r.kind == CLOCK) {                      // drawn, not recorded: one period per sample
            if (px >= 4) {
                for (size_t i = 0; i < n; ++i) {
                    const float a = X(i), m = a + px / 2, b = X(i + 1);
                    dl->AddLine(ImVec2(a, yb), ImVec2(a, yt), col_line);
                    dl->AddLine(ImVec2(a, yt), ImVec2(m, yt), col_line);
                    dl->AddLine(ImVec2(m, yt), ImVec2(m, yb), col_line);
                    dl->AddLine(ImVec2(m, yb), ImVec2(b, yb), col_line);
                }
            } else {
                dl->AddText(ImVec2(x0 + 4, y + 1), IM_COL32(140, 140, 140, 255), "(zoom in to see the clock)");
            }
            continue;
        }
        // Walk the samples in runs of equal value.
        size_t i = 0;
        while (i < n) {
            const unsigned v = value_of(s.la[i], r);
            size_t j = i + 1;
            while (j < n && value_of(s.la[j], r) == v) ++j;
            const float a = X(i), b = X(j);
            if (r.kind == DIGITAL) {
                const float yy = v ? yt : yb;
                dl->AddLine(ImVec2(a, yy), ImVec2(b, yy), col_line, 1.5f);
                if (j < n) dl->AddLine(ImVec2(b, yt), ImVec2(b, yb), col_line);   // edge
            } else if (r.kind == COLOR) {
                const ImU32 col = IM_COL32(((v >> 8) & 15) * 17, ((v >> 4) & 15) * 17, (v & 15) * 17, 255);
                dl->AddRectFilled(ImVec2(a, yt), ImVec2(std::max(b, a + 1), yb), col);
            } else {                                 // a bus: a box with the value inside
                dl->AddRect(ImVec2(a + 1, yt), ImVec2(std::max(b - 1, a + 2), yb), col_bus);
                char t[8];
                std::snprintf(t, sizeof t, r.kind == BUS16 ? "%04X" : r.kind == STATE ? "%u" : "%02X", v);
                if (b - a > ImGui::CalcTextSize(t).x + 4) dl->AddText(ImVec2(a + 3, y + 1), col_text, t);
            }
            i = j;
        }
    }
    const float total_h = row_h * float(kRows);
    ImGui::InvisibleButton("la_canvas", ImVec2(label_w + width, total_h));

    // Hover: a cursor line and the values at that clock.
    if (ImGui::IsItemHovered()) {
        const float mx = ImGui::GetIO().MousePos.x;
        if (mx >= x0 && mx < x0 + width) {
            const size_t i = std::min(n - 1, size_t((mx - x0) / px));
            dl->AddLine(ImVec2(X(i) + px / 2, origin.y), ImVec2(X(i) + px / 2, origin.y + total_h),
                        IM_COL32(255, 220, 80, 200));
            const LaSample& sm = s.la[i];
            ImGui::SetTooltip("clock %llu\naddr $%04X  din $%02X  dout $%02X  state %u\n"
                              "cpu_ce %d  cpu_we %d  hsync %d  vsync %d  rgb %03X  uart_tx %d  uart_rx %d",
                              (unsigned long long)(first_clock + i), sm.addr, sm.din, sm.dout, sm.state,
                              !!(sm.flags & LA_CE), !!(sm.flags & LA_WE), !!(sm.flags & LA_HSYNC),
                              !!(sm.flags & LA_VSYNC), sm.rgb, !!(sm.flags & LA_UART_TX),
                              !!(sm.flags & LA_UART_RX));
        }
    }
}

// ---- Breakpoints & watchpoints ----------------------------------------------------
static void DrawBreakpointsTab(UiControls& c, const UiSnapshot& s, const Symbols* syms) {
    if (ImGui::BeginTable("bpw", 2, ImGuiTableFlags_BordersInnerV)) {
        ImGui::TableNextColumn();
        ImGui::SeparatorText("Breakpoints: stop BEFORE an instruction runs");
        auto& bps = c.stops.breakpoints;
        for (size_t i = 0; i < bps.size(); ++i) {
            ImGui::PushID(int(i));
            if (ImGui::SmallButton("x")) {
                bps.erase(bps.begin() + long(i));
                ImGui::PopID();
                break;
            }
            ImGui::SameLine();
            const std::string name = syms ? syms->Name(bps[i]) : "";
            ImGui::Text("$%04X  %s", bps[i], name.c_str());
            ImGui::PopID();
        }
        static uint16_t new_bp = 0xE000;
        ImGui::SetNextItemWidth(Px(60));
        ImGui::InputScalar("##newbp", ImGuiDataType_U16, &new_bp, nullptr, nullptr, "%04X",
                           ImGuiInputTextFlags_CharsHexadecimal);
        ImGui::SameLine();
        if (ImGui::Button("Add") && !HasBreakpoint(c, new_bp)) bps.push_back(new_bp);
        if (syms && !syms->All().empty()) {
            ImGui::SameLine();
            ImGui::SetNextItemWidth(-1);
            if (ImGui::BeginCombo("##bplabel", "add label...")) {
                for (const auto& [addr, name] : syms->All()) {
                    if (addr < 0xE000) continue;                  // code labels live in ROM
                    if (ImGui::Selectable(name.c_str()) && !HasBreakpoint(c, addr)) bps.push_back(addr);
                }
                ImGui::EndCombo();
            }
        }
        ImGui::TextDisabled("Tip: click a line in the CPU panel's code view.");

        ImGui::TableNextColumn();
        ImGui::SeparatorText("Watchpoints: stop when the CPU touches an address");
        auto& ws = c.stops.watches;
        for (size_t i = 0; i < ws.size(); ++i) {
            Watch& w = ws[i];
            ImGui::PushID(int(i) + 1000);
            if (ImGui::SmallButton("x")) {
                ws.erase(ws.begin() + long(i));
                ImGui::PopID();
                break;
            }
            ImGui::SameLine();
            ImGui::Checkbox("##en", &w.enabled);
            ImGui::SameLine();
            ImGui::SetNextItemWidth(Px(50));
            ImGui::InputScalar("##lo", ImGuiDataType_U16, &w.lo, nullptr, nullptr, "%04X",
                               ImGuiInputTextFlags_CharsHexadecimal);
            ImGui::SameLine();
            ImGui::TextUnformatted("to");
            ImGui::SameLine();
            ImGui::SetNextItemWidth(Px(50));
            ImGui::InputScalar("##hi", ImGuiDataType_U16, &w.hi, nullptr, nullptr, "%04X",
                               ImGuiInputTextFlags_CharsHexadecimal);
            if (w.hi < w.lo) w.hi = w.lo;
            ImGui::SameLine();
            ImGui::Checkbox("read", &w.on_read);
            ImGui::SameLine();
            ImGui::Checkbox("write", &w.on_write);
            const std::string name = syms ? syms->Name(w.lo) : "";
            if (!name.empty()) {
                ImGui::SameLine();
                ImGui::TextDisabled("%s", name.c_str());
            }
            ImGui::PopID();
        }
        if (ImGui::Button("Add watchpoint")) ws.push_back(Watch{true, 0xD600, 0xD600, false, true});
        ImGui::SameLine();
        ImGui::TextDisabled("(starts as: writes to LEDS $D600)");
        if (s.last_stop.kind == StopEvent::WatchRead || s.last_stop.kind == StopEvent::WatchWrite)
            ImGui::TextColored(kRed, "%s", s.last_stop.Describe().c_str());
        ImGui::EndTable();
    }
}

// ---- Video chip: registers, palette, font -----------------------------------------
static ImU32 Rgb12(uint16_t c) {
    return IM_COL32(((c >> 8) & 15) * 17, ((c >> 4) & 15) * 17, (c & 15) * 17, 255);
}

static void DrawVideoTab(const UiSnapshot& s) {
    static const int kSteps[16] = {0, 1, 2, 4, 8, 16, 32, 64, 128, 256, 512, 40, 80, 160, 320, 640};
    const uint8_t* r = s.video_regs;
    ImGui::BeginGroup();
    ImGui::SeparatorText("Registers ($D000)");
    for (int p = 0; p < 2; ++p) {
        const uint8_t* q = r + 4 * p;
        ImGui::Text("Port %d  ADDR $%X%02X%02X  step %-3d  DATA $%02X%s", p, q[2] & 1, q[1], q[0], kSteps[q[2] >> 4], q[3],
                    p ? "   (kernel)" : "   (programs)");
    }
    ImGui::Text("MODE    $%02X  %s%s", r[8], (r[8] & 1) ? "40 columns" : "80 columns", (r[8] & 0x80) ? ", TEST PATTERN" : "");
    ImGui::Text("SCROLL  %-2d   (screen row 0 = map row %d)", r[9], r[9]);
    ImGui::Text("CURSOR  column %d, row %d  %s%s%s", r[10], r[11], (r[12] & 1) ? "on" : "off",
                (r[12] & 2) ? ", blink" : "", (r[12] & 4) ? ", underline" : ", block");
    ImGui::Text("MAPBASE %d   (text map at video address $%05X)", r[13] & 15, (r[13] & 15) * 0x2000);
    ImGui::Text("FRAME   %-3d  LINE %d", r[14], r[15] | (r[16] & 3) << 8);
    // Interrupts: IEN $D01A, ISR $D019 (bit 0 RASTER, bit 3 VSYNC)
    const uint8_t ien = r[26], isr = r[25];
    auto irq_row = [&](const char* name, int bit, const char* what) {
        const bool on = ien >> bit & 1, waiting = isr >> bit & 1;
        if (on) ImGui::Text("%-7s on   %s%s", name, what, waiting ? "   WAITING (not acknowledged)" : "");
        else ImGui::TextDisabled("%-7s off  %s%s", name, what, waiting ? "   (happened)" : "");
    };
    char raster[40];
    std::snprintf(raster, sizeof raster, "line %u", s.video_raster);
    irq_row("RASTER", 0, raster);
    irq_row("VSYNC", 3, "end of each picture");

    // Layers (Phase 10b): $D030 layer 0, $D038 layer 1; BACKDROP $D020
    ImGui::SeparatorText("Layers ($D030, $D038)");
    for (int l = 1; l >= 0; --l) {
        const uint8_t* q = r + 48 + 8 * l;
        const int mode = q[0] & 3, bpp = 1 << (q[0] >> 2 & 3);
        const int w = (q[0] & 0x10) ? 320 : 640, h = (q[0] & 0x20) ? 240 : 480;
        const unsigned hs = q[4] | (q[5] & 3) << 8, vs = q[6] | (q[7] & 3) << 8;
        const char* who = l ? "front" : "back";
        if (mode == 0) {
            ImGui::TextDisabled("Layer %d (%s): off", l, who);
            continue;
        }
        if (mode == 1)
            ImGui::Text("Layer %d (%s): text, %dx%d, map %dx%d at $%05X, scroll %u,%u", l, who, w, h, 32 << (q[1] & 3),
                        32 << (q[1] >> 2 & 3), q[2] * 512, hs, vs);
        else if (mode == 2)
            ImGui::Text("Layer %d (%s): tiles %dx%d, %d bit%s/pixel, %dx%d; map %dx%d at $%05X, tiles at $%05X, scroll %u,%u",
                        l, who, (q[0] & 0x40) ? 16 : 8, (q[0] & 0x80) ? 16 : 8, bpp, bpp > 1 ? "s" : "", w, h,
                        32 << (q[1] & 3), 32 << (q[1] >> 2 & 3), q[2] * 512, q[3] * 512, hs, vs);
        else
            ImGui::Text("Layer %d (%s): bitmap %dx%d, %d bit%s/pixel at $%05X, palette offset %d", l, who, w, h, bpp,
                        bpp > 1 ? "s" : "", q[3] * 512, q[5] >> 4);
    }
    ImGui::Text("BACKDROP color %d (where both layers are transparent)", r[32]);
    ImGui::EndGroup();

    // ---- Sprites (Phase 10c): the ones that are on, with their images ----
    int shown = 0;
    for (int n = 0; n < 64; ++n) shown += (s.sprite_attr[n * 8 + 6] & 0x0C) != 0;
    char title[120];
    std::snprintf(title, sizeof title, "Sprites ($D021: %s%s), %d of 64 shown; collisions in the last picture: mask %d",
                  (r[33] & 1) ? "on" : "OFF", (r[33] & 2) ? ", 320x240" : "", shown, r[30]);
    ImGui::SeparatorText(title);
    if (shown && ImGui::BeginTable("sprites", 9, ImGuiTableFlags_RowBg | ImGuiTableFlags_SizingFixedFit |
                                                     ImGuiTableFlags_ScrollY,
                                   ImVec2(0, Px(260)))) {
        static const char* const kZ[4] = {"off", "back", "middle", "front"};
        for (const char* h : {"#", "image", "X", "Y", "size", "colors", "Z", "flip", "image at / mask"})
            ImGui::TableSetupColumn(h);
        ImGui::TableHeadersRow();
        ImDrawList* sdl = ImGui::GetWindowDrawList();
        for (int n = 0; n < 64; ++n) {
            const uint8_t* b = s.sprite_attr + n * 8;
            if (!(b[6] & 0x0C)) continue;
            const int w = 8 << (b[7] >> 4 & 3), h = 8 << (b[7] >> 6);
            const bool bpp8 = b[1] & 0x80;
            ImGui::TableNextRow();
            ImGui::TableNextColumn();
            ImGui::Text("%d", n);
            ImGui::TableNextColumn();
            const float px = std::max(1.0f, std::floor(Px(32) / float(std::max(w, h))));
            const ImVec2 o = ImGui::GetCursorScreenPos();
            const auto& img = s.sprite_image[n];
            for (int y = 0; y < h; ++y)
                for (int x = 0; x < w; ++x) {
                    int v;
                    if (bpp8) v = size_t(y * w + x) < img.size() ? img[size_t(y * w + x)] : 0;
                    else {
                        const size_t i = size_t(y * w / 2 + x / 2);
                        const int nib = i < img.size() ? ((x & 1) ? img[i] & 15 : img[i] >> 4) : 0;
                        v = nib ? (b[7] & 15) * 16 + nib : 0;
                    }
                    if (v)
                        sdl->AddRectFilled(ImVec2(o.x + float(x) * px, o.y + float(y) * px),
                                           ImVec2(o.x + float(x + 1) * px, o.y + float(y + 1) * px), Rgb12(s.palette[v]));
                }
            ImGui::Dummy(ImVec2(float(w) * px, float(h) * px));
            ImGui::TableNextColumn();
            ImGui::Text("%d", b[2] | (b[3] & 3) << 8);
            ImGui::TableNextColumn();
            ImGui::Text("%d", b[4] | (b[5] & 3) << 8);
            ImGui::TableNextColumn();
            ImGui::Text("%dx%d", w, h);
            ImGui::TableNextColumn();
            ImGui::Text(bpp8 ? "256" : "16, offset %d", b[7] & 15);
            ImGui::TableNextColumn();
            ImGui::Text("%s", kZ[b[6] >> 2 & 3]);
            ImGui::TableNextColumn();
            ImGui::Text("%s%s", (b[6] & 1) ? "H" : "", (b[6] & 2) ? "V" : "");
            ImGui::TableNextColumn();
            ImGui::Text("$%05X  %d", (b[1] & 15) << 13 | b[0] << 5, b[6] >> 4);
        }
        ImGui::EndTable();
    }

    // ---- Palette: the 16 text colors big, all 256 small ----
    ImGui::SameLine(0, Px(30));
    ImGui::BeginGroup();
    ImGui::SeparatorText("Palette ($1F000)");
    ImDrawList* dl = ImGui::GetWindowDrawList();
    const float big = Px(22), small = Px(9);
    ImVec2 p0 = ImGui::GetCursorScreenPos();
    for (int i = 0; i < 16; ++i) {
        const ImVec2 a(p0.x + float(i % 8) * (big + 2), p0.y + float(i / 8) * (big + 2));
        dl->AddRectFilled(a, ImVec2(a.x + big, a.y + big), Rgb12(s.palette[i]));
        if (ImGui::IsMouseHoveringRect(a, ImVec2(a.x + big, a.y + big)))
            ImGui::SetTooltip("color %d = $%03X (R %d G %d B %d)", i, s.palette[i], s.palette[i] >> 8,
                              (s.palette[i] >> 4) & 15, s.palette[i] & 15);
    }
    p0.y += 2 * (big + 2) + Px(6);
    for (int i = 0; i < 256; ++i) {
        const ImVec2 a(p0.x + float(i % 32) * (small + 1), p0.y + float(i / 32) * (small + 1));
        dl->AddRectFilled(a, ImVec2(a.x + small, a.y + small), Rgb12(s.palette[i]));
        if (ImGui::IsMouseHoveringRect(a, ImVec2(a.x + small, a.y + small)))
            ImGui::SetTooltip("color %d = $%03X", i, s.palette[i]);
    }
    ImGui::Dummy(ImVec2(32 * (small + 1), 2 * (big + 2) + Px(6) + 8 * (small + 1)));
    ImGui::EndGroup();

    // ---- Font: all 256 characters as they are in the chip right now ----
    ImGui::SeparatorText("Font ($1E000): 256 characters, 8x16 pixels, as stored in the chip now");
    const float px = std::max(1.0f, std::floor(Px(1.5f)));
    const float cw = 8 * px + Px(3), ch = 16 * px + Px(3);
    const ImVec2 o = ImGui::GetCursorScreenPos();
    const ImU32 fg = Rgb12(s.palette[14]), bg = Rgb12(s.palette[6]);
    for (int c = 0; c < 256; ++c) {
        const ImVec2 a(o.x + float(c % 32) * cw, o.y + float(c / 32) * ch);
        dl->AddRectFilled(a, ImVec2(a.x + 8 * px, a.y + 16 * px), bg);
        for (int y = 0; y < 16; ++y) {
            const uint8_t bits = s.font[c * 16 + y];
            for (int x = 0; x < 8; ++x)
                if (bits >> (7 - x) & 1)
                    dl->AddRectFilled(ImVec2(a.x + float(x) * px, a.y + float(y) * px),
                                      ImVec2(a.x + float(x + 1) * px, a.y + float(y + 1) * px), fg);
        }
        if (ImGui::IsMouseHoveringRect(a, ImVec2(a.x + cw, a.y + ch)))
            ImGui::SetTooltip("character %d ($%02X)%s%c%s   font address $%05X", c, c, (c >= 32 && c < 127) ? "  '" : "",
                              (c >= 32 && c < 127) ? char(c) : ' ', (c >= 32 && c < 127) ? "'" : "", 0x1E000 + c * 16);
    }
    ImGui::Dummy(ImVec2(32 * cw, 8 * ch));
}

static void DrawSdTab(UiControls& c, const UiSnapshot& s);   // (Tools > SD card, further down)
static void DrawSoundTab(const UiSnapshot& s);                // (Tools > Sound chip, further down)
static int g_select_tab = -1;
void SelectToolsTab(int tab) { g_select_tab = tab; }

static bool g_tools_full = false;               // developer option: the whole window (screenshots)
void ToolsDevFullWindow(bool on) { g_tools_full = on; }

void DrawToolsPanel(UiControls& c, const UiSnapshot& s, const Symbols* syms) {
    if (!c.show_tools) return;
    ImGui::SetNextWindowSize(ImVec2(Px(900), Px(350)), ImGuiCond_FirstUseEver);
    if (g_tools_full) {
        const ImGuiViewport* vp = ImGui::GetMainViewport();
        ImGui::SetNextWindowDockID(0, ImGuiCond_Always);
        ImGui::SetNextWindowPos(vp->WorkPos, ImGuiCond_Always);
        ImGui::SetNextWindowSize(vp->WorkSize, ImGuiCond_Always);
        ImGui::SetNextWindowFocus();
    }
    if (!ImGui::Begin(kToolsWin, &c.show_tools)) {
        ImGui::End();
        return;
    }
    auto flags = [](int tab) { return g_select_tab == tab ? ImGuiTabItemFlags_SetSelected : 0; };
    if (ImGui::BeginTabBar("tools")) {
        if (ImGui::BeginTabItem("Memory", nullptr, flags(0))) { DrawMemoryTab(c, s); ImGui::EndTabItem(); }
        if (ImGui::BeginTabItem("History", nullptr, flags(1))) { DrawHistoryTab(s); ImGui::EndTabItem(); }
        if (ImGui::BeginTabItem("Logic analyzer", nullptr, flags(2))) { DrawLogicAnalyzerTab(c, s); ImGui::EndTabItem(); }
        const std::string bp_label = "Breakpoints (" + std::to_string(c.stops.breakpoints.size()) + "/" +
                                     std::to_string(c.stops.watches.size()) + ")###bp";
        if (ImGui::BeginTabItem(bp_label.c_str(), nullptr, flags(3))) { DrawBreakpointsTab(c, s, syms); ImGui::EndTabItem(); }
        if (ImGui::BeginTabItem("Video chip", nullptr, flags(4))) { DrawVideoTab(s); ImGui::EndTabItem(); }
        if (ImGui::BeginTabItem("SD card", nullptr, flags(5))) { DrawSdTab(c, s); ImGui::EndTabItem(); }
        if (ImGui::BeginTabItem("Sound chip", nullptr, flags(6))) { DrawSoundTab(s); ImGui::EndTabItem(); }
        g_select_tab = -1;
        ImGui::EndTabBar();
    }
    ImGui::End();
}

// ===========================================================================
// Screens: serial terminal | VGA monitor
// ===========================================================================
static void DrawTerminalBody(const UiSnapshot& s, Terminal& term, UiControls& c) {
    // Status line: the link settings, the adapter's counters, the UART's insides.
    ImGui::TextDisabled("%.0f baud 8N1   sent %llu   received %llu", kSerialBaud,
                        (unsigned long long)s.serial_sent, (unsigned long long)s.serial_received);
    if (s.serial_errors) {
        ImGui::SameLine();
        ImGui::TextColored(kRed, "framing errors %llu", (unsigned long long)s.serial_errors);
    }
    if (s.serial_queued) {
        ImGui::SameLine();
        ImGui::TextColored(kGold, s.serial_paused ? "sending %zu... (paused: Mirage 64 is busy)" : "sending %zu...",
                           s.serial_queued);
    }
    ImGui::SameLine();
    ImGui::TextDisabled("  UART: status $%02X  rx fifo %d  tx fifo %d", s.uart.status, s.uart.rx_waiting,
                        s.uart.tx_waiting);
    if (s.uart.status & 0x10) {
        ImGui::SameLine();
        ImGui::TextColored(kRed, "OVERRUN");
    }

    if (!s.link_status.empty()) {                 // Mirage Link: m64 may have the port
        if (s.link_connected) ImGui::TextColored(kGold, "%s: the terminal is paused", s.link_status.c_str());
        else ImGui::TextDisabled("%s  (m64 ls, put, get, run ...)", s.link_status.c_str());
    }

    const float bar_h = ImGui::GetFrameHeightWithSpacing();
    const ImVec2 avail = ImGui::GetContentRegionAvail();
    const std::string typed = term.Draw(ImVec2(avail.x, avail.y - bar_h));
    c.serial_in += typed;

    if (ImGui::Button("Paste")) c.serial_in += PasteToSerial(ImGui::GetClipboardText());
    ImGui::SameLine();
    if (ImGui::Button("Clear")) term.Clear();
    ImGui::SameLine();
    ImGui::Checkbox("RTS/CTS flow control", &c.serial_flow_control);
    if (ImGui::IsItemHovered())
        ImGui::SetTooltip("The Mirage 64 raises its RTS wire when its receive FIFO is 3/4 full;\n"
                          "the adapter then pauses between bytes. Untick to see pasting a long\n"
                          "program overrun the FIFO.");
    ImGui::SameLine();
    ImGui::TextDisabled("Ctrl+V pastes, Esc cancels a line");
}

// ---- VGA monitor ------------------------------------------------------------
// The picture is drawn at a WHOLE-number scale (1x, 2x, 3x): every VGA pixel
// becomes exactly a 1x1, 2x2 or 3x3 block, so text stays crisp. At 1.7x some
// pixel columns would be 1 screen pixel wide and others 2: uneven letters.
// "Fit" picks the biggest whole number that fits the panel (or shrinks
// smoothly if even 1x doesn't fit).
static bool g_focus_monitor = false;
void FocusMonitorPanel() { g_focus_monitor = true; }

void DrawMonitorPanel(ImTextureID texture, int w, int h, const UiSnapshot& s, bool paused_live, UiControls& c) {
    if (!c.show_monitor) return;
    if (g_focus_monitor) {
        ImGui::SetNextWindowFocus();
        g_focus_monitor = false;
    }
    ImGui::SetNextWindowSize(ImVec2(Px(680), Px(560)), ImGuiCond_FirstUseEver);
    if (!ImGui::Begin(kMonitorWin, &c.show_monitor, ImGuiWindowFlags_NoScrollbar)) {
        ImGui::End();
        return;
    }
    ImGuiWindow* win = ImGui::GetCurrentWindow();
    c.keyboard_capture = ImGui::IsWindowFocused(ImGuiFocusedFlags_RootAndChildWindows);
    const ImVec2 start_avail = ImGui::GetContentRegionAvail();
    const ImVec2 decoration(win->Size.x - start_avail.x, win->Size.y - start_avail.y);   // borders, padding
    const MonitorStatus& st = s.monitor;

    // ---- Toolbar: scale buttons + what the monitor says ----------------------
    ImGui::AlignTextToFramePadding();
    ImGui::TextUnformatted("Scale");
    for (int k : {1, 2, 3, 0}) {
        ImGui::SameLine();
        if (ImGui::RadioButton(kScaleNames[k], c.video_scale == k)) {
            c.video_scale = k;
            c.fit_monitor_request = (k != 0);
        }
    }
    ImGui::SameLine(0, Px(14));
    if (ImGui::SmallButton("Computer view")) c.computer_view = true;
    ImGui::SameLine(0, Px(14));
    if (c.keyboard_capture) ImGui::TextColored(kGreen, "KEYBOARD: your keys go to the Mirage 64");
    else ImGui::TextDisabled("(click the screen to type on it)");
    ImGui::SameLine(0, Px(20));
    if (paused_live && st.state == MonitorStatus::Locked) {
        const bool visible = s.beam_x >= 0 && s.beam_x < w && s.beam_y >= 0 && s.beam_y < h;
        ImGui::TextDisabled("PAUSED: frame in progress, beam at x=%d y=%d%s", s.beam_x, s.beam_y,
                            visible ? "" : " (in blanking)");
    } else {
        ImGui::TextDisabled("%s", st.Describe().c_str());
    }
    const float toolbar_h = ImGui::GetCursorPosY() - ImGui::GetCursorStartPos().y;

    // ---- The picture, in a scrolling area (in case it's bigger than the panel) ----
    const ImVec2 avail = ImGui::GetContentRegionAvail();
    float scale = float(c.video_scale);
    if (c.video_scale == 0) {
        const float f = std::min(avail.x / float(w), avail.y / float(h));
        scale = f >= 1.0f ? std::floor(f) : std::max(f, 0.1f);
    }
    const ImVec2 size(float(w) * scale, float(h) * scale);
    ImGui::BeginChild("##screen", avail, ImGuiChildFlags_None, ImGuiWindowFlags_HorizontalScrollbar);
    ImVec2 pos = ImGui::GetCursorScreenPos();
    pos.x += std::max(0.0f, (avail.x - size.x) * 0.5f);              // centered when smaller
    ImDrawList* dl = ImGui::GetWindowDrawList();
    const ImVec2 end(pos.x + size.x, pos.y + size.y);
    if (st.state == MonitorStatus::Locked) {
        dl->AddImage(texture, pos, end);
        if (paused_live && s.beam_x != -1) {
            // Crosshair at the beam. Clamp to the picture edge while in the porches.
            const float bx = pos.x + std::clamp(float(s.beam_x), 0.0f, float(w - 1)) * scale;
            const float by = pos.y + std::clamp(float(s.beam_y), 0.0f, float(h - 1)) * scale;
            dl->AddLine(ImVec2(bx, pos.y), ImVec2(bx, end.y), IM_COL32(255, 230, 0, 80));
            dl->AddLine(ImVec2(pos.x, by), ImVec2(end.x, by), IM_COL32(255, 230, 0, 80));
            dl->AddCircle(ImVec2(bx, by), Px(6), IM_COL32(255, 230, 0, 230), 0, Px(2));
        }
    } else {
        // Like a real monitor: black screen with a message box.
        dl->AddRectFilled(pos, end, IM_COL32(0, 0, 0, 255));
        const char* msg = st.state == MonitorStatus::NoSignal   ? "NO SIGNAL"
                          : st.state == MonitorStatus::Syncing  ? "Syncing..."
                                                                 : "OUT OF RANGE";
        const ImVec2 ts = ImGui::CalcTextSize(msg);
        const ImVec2 m((pos.x + end.x) * 0.5f, (pos.y + end.y) * 0.5f);
        dl->AddRect(ImVec2(m.x - ts.x, m.y - ts.y * 1.5f), ImVec2(m.x + ts.x, m.y + ts.y * 1.5f),
                    IM_COL32(80, 160, 255, 255));
        dl->AddText(ImVec2(m.x - ts.x * 0.5f, m.y - ts.y * 0.5f), IM_COL32(80, 160, 255, 255), msg);
    }
    if (c.keyboard_capture)                                           // a green frame: keys go here
        dl->AddRect(ImVec2(pos.x - 2, pos.y - 2), ImVec2(end.x + 2, end.y + 2), IM_COL32(80, 220, 110, 255), 0.0f, 0, 2.0f);
    ImGui::Dummy(ImVec2(std::max(size.x, avail.x - 1), size.y));     // tells the scroll area how big we are
    ImGui::EndChild();

    // ---- A scale was picked: make the panel exactly the picture's size ----------
    // (Waits until the panel has really been laid out: not on the very first frames.)
    if (c.fit_monitor_request && ImGui::GetFrameCount() > 2) {
        if (c.video_scale != 0)
            ResizePanel(win, ImVec2(decoration.x + float(w) * scale, decoration.y + toolbar_h + float(h) * scale));
        c.fit_monitor_request = false;
    }
    ImGui::End();
}

// ---- Serial terminal ------------------------------------------------------------
void DrawTerminalPanel(const UiSnapshot& s, Terminal& term, UiControls& c) {
    if (!c.show_terminal) return;
    ImGui::SetNextWindowSize(ImVec2(Px(620), Px(480)), ImGuiCond_FirstUseEver);
    if (!ImGui::Begin(kTerminalWin, &c.show_terminal)) {
        ImGui::End();
        return;
    }
    DrawTerminalBody(s, term, c);
    ImGui::End();
}

// ===========================================================================
// Programs in and out: open, examples, paste, save (File menu + Computer view)
// ===========================================================================
static UiPlatform g_platform;
void SetUiPlatform(const UiPlatform& p) { g_platform = p; }

static std::string g_status;
static double g_status_until = 0;
void UiStatus(const std::string& message) {
    g_status = message;
    g_status_until = ImGui::GetCurrentContext() ? ImGui::GetTime() + 8.0 : 8.0;
}
static const char* CurrentStatus() {
    return (!g_status.empty() && ImGui::GetTime() < g_status_until) ? g_status.c_str() : nullptr;
}

void OpenProgram(const std::string& name, const std::vector<uint8_t>& bytes, UiControls& c) {
    const LoadedProgram p = LoadProgramFile(name, bytes);
    if (p.ok) {
        c.serial_in += p.type_text;
        c.pokes.insert(c.pokes.end(), p.pokes.begin(), p.pokes.end());
    }
    UiStatus(p.message);
}

void PasteText(const char* text, UiControls& c) {
    const std::string bytes = PasteToSerial(text);
    if (bytes.empty()) return;
    c.serial_in += bytes;
    UiStatus("Pasted " + std::to_string(bytes.size()) + " characters");
}

static void DoPaste(UiControls& c) {
    if (g_platform.paste) g_platform.paste();             // the browser: asks asynchronously
    else PasteText(ImGui::GetClipboardText(), c);
}

// ---- Save program: LIST, caught as it comes back ----------------------------------
static ListingCatcher g_catcher;
static std::vector<uint8_t> g_save_data;                // a file waiting for a name (native) ...
static std::string g_save_name = "program.bas";         // ... and its suggested name
static bool g_open_save_browser = false;

// Save bytes as a PC file: the browser downloads it; native asks where.
static void SaveBytes(const std::string& name, const std::vector<uint8_t>& data) {
    if (g_platform.save_file) {
        g_platform.save_file(name, data);
        UiStatus("Saved " + name + " (" + std::to_string(data.size()) + " bytes)");
    } else {
        g_save_data = data;
        g_save_name = name;
        g_open_save_browser = true;
    }
}

void SdAddFile(const std::string& name, const std::vector<uint8_t>& data, UiControls& c) {
    std::string base = name.substr(name.find_last_of("/\\") == std::string::npos ? 0 : name.find_last_of("/\\") + 1);
    for (char& ch : base) ch = char(std::toupper(static_cast<unsigned char>(ch)));
    SdRequest r;
    r.kind = SdRequest::Put;
    r.path = base;
    r.data = data;
    c.sd_requests.push_back(std::move(r));
}

static void StartSaveProgram(UiControls& c) {
    if (g_catcher.Active()) return;
    if (!c.running) {
        UiStatus("Save program: the machine is paused (BASIC has to LIST it)");
        return;
    }
    c.serial_in += g_catcher.Start();
    UiStatus("Saving: listing the program...");
}

void UiSerialReceived(const std::string& received) {
    if (!g_catcher.Active() || !g_catcher.Feed(received)) return;
    const std::string& text = g_catcher.Text();
    if (text.empty()) {
        UiStatus("Nothing to save: there's no BASIC program in memory");
        return;
    }
    SaveBytes("program.bas", std::vector<uint8_t>(text.begin(), text.end()));
}

static bool ReadWholeFile(const std::string& path, std::vector<uint8_t>& out) {
    FILE* f = std::fopen(path.c_str(), "rb");
    if (!f) return false;
    out.clear();
    unsigned char buf[4096];
    size_t n;
    while ((n = std::fread(buf, 1, sizeof buf, f)) > 0) out.insert(out.end(), buf, buf + n);
    std::fclose(f);
    return true;
}

static void OpenPath(const std::string& path, UiControls& c) {
    std::vector<uint8_t> bytes;
    if (ReadWholeFile(path, bytes)) OpenProgram(path, bytes, c);
    else UiStatus("Can't read " + path);
}

// ---- A small file browser (native: no file dialogs under SDL) ----------------------
namespace fs = std::filesystem;
static bool g_open_open_browser = false;

static bool IsProgramFile(const fs::path& p) {
    std::string e = p.extension().string();
    for (char& ch : e) ch = char(std::tolower(static_cast<unsigned char>(ch)));
    return e == ".bas" || e == ".txt" || e == ".prg";
}

static int g_browse_purpose = 0;        // open: 0 = a program, 1 = a file for the SD card

// Open: pick a file. Save: pick a name for g_save_data.
static void DrawFileBrowser(const char* id, bool save, UiControls& c) {
    static fs::path dir = fs::current_path();
    static char name[256] = "program.bas";
    if (ImGui::IsPopupOpen(id) && ImGui::IsWindowAppearing() && save)
        std::snprintf(name, sizeof name, "%s", g_save_name.c_str());
    if (!ImGui::BeginPopupModal(id, nullptr, ImGuiWindowFlags_AlwaysAutoResize)) return;
    if (ImGui::IsWindowAppearing() && save) std::snprintf(name, sizeof name, "%s", g_save_name.c_str());
    ImGui::TextUnformatted(save ? "Save as a file on this PC"
                                : g_browse_purpose == 1 ? "Add a file to the SD card (8.3 names: NAME.EXT)"
                                                        : "Open a program (.bas, .txt, .prg)");
    ImGui::TextDisabled("%s", dir.string().c_str());
    if (ImGui::Button("Up")) dir = dir.parent_path();
    ImGui::SameLine();
    if (ImGui::Button("Home") && std::getenv("HOME")) dir = std::getenv("HOME");
    for (const std::string& ex : g_platform.example_dirs) {
        ImGui::SameLine();
        if (ImGui::Button(ex.c_str())) dir = fs::absolute(ex);
    }
    ImGui::BeginChild("##files", ImVec2(Px(520), Px(300)), ImGuiChildFlags_Borders);
    std::vector<fs::directory_entry> entries;
    std::error_code ec;
    for (const auto& e : fs::directory_iterator(dir, ec))
        if (e.is_directory(ec) || save || g_browse_purpose == 1 || IsProgramFile(e.path())) entries.push_back(e);
    std::sort(entries.begin(), entries.end(), [](const auto& a, const auto& b) {
        if (a.is_directory() != b.is_directory()) return a.is_directory();
        return a.path().filename() < b.path().filename();
    });
    for (const auto& e : entries) {
        const std::string fname = e.path().filename().string();
        const bool is_dir = e.is_directory(ec);
        if (ImGui::Selectable(((is_dir ? "[dir] " : "      ") + fname).c_str(), false,
                              ImGuiSelectableFlags_AllowDoubleClick)) {
            if (is_dir) {
                if (ImGui::IsMouseDoubleClicked(0)) dir = e.path();
            } else if (save) {
                std::snprintf(name, sizeof name, "%s", fname.c_str());
            } else if (ImGui::IsMouseDoubleClicked(0)) {
                if (g_browse_purpose == 1) {
                    std::vector<uint8_t> bytes;
                    if (ReadWholeFile(e.path().string(), bytes)) SdAddFile(fname, bytes, c);
                } else {
                    OpenPath(e.path().string(), c);
                }
                ImGui::CloseCurrentPopup();
            }
        }
    }
    ImGui::EndChild();
    if (save) {
        ImGui::SetNextItemWidth(Px(300));
        ImGui::InputText("##name", name, sizeof name);
        ImGui::SameLine();
        if (ImGui::Button("Save")) {
            const fs::path path = dir / name;
            if (FILE* f = std::fopen(path.string().c_str(), "wb")) {
                std::fwrite(g_save_data.data(), 1, g_save_data.size(), f);
                std::fclose(f);
                UiStatus("Saved " + path.string());
            } else {
                UiStatus("Can't write " + path.string());
            }
            g_save_data.clear();
            ImGui::CloseCurrentPopup();
        }
    } else {
        ImGui::TextDisabled("double-click a file to open it");
    }
    ImGui::SameLine();
    if (ImGui::Button("Cancel")) {
        g_save_data.clear();
        ImGui::CloseCurrentPopup();
    }
    ImGui::EndPopup();
}

static void ChooseFile(int purpose = 0) {
    g_browse_purpose = purpose;
    if (g_platform.choose_file) g_platform.choose_file(purpose);
    else g_open_open_browser = true;
}

// The examples: every .bas/.prg in the example folders.
static void ExamplesMenuItems(UiControls& c) {
    std::vector<fs::path> files;
    std::error_code ec;
    for (const std::string& d : g_platform.example_dirs)
        for (const auto& e : fs::directory_iterator(d, ec))
            if (IsProgramFile(e.path())) files.push_back(e.path());
    std::sort(files.begin(), files.end(), [](const fs::path& a, const fs::path& b) { return a.filename() < b.filename(); });
    if (files.empty()) ImGui::TextDisabled("(none found)");
    for (const fs::path& p : files)
        if (ImGui::MenuItem(p.filename().string().c_str())) OpenPath(p.string(), c);
}

// Called every frame: the native file browser popups, when asked for.
static void DrawFilePopups(UiControls& c) {
    if (g_open_open_browser) {
        ImGui::OpenPopup("Open program");
        g_open_open_browser = false;
    }
    if (g_open_save_browser) {
        ImGui::OpenPopup("Save program");
        g_open_save_browser = false;
    }
    DrawFileBrowser("Open program", false, c);
    DrawFileBrowser("Save program", true, c);
}

// ===========================================================================
// Tools > SD card: the card in the socket, seen from the PC
// ===========================================================================
static void DrawSdTab(UiControls& c, const UiSnapshot& s) {
    auto req = [&](SdRequest::Kind k, const std::string& path = "") {
        SdRequest r;
        r.kind = k;
        r.path = path;
        c.sd_requests.push_back(std::move(r));
    };
    static bool confirm_new = false;
    if (s.sd_present) {
        ImGui::Text("Card: %s  (%llu MB, %llu KB free)", s.sd_image.c_str(), (unsigned long long)s.sd_megabytes,
                    (unsigned long long)s.sd_free_kb);
        ImGui::SameLine();
        ImGui::TextDisabled("  blocks read %llu, written %llu", (unsigned long long)s.sd_reads,
                            (unsigned long long)s.sd_writes);
        if (ImGui::Button("Eject")) req(SdRequest::Eject);
    } else {
        ImGui::TextColored(kGold, "No card in the socket");
        if (!s.sd_image.empty()) {
            ImGui::SameLine();
            if (ImGui::Button("Insert")) req(SdRequest::Insert, s.sd_image);
        }
    }
    ImGui::SameLine();
    if (ImGui::Button("New card...")) confirm_new = true;
    if (confirm_new) {
        ImGui::SameLine();
        ImGui::TextColored(kRed, "Erase the card and start empty?");
        ImGui::SameLine();
        if (ImGui::SmallButton("Yes, erase it")) { req(SdRequest::NewCard); confirm_new = false; }
        ImGui::SameLine();
        if (ImGui::SmallButton("No")) confirm_new = false;
    }
    if (!s.sd_present) return;

    ImGui::SeparatorText("Files");
    ImGui::AlignTextToFramePadding();
    ImGui::Text("SD:%s", s.sd_dir.c_str());
    ImGui::SameLine();
    if (ImGui::SmallButton("Up")) req(SdRequest::ChangeDir, "..");
    ImGui::SameLine();
    if (ImGui::SmallButton("Refresh")) req(SdRequest::Refresh);
    ImGui::SameLine();
    if (ImGui::SmallButton("Add from PC...")) ChooseFile(1);
    ImGui::SameLine();
    static char folder[16] = "";
    ImGui::SetNextItemWidth(Px(110));
    ImGui::InputTextWithHint("##folder", "NEWDIR", folder, sizeof folder);
    ImGui::SameLine();
    if (ImGui::SmallButton("New folder") && folder[0]) { req(SdRequest::MakeDir, folder); folder[0] = 0; }

    const std::string prefix = s.sd_dir == "/" ? "/" : s.sd_dir + "/";
    if (ImGui::BeginTable("##sd", 3, ImGuiTableFlags_RowBg | ImGuiTableFlags_ScrollY | ImGuiTableFlags_BordersInnerV,
                          ImVec2(0, -ImGui::GetFrameHeightWithSpacing()))) {
        ImGui::TableSetupColumn("Name", ImGuiTableColumnFlags_WidthFixed, Px(140));
        ImGui::TableSetupColumn("Size", ImGuiTableColumnFlags_WidthFixed, Px(80));
        ImGui::TableSetupColumn("", ImGuiTableColumnFlags_WidthStretch);
        for (size_t i = 0; i < s.sd_list.size(); ++i) {
            const SdEntry& e = s.sd_list[i];
            ImGui::PushID(int(i));
            ImGui::TableNextRow();
            ImGui::TableNextColumn();
            if (e.dir) {
                if (ImGui::Selectable((e.name + "/").c_str(), false, ImGuiSelectableFlags_AllowDoubleClick) &&
                    ImGui::IsMouseDoubleClicked(0))
                    req(SdRequest::ChangeDir, e.name);
            } else {
                ImGui::TextUnformatted(e.name.c_str());
            }
            ImGui::TableNextColumn();
            if (e.dir) ImGui::TextDisabled("<DIR>");
            else ImGui::Text("%u", e.size);
            ImGui::TableNextColumn();
            if (!e.dir) {
                if (ImGui::SmallButton("Run")) c.serial_in += "RUN \"" + prefix + e.name + "\"\r";
                ImGui::SameLine();
                if (ImGui::SmallButton("Save to PC")) req(SdRequest::Get, e.name);
                ImGui::SameLine();
            }
            if (ImGui::SmallButton("Delete")) req(SdRequest::Remove, e.name);
            ImGui::PopID();
        }
        ImGui::EndTable();
    }
    ImGui::TextDisabled("%zu entries.  Run = types RUN \"PATH\" into BASIC.  Changes wait until the Mirage 64 isn't "
                        "using the card.", s.sd_list.size());
}

static void FileMenu(UiControls& c) {
    if (ImGui::MenuItem("Open program...")) ChooseFile();
    if (ImGui::BeginMenu("Examples")) {
        ExamplesMenuItems(c);
        ImGui::EndMenu();
    }
    if (ImGui::MenuItem("Save program...", nullptr, false, !g_catcher.Active())) StartSaveProgram(c);
    ImGui::Separator();
    if (ImGui::MenuItem("Paste into the Mirage 64", "Ctrl+V")) DoPaste(c);
    ImGui::Separator();
    ImGui::TextDisabled("Tip: drop a .bas or .prg file on the window");
}

// ===========================================================================
// The keyboard follows the program: when it starts reading the gamepads ($D700,
// seen in the chip activity counters), the keyboard plays pad 1; when it stops
// (back to BASIC), the keyboard types again. F9 still switches by hand.
// ===========================================================================
static bool g_pads_in_use = false;     // the running program reads the gamepads
static void FollowPadUse(UiControls& c, const UiSnapshot& s) {
    static uint64_t last_count = 0;
    static double last_change = -10;
    static bool switched_by_us = false;
    const double now = ImGui::GetTime();
    const uint64_t count = s.chip_activity[11];            // (SRC_PAD in addr_decoder.v)
    if (count != last_count) {
        last_count = count;
        last_change = now;
    }
    if (!c.running) return;                                // (paused: nothing changes, nothing to follow)
    const bool reading = now - last_change < 0.5;
    if (reading && !g_pads_in_use) {
        g_pads_in_use = true;
        if (!c.pad_keys) {
            c.pad_keys = true;
            c.pad_held[0] = 0;
            switched_by_us = true;
            UiStatus("This program reads the gamepads: your keyboard plays pad 1 now (F9: type instead)");
        }
    } else if (!reading && g_pads_in_use && now - last_change > 1.0) {
        g_pads_in_use = false;
        if (switched_by_us && c.pad_keys) {
            c.pad_keys = false;
            c.pad_held[0] = 0;
            UiStatus("Back to typing");
        }
        switched_by_us = false;
    }
}

// The pad's keys in one line (when there's no room beside the picture)
static const char* const kPadKeysLine =
    "PAD 1:  arrows = D-pad   Z = cross   X = circle   A = square   S = triangle   Enter = START   "
    "R-Shift = SELECT   Q/W = L1/R1   1/2 = L2/R2";

// ===========================================================================
// Computer view: just the Mirage 64, filling the window
// ===========================================================================
static bool was_computer = false;      // (focus the screen when switching to the Computer view)
static void DrawComputerView(ImTextureID texture, int w, int h, const UiSnapshot& s, UiControls& c) {
    const ImGuiViewport* vp = ImGui::GetMainViewport();
    ImGui::SetNextWindowPos(vp->Pos);
    ImGui::SetNextWindowSize(vp->Size);
    if (!was_computer) ImGui::SetNextWindowFocus();       // just switched here: keys go to the Mirage
    was_computer = true;
    ImGui::PushStyleVar(ImGuiStyleVar_WindowPadding, ImVec2(0, 0));
    ImGui::PushStyleVar(ImGuiStyleVar_WindowBorderSize, 0);
    ImGui::PushStyleColor(ImGuiCol_WindowBg, IM_COL32(8, 8, 12, 255));
    ImGui::Begin("##computer", nullptr,
                 ImGuiWindowFlags_NoDecoration | ImGuiWindowFlags_NoMove | ImGuiWindowFlags_NoSavedSettings |
                     ImGuiWindowFlags_NoDocking | ImGuiWindowFlags_NoBringToFrontOnFocus);
    ImGui::PopStyleVar(2);

    // ---- The slim top bar -----------------------------------------------------------
    ImGui::SetCursorPos(ImVec2(Px(8), Px(5)));
    ImGui::BeginGroup();
    ImGui::TextColored(kCyan, "MIRAGE 64");
    ImGui::SameLine(0, Px(16));
    if (ImGui::SmallButton("Lab bench")) {
        c.computer_view = false;
        was_computer = false;
    }
    ImGui::SameLine();
    if (ImGui::SmallButton("Reset")) c.reset_pressed = true;
    ImGui::SameLine();
    if (ImGui::SmallButton("Paste")) DoPaste(c);
    ImGui::SameLine();
    if (ImGui::SmallButton("Open...")) ChooseFile();
    ImGui::SameLine();
    if (ImGui::SmallButton("Examples")) ImGui::OpenPopup("##examples");
    if (ImGui::BeginPopup("##examples")) {
        ExamplesMenuItems(c);
        ImGui::EndPopup();
    }
    ImGui::SameLine();
    if (ImGui::SmallButton("Save program")) StartSaveProgram(c);
    ImGui::SameLine();
    // What the keyboard does: types on the Mirage 64's keyboard, or plays gamepad 1
    if (c.pad_keys) ImGui::PushStyleColor(ImGuiCol_Button, IM_COL32(150, 110, 20, 255));
    if (ImGui::SmallButton(c.pad_keys ? "Keys: gamepad 1 (F9)###keys" : "Keys: typing (F9)###keys")) {
        c.pad_keys = !c.pad_keys;
        c.pad_held[0] = 0;
    }
    if (c.pad_keys) ImGui::PopStyleColor();
    if (ImGui::IsItemHovered())
        ImGui::SetTooltip("Your keyboard either TYPES on the Mirage 64's keyboard, or PLAYS gamepad 1.\n"
                          "F9 (or this button) switches. A program that reads the gamepads switches it by\n"
                          "itself, and back to typing when it ends.");
    if (g_platform.toggle_fullscreen) {
        ImGui::SameLine();
        if (ImGui::SmallButton("Full screen")) g_platform.toggle_fullscreen();
    }
    ImGui::SameLine(0, Px(20));
    if (const char* msg = CurrentStatus()) {
        ImGui::TextColored(kGold, "%s", msg);
    } else {
        static const double kCpuHzTable[4] = {3.146875e6, 6.29375e6, 12.5875e6, 25.175e6};
        ImGui::TextDisabled("6502 at %.2f MHz  |  simulated at %.0f%% of real speed  |  %s",
                            kCpuHzTable[s.cpu_speed & 3] / 1e6, 100.0 * s.speed_hz / kClockHz,
                            !c.keyboard_capture ? "click the screen to type"
                            : c.pad_keys        ? "your keyboard plays gamepad 1"
                                                : "your keyboard is the Mirage 64's");
    }
    ImGui::EndGroup();
    const float bar_h = ImGui::GetItemRectMax().y - ImGui::GetWindowPos().y + Px(5);

    // ---- The picture: as big as fits. A whole-number scale keeps every pixel the
    //      same size (crisp), so use one if it's nearly as big (85%+) as the best fit.
    //      With the gamepad in play, pad 1 is drawn beside it (or its keys listed under it).
    const bool show_pad = c.pad_keys || g_pads_in_use;
    const float line_h = ImGui::GetTextLineHeightWithSpacing();
    const float min_u = std::max(Px(8), ImGui::GetFontSize() * 0.95f);   // (the key names must fit)
    auto fit = [&](ImVec2 area, ImVec2& size, ImVec2& pos) {        // (centred in the window's width)
        float scale = std::min(area.x / float(w), area.y / float(h));
        if (scale >= 1.0f && std::floor(scale) / scale >= 0.85f) scale = std::floor(scale);
        size = ImVec2(float(w) * scale, float(h) * scale);
        pos = ImVec2(vp->Pos.x + (vp->Size.x - size.x) * 0.5f, vp->Pos.y + bar_h + (area.y - size.y) * 0.5f);
    };
    ImVec2 area(vp->Size.x, vp->Size.y - bar_h), size, pos;
    fit(area, size, pos);
    bool pad_beside = false;
    float pad_u = 0;
    if (show_pad) {
        // Pad 1 beside the picture: in the margin as it is, or with the picture up to 20% smaller
        const float need = min_u * 22 + Px(24);            // a margin that fits it
        if (pos.x - vp->Pos.x < need) {
            ImVec2 size2, pos2;
            fit(ImVec2(vp->Size.x - 2 * need, area.y), size2, pos2);
            if (size2.x >= size.x * 0.8f) { size = size2; pos = pos2; }
        }
        pad_u = std::min(Px(16), (pos.x - vp->Pos.x - Px(24)) / 22);
        pad_beside = pad_u >= min_u;
        if (!pad_beside) {                                 // no room beside: a line of keys under it
            area.y -= line_h * 2;
            fit(area, size, pos);
        }
    }
    const float margin = pos.x - vp->Pos.x;
    ImDrawList* dl = ImGui::GetWindowDrawList();
    if (s.monitor.state == MonitorStatus::Locked) dl->AddImage(texture, pos, ImVec2(pos.x + size.x, pos.y + size.y));
    else dl->AddRectFilled(pos, ImVec2(pos.x + size.x, pos.y + size.y), IM_COL32(0, 0, 0, 255));
    c.pad_click[0] = 0;
    if (pad_beside) {                                       // pad 1 in the left margin, middle height
        const float u = pad_u;
        const float pw = u * 22, ph = u * 11.4f + line_h * 3;
        const ImVec2 o(vp->Pos.x + (margin - pw) / 2, pos.y + (size.y - ph) / 2);
        c.pad_click[0] = DrawPadPicture(dl, o, u, s.pad_read[0], "PAD 1", true, true);
        const char* const how = c.pad_keys ? "your keyboard plays it" : "F9: play it with your keyboard";
        const char* const back = c.pad_keys ? "F9: type instead" : "";
        float y = o.y + u * 11.4f + line_h * 0.5f;
        for (const char* t : {how, back}) {
            const ImVec2 ts = ImGui::CalcTextSize(t);
            dl->AddText(ImVec2(o.x + (pw - ts.x) / 2, y), c.pad_keys ? IM_COL32(255, 210, 60, 255) : IM_COL32(170, 170, 185, 255), t);
            y += line_h;
        }
    } else if (show_pad) {                                  // the keys under the picture (two lines if needed)
        const std::string t = std::string(kPadKeysLine) + (c.pad_keys ? "   F9: type instead" : "   F9: play with the keyboard");
        std::vector<std::string> lines = {t};
        if (ImGui::CalcTextSize(t.c_str()).x > vp->Size.x - Px(16)) {       // split at the middle "   "
            size_t cut = t.find("   ", t.size() / 2);
            if (cut == std::string::npos) cut = t.size() / 2;
            lines = {t.substr(0, cut), t.substr(t.find_first_not_of(' ', cut))};
        }
        float y = pos.y + size.y + line_h * 0.3f;
        for (const std::string& l : lines) {
            const ImVec2 ts = ImGui::CalcTextSize(l.c_str());
            dl->AddText(ImVec2(vp->Pos.x + std::max(Px(8), (vp->Size.x - ts.x) / 2), y),
                        c.pad_keys ? IM_COL32(255, 210, 60, 255) : IM_COL32(170, 170, 185, 255), l.c_str());
            y += line_h;
        }
    }
    ImGui::SetCursorScreenPos(ImVec2(vp->Pos.x, vp->Pos.y + bar_h));
    ImGui::InvisibleButton("##screen", ImVec2(vp->Size.x, vp->Size.y - bar_h));   // clicking the screen focuses the Mirage

    c.keyboard_capture = ImGui::IsWindowFocused() && !ImGui::IsPopupOpen("", ImGuiPopupFlags_AnyPopupId);
    DrawFilePopups(c);
    ImGui::End();
    ImGui::PopStyleColor();
}

void DrawUi(ImTextureID texture, int w, int h, const UiSnapshot& s, Terminal& term, UiControls& c,
            const Symbols* syms) {
    // The SD card panel's results: a file fetched from the card, a message.
    static uint64_t seen_got = 0, seen_msg = 0;
    if (s.sd_got_serial != seen_got) {
        if (seen_got || s.sd_got_serial) SaveBytes(s.sd_got_name, s.sd_got_data);
        seen_got = s.sd_got_serial;
    }
    if (s.sd_message_serial != seen_msg) {
        seen_msg = s.sd_message_serial;
        if (!s.sd_message.empty()) UiStatus(s.sd_message);
    }
    FollowPadUse(c, s);
    if (c.computer_view) {
        DrawComputerView(texture, w, h, s, c);
        NoteSettingsChanges(c);
        return;
    }
    was_computer = false;
    DrawMainMenuAndDockspace(c);
    DrawMonitorPanel(texture, w, h, s, !c.running && c.show_live_frame, c);
    DrawTerminalPanel(s, term, c);
    DrawBoardPanel(c, s);
    DrawCpuPanel(c, s, syms);
    DrawToolsPanel(c, s, syms);
    DrawSchematicPanel(c, s);
    DrawFilePopups(c);
}

// ===========================================================================
// Tools > Sound chip: the speaker, recording, an oscilloscope, the SID's voices
// ===========================================================================
static AudioOut* g_audio = nullptr;
void SetUiAudio(AudioOut* audio) { g_audio = audio; }

static std::string NoteName(double hz) {
    if (hz < 8) return "-";
    static const char* const kNames[12] = {"C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B"};
    const int n = int(std::lround(12.0 * std::log2(hz / 440.0) + 69.0));
    if (n < 0 || n > 127) return "-";
    return std::string(kNames[n % 12]) + std::to_string(n / 12 - 1);
}

static void DrawSoundTab(const UiSnapshot& s) {
    const double clock = (s.bank & 0x80) ? 1022727.0 : 985248.0;
    const uint8_t* r = s.sid.reg;

    // ---- Left: the speaker, recording, the oscilloscope ----
    ImGui::BeginGroup();
    ImGui::SeparatorText("The PC's speaker");
    if (!g_audio || !g_audio->IsOpen()) {
        ImGui::TextColored(kRed, "no audio output on this PC");
    } else {
        ImGui::Checkbox("Sound", &g_audio->enabled);
        ImGui::SameLine();
        ImGui::SetNextItemWidth(Px(120));
        ImGui::SliderFloat("##vol", &g_audio->volume, 0.0f, 1.0f, "volume %.2f");
        const double sp = g_audio->Speed();
        if (g_audio->PlayingRecording())
            ImGui::TextColored(kGold, "playing the recording, at true speed");
        else if (sp < 0.02)
            ImGui::TextDisabled("paused");
        else if (g_audio->Stretching())
            ImGui::TextColored(kCyan, "simulating at %.0f%% of real speed: notes keep their pitch,\nthe music plays at %.0f%% speed", sp * 100, sp * 100);
        else
            ImGui::TextColored(kGreen, "real speed: playing exactly");
        if (ImGui::IsItemHovered())
            ImGui::SetTooltip("The sound chip makes 48,000 samples per SIMULATED second. When the simulation runs\n"
                              "slower than real time, the lab bench stretches the sound in time (short pieces,\n"
                              "overlapped) so notes keep their pitch. For the exact sound: Record, then play it.");
        // Recording: the exact samples from the audio pins
        if (!g_audio->Recording()) {
            if (ImGui::Button("Record")) g_audio->StartRecording();
        } else if (ImGui::Button("Stop recording")) {
            g_audio->StopRecording();
        }
        const double rec_s = double(g_audio->Recorded().size()) / AudioOut::kRate;
        if (!g_audio->Recorded().empty() || g_audio->Recording()) {
            ImGui::SameLine();
            ImGui::Text("%s%.1f s", g_audio->Recording() ? "recording " : "", rec_s);
        }
        if (!g_audio->Recording() && !g_audio->Recorded().empty()) {
            if (!g_audio->PlayingRecording()) {
                if (ImGui::Button("Play recording")) g_audio->PlayRecording();
            } else if (ImGui::Button("Stop playing")) {
                g_audio->StopPlaying();
            }
            ImGui::SameLine();
            if (ImGui::Button("Save WAV")) SaveBytes("mirage64.wav", MakeWav(g_audio->Recorded(), AudioOut::kRate));
        }
    }

    // Oscilloscope: the last ~40 ms from the audio pins, started at a rising zero crossing (steady picture)
    ImGui::SeparatorText("Output (audio pins)");
    if (g_audio) {
        const std::vector<int16_t> w = g_audio->Recent(4096);
        const size_t show = 1920;
        size_t start = w.size() > show ? w.size() - show : 0;
        for (size_t i = w.size() > show + 1 ? w.size() - show - 1 : 1; i-- > 1;)
            if (w[i - 1] < 0 && w[i] >= 0) { start = i; break; }
        const ImVec2 o = ImGui::GetCursorScreenPos(), sz(Px(360), Px(110));
        ImDrawList* dl = ImGui::GetWindowDrawList();
        dl->AddRectFilled(o, ImVec2(o.x + sz.x, o.y + sz.y), IM_COL32(10, 20, 14, 255));
        dl->AddLine(ImVec2(o.x, o.y + sz.y / 2), ImVec2(o.x + sz.x, o.y + sz.y / 2), IM_COL32(40, 70, 50, 255));
        ImVec2 prev;
        for (size_t i = 0; i < show && start + i < w.size(); ++i) {
            const ImVec2 pt(o.x + sz.x * float(i) / float(show), o.y + sz.y * (0.5f - float(w[start + i]) / 65536.0f));
            if (i) dl->AddLine(prev, pt, IM_COL32(80, 255, 120, 255));
            prev = pt;
        }
        ImGui::Dummy(sz);
    }
    ImGui::EndGroup();

    // ---- Right: the chip ----
    ImGui::SameLine(0, Px(24));
    ImGui::BeginGroup();
    ImGui::SeparatorText(s.sid.model_8580 ? "Sound chip $D400: 8580 model" : "Sound chip $D400: 6581 model");
    if (ImGui::BeginTable("voices", 7, ImGuiTableFlags_SizingFixedFit | ImGuiTableFlags_RowBg)) {
        for (const char* h : {"voice", "note", "Hz", "wave", "pulse", "A D S R", "level"}) ImGui::TableSetupColumn(h);
        ImGui::TableHeadersRow();
        for (int v = 0; v < 3; ++v) {
            const uint8_t* q = r + 7 * v;
            const double hz = double(q[0] | q[1] << 8) * clock / 16777216.0;
            const uint8_t ctrl = q[4];
            std::string wave;
            if (ctrl & 0x10) wave += "tri ";
            if (ctrl & 0x20) wave += "saw ";
            if (ctrl & 0x40) wave += "pulse ";
            if (ctrl & 0x80) wave += "noise ";
            if (ctrl & 0x04) wave += "ring ";
            if (ctrl & 0x02) wave += "sync ";
            if (ctrl & 0x08) wave += "TEST ";
            if (wave.empty()) wave = "-";
            ImGui::TableNextRow();
            ImGui::TableNextColumn();
            ImGui::TextColored((ctrl & 1) ? kGreen : ImVec4(0.6f, 0.6f, 0.6f, 1), "%d %s", v + 1, (ctrl & 1) ? "GATE" : "");
            ImGui::TableNextColumn();
            ImGui::Text("%s", NoteName(hz).c_str());
            ImGui::TableNextColumn();
            ImGui::Text("%8.2f", hz);
            ImGui::TableNextColumn();
            ImGui::Text("%s", wave.c_str());
            ImGui::TableNextColumn();
            ImGui::Text("%4.1f%%", double((q[2] | (q[3] & 15) << 8)) / 40.96);
            ImGui::TableNextColumn();
            ImGui::Text("%X %X %X %X", q[5] >> 4, q[5] & 15, q[6] >> 4, q[6] & 15);
            ImGui::TableNextColumn();
            ImGui::ProgressBar(float(s.sid.env[v]) / 255.0f, ImVec2(Px(110), 0), std::to_string(s.sid.env[v]).c_str());
        }
        ImGui::EndTable();
    }
    const int fc = (r[21] & 7) | r[22] << 3;
    std::string modes;
    for (int b = 0; b < 3; ++b)
        if (r[24] & (0x10 << b)) modes += std::string(modes.empty() ? "" : " + ") + (b == 0 ? "low" : b == 1 ? "band" : "high");
    std::string routed;
    for (int v = 0; v < 3; ++v)
        if (r[23] >> v & 1) routed += std::to_string(v + 1) + " ";
    ImGui::Text("Filter: cutoff %d, resonance %d, %s-pass, voices %s", fc, r[23] >> 4, modes.empty() ? "no" : modes.c_str(),
                routed.empty() ? "none" : routed.c_str());
    ImGui::Text("Volume %d%s", r[24] & 15, (r[24] & 0x80) ? "   voice 3 off (3OFF)" : "");
    ImGui::SeparatorText("Timer $DC00 (CIA timer A)");
    if (s.timer.start)
        ImGui::Text("running: latch %u, count %u: runs out %.2f times per second%s", s.timer.latch, s.timer.count,
                    clock / (double(s.timer.latch) + 1.0), s.timer.one_shot ? " (one-shot)" : "");
    else
        ImGui::TextDisabled("stopped (latch %u)", s.timer.latch);
    if (s.timer.mask) ImGui::Text("its interrupt: on%s", s.timer.flag ? "   WAITING (not acknowledged)" : "");
    else ImGui::TextDisabled("its interrupt: off (programs poll its flag)");
    ImGui::Text("C64 clock %s %.0f Hz   BASIC ROM %s   kernel ROM %s", (s.bank & 0x80) ? "NTSC" : "PAL", clock,
                (s.bank & 1) ? "OFF" : "on", (s.bank & 2) ? "OFF" : "on");
    ImGui::EndGroup();
}
