// ============================================================================
// Mirage 64 — the math unit at $D300 against C++ arithmetic (sim/test/math_test.cpp)
// ============================================================================
// `make test-math`. A 6502 driver (sim/test/math_drive.s) runs 500 random
// multiplications and divisions, signed and unsigned, with the awkward cases on
// purpose (0, 1, -1, -32768, $FFFF, divide by zero, quotients too big for 16
// bits), reading each result right after starting it (so the CPU must be made to
// wait). Every result and STATUS is compared with C++; at full speed (25 MHz) and
// at the slowest (3 MHz, where the unit is done before the CPU asks).
// ============================================================================
#include <cstdio>
#include <cstdlib>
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

struct Op { int mode; uint16_t a, ah, b; };
struct Want { uint32_t result; bool fail; bool check_r; };

static Want Expect(const Op& o) {
    const bool div = o.mode & 1, sgn = o.mode & 2;
    if (!div) {
        if (sgn) return {uint32_t(int32_t(int16_t(o.a)) * int32_t(int16_t(o.b))), false, true};
        return {uint32_t(o.a) * uint32_t(o.b), false, true};
    }
    const uint32_t dvd = uint32_t(o.ah) << 16 | o.a;
    if (!sgn) {
        if (o.b == 0 || (dvd >> 16) >= o.b) return {0xFFFF, true, false};
        return {(dvd % o.b) << 16 | (dvd / o.b), false, true};
    }
    const int64_t sd = int32_t(dvd), sb = int16_t(o.b);
    const uint64_t ad = uint64_t(sd < 0 ? -sd : sd), ab = uint64_t(sb < 0 ? -sb : sb);
    if (ab == 0 || (ad >> 16) >= ab) return {0xFFFF, true, false};
    const int64_t q = sd / sb, r = sd % sb;
    if (q > 32767 || q < -32768) return {0xFFFF, true, false};
    return {uint32_t(uint16_t(r)) << 16 | uint16_t(q), false, true};
}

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
    for (int i = 0; i < 300 && got.find("READY.") == std::string::npos; ++i) {
        m.Run(kMs * 10);
        got += m.Serial().TakeReceived();
    }
    return got.find("READY.") != std::string::npos;
}

int main(int argc, char** argv) {
    Machine m(argc, argv);
    m.Reset();
    m.RunUntilReady();                  // (until BASIC says READY.)
    const std::vector<uint8_t> d = ReadFile("build/test/math_drive.prg");
    if (d.size() < 3) { std::printf("missing build/test/math_drive.prg\n"); return 1; }
    for (size_t i = 2; i < d.size(); ++i) m.Poke(uint16_t(0xC000 + i - 2), d[i]);

    std::mt19937 rng(16);
    auto R = [&](int lo, int hi) { return int(std::uniform_int_distribution<int>(lo, hi)(rng)); };
    const uint16_t edge[] = {0, 1, 2, 0x7FFF, 0x8000, 0x8001, 0xFFFF, 0xFFFE, 0x00FF, 0x0100};
    auto val = [&]() { return R(0, 3) == 0 ? edge[R(0, 9)] : uint16_t(R(0, 0xFFFF)); };
    std::vector<Op> ops;
    std::vector<uint32_t> mac_sum(500, 0);           // (a running sum, for multiply-accumulate)
    for (int i = 0; i < 400; ++i) {
        Op o{R(0, 3), val(), val(), val()};
        if ((o.mode & 1) && R(0, 2)) o.ah = uint16_t(R(0, 1) ? R(0, 0x00FF) : 0xFFFF - R(0, 0x00FF));  // mostly divides that fit
        ops.push_back(o);
    }
    // 100 multiply-accumulates: sums of 3 to 6 products (signed or not), MODE written once
    while (ops.size() < 500) {
        const int n = R(3, 6), sg = R(0, 1) ? 2 : 0;
        for (int k = 0; k < n && ops.size() < 500; ++k)
            ops.push_back(Op{(k ? 0x80 : 0) | 4 | sg, val(), 0, val()});
    }
    uint16_t at = 0xC100;
    for (const Op& o : ops) {
        const uint8_t rec[7] = {uint8_t(o.mode), uint8_t(o.a), uint8_t(o.a >> 8), uint8_t(o.ah), uint8_t(o.ah >> 8),
                                uint8_t(o.b), uint8_t(o.b >> 8)};
        for (uint8_t v : rec) m.Poke(at++, v);
    }
    m.Poke(at, 0xFF);

    std::printf("The math unit at $D300\n");
    for (int speed : {3, 0}) {
        for (int i = 0; i < 5 * 500; ++i) m.Poke(uint16_t(0x4000 + i), 0xAA);
        Check(Run(m, "POKE 54785," + std::to_string(speed) + ":SYS 49152"), "the driver runs (SPEED " +
                                                                               std::to_string(speed) + ")");
        int bad = 0, muls = 0, divs = 0, fails = 0, macs = 0;
        uint32_t sum = 0;
        for (size_t i = 0; i < ops.size(); ++i) {
            Want w = Expect(Op{ops[i].mode & 3, ops[i].a, ops[i].ah, ops[i].b});
            if (ops[i].mode & 4) {                   // accumulate: the sum so far
                sum = (ops[i].mode & 0x80) ? sum + w.result : w.result;
                w.result = sum;
                ++macs;
            }
            const uint16_t p = uint16_t(0x4000 + 5 * i);
            const uint32_t got = uint32_t(m.Peek(p)) | uint32_t(m.Peek(p + 1)) << 8 | uint32_t(m.Peek(p + 2)) << 16 |
                                 uint32_t(m.Peek(p + 3)) << 24;
            const uint8_t st = m.Peek(uint16_t(p + 4));
            const bool gf = st & 0x80;
            const bool ok = (st & 1) == 0 && gf == w.fail &&
                            (w.check_r ? got == w.result : (got & 0xFFFF) == 0xFFFF);
            if (!(ops[i].mode & 4)) (ops[i].mode & 1) ? ++divs : ++muls;
            fails += w.fail;
            if (!ok && ++bad <= 5)
                std::printf("    mode %d  A %04X AH %04X B %04X: got %08X status %02X, want %08X%s\n", ops[i].mode,
                            ops[i].a, ops[i].ah, ops[i].b, got, st, w.result, w.fail ? " (fail)" : "");
        }
        Check(bad == 0, "SPEED " + std::to_string(speed) + ": " + std::to_string(muls) + " multiplies, " +
                            std::to_string(divs) + " divides (" + std::to_string(fails) +
                            " impossible ones flagged), " + std::to_string(macs) +
                            " multiply-accumulates: every result right");
    }

    std::printf(g_failures ? "FAILED: %d\n" : "All math unit checks passed.\n", g_failures);
    return g_failures ? 1 : 0;
}
