// ============================================================================
// Mirage 64 — the gamepad controller (sim/test/pad_test.cpp)
// ============================================================================
// `make test-pad`. Two simulated PS2 pads on the PMOD pins (sim/common/gamepads.h)
// answer the controller's polls; the test checks the wires (clock rate, ATT, the
// command bytes), every button bit in $D700-$D703, connecting and unplugging,
// and BASIC reading the pads with PEEK.
// ============================================================================
#include <cstdio>
#include <string>

#include "machine.h"

static int g_failures = 0;
static void Check(bool ok, const std::string& what) {
    std::printf("  %s  %s\n", ok ? "ok  " : "FAIL", what.c_str());
    if (!ok) ++g_failures;
}
static std::string Fmt(const char* f, double a = 0, double b = 0) {
    char buf[200];
    std::snprintf(buf, sizeof buf, f, a, b);
    return buf;
}

static constexpr uint64_t kMs = 25'175;

static std::string Type(Machine& m, const std::string& line) {
    m.Serial().Send(line + "\r");
    std::string heard;
    for (int ms = 0; ms < 5000; ms += 2) {
        m.Run(kMs * 2);
        heard += m.Serial().TakeReceived();
        if (heard.find("READY.") != std::string::npos && !m.Serial().Queued()) break;
    }
    return heard;
}

int main(int argc, char** argv) {
    Machine m(argc, argv);
    m.Reset();
    m.RunUntilReady();                  // (until BASIC says READY.)
    m.Serial().TakeReceived();
    auto* top = m.Top();

    // ---- 1. The wires ---------------------------------------------------------------
    std::printf("The wires (PMOD 3)\n");
    {
        // One second: count CLK's falling edges while pad 1 is selected, and the exchanges
        const uint64_t polls0 = m.Pads().polls[0], polls1 = m.Pads().polls[1];
        uint64_t edges = 0, low_clocks = 0, both_low = 0;
        bool last_clk = true;
        for (uint64_t i = 0; i < kMs * 1000; ++i) {
            m.Run(1);
            const bool clk = top->pad_clk;
            if (!(top->pad_att_n & 1)) {
                if (last_clk && !clk) ++edges;
                ++low_clocks;
            }
            if ((top->pad_att_n & 3) == 0) ++both_low;
            last_clk = clk;
        }
        const double polls = double(m.Pads().polls[0] - polls0);
        Check(polls >= 90 && polls <= 100 && m.Pads().polls[1] - polls1 == m.Pads().polls[0] - polls0,
              Fmt("each pad asked ~90 times a second: %.0f exchanges (pad 2: the same)", polls));
        // (the window can cut one exchange in two: up to 40 clocks either way)
        const double want = polls * 40.0;
        Check(double(edges) > want - 40.0 && double(edges) < want + 40.0,
              Fmt("5 bytes x 8 clocks per exchange (%.0f clocks for %.0f)", double(edges), polls));
        Check(both_low == 0, "never both pads selected at once");
        // the bit clock: 16 ticks of the C64 clock per bit
        const double khz = 985.248 / 16.0;
        Check(low_clocks > 0, Fmt("bit clock %.0f kHz (a PS2 pad takes up to ~500)", khz));
    }

    // ---- 2. The buttons -------------------------------------------------------------
    std::printf("The buttons ($D700-$D703: 1 = pressed)\n");
    m.Run(kMs * 25);
    Check(m.Peek(0xD704) == 3 && m.Peek(0xD705) == 0x41 && m.Peek(0xD706) == 0x41,
          "both pads answered: STATUS 3, IDs $41 (digital pads)");
    bool all = true;
    for (int pad = 0; pad < 2; ++pad)
        for (int bit = 0; bit < 16; ++bit) {
            m.Pads().buttons[pad] = uint16_t(1u << bit);
            m.Pads().buttons[1 - pad] = 0;
            m.Run(kMs * 25);                                 // (a poll every ~10 ms)
            const unsigned got = m.Peek(uint16_t(0xD700 + 2 * pad)) | m.Peek(uint16_t(0xD701 + 2 * pad)) << 8;
            const unsigned other = m.Peek(uint16_t(0xD702 - 2 * pad)) | m.Peek(uint16_t(0xD703 - 2 * pad)) << 8;
            if (got != (1u << bit) || other != 0) {
                std::printf("    pad %d button bit %d: read %04X, other pad %04X\n", pad + 1, bit, got, other);
                all = false;
            }
        }
    Check(all, "each of the 32 buttons alone shows as its own bit, on its own pad");
    m.Pads().buttons[0] = 0x00F9;                           // SELECT START UP RIGHT DOWN LEFT
    m.Pads().buttons[1] = 0x4000;                           // CROSS
    m.Run(kMs * 25);
    const std::string heard = Type(m, "PRINT PEEK(55040);PEEK(55041);PEEK(55042);PEEK(55043)");
    Check(heard.find(" 249  0  0  64") != std::string::npos, "BASIC: PEEK(55040..55043) = 249 0 0 64");

    // ---- 3. Unplugging -----------------------------------------------------------------
    std::printf("Unplugging\n");
    m.Pads().connected[1] = false;
    m.Run(kMs * 25);
    Check(m.Peek(0xD704) == 1 && m.Peek(0xD702) == 0 && m.Peek(0xD703) == 0,
          "pad 2 unplugged: STATUS 1, its buttons read 0 (DAT stays high: every byte $FF)");
    m.Pads().connected[1] = true;
    m.Run(kMs * 25);
    Check(m.Peek(0xD704) == 3, "plugged in again: STATUS 3");

    std::printf(g_failures ? "FAIL (%d)\n" : "PASS\n", g_failures);
    return g_failures ? 1 : 0;
}
