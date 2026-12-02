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

// `--bench`: simulate 3 seconds of hardware time, no window, and report speed.
int RunBenchmark(int argc, char** argv) {
    Machine m(argc, argv);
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
    return 0;
}

// `--screenshot FILE.ppm [--frames N] [--pattern P]`: run N frames, save the picture.
int RunScreenshot(int argc, char** argv, const std::string& path, int frames, int pattern) {
    Machine m(argc, argv);
    m.SetSwitches(uint8_t(pattern));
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
