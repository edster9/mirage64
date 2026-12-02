// ============================================================================
// Mirage 64 — lab bench panels (sim/common/ui.h)
// ============================================================================
// The Dear ImGui panels, shared by the native and browser builds.
// The panels never touch the Machine directly: they read a Snapshot (what the
// machine is doing) and edit Controls (what the user wants). That separation is
// what lets the native build run the machine on its own thread.
// ============================================================================
#pragma once

#include <cstdint>

#include "imgui.h"
#include "vga_monitor.h"

// What the user wants (written by the panels).
struct UiControls {
    bool running = true;          // clock running?
    bool throttle = true;         // limit to real hardware speed?
    bool reset_pressed = false;   // reset button clicked this frame
    uint64_t step_cycles = 0;     // single-step requests (when paused)
    int switches = 0;             // the 3 board switches (0..7)
};

// What the machine is doing (read by the panels).
struct UiSnapshot {
    uint64_t cycles = 0;
    bool led = false;
    double speed_hz = 0;          // measured simulation speed
    MonitorStatus monitor;
};

void DrawBoardPanel(UiControls& c, const UiSnapshot& s);

// `texture` holds the monitor picture (w x h). Shown scaled to fit, 4:3.
void DrawMonitorPanel(ImTextureID texture, int w, int h, const MonitorStatus& st);

// Arrange the two panels to fill the window (called once at startup).
void SetDefaultLayout(float window_w, float window_h);
