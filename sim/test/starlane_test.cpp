// ============================================================================
// Mirage 64 — STARLANE flies (sim/test/starlane_test.cpp)
// ============================================================================
// `make test-starlane`. Runs the space game (sw/games/starlane.s) from a card and
// plays it the way you would, with the pad's sticks and buttons and the keyboard:
// the title, a start, turning (the station swings round), a pirate wave, a pirate
// put in the crosshair and shot down, being shot at, flight assist off, quitting.
// STARLANE_SHOT=dir saves pictures along the way (dir/starlane-*.ppm).
// ============================================================================
#include <cstdio>
#include <algorithm>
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

// The game's variables (starlane.s's zero page and RAM)
enum : uint16_t {
    kState = 0x1D, kNewton = 0x3A, kShield = 0x3B, kEnergy = 0x3C, kKills = 0x40, kWave = 0x42, kLive = 0x43,
    kVel = 0x2E, kThr = 0x2C, kDt = 0x19, kFrames = 0x4F,
    kObjW = 0x7A00, kType = 0x7BB0, kShape = 0x7BC0, kHp = 0x7BE0, kAi = 0x7BF0, kFire = 0x7C10,
};
enum { S_TITLE, S_PLAY, S_DEAD };
enum { T_NONE, T_STATION, T_PIRATE, T_DEMO };
constexpr int kMaxObj = 16;

int main() {
    const std::string image = "build/test/starlane_card.img";
    {
        std::string err;
        if (!CreateCardImage(image, 64, &err)) Check(false, "make a card: " + err);
        FileDevice dev;
        dev.Open(image);
        Fat32 fs(dev);
        fs.Mount();
        fs.MakeDir("/GAMES");
        fs.WriteFile("/GAMES/STARLANE.PRG", ReadFile("build/games/starlane.prg"));
    }
    char a0[] = "starlane_test", a1[] = "--sd";
    std::vector<char> path(image.begin(), image.end());
    path.push_back(0);
    char* av[] = {a0, a1, path.data(), nullptr};
    Machine m(3, av);
    m.Reset();
    m.RunUntilReady();
    m.Serial().TakeReceived();
    const char* shots = std::getenv("STARLANE_SHOT");
    auto shot = [&](const char* name) {
        if (shots) m.SaveScreenshot(std::string(shots) + "/starlane-" + name + ".ppm");
    };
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
        m.Run(40 * kMs);
    };
    // an object's coordinate (24 bits, signed): axis 0 x, 1 y, 2 z
    auto coord = [&](int obj, int axis) {
        int v = 0;
        for (int b = 2; b >= 0; --b) v = v << 8 | m.Peek(kObjW + (axis * 3 + b) * kMaxObj + obj);
        return v & 0x800000 ? v - 0x1000000 : v;
    };
    auto set_coord = [&](int obj, int axis, int v) {
        for (int b = 0; b < 3; ++b) m.Poke(kObjW + (axis * 3 + b) * kMaxObj + obj, uint8_t(v >> (8 * b)));
    };
    auto pirates = [&] {
        int n = 0;
        for (int i = 0; i < kMaxObj; ++i) n += m.Peek(kType + i) == T_PIRATE;
        return n;
    };
    auto bcd = [](int lo, int hi) { return (hi >> 4) * 1000 + (hi & 15) * 100 + (lo >> 4) * 10 + (lo & 15); };

    std::printf("STARLANE\n");
    m.Serial().Send("RUN \"GAMES/STARLANE\"\r");
    const bool title = run_until(5000, [&] {
        return m.Peek(kState) == S_TITLE && m.Peek(kType) == T_DEMO && m.Root()->system_top__DOT__video__DOT__spr_ctrl == 3;
    });
    Check(title, "RUN \"GAMES/STARLANE\": the title, its ship turning");
    {                                                    // the title theme: real sound out of the SID
        std::vector<int16_t> a;
        m.TakeAudio(a);
        a.clear();
        m.Run(1500 * kMs);
        m.TakeAudio(a);
        int lo = 0, hi = 0;
        for (int16_t v : a) { lo = std::min<int>(lo, v); hi = std::max<int>(hi, v); }
        Check(m.Peek(0x8710) == 1 && hi - lo > 4000, "the title theme plays (" + std::to_string(a.size()) +
                                                         " samples, " + std::to_string(lo) + ".." + std::to_string(hi) + ")");
    }
    shot("title");
    Check(m.Pads().analog[0], "pad 1 is in analog mode (the sticks)");

    // Start: the station ahead, shields and energy full, flight assist on
    key(0x28, 60);                                       // Enter
    Check(run_until(500, [&] { return m.Peek(kState) == S_PLAY; }) && m.Peek(0x8710) == 0,
          "Enter: we fly (the music stops)");
    Check(m.Peek(kType) == T_STATION && coord(0, 2) > 3000 && m.Peek(kShield) == 255 && m.Peek(kEnergy) == 255 &&
              m.Peek(kNewton) == 0,
          "the station ahead (z " + std::to_string(coord(0, 2)) + "), shields and energy full, assist on");
    m.Run(400 * kMs);
    shot("start");
    const int z0 = coord(0, 2);
    m.Run(500 * kMs);
    const int z1 = coord(0, 2);
    Check(z1 < z0 - 100, "we move forward: the station comes nearer (z " + std::to_string(z0) + " -> " +
                             std::to_string(z1) + ")");

    // The left stick: pulled back (nose up) turns the station down the screen; pushed right rolls
    const int y0 = coord(0, 1);
    m.Pads().sticks[0][3] = 255;                         // LY: pulled back
    m.Run(400 * kMs);
    m.Pads().sticks[0][3] = 128;
    const int y1 = coord(0, 1);
    Check(y1 < y0 - 200, "left stick back, nose up: the station drops (y " + std::to_string(y0) + " -> " +
                             std::to_string(y1) + ")");
    const int x0 = coord(0, 0);
    m.Pads().sticks[0][2] = 255;                         // LX: right, roll right: the world turns left round us
    m.Run(400 * kMs);
    m.Pads().sticks[0][2] = 128;
    const int x1 = coord(0, 0), y2 = coord(0, 1);
    Check(x1 != x0 && y2 != y1, "left stick right: we roll, the station swings round (x " + std::to_string(x0) +
                                    " -> " + std::to_string(x1) + ")");
    shot("turned");

    // The first wave
    Check(run_until(3000, [&] { return pirates() == 2 && m.Peek(kWave) == 1; }), "wave 1: two pirates");
    m.Run(300 * kMs);
    shot("wave1");
    {                                                    // pictures a second, with the station and two pirates
        const int f0 = m.Peek(kFrames);
        m.Run(1000 * kMs);
        const int fps = (m.Peek(kFrames) - f0) & 255;
        std::printf("    (%d pictures a second)\n", fps);
        Check(fps >= 30, "at least 30 pictures a second (" + std::to_string(fps) + ")");
    }

    // One of them put right in front of us, its hull nearly gone: fire
    int p = -1;
    for (int i = 0; i < kMaxObj; ++i)
        if (m.Peek(kType + i) == T_PIRATE) { p = i; break; }
    if (p >= 0) {
        set_coord(p, 0, 0);
        set_coord(p, 1, 0);
        set_coord(p, 2, 700);
        m.Poke(kHp + p, 30);
        m.Poke(kAi + p, 200);                            // (breaking away: it won't move into us first)
    }
    m.Run(20 * kMs);
    shot("target");
    m.Pads().buttons[0] = 1 << 11;                       // R1 (PAD1H bit 3)
    m.Run(150 * kMs);
    m.Pads().buttons[0] = 0;
    m.Run(100 * kMs);
    Check(p >= 0 && m.Peek(kType + p) == T_NONE && bcd(m.Peek(kKills), m.Peek(kKills + 1)) == 1 &&
              m.Peek(kLive) == 1,
          "R1 fires: the pirate in the crosshair is destroyed (1 kill, 1 left)");
    shot("boom");

    // The other one, lined up on us and close: it shoots
    int q = -1;
    for (int i = 0; i < kMaxObj; ++i)
        if (m.Peek(kType + i) == T_PIRATE) { q = i; break; }
    const int sh0 = m.Peek(kShield);
    bool hit = false;
    if (q >= 0) {
        for (int t = 0; t < 30 && !hit; ++t) {         // (keep it in place, facing us: it fires when its gun is cool)
            set_coord(q, 0, 0);
            set_coord(q, 1, 0);
            set_coord(q, 2, 1500);
            // its arrows: facing us (side -x, roof +y, nose -z)
            const int arrows[9] = {-16384, 0, 0, 0, 16384, 0, 0, 0, -16384};
            for (int k = 0; k < 9; ++k) {
                m.Poke(kObjW + (9 + 2 * k) * kMaxObj + q, uint8_t(arrows[k]));
                m.Poke(kObjW + (10 + 2 * k) * kMaxObj + q, uint8_t(arrows[k] >> 8));
            }
            m.Poke(kAi + q, 0);
            m.Run(50 * kMs);
            hit = m.Peek(kShield) < sh0;
        }
    }
    Check(hit, "a pirate lined up on us shoots: the shield drops (" + std::to_string(sh0) + " -> " +
                   std::to_string(m.Peek(kShield)) + ")");
    shot("hit");

    // Flight assist off (TRIANGLE): turning no longer turns the velocity
    m.Pads().buttons[0] = 1 << 12;                       // TRIANGLE (PAD1H bit 4)
    m.Run(60 * kMs);
    m.Pads().buttons[0] = 0;
    Check(m.Peek(kNewton) == 1, "TRIANGLE: flight assist off (Newtonian)");
    auto vz = [&] { return int16_t(m.Peek(kVel + 4) | m.Peek(kVel + 5) << 8); };
    auto vy = [&] { return int16_t(m.Peek(kVel + 2) | m.Peek(kVel + 3) << 8); };
    const int vz0 = vz();
    m.Pads().sticks[0][3] = 255;                         // nose up, hard, for a while
    m.Run(900 * kMs);
    m.Pads().sticks[0][3] = 128;
    m.Run(300 * kMs);
    Check(vz() < vz0 - 200 && vy() < -200, "... we pitch up and keep drifting the old way (velocity z " +
                                               std::to_string(vz0) + " -> " + std::to_string(vz()) + ", y " +
                                               std::to_string(vy()) + ")");
    shot("newton");

    // Quit: ESC to the title, ESC again to BASIC
    key(0x29, 60);
    Check(run_until(500, [&] { return m.Peek(kState) == S_TITLE; }), "ESC: back to the title");
    // A pad in the second port only (as on the board, Day 10): START starts, its stick flies
    m.Pads().connected[0] = false;
    m.Run(200 * kMs);
    m.Pads().buttons[1] = 1 << 3;                        // pad 2's START
    m.Run(60 * kMs);
    m.Pads().buttons[1] = 0;
    Check(run_until(500, [&] { return m.Peek(kState) == S_PLAY; }), "pad 1 unplugged: pad 2's START starts");
    m.Run(200 * kMs);
    const int py0 = coord(0, 1);
    m.Pads().sticks[1][3] = 255;                         // pad 2's left stick pulled back
    m.Run(400 * kMs);
    m.Pads().sticks[1][3] = 128;
    Check(coord(0, 1) < py0 - 200, "... and its left stick flies the ship (station y " + std::to_string(py0) +
                                      " -> " + std::to_string(coord(0, 1)) + ")");
    // The engines take time: the throttle up, the speed follows behind; then backwards
    auto thr = [&] { return int16_t(m.Peek(kThr) | m.Peek(kThr + 1) << 8); };
    m.Pads().sticks[1][1] = 0;                           // right stick up: throttle up
    m.Run(1300 * kMs);
    m.Pads().sticks[1][1] = 128;
    Check(thr() == 0x2000 && vz() < thr() - 0x0800, "right stick up: full throttle at once, the speed behind it (" +
                                                       std::to_string(vz() / 256) + " of 32)");
    m.Pads().sticks[1][1] = 255;                         // right stick down: slower, then backwards
    m.Run(5000 * kMs);
    m.Pads().sticks[1][1] = 128;
    const int sz0 = coord(0, 2);
    m.Run(300 * kMs);
    Check(thr() == -0x0800 && vz() < 0 && coord(0, 2) > sz0,
          "right stick down: the throttle into reverse, we back away (speed " + std::to_string(vz() / 256) +
              ", the station z " + std::to_string(sz0) + " -> " + std::to_string(coord(0, 2)) + ")");
    shot("reverse");
    key(0x29, 60);
    Check(run_until(500, [&] { return m.Peek(kState) == S_TITLE; }), "ESC: the title again");
    key(0x29, 60);
    const bool basic = run_until(3000, [&] { return m.Serial().TakeReceived().find("READY.") != std::string::npos; });
    Check(basic, "ESC on the title: back to BASIC");

    std::printf(g_failures ? "STARLANE: %d FAILED\n" : "STARLANE: all passed\n", g_failures);
    return g_failures ? 1 : 0;
}
