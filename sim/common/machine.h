// ============================================================================
// Mirage 64 — the virtual machine on the lab bench (sim/common/machine.h)
// ============================================================================
// Machine = the Verilated hardware (Vsystem_top) + everything plugged into its
// pins (a VGA monitor, 3 switches) + read-only debug probes (CPU registers,
// memory) for the debugger panels. Shared by the native and the browser
// (WebAssembly) front-ends; they only differ in how they draw and loop.
// ============================================================================
#pragma once

#include <cstdint>
#include <string>

#include "Vsystem_top.h"
#include "Vsystem_top___024root.h"   // internal signals made public by rtl/mirage64.vlt
#include "vga_monitor.h"
#include "verilated.h"

// The real hardware's system clock (VGA 640x480@60 pixel clock).
constexpr double kClockHz = 25'175'000.0;
// Clocks in one video frame (800 x 525) — handy for "step one frame".
constexpr uint64_t kClocksPerFrame = 800 * 525;

// CPU clock for each SPEED register setting (master clock / 8, 4, 2, 1).
constexpr double kCpuHz[4] = {kClockHz / 8, kClockHz / 4, kClockHz / 2, kClockHz};

// A snapshot of the 6502's registers, read through the debug probes.
struct CpuState {
    uint16_t pc = 0;      // program counter (Arlet core: address of the NEXT byte to fetch)
    uint8_t a = 0, x = 0, y = 0, s = 0;
    uint8_t p = 0;        // status register: N V - B D I Z C
    uint8_t state = 0;    // the core's internal micro-step (12 = DECODE)
    uint16_t ab = 0;      // address bus right now
};

class Machine {
public:
    Machine(int argc, char** argv);
    ~Machine();
    Machine(const Machine&) = delete;
    Machine& operator=(const Machine&) = delete;

    // Hold reset for a few clocks, then release (the reset button).
    void Reset();

    // One clock cycle, then let everything on the pins react.
    inline void Tick() {
        top_->clk = 0;
        top_->eval();
        const bool cpu_moves = root_->system_top__DOT__cpu_ce;  // enable seen by THIS rising edge
        top_->clk = 1;
        top_->eval();         // rising edge: all `always @(posedge clk)` blocks run
        ++cycles_;
        if (cpu_moves) {                                        // the 6502 just took one step
            ++cpu_cycles_;
            if (root_->system_top__DOT__cpu__DOT__state == kStateDecode) {
                // A new instruction starts. (The core's PC is already one past the opcode.)
                instr_pc_ = uint16_t(root_->system_top__DOT__cpu__DOT__PC - 1);
                ++instructions_;
            }
        }
        monitor_.Sample(top_->vga_hsync, top_->vga_vsync,
                        top_->vga_r, top_->vga_g, top_->vga_b);
    }

    void Run(uint64_t n) {
        for (uint64_t i = 0; i < n; ++i) Tick();
    }

    // Debugger stepping. A CPU cycle = run master clocks until the CPU has
    // advanced exactly once (8, 4, 2 or 1 clocks depending on SPEED).
    void StepCpuCycle() {
        const uint64_t target = cpu_cycles_ + 1;
        while (cpu_cycles_ < target) Tick();   // until the CPU has taken exactly one step
    }
    // An instruction = CPU cycles until the core reaches DECODE (state 12),
    // the moment a freshly fetched opcode starts executing.
    void StepInstruction() {
        for (int guard = 0; guard < 16; ++guard) {   // no 6502 instruction is longer than 8 cycles
            StepCpuCycle();
            if (root_->system_top__DOT__cpu__DOT__state == kStateDecode) break;
        }
    }
    static constexpr uint8_t kStateDecode = 12;

    // Run until the CPU "traps": executes the same instruction address several
    // times in a row (JMP * or a branch to itself). That's how 6502 test programs
    // signal "done" or "failed here". Gives up after max_cpu_cycles.
    struct TrapResult {
        bool trapped = false;
        uint16_t pc = 0;          // the trap address
        uint64_t cpu_cycles = 0, instructions = 0;
    };
    TrapResult RunUntilTrap(uint64_t max_cpu_cycles);

    // Run up to `clocks` master clocks, but stop as soon as a NEW instruction
    // starts at address `bp` (a breakpoint). Returns true if it stopped there.
    bool RunUntilBreak(uint64_t clocks, uint16_t bp) {
        for (uint64_t i = 0; i < clocks; ++i) {
            const uint64_t before = instructions_;
            Tick();
            if (instructions_ != before && instr_pc_ == bp) return true;
        }
        return false;
    }

    // ---- Pins ----------------------------------------------------------------
    void SetSwitches(uint8_t sw) { top_->sw = sw & 7; }
    uint8_t Switches() const { return top_->sw; }
    bool Led() const { return top_->led; }
    uint8_t Leds() const { return top_->leds; }
    uint64_t Cycles() const { return cycles_; }
    const VgaMonitor& Monitor() const { return monitor_; }

    // ---- Debug probes (read-only, simulation only) ---------------------------
    CpuState Cpu() const;
    uint64_t CpuCycles() const { return cpu_cycles_; }
    uint64_t Instructions() const { return instructions_; }
    uint16_t InstrPc() const { return instr_pc_; }   // address of the instruction now executing
    uint8_t CpuSpeed() const { return root_->system_top__DOT__cpu_speed; }
    // What the CPU would read at `addr` (ROM at $E000+, RAM elsewhere; the I/O
    // page shows the RAM underneath, since reading registers could change them).
    uint8_t Peek(uint16_t addr) const;
    Vsystem_top___024root* Root() const { return root_; }   // all probes (read-only use!)

    // Save the monitor's current picture as a PPM image file.
    bool SaveScreenshot(const std::string& path) const;

private:
    VerilatedContext* ctx_;
    Vsystem_top* top_;
    Vsystem_top___024root* root_;
    VgaMonitor monitor_{kClockHz};
    uint64_t cycles_ = 0;
    uint64_t cpu_cycles_ = 0;
    uint64_t instructions_ = 0;
    uint16_t instr_pc_ = 0;
};

// Headless tools (no window): used by `--bench` and `--screenshot`.
int RunBenchmark(int argc, char** argv, int switches);
int RunScreenshot(int argc, char** argv, const std::string& path, int frames, int switches);
int RunTrace(int argc, char** argv, int n, int switches);
