// ============================================================================
// Mirage 64 — the virtual machine on the lab bench (sim/common/machine.h)
// ============================================================================
// Machine = the Verilated hardware (Vsystem_top) + everything plugged into its
// pins (so far: a VGA monitor and 3 switches). Shared by the native and the
// browser (WebAssembly) front-ends; they only differ in how they draw and loop.
// ============================================================================
#pragma once

#include <cstdint>
#include <string>

#include "Vsystem_top.h"
#include "vga_monitor.h"
#include "verilated.h"

// The real hardware's system clock (VGA 640x480@60 pixel clock).
constexpr double kClockHz = 25'175'000.0;
// Clocks in one video frame (800 x 525) — handy for "step one frame".
constexpr uint64_t kClocksPerFrame = 800 * 525;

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
        top_->clk = 1;
        top_->eval();         // rising edge: all `always @(posedge clk)` blocks run
        ++cycles_;
        monitor_.Sample(top_->vga_hsync, top_->vga_vsync,
                        top_->vga_r, top_->vga_g, top_->vga_b);
    }

    void Run(uint64_t n) {
        for (uint64_t i = 0; i < n; ++i) Tick();
    }

    void SetSwitches(uint8_t sw) { top_->sw = sw & 7; }
    uint8_t Switches() const { return top_->sw; }
    bool Led() const { return top_->led; }
    uint64_t Cycles() const { return cycles_; }
    const VgaMonitor& Monitor() const { return monitor_; }

    // Save the monitor's current picture as a PPM image file.
    bool SaveScreenshot(const std::string& path) const;

private:
    VerilatedContext* ctx_;
    Vsystem_top* top_;
    VgaMonitor monitor_{kClockHz};
    uint64_t cycles_ = 0;
};

// Headless tools (no window): used by `--bench` and `--screenshot`.
int RunBenchmark(int argc, char** argv);
int RunScreenshot(int argc, char** argv, const std::string& path, int frames, int pattern);
