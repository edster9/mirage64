// ============================================================================
// Mirage 64 — the blitter at $D800 against a model (sim/test/blit_test.cpp)
// ============================================================================
// `make test-blit`. A 6502 driver (sim/test/blit_drive.s) feeds the blitter
// batches of random jobs, back to back: fills, copies from main RAM, copies
// with a transparent byte; steps forwards and backwards, across rows and down
// columns, the source stepping in fixed point (stretching and shrinking). A
// C++ model does the same jobs on its own copy of video memory; afterwards the
// two must match byte for byte. Twice: with the simulator's instant video
// memory, and with a slow, busy one (STRESS, as the SDRAM on the board).
// Also: the registers read back as written, and a GO while busy loses nothing.
//
// Then MAZE3D against MAZE3DB (the blitter draws it): both start their tour at
// the same spot, so their first pictures must be identical, byte for byte. And
// how long each takes for that first picture (casting the rays + drawing).
// ============================================================================
#include <cstdio>
#include <cstdlib>
#include <map>
#include <random>
#include <string>
#include <vector>

#include "machine.h"

static int g_failures = 0;
static void Check(bool ok, const std::string& what) {
    std::printf("  %s  %s\n", ok ? "ok  " : "FAIL", what.c_str());
    if (!ok) ++g_failures;
}
static constexpr uint64_t kMs = 25'175;
static constexpr uint32_t kVramLo = 0x2000;             // (below: the text screen, which BASIC writes)
static constexpr uint32_t kVramEnd = 0x1E000;           // (the chip's own memories start here)
static constexpr uint16_t kSrcLo = 0x2000, kSrcHi = 0x9AFF;   // the source data: random bytes (the DOS's RAM above)

struct Job {
    uint32_t dst;  int16_t dstep, drow;
    uint32_t src;  int32_t sstep, srow;                 // 16.8 (signed)
    uint16_t width, height;
    uint8_t value, mode;
};

static std::vector<uint8_t> ReadFile(const char* path) {
    std::vector<uint8_t> d;
    if (FILE* f = std::fopen(path, "rb")) {
        int ch;
        while ((ch = std::fgetc(f)) != EOF) d.push_back(uint8_t(ch));
        std::fclose(f);
    }
    return d;
}

static bool Run(Machine& m, const std::string& line) {
    m.Serial().TakeReceived();
    m.Serial().Send(line + "\r");
    std::string got;
    for (int i = 0; i < 600 && got.find("READY.") == std::string::npos; ++i) {
        m.Run(kMs * 10);
        got += m.Serial().TakeReceived();
    }
    return got.find("READY.") != std::string::npos;
}

// Walk a job's bytes as the blitter does: f(destination, source address); false = stop
template <typename F> static bool Walk(const Job& j, F f) {
    uint32_t drow = j.dst, srow = j.src;
    for (int y = 0; y < j.height; ++y) {
        uint32_t d = drow, s = srow;
        for (int x = 0; x < j.width; ++x) {
            if (!f(d & 0x1FFFF, (s >> 8) & 0xFFFF)) return false;
            d += uint32_t(int32_t(j.dstep));
            s += uint32_t(j.sstep);
            s &= 0xFFFFFF;
        }
        drow += uint32_t(int32_t(j.drow));
        srow = (srow + uint32_t(j.srow)) & 0xFFFFFF;
    }
    return true;
}

int main(int argc, char** argv) {
    Machine m(argc, argv);
    m.Reset();
    m.Run(kMs * 1500);                  // (NOT RunUntilReady: with it, the MAZE part below came up with ?SYNTAX ERROR after its reset: open issue, Day 8)
    const std::vector<uint8_t> d = ReadFile("build/test/blit_drive.prg");
    if (d.size() < 3) { std::printf("missing build/test/blit_drive.prg\n"); return 1; }
    for (size_t i = 2; i < d.size(); ++i) m.Poke(uint16_t(0xC000 + i - 2), d[i]);

    std::mt19937 rng(17);
    auto R = [&](int lo, int hi) { return int(std::uniform_int_distribution<int>(lo, hi)(rng)); };
    std::vector<uint8_t> ram(0x10000, 0);
    for (int a = kSrcLo; a <= kSrcHi; ++a) {
        ram[a] = uint8_t(R(0, 9) == 0 ? 0x5A : R(0, 255));   // (0x5A often: the transparent byte below)
        m.Poke(uint16_t(a), ram[a]);
    }
    std::vector<uint8_t> vram(kVramEnd);
    for (uint32_t a = 0; a < kVramEnd; ++a) vram[a] = PeekVram(m, a);

    const int16_t dsteps[] = {1, 1, -1, 160, -160, 320, 2, 7};
    const int32_t ssteps[] = {0x100, 0x100, 0x80, 0x180, 0x55, 0x2A0, -0x100, -0x90, 0, 0x3F};
    auto random_job = [&]() {
        for (;;) {
            Job j{};
            j.mode = uint8_t(R(0, 2));                           // 0 fill, 1 copy, 2 = 3: copy + trans
            if (j.mode == 2) j.mode = 3;
            j.value = uint8_t(j.mode == 3 ? 0x5A : R(0, 255));
            j.width = uint16_t(R(1, 40));
            j.height = uint16_t(R(1, 10));
            if (R(0, 15) == 0) { j.width = uint16_t(R(100, 300)); j.height = uint16_t(R(20, 60)); }
            j.dstep = dsteps[R(0, 7)];
            j.drow = int16_t(R(0, 3) == 0 ? R(-400, 400) : (j.dstep == 1 ? 160 : (j.dstep == 160 ? 1 : 320)));
            j.dst = uint32_t(R(kVramLo, kVramEnd - 1));
            j.sstep = ssteps[R(0, 9)];
            j.srow = R(0, 2) == 0 ? R(-0x8000, 0x8000) : int32_t(R(1, 2)) * 0x4000;
            j.src = uint32_t(R(kSrcLo, kSrcHi)) << 8 | uint32_t(R(0, 255));
            const bool inside = Walk(j, [&](uint32_t dd, uint32_t ss) {
                return dd >= kVramLo && dd < kVramEnd && (j.mode == 0 || (ss >= kSrcLo && ss <= kSrcHi));
            });
            // (the destination must not wrap round 17 bits: the model would too, but keep it plain)
            if (inside) return j;
        }
    };

    std::printf("The blitter at $D800\n");
    for (int pass = 0; pass < 2; ++pass) {
        const bool stress = pass == 1;
        m.SetVramStress(stress);
        int jobs = 0, fills = 0, copies = 0, trans = 0;
        long bytes = 0;
        bool all_ok = true;
        for (int batch = 0; batch < 3; ++batch) {
            const int n = 150;
            uint16_t at = 0xC100;
            Job last{};
            for (int k = 0; k < n; ++k) {
                const Job j = random_job();
                last = j;
                const uint8_t rec[22] = {
                    uint8_t(j.dst), uint8_t(j.dst >> 8), uint8_t(j.dst >> 16),
                    uint8_t(j.dstep), uint8_t(uint16_t(j.dstep) >> 8), uint8_t(j.drow), uint8_t(uint16_t(j.drow) >> 8),
                    uint8_t(j.src), uint8_t(j.src >> 8), uint8_t(j.src >> 16),
                    uint8_t(j.sstep), uint8_t(j.sstep >> 8), uint8_t(j.sstep >> 16),
                    uint8_t(j.srow), uint8_t(j.srow >> 8), uint8_t(j.srow >> 16),
                    uint8_t(j.width), uint8_t(j.width >> 8), uint8_t(j.height), uint8_t(j.height >> 8),
                    j.value, j.mode};
                for (uint8_t v : rec) m.Poke(at++, v);
                // the model
                Walk(j, [&](uint32_t dd, uint32_t ss) {
                    const uint8_t b = (j.mode & 1) ? ram[ss] : j.value;
                    if (!((j.mode & 2) && b == j.value)) vram[dd] = b;
                    ++bytes;
                    return true;
                });
                ++jobs;
                (j.mode == 0 ? fills : (j.mode == 1 ? copies : trans))++;
            }
            m.Poke(0xC0FE, uint8_t(n));
            if (!Run(m, "SYS 49152")) { Check(false, "the driver runs"); all_ok = false; break; }
            int bad = 0;
            for (uint32_t a = kVramLo; a < kVramEnd; ++a) {
                const uint8_t got = PeekVram(m, a);
                if (got != vram[a] && ++bad <= 5)
                    std::printf("    batch %d: video $%05X = %02X, want %02X\n", batch, a, got, vram[a]);
            }
            if (bad) all_ok = false;
            int changed = 0;                                 // (nothing else may write the source data)
            for (int a = kSrcLo; a <= kSrcHi; ++a) changed += m.Peek(uint16_t(a)) != ram[a];
            if (changed) { all_ok = false; std::printf("    batch %d: %d source bytes changed\n", batch, changed); }
            // the registers read back as the last job wrote them (GO: idle, nothing waiting)
            const uint8_t want_regs[23] = {
                uint8_t(last.dst), uint8_t(last.dst >> 8), uint8_t((last.dst >> 16) & 1),
                uint8_t(last.dstep), uint8_t(uint16_t(last.dstep) >> 8), uint8_t(last.drow), uint8_t(uint16_t(last.drow) >> 8),
                uint8_t(last.src), uint8_t(last.src >> 8), uint8_t(last.src >> 16),
                uint8_t(last.sstep), uint8_t(last.sstep >> 8), uint8_t(last.sstep >> 16),
                uint8_t(last.srow), uint8_t(last.srow >> 8), uint8_t(last.srow >> 16),
                uint8_t(last.width), uint8_t(last.width >> 8), uint8_t(last.height), uint8_t(last.height >> 8),
                last.value, last.mode, 0};
            int rb = 0;
            for (int r = 0; r < 23; ++r) rb += m.Peek(uint16_t(0xC0E0 + r)) != want_regs[r];
            if (rb) { all_ok = false; std::printf("    batch %d: %d registers read back wrong\n", batch, rb); }
        }
        Check(all_ok, std::string(stress ? "slow, busy video memory: " : "instant video memory: ") +
                          std::to_string(jobs) + " jobs (" + std::to_string(fills) + " fills, " +
                          std::to_string(copies) + " copies, " + std::to_string(trans) + " transparent), " +
                          std::to_string(bytes) + " bytes: video memory exactly as the model's, registers read back");
    }

    // ---- MAZE3D and MAZE3DB: the same first picture --------------------------------
    std::printf("MAZE3D (the CPU draws) and MAZE3DB (the blitter draws)\n");
    m.SetVramStress(false);
    std::vector<uint8_t> pictures[2];
    uint64_t frame_clocks[2] = {0, 0};
    const char* names[2] = {"maze3d", "maze3db"};
    for (int v = 0; v < 2; ++v) {
        const std::string base = std::string("build/demos/") + names[v];
        const std::vector<uint8_t> prg = ReadFile((base + ".prg").c_str());
        std::map<std::string, uint16_t> lbl;              // its labels (ld65 -Ln)
        if (FILE* f = std::fopen((base + ".lbl").c_str(), "r")) {
            char name[128];
            unsigned addr;
            while (std::fscanf(f, "al %x .%127s\n", &addr, name) == 2) lbl[name] = uint16_t(addr);
            std::fclose(f);
        }
        if (prg.size() < 3 || !lbl.count("rays") || !lbl.count("flip")) {
            Check(false, "load " + base + ".prg and its labels");
            continue;
        }
        m.Reset();
        m.RunUntilReady();                  // (until BASIC says READY.)
        const uint16_t load = uint16_t(prg[0] | prg[1] << 8);
        for (size_t i = 2; i < prg.size(); ++i) m.Poke(uint16_t(load + i - 2), prg[i]);
        m.Serial().Send("SYS " + std::to_string(load) + "\r");
        StopConditions at_rays, at_flip;
        at_rays.breakpoints = {lbl["rays"]};
        at_flip.breakpoints = {lbl["flip"]};
        const StopEvent e1 = m.RunWithStops(kMs * 3000, at_rays);
        const uint64_t t0 = m.Cycles();
        const StopEvent e2 = m.RunWithStops(kMs * 1000, at_flip);
        frame_clocks[v] = m.Cycles() - t0;
        if (e1.kind != StopEvent::Breakpoint || e2.kind != StopEvent::Breakpoint) {
            std::printf("    %s: stopped %s / %s; the serial port said [%s]; PC $%04X\n", names[v], e1.Describe().c_str(),
                        e2.Describe().c_str(), m.Serial().TakeReceived().substr(0, 120).c_str(), m.InstrPc());
            for (const auto& h : m.History(6)) std::printf("      $%04X\n", h.pc);
            Check(false, std::string(names[v]) + ": reaches its first picture");
            continue;
        }
        for (uint32_t a = 0x08E00; a < 0x08E00 + 160 * 176; ++a) pictures[v].push_back(PeekVram(m, a));
    }
    if (!pictures[0].empty() && !pictures[1].empty()) {
        int diff = 0;
        for (size_t i = 0; i < pictures[0].size(); ++i) diff += pictures[0][i] != pictures[1][i];
        Check(diff == 0, "the first picture (320 x 176): identical" +
                             (diff ? " (" + std::to_string(diff) + " bytes differ)" : std::string()));
        char line[160];
        std::snprintf(line, sizeof line, "the first picture takes %.2f ms (the CPU draws) vs %.2f ms (the blitter): %.1fx",
                      frame_clocks[0] / 25175.0, frame_clocks[1] / 25175.0, double(frame_clocks[0]) / frame_clocks[1]);
        Check(frame_clocks[1] < frame_clocks[0], line);
    }

    std::printf(g_failures ? "FAILED: %d\n" : "All blitter checks passed.\n", g_failures);
    return g_failures ? 1 : 0;
}
