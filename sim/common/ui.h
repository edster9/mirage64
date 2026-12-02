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

#include <vector>

#include "disasm.h"
#include "imgui.h"
#include "machine.h"        // CpuState
#include "vga_monitor.h"

// What the user wants (written by the panels).
struct UiControls {
    bool running = true;          // clock running?
    bool throttle = true;         // limit to real hardware speed?
    bool reset_pressed = false;   // reset button clicked this frame
    uint64_t step_cycles = 0;     // single-step requests (when paused): master clocks
    int step_cpu = 0;             //   ... CPU cycles
    int step_instr = 0;           //   ... whole 6502 instructions
    int switches = 0;             // the 3 board switches (0..7)
    uint16_t mem_addr = 0x0200;   // memory viewer start address
    bool bp_enabled = false;      // breakpoint on?
    uint16_t bp_addr = 0xE000;    // ... stop when an instruction starts here
};

// What the machine is doing (read by the panels).
struct UiSnapshot {
    uint64_t cycles = 0;          // master clock cycles
    bool led = false;             // heartbeat LED
    uint8_t leds = 0;             // the 8 CPU-controlled LEDs
    double speed_hz = 0;          // measured simulation speed (master clock)
    MonitorStatus monitor;

    CpuState cpu;                 // 6502 registers (debug probes)
    uint64_t cpu_cycles = 0;
    uint8_t cpu_speed = 0;        // SPEED register 0..3
    double cpu_hz = 0;            // measured CPU cycles per real second

    uint16_t mem_base = 0;        // memory viewer: 256 bytes from mem_base
    uint8_t mem[256] = {};

    uint16_t instr_pc = 0;        // address of the instruction now executing
    uint64_t instructions = 0;
    std::vector<DisasmLine> disasm;   // listing from instr_pc onward
    uint64_t break_hits = 0;      // goes up each time the breakpoint stops the CPU
};

// Shared by both front-ends ------------------------------------------------------
// Carry out single-step requests (only meaningful while paused).
void RunStepRequests(Machine& m, uint64_t clocks, int cpu_cycles, int instructions);
// Copy the machine's state into a snapshot (everything except the measured
// speeds speed_hz / cpu_hz, which the GUI computes from cycle counts over time).
void FillSnapshot(const Machine& m, uint16_t mem_addr, UiSnapshot& s, const Symbols* syms);

// Load labels (build/sw/rom.lbl) and hardware names (sw/include/mirage64.inc).
void LoadSymbols(Symbols& syms, const std::string& rom_lbl, const std::string& inc_file);

void DrawBoardPanel(UiControls& c, const UiSnapshot& s);
void DrawCpuPanel(UiControls& c, const UiSnapshot& s, const Symbols* syms);
void DrawMemoryPanel(UiControls& c, const UiSnapshot& s);

// `texture` holds the monitor picture (w x h). Shown scaled to fit, 4:3.
void DrawMonitorPanel(ImTextureID texture, int w, int h, const MonitorStatus& st);

// Recommended window size, and panel arrangement for it.
constexpr int kWindowW = 1400, kWindowH = 900;
void SetDefaultLayout(float window_w, float window_h);
