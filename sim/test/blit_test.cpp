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
// Stage 2's lines (Bresenham, any direction) and spans (a shape's rows from four
// tables in RAM) are in the same random batches.
//
// Then MAZE3D against MAZE3DB (the blitter draws it): both start their tour at
// the same spot, so their first pictures must be identical, byte for byte; and
// SPIN3DM against SPIN3DB, a wireframe test and a solid one, the same way. And
// how long each takes for that first picture.
// ============================================================================
#include <algorithm>
#include <cstdio>
#include <cstdlib>
#include <map>
#include <set>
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
    uint8_t value, mode;                                // mode bits 3-2: 0 RECT, 1 LINE, 2 SPANS
    uint16_t err, emin, emaj;                           // LINE
    uint8_t srcb;                                       // bit 16 of a video memory source (mode bit 4)
    uint8_t srfrac, srstride;                           // RECT: the rows' fraction, the row length
};
static int Op(const Job& j) { return (j.mode >> 2) & 3; }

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

// Walk a job's bytes as the blitter does: f(destination, source address, or -1: VALUE);
// false = stop. SPANS read their tables from `ram`.
template <typename F> static bool Walk(const Job& j, const std::vector<uint8_t>& ram, F f) {
    if (Op(j) == 1) {                                   // LINE
        uint32_t d = j.dst;
        uint16_t e = j.err;
        for (int i = 0; i < j.width; ++i) {
            if (!f(d & 0x1FFFF, -1)) return false;
            const uint16_t es = uint16_t(e - j.emin);
            const bool side = es & 0x8000;
            e = side ? uint16_t(es + j.emaj) : es;
            d += uint32_t(int32_t(j.dstep)) + (side ? uint32_t(int32_t(j.drow)) : 0);
        }
        return true;
    }
    if (Op(j) == 2) {                                   // SPANS
        const uint32_t t = (j.src >> 8) & 0xFFFF;
        uint32_t row = j.dst;
        for (int y = 0; y < j.height; ++y) {
            const uint32_t a = (t + uint32_t(y)) & 0xFFFF;
            const uint16_t left = uint16_t(ram[a] | ram[(a + 256) & 0xFFFF] << 8);
            const uint16_t right = uint16_t(ram[(a + 512) & 0xFFFF] | ram[(a + 768) & 0xFFFF] << 8);
            const uint16_t w1 = uint16_t(right - left);
            if (!(w1 & 0x8000)) {
                uint32_t d = row + left;
                for (int x = 0; x <= w1; ++x) {
                    if (!f(d & 0x1FFFF, -1)) return false;
                    d += uint32_t(int32_t(j.dstep));
                }
            }
            row += uint32_t(int32_t(j.drow));
        }
        return true;
    }
    // RECT: the source is 17.8 (25 bits; main RAM uses 16 of the address bits)
    const uint32_t smask = 0x1FFFFFF, amask = (j.mode & 0x10) ? 0x1FFFF : 0xFFFF;
    uint32_t drow = j.dst, srow = (uint32_t(j.srcb & 1) << 24 | j.src) & smask;
    unsigned racc = 0;
    for (int y = 0; y < j.height; ++y) {
        uint32_t d = drow, s = srow;
        for (int x = 0; x < j.width; ++x) {
            if (!f(d & 0x1FFFF, (j.mode & 1) ? int((s >> 8) & amask) : -1)) return false;
            d += uint32_t(int32_t(j.dstep));
            s = (s + uint32_t(j.sstep)) & smask;        // (sstep: a signed 24-bit number)
        }
        drow += uint32_t(int32_t(j.drow));
        racc += j.srfrac;                               // past a whole row: one row length more
        srow = (srow + uint32_t(j.srow) + (racc >= 256 ? uint32_t(j.srstride) << 8 : 0)) & smask;
        racc &= 255;
    }
    return true;
}

int main(int argc, char** argv) {
    // --part N: one part only (make test runs them side by side): 1 random jobs, instant
    // memory; 2 the same, STRESS; 3 MAZE3D/MAZE3DB; 4 SPIN3DM/SPIN3DB; 5 ARENA. None: all.
    int part = 0;
    for (int i = 1; i + 1 < argc; ++i) if (std::string(argv[i]) == "--part") part = std::atoi(argv[i + 1]);
    Machine m(argc, argv);
    m.Reset();
    m.RunUntilReady();                  // (until BASIC says READY.)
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
    // SPANS tables: written into the source data, each job of a batch its own rows (a later
    // job's tables must not change an earlier one's: the model reads them after the batch)
    // in 6 blocks of 4 pages from $8000: block b, rows from tab_next
    int tab_block = 0, tab_next = 0;
    auto inside = [&](const Job& j) {
        const bool srcv = (j.mode & 0x10) && Op(j) == 0 && (j.mode & 1);
        std::set<uint32_t> dsts, srcs;
        const bool ok = Walk(j, ram, [&](uint32_t dd, int ss) {
            if (!(dd >= kVramLo && dd < kVramEnd)) return false;
            if (!dsts.insert(dd).second && Op(j) == 0 && (j.mode & 0x20)) return false;   // (TRANS4: each byte once)
            if (ss >= 0) {
                if (srcv) {
                    if (!(uint32_t(ss) >= kVramLo && uint32_t(ss) < kVramEnd)) return false;
                    srcs.insert(uint32_t(ss));
                } else if (!(ss >= kSrcLo && ss <= kSrcHi)) return false;
            }
            return true;
        });
        if (!ok) return false;
        for (uint32_t a : srcs) if (dsts.count(a)) return false;   // (no overlap inside a job)
        return true;
    };
    auto random_job = [&]() {
        for (;;) {
            Job j{};
            const int kind = R(0, 9);                            // 0-5 RECT, 6-7 LINE, 8-9 SPANS
            if (kind <= 5) {
                j.mode = uint8_t(R(0, 2));                       // 0 fill, 1 copy, 2 = 3: copy + trans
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
                if (j.mode & 1) {                                // stage 3: copies from video memory,
                    if (R(0, 1)) {                               //   4-bit see-through, swapped pixels
                        const uint32_t va = uint32_t(R(kVramLo, kVramEnd - 1));
                        j.mode |= 0x10;
                        j.srcb = uint8_t(va >> 16);
                        j.src = (va & 0xFFFF) << 8 | uint32_t(R(0, 255));
                    }
                    if (R(0, 2) == 0) { j.mode = uint8_t((j.mode & ~2) | 0x20); j.value = uint8_t(R(0, 255)); }
                    if (R(0, 2) == 0) j.mode |= 0x40;
                }
                if (R(0, 1)) { j.srfrac = uint8_t(R(0, 255)); j.srstride = uint8_t(R(0, 64)); }
            } else if (kind <= 7) {                              // a line: flat or steep, any direction
                j.mode = 1 << 2;
                j.value = uint8_t(R(0, 255));
                const bool steep = R(0, 1);
                const int16_t along = int16_t(R(0, 1) ? 1 : -1), side = int16_t(R(0, 1) ? 320 : -320);
                j.dstep = steep ? side : along;
                j.drow = steep ? along : side;
                j.emaj = uint16_t(R(0, 300));
                j.emin = uint16_t(R(0, j.emaj));
                j.err = uint16_t(j.emaj / 2);
                j.width = uint16_t(j.emaj + 1);
                j.height = 1;
                j.dst = uint32_t(R(kVramLo, kVramEnd - 1));
            } else {                                             // spans: tables in RAM
                j.mode = 2 << 2;
                j.value = uint8_t(R(0, 255));
                j.sstep = ssteps[R(0, 9)];                       // (ignored by SPANS: must not matter)
                j.srow = R(-0x8000, 0x8000);
                j.height = uint16_t(R(1, 40));
                j.dstep = 1;
                j.drow = int16_t(R(0, 2) ? 320 : (R(0, 1) ? 160 : -320));
                if (tab_next + j.height > 256) { ++tab_block; tab_next = 0; }
                if (tab_block >= 6) continue;                    // (the batch's table room is used up)
                const uint16_t t = uint16_t(0x8000 + tab_block * 0x400 + tab_next);
                tab_next += j.height;
                j.src = uint32_t(t) << 8;
                for (int y = 0; y < j.height; ++y) {
                    const int left = R(0, 280), right = left + R(-6, 120);   // (some rows empty)
                    const uint8_t v[4] = {uint8_t(left), uint8_t(left >> 8), uint8_t(right), uint8_t(uint16_t(right) >> 8)};
                    for (int k = 0; k < 4; ++k) {
                        ram[t + y + 256 * k] = v[k];
                        m.Poke(uint16_t(t + y + 256 * k), v[k]);
                    }
                }
                j.dst = uint32_t(R(kVramLo, kVramEnd - 1));
                j.width = 1;
            }
            if (inside(j)) return j;
        }
    };

    std::printf("The blitter at $D800\n");
    for (int pass = 0; pass < 2; ++pass) {
        if (part != 0 && part != pass + 1) continue;
        const bool stress = pass == 1;
        m.SetVramStress(stress);
        int jobs = 0, fills = 0, copies = 0, trans = 0, lines = 0, spans = 0, vsrc = 0, t4 = 0, sw4 = 0;
        long bytes = 0;
        bool all_ok = true;
        for (int batch = 0; batch < 3; ++batch) {
            const int n = 110;                            // (32 bytes each: $C100-$CEBF)
            uint16_t at = 0xC100;
            tab_block = 0;
            tab_next = 0;
            std::vector<Job> batch_jobs;
            for (int k = 0; k < n; ++k) {
                const Job j = random_job();
                batch_jobs.push_back(j);
                const uint8_t rec[32] = {
                    uint8_t(j.dst), uint8_t(j.dst >> 8), uint8_t(j.dst >> 16),
                    uint8_t(j.dstep), uint8_t(uint16_t(j.dstep) >> 8), uint8_t(j.drow), uint8_t(uint16_t(j.drow) >> 8),
                    uint8_t(j.src), uint8_t(j.src >> 8), uint8_t(j.src >> 16),
                    uint8_t(j.sstep), uint8_t(j.sstep >> 8), uint8_t(j.sstep >> 16),
                    uint8_t(j.srow), uint8_t(j.srow >> 8), uint8_t(j.srow >> 16),
                    uint8_t(j.width), uint8_t(j.width >> 8), uint8_t(j.height), uint8_t(j.height >> 8),
                    j.value, j.mode, 0,
                    uint8_t(j.err), uint8_t(j.err >> 8), uint8_t(j.emin), uint8_t(j.emin >> 8), uint8_t(j.emaj), uint8_t(j.emaj >> 8),
                    j.srcb, j.srfrac, j.srstride};
                for (uint8_t v : rec) m.Poke(at++, v);
                ++jobs;
                if (Op(j) == 0 && (j.mode & 1)) { vsrc += !!(j.mode & 0x10); t4 += !!(j.mode & 0x20); sw4 += !!(j.mode & 0x40); }
                if (Op(j) == 1) ++lines;
                else if (Op(j) == 2) ++spans;
                else (j.mode == 0 ? fills : (j.mode == 1 ? copies : trans))++;
            }
            // the model, with RAM as the blitter will see it (all of the batch's tables written)
            for (const Job& j : batch_jobs) {
                const bool rect_copy = Op(j) == 0 && (j.mode & 1);
                Walk(j, ram, [&](uint32_t dd, int ss) {
                    uint8_t b = ss < 0 ? j.value : (rect_copy && (j.mode & 0x10)) ? vram[size_t(ss)] : ram[size_t(ss)];
                    if (rect_copy && (j.mode & 0x40)) b = uint8_t(b << 4 | b >> 4);
                    ++bytes;
                    if (rect_copy && (j.mode & 2) && b == j.value) return true;
                    if (rect_copy && (j.mode & 0x20)) {
                        const bool hi = (b >> 4) == (j.value & 15), lo = (b & 15) == (j.value & 15);
                        if (hi && lo) return true;
                        b = uint8_t((hi ? vram[dd] & 0xF0 : b & 0xF0) | (lo ? vram[dd] & 0x0F : b & 0x0F));
                    }
                    vram[dd] = b;
                    return true;
                });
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
            const Job& last = batch_jobs.back();
            const uint8_t want_regs[32] = {
                uint8_t(last.dst), uint8_t(last.dst >> 8), uint8_t((last.dst >> 16) & 1),
                uint8_t(last.dstep), uint8_t(uint16_t(last.dstep) >> 8), uint8_t(last.drow), uint8_t(uint16_t(last.drow) >> 8),
                uint8_t(last.src), uint8_t(last.src >> 8), uint8_t(last.src >> 16),
                uint8_t(last.sstep), uint8_t(last.sstep >> 8), uint8_t(last.sstep >> 16),
                uint8_t(last.srow), uint8_t(last.srow >> 8), uint8_t(last.srow >> 16),
                uint8_t(last.width), uint8_t(last.width >> 8), uint8_t(last.height), uint8_t(last.height >> 8),
                last.value, uint8_t(last.mode & 0x7F), 0,
                uint8_t(last.err), uint8_t(last.err >> 8), uint8_t(last.emin), uint8_t(last.emin >> 8),
                uint8_t(last.emaj), uint8_t(last.emaj >> 8), uint8_t(last.srcb & 1), last.srfrac, last.srstride};
            int rb = 0;
            for (int r = 0; r < 32; ++r) rb += m.Peek(uint16_t(0xC0C0 + r)) != want_regs[r];
            if (rb) { all_ok = false; std::printf("    batch %d: %d registers read back wrong\n", batch, rb); }
        }
        Check(all_ok, std::string(stress ? "slow, busy video memory: " : "instant video memory: ") +
                          std::to_string(jobs) + " jobs (" + std::to_string(fills) + " fills, " +
                          std::to_string(copies) + " copies, " + std::to_string(trans) + " transparent, " +
                          std::to_string(lines) + " lines, " + std::to_string(spans) + " spans; " + std::to_string(vsrc) +
                          " from video memory, " + std::to_string(t4) + " 4-bit see-through, " + std::to_string(sw4) + " swapped), " +
                          std::to_string(bytes) + " bytes: video memory exactly as the model's, registers read back");
    }

    if (part == 0 || part == 3) {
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

    }   // (part 3)

    if (part == 0 || part == 4) {
    // ---- SPIN3DM and SPIN3DB: the same first picture, wireframe and solid -------------
    // (both multiply on the math unit; SPIN3DB's lines, faces and wiped boxes are blitter jobs)
    std::printf("SPIN3DM (the CPU draws) and SPIN3DB (the blitter draws)\n");
    for (const int sc : {1, 6}) {                       // 8 wire objects; 5 solid ones
        std::vector<uint8_t> pics[2];
        uint64_t clocks[2] = {0, 0};
        const char* names3[2] = {"spin3dm", "spin3db"};
        bool ran = true;
        for (int v = 0; v < 2; ++v) {
            const std::string base = std::string("build/demos/") + names3[v];
            const std::vector<uint8_t> prg = ReadFile((base + ".prg").c_str());
            std::map<std::string, uint16_t> lbl;
            if (FILE* f = std::fopen((base + ".lbl").c_str(), "r")) {
                char name[128];
                unsigned addr;
                while (std::fscanf(f, "al %x .%127s\n", &addr, name) == 2) lbl[name] = uint16_t(addr);
                std::fclose(f);
            }
            if (prg.size() < 3 || !lbl.count("scene_start") || !lbl.count("frame") || !lbl.count("flip")) {
                Check(false, "load " + base + ".prg and its labels");
                ran = false;
                continue;
            }
            m.Reset();
            m.RunUntilReady();
            const uint16_t load = uint16_t(prg[0] | prg[1] << 8);
            for (size_t i = 2; i < prg.size(); ++i) m.Poke(uint16_t(load + i - 2), prg[i]);
            m.Serial().Send("SYS " + std::to_string(load) + "\r");
            StopConditions at_scene, at_frame, at_flip;
            at_scene.breakpoints = {lbl["scene_start"]};
            at_frame.breakpoints = {lbl["frame"]};
            at_flip.breakpoints = {lbl["flip"]};
            const StopEvent e0 = m.RunWithStops(kMs * 3000, at_scene);
            m.Poke(0x20, uint8_t(sc));                  // (zero page `scene`: start with this test)
            const StopEvent e1 = m.RunWithStops(kMs * 1000, at_frame);
            const uint64_t t0 = m.Cycles();
            const StopEvent e2 = m.RunWithStops(kMs * 1000, at_flip);
            clocks[v] = m.Cycles() - t0;
            if (e0.kind != StopEvent::Breakpoint || e1.kind != StopEvent::Breakpoint || e2.kind != StopEvent::Breakpoint) {
                Check(false, std::string(names3[v]) + ": reaches its first picture");
                ran = false;
                continue;
            }
            for (uint32_t a = 0x02000; a < 0x02000 + 2 * 56320; ++a) pics[v].push_back(PeekVram(m, a));
        }
        if (!ran) continue;
        int diff = 0;
        for (size_t i = 0; i < pics[0].size(); ++i) {
            if (pics[0][i] != pics[1][i] && ++diff <= 6)
                std::printf("    $%05zX (row %zu, x %zu): %02X vs %02X\n", 0x02000 + i, (i % 56320) / 320, i % 320,
                            pics[0][i], pics[1][i]);
        }
        if (diff && std::getenv("SPIN_DUMP"))
            for (int v = 0; v < 2; ++v)
                if (FILE* f = std::fopen((std::string(std::getenv("SPIN_DUMP")) + std::to_string(v)).c_str(), "wb")) {
                    std::fwrite(pics[v].data(), 1, pics[v].size(), f);
                    std::fclose(f);
                }
        if (diff) {                                      // (where: the differing area's box per picture)
            for (int pic = 0; pic < 2; ++pic) {
                int x0 = 999, x1 = -1, y0 = 999, y1 = -1, n = 0;
                for (size_t i = 0; i < 56320; ++i) {
                    const size_t k = size_t(pic) * 56320 + i;
                    if (pics[0][k] == pics[1][k]) continue;
                    const int x = int(i % 320), y = int(i / 320);
                    x0 = std::min(x0, x); x1 = std::max(x1, x); y0 = std::min(y0, y); y1 = std::max(y1, y); ++n;
                }
                if (n) std::printf("    picture %d: %d bytes in x %d..%d, rows %d..%d\n", pic, n, x0, x1, y0, y1);
            }
        }
        char line[200];
        std::snprintf(line, sizeof line, "test %d (%s): both pictures identical%s; the first takes %.2f ms vs %.2f ms (%.1fx)", sc + 1,
                      sc < 5 ? "wireframe" : "solid", diff ? (" (" + std::to_string(diff) + " bytes differ)").c_str() : "",
                      clocks[0] / 25175.0, clocks[1] / 25175.0, double(clocks[0]) / double(clocks[1]));
        Check(diff == 0, line);
    }

    }   // (part 4)

    // ---- ARENA: the stage 3 mini game runs (its picture is random: it must keep drawing) --
    if (part == 0 || part == 5) {
    std::printf("ARENA (4-bit BOBs from video memory: see-through, mirrored, stretched)\n");
        const std::vector<uint8_t> prg = ReadFile("build/demos/arena.prg");
        if (prg.size() < 3) {
            Check(false, "load build/demos/arena.prg");
        } else {
            m.Reset();
            m.RunUntilReady();
            for (size_t i = 2; i < prg.size(); ++i) m.Poke(uint16_t(0x1000 + i - 2), prg[i]);
            m.Serial().Send("SYS 4096\r");
            m.Run(kMs * 800);
            const uint8_t f0 = m.Peek(0x35);                    // (zero page `frames`: pictures this second)
            m.Run(kMs * 300);
            const uint8_t f1 = m.Peek(0x35);
            // the picture on the screen (layer 0's TILEBASE): the player's color (7) and the creatures' (9)?
            const uint32_t shown = uint32_t(m.Root()->system_top__DOT__video__DOT__l_tilebase[0]) << 9;
            int player = 0, creatures = 0;
            for (uint32_t a = shown; a < shown + 160 * 176; ++a) {
                const uint8_t b = PeekVram(m, a);
                player += (b >> 4) == 7 || (b & 15) == 7;
                creatures += (b >> 4) == 9 || (b & 15) == 9;
            }
            const std::string said = m.Serial().TakeReceived();
            Check(said.find("ARENA: THE BLITTER DRAWS") != std::string::npos && f1 != f0 && player > 20 && creatures > 300,
                  "it runs: pictures keep coming (" + std::to_string(f0) + " -> " + std::to_string(f1) + " this second), the player (" +
                      std::to_string(player) + " pixels) and the creatures (" + std::to_string(creatures) + ") on the screen");
        }
    }

    std::printf(g_failures ? "FAILED: %d\n" : "All blitter checks passed.\n", g_failures);
    return g_failures ? 1 : 0;
}
