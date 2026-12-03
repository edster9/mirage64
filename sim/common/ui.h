// ============================================================================
// Mirage 64 — lab bench panels (sim/common/ui.h)
// ============================================================================
// The Dear ImGui panels, shared by the native and browser builds.
// The panels never touch the Machine directly: they read a Snapshot (what the
// machine is doing) and edit Controls (what the user wants). That boundary is
// shaped like a debug protocol: one day the same panels could talk to the real
// FPGA through a debug link, by filling the same Snapshot from the hardware.
// ============================================================================
#pragma once

#include <cstdint>
#include <string>
#include <utility>
#include <vector>

#include "disasm.h"
#include "imgui.h"
#include "logic_analyzer.h"
#include "machine.h"
#include "terminal.h"
#include "vga_monitor.h"

// What the user wants (written by the panels).
struct UiControls {
    // Clock
    bool running = true;          // clock running?
    bool throttle = true;         // limit to real hardware speed?
    bool reset_pressed = false;   // reset button clicked this frame (one-shot)
    int switches = 0;             // the 3 board switches (0..7)

    // One-shot step requests (only meaningful while paused)
    uint64_t step_clocks = 0;     // master clocks
    int step_cpu = 0;             // CPU cycles
    int step_instr = 0;           // whole instructions
    int step_over = 0;            // instruction, but run through JSR subroutines
    int step_out = 0;             // run until the current subroutine returns

    // Stop conditions
    StopConditions stops;         // breakpoints + watchpoints

    // Memory viewer / editor
    uint16_t mem_addr = 0x0200;
    std::vector<std::pair<uint16_t, uint8_t>> pokes;   // one-shot memory writes

    // Logic analyzer view
    bool la_enabled = true;
    int la_span = 512;            // samples (master clocks) visible
    int la_offset = 0;            // how far back from the newest sample the view ends

    // Video
    bool show_live_frame = true;  // when paused: show the half-drawn frame + beam

    // Serial terminal
    std::string serial_in;        // one-shot: typed/pasted bytes to send to the Mirage 64
    bool serial_flow_control = true;   // the adapter obeys the Mirage 64's RTS ("pause!") wire
};

// What the machine is doing (read by the panels).
struct UiSnapshot {
    uint64_t cycles = 0;          // master clock cycles
    bool led = false;             // heartbeat LED
    uint8_t leds = 0;             // the 8 CPU-controlled LEDs
    double speed_hz = 0;          // measured simulation speed (master clock)
    MonitorStatus monitor;
    int beam_x = -1, beam_y = -1; // beam position on the picture

    CpuState cpu;                 // 6502 registers (debug probes)
    uint64_t cpu_cycles = 0;
    uint8_t cpu_speed = 0;        // SPEED register 0..3
    double cpu_hz = 0;            // measured CPU cycles per real second
    uint64_t instructions = 0;
    uint16_t instr_pc = 0;        // address of the instruction now executing
    std::vector<DisasmLine> disasm;    // listing from instr_pc onward
    BusCycle last_bus;

    uint16_t mem_base = 0;        // memory viewer: 256 bytes from mem_base
    uint8_t mem[256] = {};

    std::vector<InstrRecord> history;  // oldest first
    std::vector<std::string> history_text;

    std::vector<LaSample> la;     // logic analyzer window, oldest first
    uint64_t la_newest_clock = 0; // clock number of the newest sample in the buffer
    size_t la_stored = 0;         // samples available to scroll through

    UartView uart;                // the UART's registers and FIFOs
    uint64_t serial_sent = 0, serial_received = 0, serial_errors = 0;
    size_t serial_queued = 0;     // typed bytes the adapter hasn't sent yet
    bool serial_paused = false;   // ... because the Mirage 64 asked it to pause (RTS)

    StopEvent last_stop;          // why the machine last stopped by itself
    uint64_t stop_serial = 0;     // +1 per stop (breakpoint, watchpoint, step done)
};

// ---- Shared by both front-ends ----------------------------------------------------
// Carry out step requests and memory pokes. Returns a stop event if a step
// finished or a breakpoint/watchpoint fired (kind None otherwise).
StopEvent ApplyRequests(Machine& m, UiControls& c);
// Run while "Running": honours breakpoints/watchpoints. Returns the stop event.
StopEvent RunMachine(Machine& m, const UiControls& c, uint64_t clocks);
// Copy the machine's state into a snapshot (everything except the measured
// speeds speed_hz / cpu_hz, which the GUI computes from cycle counts over time).
void FillSnapshot(const Machine& m, const UiControls& c, UiSnapshot& s, const Symbols* syms);
// Load labels (build/sw/rom.lbl) and hardware names (sw/include/mirage64.inc).
void LoadSymbols(Symbols& syms, const std::string& rom_lbl, const std::string& inc_file);

// ---- Panels ---------------------------------------------------------------------------
void DrawBoardPanel(UiControls& c, const UiSnapshot& s);
void DrawCpuPanel(UiControls& c, const UiSnapshot& s, const Symbols* syms);
void DrawToolsPanel(UiControls& c, const UiSnapshot& s, const Symbols* syms);   // tabs
// Select a Tools tab from code (0 Memory, 1 History, 2 Logic analyzer, 3 Breakpoints).
void SelectToolsTab(int tab);
// The "screens" the Mirage 64 is plugged into, as tabs:
//   Serial terminal — talks to the UART; what you type goes into c.serial_in
//   VGA monitor     — `texture` holds the picture (w x h), shown scaled to fit, 4:3.
//                     When paused with "show frame in progress", a crosshair marks the beam.
void DrawScreenPanel(ImTextureID texture, int w, int h, const UiSnapshot& s, bool paused_live, Terminal& term,
                     UiControls& c);
// Select a screen tab from code (0 Serial terminal, 1 VGA monitor).
void SelectScreenTab(int tab);

// Recommended window size, and panel arrangement for it.
constexpr int kWindowW = 1400, kWindowH = 900;
void SetDefaultLayout(float window_w, float window_h);
