// ============================================================================
// Mirage 64 — lab bench panels (sim/common/ui.cpp)
// ============================================================================
#include "ui.h"

#include <algorithm>
#include <cstdio>

#include "machine.h"   // kClockHz, kClocksPerFrame

static const char* kPatternNames[8] = {
    "Color bars", "Gradient (16 steps)", "Checkerboard", "Border + cross",
    "Animated", "Solid red", "Solid green", "Solid blue",
};

static float g_board_x = 700, g_board_w = 380, g_win_h = 600;

void SetDefaultLayout(float window_w, float window_h) {
    g_board_w = 380;
    g_board_x = window_w - g_board_w - 10;
    g_win_h = window_h;
}

static void DrawLed(const char* label, bool on) {
    ImDrawList* dl = ImGui::GetWindowDrawList();
    ImVec2 p = ImGui::GetCursorScreenPos();
    const float r = 11.0f;
    ImVec2 c(p.x + r + 2, p.y + r + 2);
    if (on) dl->AddCircleFilled(c, r + 5, IM_COL32(255, 60, 40, 60));   // glow
    dl->AddCircleFilled(c, r, on ? IM_COL32(255, 60, 40, 255) : IM_COL32(70, 15, 10, 255));
    dl->AddCircle(c, r, IM_COL32(20, 20, 20, 255), 0, 2.0f);
    ImGui::Dummy(ImVec2(2 * r + 4, 2 * r + 4));
    ImGui::SameLine();
    ImGui::AlignTextToFramePadding();
    ImGui::TextUnformatted(label);
}

void DrawBoardPanel(UiControls& c, const UiSnapshot& s) {
    ImGui::SetNextWindowPos(ImVec2(g_board_x, 10), ImGuiCond_FirstUseEver);
    ImGui::SetNextWindowSize(ImVec2(g_board_w, g_win_h - 20), ImGuiCond_FirstUseEver);
    ImGui::Begin("Mirage 64 board");

    ImGui::SeparatorText("Pins");
    DrawLed("Heartbeat LED", s.led);

    // Three switches = a 3-bit number on the `sw` pins.
    ImGui::AlignTextToFramePadding();
    ImGui::TextUnformatted("Switches:");
    for (int bit = 2; bit >= 0; --bit) {
        ImGui::SameLine();
        bool on = (c.switches >> bit) & 1;
        char label[8];
        std::snprintf(label, sizeof label, "SW%d", bit);
        if (ImGui::Checkbox(label, &on)) c.switches ^= (1 << bit);
    }
    ImGui::Text("Pattern %d: %s", c.switches, kPatternNames[c.switches & 7]);

    ImGui::SeparatorText("Clock");
    ImGui::Checkbox("Running", &c.running);
    ImGui::SameLine();
    if (ImGui::Button("Reset")) c.reset_pressed = true;
    ImGui::Checkbox("Throttle to real speed", &c.throttle);
    ImGui::BeginDisabled(c.running);
    if (ImGui::Button("Step 1 cycle")) c.step_cycles += 1;
    ImGui::SameLine();
    if (ImGui::Button("Step 1 line")) c.step_cycles += 800;
    ImGui::SameLine();
    if (ImGui::Button("Step 1 frame")) c.step_cycles += kClocksPerFrame;
    ImGui::EndDisabled();

    ImGui::SeparatorText("Simulation");
    ImGui::Text("Cycles     : %llu", (unsigned long long)s.cycles);
    ImGui::Text("Sim time   : %.3f s", s.cycles / kClockHz);
    ImGui::Text("Speed      : %.2f MHz", s.speed_hz / 1e6);
    char pct[48];
    std::snprintf(pct, sizeof pct, "%.0f%% of real hardware", 100.0 * s.speed_hz / kClockHz);
    ImGui::ProgressBar(float(std::min(1.0, s.speed_hz / kClockHz)), ImVec2(-1, 0), pct);
    ImGui::Text("Frames     : %llu", (unsigned long long)s.monitor.frames);

    ImGui::End();
}

void DrawMonitorPanel(ImTextureID texture, int w, int h, const MonitorStatus& st) {
    ImGui::SetNextWindowPos(ImVec2(10, 10), ImGuiCond_FirstUseEver);
    ImGui::SetNextWindowSize(ImVec2(g_board_x - 20, g_win_h - 20), ImGuiCond_FirstUseEver);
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
