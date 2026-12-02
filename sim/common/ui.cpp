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

// ---- Layout (for the default 1400 x 900 window) ------------------------------
static ImVec2 g_mon_pos, g_mon_size, g_board_pos, g_board_size, g_cpu_pos, g_cpu_size,
              g_mem_pos, g_mem_size;

void SetDefaultLayout(float w, float h) {
    const float top_h = std::min(560.0f, h * 0.62f);
    g_mon_pos = ImVec2(10, 10);                g_mon_size = ImVec2(w - 720, top_h);
    g_board_pos = ImVec2(w - 700, 10);         g_board_size = ImVec2(340, top_h);
    g_cpu_pos = ImVec2(w - 350, 10);           g_cpu_size = ImVec2(340, h - 20);   // full height
    g_mem_pos = ImVec2(10, top_h + 20);        g_mem_size = ImVec2(w - 370, h - top_h - 30);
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

// ---- Board ---------------------------------------------------------------------
void DrawBoardPanel(UiControls& c, const UiSnapshot& s) {
    PlaceWindow(g_board_pos, g_board_size);
    ImGui::Begin("Mirage 64 board");

    ImGui::SeparatorText("LEDs");
    DrawLedDot(s.led);
    ImGui::SameLine();
    ImGui::AlignTextToFramePadding();
    ImGui::TextUnformatted("heartbeat");

    // The 8 LEDs the 6502 controls through $D600, bit 7 on the left.
    for (int bit = 7; bit >= 0; --bit) {
        DrawLedDot((s.leds >> bit) & 1, IM_COL32(60, 220, 90, 255), 8.0f);
        ImGui::SameLine(0, 2);
    }
    ImGui::NewLine();
    ImGui::Text("$D600 = $%02X  (%d)", s.leds, s.leds);

    // Three switches = a 3-bit number on the `sw` pins.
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
    if (ImGui::Button("Step clock")) c.step_cycles += 1;
    ImGui::SameLine();
    if (ImGui::Button("Step CPU cycle")) c.step_cpu += 1;
    ImGui::SameLine();
    if (ImGui::Button("Step instruction")) c.step_instr += 1;
    if (ImGui::Button("Step line")) c.step_cycles += 800;
    ImGui::SameLine();
    if (ImGui::Button("Step frame")) c.step_cycles += kClocksPerFrame;
    ImGui::EndDisabled();

    ImGui::SeparatorText("Simulation");
    ImGui::Text("Master clock: %.2f MHz", s.speed_hz / 1e6);
    char pct[48];
    std::snprintf(pct, sizeof pct, "%.0f%% of real hardware", 100.0 * s.speed_hz / kClockHz);
    ImGui::ProgressBar(float(std::min(1.0, s.speed_hz / kClockHz)), ImVec2(-1, 0), pct);
    ImGui::Text("Sim time    : %.3f s", s.cycles / kClockHz);
    ImGui::Text("Video frames: %llu", (unsigned long long)s.monitor.frames);

    ImGui::End();
}

// ---- CPU -----------------------------------------------------------------------
void DrawCpuPanel(UiControls& c, const UiSnapshot& s, const Symbols* syms) {
    PlaceWindow(g_cpu_pos, g_cpu_size);
    ImGui::Begin("6502 CPU");
    const CpuState& r = s.cpu;

    ImGui::SeparatorText("Registers");
    ImGui::Text("PC  $%04X", r.pc);
    ImGui::Text("A   $%02X   X  $%02X   Y  $%02X", r.a, r.x, r.y);
    ImGui::Text("SP  $%02X   (stack top $01%02X)", r.s, r.s);

    // Status register: each flag lit when set.
    ImGui::Text("P   $%02X  ", r.p);
    const char* names = "NV-BDIZC";
    for (int bit = 7; bit >= 0; --bit) {
        ImGui::SameLine(0, 4);
        bool on = (r.p >> bit) & 1;
        if (bit == 5 || bit == 4) ImGui::TextDisabled("%c", names[7 - bit]);
        else if (on) ImGui::TextColored(ImVec4(0.3f, 1.0f, 0.4f, 1), "%c", names[7 - bit]);
        else ImGui::TextDisabled("%c", names[7 - bit] + 32);   // lowercase = clear
    }
    ImGui::PushStyleColor(ImGuiCol_Text, ImGui::GetStyleColorVec4(ImGuiCol_TextDisabled));
    ImGui::TextWrapped("N negative, V overflow, D decimal, I interrupts off, Z zero, C carry "
                       "(capital = set)");
    ImGui::PopStyleColor();

    ImGui::SeparatorText("Bus");
    ImGui::Text("Address bus  $%04X", r.ab);
    // At DECODE the core has just fetched an opcode, and its PC already points
    // one byte further: the instruction itself starts at PC-1.
    if (r.state == Machine::kStateDecode)
        ImGui::Text("Core state   %d  (DECODE: opcode at $%04X)", r.state, uint16_t(r.pc - 1));
    else
        ImGui::Text("Core state   %d  (mid-instruction)", r.state);

    ImGui::SeparatorText("Clock");
    ImGui::Text("SPEED = %d  ->  %.2f MHz (real hardware)", s.cpu_speed, kCpuHz[s.cpu_speed & 3] / 1e6);
    ImGui::Text("Simulated:     %.2f MHz", s.cpu_hz / 1e6);
    ImGui::Text("CPU cycles:    %llu", (unsigned long long)s.cpu_cycles);
    ImGui::Text("Instructions:  %llu", (unsigned long long)s.instructions);

    // ---- Disassembly: what the CPU is doing now, and what comes next ----------
    ImGui::SeparatorText("Code");
    for (size_t i = 0; i < s.disasm.size(); ++i) {
        const DisasmLine& d = s.disasm[i];
        if (syms && !syms->Name(d.addr).empty() && syms->Name(d.addr)[0] != '@')
            ImGui::TextColored(ImVec4(1.0f, 0.8f, 0.3f, 1), "%s:", syms->Name(d.addr).c_str());
        char bytes[12];
        if (d.length == 1) std::snprintf(bytes, sizeof bytes, "%02X", d.bytes[0]);
        else if (d.length == 2) std::snprintf(bytes, sizeof bytes, "%02X %02X", d.bytes[0], d.bytes[1]);
        else std::snprintf(bytes, sizeof bytes, "%02X %02X %02X", d.bytes[0], d.bytes[1], d.bytes[2]);
        const bool current = (i == 0);
        const bool is_bp = c.bp_enabled && d.addr == c.bp_addr;
        const ImVec4 col = current ? ImVec4(0.3f, 1, 0.4f, 1) : ImVec4(0.85f, 0.85f, 0.85f, 1);
        ImGui::TextColored(col, "%s %04X  %-8s  %s", is_bp ? "*" : (current ? ">" : " "), d.addr, bytes,
                           d.text.c_str());
    }

    // ---- Breakpoint ------------------------------------------------------------
    ImGui::SeparatorText("Breakpoint");
    ImGui::Checkbox("Stop at", &c.bp_enabled);
    ImGui::SameLine();
    ImGui::SetNextItemWidth(70);
    ImGui::InputScalar("##bp", ImGuiDataType_U16, &c.bp_addr, nullptr, nullptr, "%04X",
                       ImGuiInputTextFlags_CharsHexadecimal);
    if (syms && !syms->All().empty()) {
        ImGui::SameLine();
        ImGui::SetNextItemWidth(-1);
        const std::string& cur = syms->Name(c.bp_addr);
        if (ImGui::BeginCombo("##bplabel", cur.empty() ? "label..." : cur.c_str())) {
            for (const auto& [addr, name] : syms->All()) {
                if (addr < 0xE000) continue;                    // code labels live in ROM
                if (ImGui::Selectable(name.c_str(), addr == c.bp_addr)) c.bp_addr = addr;
            }
            ImGui::EndCombo();
        }
    }
    ImGui::TextDisabled("Hits: %llu   (> = executing now, * = breakpoint)", (unsigned long long)s.break_hits);
    ImGui::End();
}

// ---- Shared helpers ------------------------------------------------------------
void RunStepRequests(Machine& m, uint64_t clocks, int cpu_cycles, int instructions) {
    m.Run(clocks);
    for (int i = 0; i < cpu_cycles; ++i) m.StepCpuCycle();
    for (int i = 0; i < instructions; ++i) m.StepInstruction();
}

void LoadSymbols(Symbols& syms, const std::string& rom_lbl, const std::string& inc_file) {
    if (!syms.LoadViceLabels(rom_lbl)) std::fprintf(stderr, "note: no labels file %s\n", rom_lbl.c_str());
    if (!syms.LoadIncludeEquates(inc_file)) std::fprintf(stderr, "note: no include file %s\n", inc_file.c_str());
}

void FillSnapshot(const Machine& m, uint16_t mem_addr, UiSnapshot& s, const Symbols* syms) {
    s.cycles = m.Cycles();
    s.led = m.Led();
    s.leds = m.Leds();
    s.monitor = m.Monitor().Status();
    s.cpu = m.Cpu();
    s.cpu_cycles = m.CpuCycles();
    s.cpu_speed = m.CpuSpeed();
    s.mem_base = mem_addr & 0xFFF0;
    for (int i = 0; i < 256; ++i) s.mem[i] = m.Peek(uint16_t(s.mem_base + i));

    // Disassemble from the instruction now executing.
    s.instr_pc = m.InstrPc();
    s.instructions = m.Instructions();
    s.disasm.clear();
    const PeekFn peek = [&m](uint16_t a) { return m.Peek(a); };
    uint16_t a = s.instr_pc;
    for (int i = 0; i < 14; ++i) {
        s.disasm.push_back(Disassemble(a, peek, syms));
        a = uint16_t(a + s.disasm.back().length);
    }
}

// ---- Memory --------------------------------------------------------------------

void DrawMemoryPanel(UiControls& c, const UiSnapshot& s) {
    PlaceWindow(g_mem_pos, g_mem_size);
    ImGui::Begin("Memory");

    // Address entry + shortcuts to the interesting places.
    uint16_t addr = c.mem_addr;
    const uint16_t step = 16, step_fast = 256;
    ImGui::SetNextItemWidth(110);
    if (ImGui::InputScalar("##addr", ImGuiDataType_U16, &addr, &step, &step_fast, "%04X",
                           ImGuiInputTextFlags_CharsHexadecimal))
        c.mem_addr = std::min<uint16_t>(addr, 0xFF00);
    struct Jump { const char* label; uint16_t a; };
    static const Jump jumps[] = {{"Zero page", 0x0000}, {"Stack", 0x0100}, {"$0200", 0x0200},
                                 {"ROM $E000", 0xE000}, {"Vectors", 0xFF00}};
    for (const Jump& j : jumps) {
        ImGui::SameLine();
        if (ImGui::SmallButton(j.label)) c.mem_addr = j.a;
    }
    ImGui::SameLine();
    ImGui::TextDisabled("  (green = changed since last look)");

    // Highlight bytes that changed since the previous frame of the panel.
    static uint8_t prev[256];
    static uint16_t prev_base = 0xFFFF;
    const bool same_page = (prev_base == s.mem_base);

    for (int row = 0; row < 16; ++row) {
        const uint16_t a = uint16_t(s.mem_base + row * 16);
        ImGui::Text("%04X:", a);
        for (int col = 0; col < 16; ++col) {
            const int i = row * 16 + col;
            ImGui::SameLine(0, col == 8 ? 12 : 6);
            if (same_page && prev[i] != s.mem[i]) ImGui::TextColored(ImVec4(0.3f, 1, 0.4f, 1), "%02X", s.mem[i]);
            else ImGui::Text("%02X", s.mem[i]);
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
    ImGui::End();
}

// ---- Monitor -------------------------------------------------------------------
void DrawMonitorPanel(ImTextureID texture, int w, int h, const MonitorStatus& st) {
    PlaceWindow(g_mon_pos, g_mon_size);
    ImGui::Begin("VGA monitor");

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
    ImGui::TextDisabled("%s", st.Describe().c_str());
    ImGui::End();
}
