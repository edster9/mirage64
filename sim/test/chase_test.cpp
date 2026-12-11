// ============================================================================
// Mirage 64 — CIRCUIT CHASE plays (sim/test/chase_test.cpp)
// ============================================================================
// `make test-chase`. Runs the game (sw/games/chase.s) from a card and plays it
// with the keyboard, the way you would: Enter starts, the arrows steer. Some
// moments are set up by moving the actors in memory (the game's zero page, see
// chase.s): a debug chip turns the glitches green, a green one caught turns
// into eyes (200 points), an active one costs a life, the last dot clears the
// board. ESC: back to BASIC.
// ============================================================================
#include <cstdio>
#include <cstdlib>
#include <string>
#include <vector>

#include "fat32.h"
#include "machine.h"

static int g_failures = 0;
static void Check(bool ok, const std::string& what) {
    std::printf("  %s  %s\n", ok ? "ok  " : "FAIL", what.c_str());
    if (!ok) ++g_failures;
}
static constexpr uint64_t kMs = 25'175;

static std::vector<uint8_t> ReadFile(const char* path) {
    std::vector<uint8_t> d;
    if (FILE* f = std::fopen(path, "rb")) {
        int c;
        while ((c = std::fgetc(f)) != EOF) d.push_back(uint8_t(c));
        std::fclose(f);
    }
    return d;
}

// The game's variables (chase.s's zero page)
enum : uint16_t { kState = 0x10, kLives = 0x19, kLevel = 0x1A, kScore = 0x1B, kDots = 0x21, kFright = 0x23,
                  kAx = 0x40, kAy = 0x45, kAdir = 0x4A, kMode = 0x54, kWant = 0x18 };
enum { S_TITLE, S_READY, S_PLAY, S_DYING, S_CLEAR, S_OVER };

int main() {
    const std::string image = "build/test/chase_card.img";
    {
        std::string err;
        if (!CreateCardImage(image, 64, &err)) Check(false, "make a card: " + err);
        FileDevice dev;
        dev.Open(image);
        Fat32 fs(dev);
        fs.Mount();
        fs.MakeDir("/GAMES");
        fs.WriteFile("/GAMES/CHASE.PRG", ReadFile("build/games/chase.prg"));
        fs.MakeDir("/CHASE");                             // (a test tone as its "READY!": the speech path)
        fs.WriteFile("/CHASE/READY.SMP", ReadFile("build/samples/tone.smp"));
    }
    char a0[] = "chase_test", a1[] = "--sd";
    std::vector<char> path(image.begin(), image.end());
    path.push_back(0);
    char* av[] = {a0, a1, path.data(), nullptr};
    Machine m(3, av);
    m.Reset();
    m.RunUntilReady();
    m.Serial().TakeReceived();
    auto run_until = [&](int ms, auto cond) {
        for (int t = 0; t < ms; t += 10) {
            if (cond()) return true;
            m.Run(10 * kMs);
        }
        return cond();
    };
    auto key = [&](uint8_t code, int ms) {
        m.Key(code, true);
        m.Run(uint64_t(ms) * kMs);
        m.Key(code, false);
        m.Run(30 * kMs);
    };
    auto score = [&] {
        auto d = [](uint8_t b) { return (b >> 4) * 10 + (b & 15); };
        return d(m.Peek(kScore + 2)) * 10000 + d(m.Peek(kScore + 1)) * 100 + d(m.Peek(kScore));
    };
    auto dots = [&] { return m.Peek(kDots) | m.Peek(kDots + 1) << 8; };

    std::printf("CIRCUIT CHASE\n");
    m.Serial().Send("RUN \"GAMES/CHASE\"\r");
    const bool title = run_until(4000, [&] { return m.Peek(kState) == S_TITLE && m.Root()->system_top__DOT__video__DOT__spr_ctrl == 3; });
    Check(title, "RUN \"GAMES/CHASE\": the title (sprites on, 320 x 240)");
    key(0x28, 50);                                        // Enter
    Check(run_until(500, [&] { return m.Peek(kState) == S_READY; }) && m.Peek(kLives) == 3 && dots() == 275,
          "Enter: READY!, 3 BLIPs, 275 dots");
    Check(m.Root()->system_top__DOT__cia2__DOT__start, "... spoken: CHASE/READY.SMP from the card, through timer 2's NMI");
    Check(run_until(4000, [&] { return m.Peek(kState) == S_PLAY; }), "... then play");

    // Steering: left along BLIP's row eats dots; the glitches come out of home
    m.Key(0x50, true);                                    // (left arrow, held)
    m.Run(900 * kMs);
    m.Key(0x50, false);
    const int x_after = m.Peek(kAx);
    Check(x_after == 64 && score() >= 50 && dots() <= 270,
          "the left arrow: BLIP runs left to the wall (x 104 -> " + std::to_string(x_after) + "), eating dots (score " +
              std::to_string(score()) + ")");
    m.Run(2000 * kMs);
    int out = 0;
    for (int i = 1; i < 5; ++i) out += m.Peek(kMode + i) >= 1;
    Check(out >= 2, "the glitches leave home, one by one (" + std::to_string(out) + " out)");

    // A debug chip: BLIP above the one at cell (1, 15), heading down
    m.Poke(kAx, 8);
    m.Poke(kAy, 14 * 8);
    m.Poke(kAdir, 2);
    m.Poke(kWant, 2);
    m.Run(300 * kMs);
    int green = 0, gi = 0;
    for (int i = 1; i < 5; ++i)
        if (m.Peek(kMode + i) == 3) { ++green; if (!gi) gi = i; }
    Check(green >= 1 && (m.Peek(kFright) | m.Peek(kFright + 1) << 8) > 300,
          "a debug chip: the glitches outside go green (" + std::to_string(green) + "), for ~6 s");
    const int before = score();
    if (gi) {                                             // a green one meets BLIP
        m.Poke(kAx + gi, m.Peek(kAx));
        m.Poke(kAy + gi, m.Peek(kAy));
    }
    m.Run(100 * kMs);
    Check(gi && m.Peek(kMode + gi) == 4 && score() == before + 200, "a green glitch caught: its eyes run home, 200 points");
    const bool fixed = run_until(6000, [&] { return m.Peek(kMode + gi) == 1 || m.Peek(kMode + gi) == 2; });
    if (!fixed) std::printf("    (glitch %d: mode %d at %d,%d dir %d)\n", gi, m.Peek(kMode + gi), m.Peek(kAx + gi), m.Peek(kAy + gi), m.Peek(kAdir + gi));
    Check(fixed, "... and it comes out again, fixed");

    // The green time over: an active glitch meets BLIP
    m.Poke(kFright, 1);
    m.Poke(kFright + 1, 0);
    m.Run(50 * kMs);
    int ai = 0;
    for (int i = 1; i < 5; ++i)
        if (m.Peek(kMode + i) == 2) { ai = i; break; }
    if (ai) {
        m.Poke(kAx + ai, m.Peek(kAx));
        m.Poke(kAy + ai, m.Peek(kAy));
    }
    m.Run(60 * kMs);
    Check(m.Peek(kState) == S_DYING, "an active glitch catches BLIP");
    Check(run_until(4000, [&] { return m.Peek(kState) == S_READY; }) && m.Peek(kLives) == 2,
          "... a BLIP less (2), READY! again, the dots as they were");
    run_until(4000, [&] { return m.Peek(kState) == S_PLAY; });

    // The last dot: the board is clear, the next one comes (board 2, every dot back)
    m.Poke(kDots, 1);
    m.Poke(kDots + 1, 0);
    m.Key(0x4F, true);                                    // (right: the dots of BLIP's row)
    const bool clear = run_until(1500, [&] { return m.Peek(kState) == S_CLEAR; });
    m.Key(0x4F, false);
    Check(clear, "the last dot eaten: the board is clear (the walls flash)");
    Check(run_until(5000, [&] { return m.Peek(kState) == S_READY; }) && m.Peek(kLevel) == 2 && dots() == 275,
          "... board 2: every dot back");

    // ESC: back to the title, ESC again: BASIC
    run_until(4000, [&] { return m.Peek(kState) == S_PLAY; });
    key(0x29, 50);
    Check(run_until(1000, [&] { return m.Peek(kState) == S_TITLE; }), "ESC while playing: the title");
    m.Serial().TakeReceived();
    key(0x29, 50);
    std::string said;
    run_until(3000, [&] { said += m.Serial().TakeReceived(); return said.find("READY.") != std::string::npos; });
    Check(said.find("READY.") != std::string::npos && m.Root()->system_top__DOT__video__DOT__spr_ctrl == 0 &&
              m.Peek(0xD00C) == 3,
          "ESC on the title: BASIC (sprites off, the cursor back)");
    std::printf(g_failures ? "FAIL (%d)\n" : "PASS\n", g_failures);
    return g_failures ? 1 : 0;
}
