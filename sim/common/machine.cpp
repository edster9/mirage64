// ============================================================================
// Mirage 64 — sim/common/machine.cpp
// ============================================================================
#include "machine.h"

#include <chrono>
#include <cstdio>

Machine::Machine(int argc, char** argv) {
    ctx_ = new VerilatedContext;
    ctx_->commandArgs(argc, argv);
    top_ = new Vsystem_top{ctx_};
    root_ = top_->rootp;
    top_->clk = 0;
    top_->reset = 0;
    top_->sw = 0;
}

Machine::~Machine() {
    top_->final();
    delete top_;
    delete ctx_;
}

void Machine::Reset() {
    top_->reset = 1;
    for (int i = 0; i < 4; ++i) Tick();
    top_->reset = 0;
}

// Read the CPU's registers through the debug probes.
CpuState Machine::Cpu() const {
    CpuState c;
    c.pc = root_->system_top__DOT__cpu__DOT__PC;
    // Arlet's core keeps A, S, X, Y in one little register file: index 0=A 1=S 2=X 3=Y
    c.a = root_->system_top__DOT__cpu__DOT__AXYS[0];
    c.s = root_->system_top__DOT__cpu__DOT__AXYS[1];
    c.x = root_->system_top__DOT__cpu__DOT__AXYS[2];
    c.y = root_->system_top__DOT__cpu__DOT__AXYS[3];
    // The flags are separate 1-bit registers; pack them like the real P register.
    // Bits 5 and 4 ("-" and "B") don't physically exist in a 6502; shown as 1 by convention.
    c.p = uint8_t(root_->system_top__DOT__cpu__DOT__N << 7 | root_->system_top__DOT__cpu__DOT__V << 6 |
                  0x30 | root_->system_top__DOT__cpu__DOT__D << 3 | root_->system_top__DOT__cpu__DOT__I << 2 |
                  root_->system_top__DOT__cpu__DOT__Z << 1 | root_->system_top__DOT__cpu__DOT__C);
    c.state = root_->system_top__DOT__cpu__DOT__state;
    c.ab = root_->system_top__DOT__cpu__DOT__AB;
    return c;
}

uint8_t Machine::Peek(uint16_t addr) const {
    if (addr >= 0xE000) return root_->system_top__DOT__rom__DOT__mem[addr - 0xE000];
    return root_->system_top__DOT__ram__DOT__mem[addr];
}

// PPM ("portable pixmap") is the simplest image format there is:
// a text header "P6 <width> <height> 255" followed by raw R,G,B bytes.
bool Machine::SaveScreenshot(const std::string& path) const {
    FILE* f = std::fopen(path.c_str(), "wb");
    if (!f) return false;
    const int w = monitor_.Width(), h = monitor_.Height();
    std::fprintf(f, "P6\n%d %d\n255\n", w, h);
    for (uint32_t px : monitor_.Frame()) {
        const unsigned char rgb[3] = {uint8_t(px >> 16), uint8_t(px >> 8), uint8_t(px)};
        std::fwrite(rgb, 1, 3, f);
    }
    std::fclose(f);
    return true;
}

Machine::TrapResult Machine::RunUntilTrap(uint64_t max_cpu_cycles) {
    TrapResult r;
    const uint64_t c0 = cpu_cycles_, i0 = instructions_;
    uint64_t seen = instructions_;
    uint16_t last_pc = 0xFFFF;
    int repeats = 0;
    while (cpu_cycles_ - c0 < max_cpu_cycles) {
        Tick();
        if (instructions_ == seen) continue;          // no new instruction this clock
        seen = instructions_;
        if (instr_pc_ == last_pc) {
            if (++repeats >= 3) { r.trapped = true; break; }
        } else {
            last_pc = instr_pc_;
            repeats = 0;
        }
    }
    r.pc = instr_pc_;
    r.cpu_cycles = cpu_cycles_ - c0;
    r.instructions = instructions_ - i0;
    return r;
}

// `--bench [--switches N]`: simulate 3 seconds of hardware time, no window, and report speed.
int RunBenchmark(int argc, char** argv, int switches) {
    Machine m(argc, argv);
    m.SetSwitches(uint8_t(switches));
    m.Reset();
    const uint64_t n = uint64_t(kClockHz * 3);
    auto t0 = std::chrono::steady_clock::now();
    m.Run(n);
    double secs = std::chrono::duration<double>(std::chrono::steady_clock::now() - t0).count();
    double hz = n / secs;
    std::printf("Simulated %llu cycles in %.2f s  ->  %.1f MHz  (%.0f%% of real hardware)\n",
                (unsigned long long)n, secs, hz / 1e6, 100.0 * hz / kClockHz);
    std::printf("Monitor: %s   (%llu frames shown)\n", m.Monitor().Status().Describe().c_str(),
                (unsigned long long)m.Monitor().Status().frames);
    std::printf("CPU: %llu cycles at SPEED=%d (%.2f MHz)   LEDs=$%02X   PC=$%04X\n",
                (unsigned long long)m.CpuCycles(), m.CpuSpeed(), kCpuHz[m.CpuSpeed()] / 1e6,
                m.Leds(), m.Cpu().pc);
    return 0;
}

// `--trace N [--switches S]`: a logic analyzer on the CPU bus. Prints the first
// N CPU cycles after reset: the address the CPU put out, read or write, and the
// data byte. (Synchronous memory: a read's data arrives during the NEXT CPU
// cycle, so each line pairs an address with the byte that came back for it.)
int RunTrace(int argc, char** argv, int n, int switches) {
    Machine m(argc, argv);
    m.SetSwitches(uint8_t(switches));
    auto* r = m.Root();
    std::printf("cycle  addr  R/W data   PC    A  X  Y  SP  state\n");
    bool have_prev = false;
    uint16_t prev_addr = 0;
    bool prev_we = false;
    uint8_t prev_dout = 0;
    int printed = 0;
    m.Reset();
    while (printed < n) {
        m.Tick();
        if (!r->system_top__DOT__cpu_ce) continue;        // CPU doesn't advance this clock
        // An enabled CPU cycle: report the PREVIOUS cycle, whose read data is now on DI.
        if (have_prev) {
            const CpuState c = m.Cpu();
            const uint8_t data = prev_we ? prev_dout : r->system_top__DOT__cpu_din;
            std::printf("%5d  %04X   %c  %02X    %04X  %02X %02X %02X  %02X   %2d\n", printed, prev_addr,
                        prev_we ? 'W' : 'R', data, c.pc, c.a, c.x, c.y, c.s, c.state);
            ++printed;
        }
        prev_addr = r->system_top__DOT__cpu_addr;
        prev_we = r->system_top__DOT__cpu_we;
        prev_dout = r->system_top__DOT__cpu_dout;
        have_prev = true;
    }
    return 0;
}

// `--screenshot FILE.ppm [--frames N] [--switches N]`: run N frames, save the picture.
int RunScreenshot(int argc, char** argv, const std::string& path, int frames, int switches) {
    Machine m(argc, argv);
    m.SetSwitches(uint8_t(switches));
    m.Reset();
    m.Run(kClocksPerFrame * uint64_t(frames));
    std::printf("Monitor: %s\n", m.Monitor().Status().Describe().c_str());
    if (!m.SaveScreenshot(path)) {
        std::fprintf(stderr, "Could not write %s\n", path.c_str());
        return 1;
    }
    std::printf("Saved %s\n", path.c_str());
    return 0;
}
