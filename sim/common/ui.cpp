// ============================================================================
// Mirage 64 — lab bench panels (sim/common/ui.cpp)
// ============================================================================
#include "ui.h"

#include <algorithm>
#include <cstdio>
#include <cstring>
#include <string>

static const char* kPatternNames[8] = {
    "Color bars", "Gradient (16 steps)", "Checkerboard", "Border + cross",
    "Animated", "Solid red", "Solid green", "Solid blue",
};

static const ImVec4 kGreen(0.3f, 1.0f, 0.4f, 1), kGold(1.0f, 0.8f, 0.3f, 1), kCyan(0.4f, 0.85f, 1.0f, 1),
    kRed(1.0f, 0.4f, 0.35f, 1);

// ---- Layout (for the default 1400 x 900 window) ------------------------------
static ImVec2 g_mon_pos, g_mon_size, g_board_pos, g_board_size, g_cpu_pos, g_cpu_size,
              g_tools_pos, g_tools_size;

void SetDefaultLayout(float w, float h) {
    const float top_h = std::min(530.0f, h * 0.6f);
    g_mon_pos = ImVec2(10, 10);           g_mon_size = ImVec2(w - 720, top_h);
    g_board_pos = ImVec2(w - 700, 10);    g_board_size = ImVec2(340, top_h);
    g_cpu_pos = ImVec2(w - 350, 10);      g_cpu_size = ImVec2(340, h - 20);   // full height
    g_tools_pos = ImVec2(10, top_h + 20); g_tools_size = ImVec2(w - 370, h - top_h - 30);
}

static void PlaceWindow(ImVec2 pos, ImVec2 size) {
    ImGui::SetNextWindowPos(pos, ImGuiCond_FirstUseEver);
    ImGui::SetNextWindowSize(size, ImGuiCond_FirstUseEver);
}

static void DrawLedDot(bool on, ImU32 lit = IM_COL32(255, 60, 40, 255), float r = 9.0f) {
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

StopEvent ApplyRequests(Machine& m, UiControls& c) {
    for (const auto& [addr, value] : c.pokes) m.Poke(addr, value);
    c.pokes.clear();
    m.Serial().flow_control = c.serial_flow_control;
    if (!c.serial_in.empty()) m.Serial().Send(c.serial_in);   // sent bit by bit as the clock runs
    c.serial_in.clear();

    StopEvent ev;
    bool stepped = false;
    if (c.step_clocks) { m.Run(c.step_clocks); stepped = true; }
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
void DrawBoardPanel(UiControls& c, const UiSnapshot& s) {
    PlaceWindow(g_board_pos, g_board_size);
    ImGui::Begin("Mirage 64 board");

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
    PlaceWindow(g_cpu_pos, g_cpu_size);
    ImGui::Begin("6502 CPU");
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
    ImGui::SetNextItemWidth(110);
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
        ImGui::SetNextItemWidth(60);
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
    ImGui::SetNextItemWidth(220);
    ImGui::SliderInt("##zoom", &c.la_span, 16, 16384, "zoom: %d clocks", ImGuiSliderFlags_Logarithmic);
    ImGui::SameLine();
    const int max_offset = int(s.la_stored > size_t(c.la_span) ? s.la_stored - size_t(c.la_span) : 0);
    ImGui::SetNextItemWidth(220);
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
    const float label_w = 80, row_h = 18;
    ImDrawList* dl = ImGui::GetWindowDrawList();
    const ImVec2 origin = ImGui::GetCursorScreenPos();
    const float width = std::max(100.0f, ImGui::GetContentRegionAvail().x - label_w - 8);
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
        const float y = origin.y + float(ri) * row_h, yt = y + 3, yb = y + row_h - 3;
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
        ImGui::SetNextItemWidth(60);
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
            ImGui::SetNextItemWidth(50);
            ImGui::InputScalar("##lo", ImGuiDataType_U16, &w.lo, nullptr, nullptr, "%04X",
                               ImGuiInputTextFlags_CharsHexadecimal);
            ImGui::SameLine();
            ImGui::TextUnformatted("to");
            ImGui::SameLine();
            ImGui::SetNextItemWidth(50);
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

static int g_select_tab = -1;
void SelectToolsTab(int tab) { g_select_tab = tab; }

void DrawToolsPanel(UiControls& c, const UiSnapshot& s, const Symbols* syms) {
    PlaceWindow(g_tools_pos, g_tools_size);
    ImGui::Begin("Tools");
    auto flags = [](int tab) { return g_select_tab == tab ? ImGuiTabItemFlags_SetSelected : 0; };
    if (ImGui::BeginTabBar("tools")) {
        if (ImGui::BeginTabItem("Memory", nullptr, flags(0))) { DrawMemoryTab(c, s); ImGui::EndTabItem(); }
        if (ImGui::BeginTabItem("History", nullptr, flags(1))) { DrawHistoryTab(s); ImGui::EndTabItem(); }
        if (ImGui::BeginTabItem("Logic analyzer", nullptr, flags(2))) { DrawLogicAnalyzerTab(c, s); ImGui::EndTabItem(); }
        const std::string bp_label = "Breakpoints (" + std::to_string(c.stops.breakpoints.size()) + "/" +
                                     std::to_string(c.stops.watches.size()) + ")###bp";
        if (ImGui::BeginTabItem(bp_label.c_str(), nullptr, flags(3))) { DrawBreakpointsTab(c, s, syms); ImGui::EndTabItem(); }
        g_select_tab = -1;
        ImGui::EndTabBar();
    }
    ImGui::End();
}

// ===========================================================================
// Screens: serial terminal | VGA monitor
// ===========================================================================
static void DrawTerminalTab(const UiSnapshot& s, Terminal& term, UiControls& c) {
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

static void DrawVgaTab(ImTextureID texture, int w, int h, const UiSnapshot& s, bool paused_live) {
    const MonitorStatus& st = s.monitor;

    // Fit a 4:3 picture into the available space, centered.
    ImVec2 avail = ImGui::GetContentRegionAvail();
    avail.y -= ImGui::GetTextLineHeightWithSpacing();   // leave room for the status line
    float scale = std::min(avail.x / w, avail.y / h);
    ImVec2 size(w * scale, h * scale);
    ImVec2 pos = ImGui::GetCursorScreenPos();
    pos.x += (avail.x - size.x) * 0.5f;

    ImDrawList* dl = ImGui::GetWindowDrawList();
    ImVec2 end(pos.x + size.x, pos.y + size.y);
    if (st.state == MonitorStatus::Locked) {
        dl->AddImage(texture, pos, end);
        if (paused_live && s.beam_x != -1) {
            // Crosshair at the beam. Clamp to the picture edge while in the porches.
            const float bx = pos.x + std::clamp(float(s.beam_x), 0.0f, float(w - 1)) * scale;
            const float by = pos.y + std::clamp(float(s.beam_y), 0.0f, float(h - 1)) * scale;
            const ImU32 col = IM_COL32(255, 230, 0, 230);
            dl->AddLine(ImVec2(bx, pos.y), ImVec2(bx, end.y), IM_COL32(255, 230, 0, 80));
            dl->AddLine(ImVec2(pos.x, by), ImVec2(end.x, by), IM_COL32(255, 230, 0, 80));
            dl->AddCircle(ImVec2(bx, by), 6, col, 0, 2);
        }
    } else {
        // Like a real monitor: black screen with a message box.
        dl->AddRectFilled(pos, end, IM_COL32(0, 0, 0, 255));
        const char* msg = st.state == MonitorStatus::NoSignal   ? "NO SIGNAL"
                          : st.state == MonitorStatus::Syncing  ? "Syncing..."
                                                                 : "OUT OF RANGE";
        ImVec2 ts = ImGui::CalcTextSize(msg);
        ImVec2 c((pos.x + end.x) * 0.5f, (pos.y + end.y) * 0.5f);
        dl->AddRect(ImVec2(c.x - ts.x, c.y - ts.y * 1.5f), ImVec2(c.x + ts.x, c.y + ts.y * 1.5f),
                    IM_COL32(80, 160, 255, 255));
        dl->AddText(ImVec2(c.x - ts.x * 0.5f, c.y - ts.y * 0.5f), IM_COL32(80, 160, 255, 255), msg);
    }
    ImGui::Dummy(ImVec2(avail.x, size.y));
    if (paused_live && st.state == MonitorStatus::Locked) {
        const bool visible = s.beam_x >= 0 && s.beam_x < w && s.beam_y >= 0 && s.beam_y < h;
        ImGui::TextDisabled("PAUSED: frame in progress, beam at x=%d y=%d%s", s.beam_x, s.beam_y,
                            visible ? "" : " (in blanking)");
    } else {
        ImGui::TextDisabled("%s", st.Describe().c_str());
    }
}

static int g_select_screen = -1;
void SelectScreenTab(int tab) { g_select_screen = tab; }

void DrawScreenPanel(ImTextureID texture, int w, int h, const UiSnapshot& s, bool paused_live, Terminal& term,
                     UiControls& c) {
    PlaceWindow(g_mon_pos, g_mon_size);
    ImGui::Begin("Screens");
    auto flags = [](int tab) { return g_select_screen == tab ? ImGuiTabItemFlags_SetSelected : 0; };
    if (ImGui::BeginTabBar("screens")) {
        // "###term" keeps the tab's identity while its label changes. The "*" (new
        // output) only matters while you're looking at another tab.
        static bool term_was_shown = false;
        const char* term_label =
            term.HasUnseenOutput() && !term_was_shown ? "Serial terminal *###term" : "Serial terminal###term";
        const bool term_shown = ImGui::BeginTabItem(term_label, nullptr, flags(0));
        if (term_shown) {
            if (!term_was_shown) term.Focus();       // switched to this tab: ready to type
            DrawTerminalTab(s, term, c);
            ImGui::EndTabItem();
        }
        term_was_shown = term_shown;
        if (ImGui::BeginTabItem("VGA monitor", nullptr, flags(1))) {
            DrawVgaTab(texture, w, h, s, paused_live);
            ImGui::EndTabItem();
        }
        g_select_screen = -1;
        ImGui::EndTabBar();
    }
    ImGui::End();
}
