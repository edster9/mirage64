// ============================================================================
// Mirage 64 — STARLANE flies (sim/test/starlane_test.cpp)
// ============================================================================
// `make test-starlane`. Runs the space game (sw/games/starlane.s) from a card and
// plays it the way you would, with the pad's sticks and buttons and the keyboard:
// the title, a start, turning (the station swings round), a pirate wave, a pirate
// put in the crosshair and shot down, being shot at, flight assist off, quitting;
// docking, the market, equipment, launching, scooping, the docking computer
// (milestone 2); the planet, the chart, a course, the jump, another system's prices,
// fuel (milestone 3).
// STARLANE_SHOT=dir saves pictures along the way (dir/starlane-*.ppm).
// ============================================================================
#include <cstdio>
#include <algorithm>
#include <cmath>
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
    kObjW = 0x7A00, kType = 0x7BE0, kShape = 0x7BF0, kSpd = 0x7C00, kHp = 0x7C10, kAi = 0x7C20, kTmr = 0x7C30,
    kFire = 0x7C40,
};
enum { S_TITLE, S_PLAY, S_DEAD, S_DOCKING, S_STATION, S_LAUNCH, S_HYPER };
enum { T_NONE, T_STATION, T_PIRATE, T_DEMO, T_CARGO, T_PLANET };
enum { SH_JACKAL, SH_MANTA, SH_STATION, SH_KESTREL, SH_CANISTER };
// milestone 2 (sw/games/starlane/station.s)
enum : uint16_t { kCredits = 0x8720, kCargo = 0x8724, kStock = 0x872E, kScoop = 0x8739, kDockC = 0x873A,
                  kPage = 0x873C, kAuto = 0x873E, kStimer = 0x1E };
// milestone 3 (sw/games/starlane/galaxy.s)
enum : uint16_t { kCurSys = 0x8755, kDest = 0x8756, kFuel = 0x8757, kHypT = 0x8758, kDestD = 0x8759,
                  kPriceL = 0x8790, kPriceH = 0x879A, kSel = 0x873B };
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
        for (int b = 2; b >= 0; --b) v = v << 8 | m.Peek(kObjW + (axis * 4 + 1 + b) * kMaxObj + obj);
        return v & 0x800000 ? v - 0x1000000 : v;
    };
    auto set_coord = [&](int obj, int axis, int v) {
        m.Poke(kObjW + (axis * 4) * kMaxObj + obj, 0);                     // (the fraction)
        for (int b = 0; b < 3; ++b) m.Poke(kObjW + (axis * 4 + 1 + b) * kMaxObj + obj, uint8_t(v >> (8 * b)));
    };
    auto pirates = [&] {
        int n = 0;
        for (int i = 0; i < kMaxObj; ++i) n += m.Peek(kType + i) == T_PIRATE;
        return n;
    };
    auto bcd = [](int lo, int hi) { return (hi >> 4) * 1000 + (hi & 15) * 100 + (lo >> 4) * 10 + (lo & 15); };

    auto clear_pirates = [&] {                           // (pirates and canisters: the planet stays)
        for (int i = 1; i < kMaxObj; ++i)
            if (m.Peek(kType + i) == T_PIRATE || m.Peek(kType + i) == T_CARGO) m.Poke(kType + i, T_NONE);
        m.Poke(kLive, 0);
        m.Poke(kStimer, 250);                            // (no new wave for a while)
    };
    auto set_arrows = [&](int obj, const int a[9]) {
        for (int k = 0; k < 9; ++k) {
            m.Poke(kObjW + (12 + 2 * k) * kMaxObj + obj, uint8_t(a[k]));
            m.Poke(kObjW + (13 + 2 * k) * kMaxObj + obj, uint8_t(a[k] >> 8));
        }
    };
    // the station at (x, y, z), its slot facing us, turned by th round the line of sight
    auto place_station = [&](int x, int y, int z, double th) {
        const int c = int(16384 * std::cos(th)), sn = int(16384 * std::sin(th));
        const int a[9] = {-c, sn, 0, sn, c, 0, 0, 0, -16384};   // side, roof, nose
        set_coord(0, 0, x);
        set_coord(0, 1, y);
        set_coord(0, 2, z);
        set_arrows(0, a);
    };
    auto set_speed = [&](int v) {                        // 8.8, along the nose, assisted
        for (int i = 0; i < 6; ++i) m.Poke(kVel + i, 0);
        m.Poke(kVel + 4, uint8_t(v));
        m.Poke(kVel + 5, uint8_t(v >> 8));
        m.Poke(kThr, uint8_t(v));
        m.Poke(kThr + 1, uint8_t(v >> 8));
    };
    auto press2 = [&](int bit) {                         // a button on pad 2
        m.Pads().buttons[1] = uint16_t(1 << bit);
        m.Run(60 * kMs);
        m.Pads().buttons[1] = 0;
        m.Run(60 * kMs);
    };
    // The docking computer: off to the side and turned away; it flies us in
    auto dock_computer = [&] {
        clear_pirates();
        m.Poke(kDockC, 1);
        place_station(1200, 500, 4000, 0.5);
        set_speed(0x0400);
        press2(13);                                          // CIRCLE: the docking computer
        Check(m.Peek(kAuto) == 1, "CIRCLE: the docking computer on");
        bool in = false;
        for (int t = 0; t < 300 && !in; ++t) {               // (up to 30 s)
            m.Run(100 * kMs);
            if (m.Peek(kLive)) clear_pirates();
            in = m.Peek(kState) == S_DOCKING || m.Peek(kState) == S_STATION;
            if (t % 50 == 49 || (m.Peek(kAuto) == 0 && t % 10 == 0))
                std::printf("    (%d s: on %d, phase %d, station %d %d %d; slot frame s %d r %d n %d)\n", (t + 1) / 10,
                            m.Peek(kAuto), m.Peek(0x873F), coord(0, 0), coord(0, 1), coord(0, 2),
                            int16_t(m.Peek(0x8741) | m.Peek(0x8742) << 8), int16_t(m.Peek(0x8743) | m.Peek(0x8744) << 8),
                            int16_t(m.Peek(0x8745) | m.Peek(0x8746) << 8));
            if (t % 50 == 49)
                std::printf("      side %d %d %d  roll_in %d yaw_in %d pitch_in %d\n",
                            int16_t(m.Peek(kObjW + 12 * kMaxObj) | m.Peek(kObjW + 13 * kMaxObj) << 8),
                            int16_t(m.Peek(kObjW + 14 * kMaxObj) | m.Peek(kObjW + 15 * kMaxObj) << 8),
                            int16_t(m.Peek(kObjW + 16 * kMaxObj) | m.Peek(kObjW + 17 * kMaxObj) << 8),
                            int8_t(m.Peek(0x28)), int8_t(m.Peek(0x2A)), int8_t(m.Peek(0x29)));
        }
        Check(in, "... and docks us");
    };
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
    if (std::getenv("STARLANE_DOCKONLY")) {              // (quick: just the docking computer)
        m.Run(300 * kMs);
        m.Pads().connected[0] = false;
        dock_computer();
        Check(run_until(3000, [&] { return m.Peek(kState) == S_STATION; }), "docked");
        key(0x29, 60);
        Check(run_until(500, [&] { return m.Peek(kState) == S_TITLE; }), "ESC at the station: the title");
        key(0x28, 60);
        Check(run_until(500, [&] { return m.Peek(kState) == S_PLAY; }), "Enter: a game");
        key(0x29, 60);
        Check(run_until(500, [&] { return m.Peek(kState) == S_TITLE; }), "ESC: the title");
        m.Run(300 * kMs);
        shot("end-title");
        key(0x29, 60);
        Check(run_until(3000, [&] { return m.Serial().TakeReceived().find("READY.") != std::string::npos; }),
              "ESC on the title: BASIC");
        std::printf("    (state %d, quit %d, PC $%04X)\n", m.Peek(kState), m.Peek(0x53), m.InstrPc());
        std::printf(g_failures ? "STARLANE: %d FAILED\n" : "STARLANE: all passed\n", g_failures);
        return g_failures ? 1 : 0;
    }
    Check(m.Peek(kType) == T_STATION && coord(0, 2) > 3000 && m.Peek(kShield) == 255 && m.Peek(kEnergy) == 255 &&
              m.Peek(kNewton) == 0,
          "the station ahead (z " + std::to_string(coord(0, 2)) + "), shields and energy full, assist on");
    m.Run(400 * kMs);
    shot("start");
    // the planet: object 1, beyond the station, drawn in its own colors (palette 160..255)
    auto planet_pixels = [&] {
        int best = 0;
        for (uint32_t buf : {0x02000u, 0x0FC00u}) {
            int n = 0;
            for (uint32_t i = 0; i < 320 * 176; i += 3) n += PeekVram(m, buf + i) >= 160;
            best = std::max(best, n * 3);
        }
        return best;
    };
    {
        const int px = planet_pixels();
        Check(m.Peek(kType + 1) == T_PLANET && coord(1, 2) > coord(0, 2) && px > 500,
              "HAVEN's planet beyond the station (z " + std::to_string(coord(1, 2)) + "), " + std::to_string(px) +
                  " pixels of it");
    }
    const int z0 = coord(0, 2);
    m.Run(500 * kMs);
    const int z1 = coord(0, 2);
    Check(z1 < z0 - 100, "we move forward: the station comes nearer (z " + std::to_string(z0) + " -> " +
                             std::to_string(z1) + ")");

    // The left stick: pulled back (nose up) turns the station down the screen; pushed right rolls
    const int y0 = coord(0, 1);
    // (and the turn eases in and out: the rate flown follows the stick by steps)
    const auto rot_p = [&] { return int(int8_t(m.Peek(0x8753))); };
    m.Pads().sticks[0][3] = 255;                         // LY: pulled back
    m.Run(50 * kMs);
    const int p_early = rot_p();
    m.Run(350 * kMs);
    const int p_full = rot_p();
    m.Pads().sticks[0][3] = 128;
    m.Run(50 * kMs);
    const int p_let = rot_p();
    m.Run(400 * kMs);
    const int p_rest = rot_p();
    Check(p_early > 0 && p_early < 32 && p_full == 64 && p_let > 0 && p_let < p_full && p_rest == 0,
          "the turn eases: pitch rate " + std::to_string(p_early) + " after 50 ms, " + std::to_string(p_full) +
              " held, " + std::to_string(p_let) + " 50 ms after letting go, " + std::to_string(p_rest) + " later");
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
    auto credits = [&] {                                 // BCD tenths -> tenths
        int v = 0;
        for (int b = 3; b >= 0; --b) { const int x = m.Peek(kCredits + b); v = v * 100 + (x >> 4) * 10 + (x & 15); }
        return v;
    };
    Check(credits() == 1250, "... its bounty: 100.0 + 25.0 = " + std::to_string(credits() / 10) + "." +
                                 std::to_string(credits() % 10) + " credits");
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
                m.Poke(kObjW + (12 + 2 * k) * kMaxObj + q, uint8_t(arrows[k]));
                m.Poke(kObjW + (13 + 2 * k) * kMaxObj + q, uint8_t(arrows[k] >> 8));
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

    // ---- Milestone 2: docking, the station, the market, cargo ----
    // A bump: the slot ahead but we're rolled 60 degrees to it
    m.Pads().sticks[1][1] = 128;
    clear_pirates();
    m.Poke(kNewton, 0);
    place_station(0, 0, 600, 1.05);
    set_speed(0x0800);
    const int shb = m.Peek(kShield);
    const bool bumped = run_until(2500, [&] { return m.Peek(kShield) < shb; });
    Check(bumped && m.Peek(kState) == S_PLAY, "rolled 60 degrees to the slot: we hit the hull (shield " +
                                                  std::to_string(shb) + " -> " + std::to_string(m.Peek(kShield)) + ")");
    // Docking: lined up, slow, straight in
    clear_pirates();
    place_station(0, 0, 700, 0.0);
    set_speed(0x0800);
    m.Run(400 * kMs);
    shot("approach");
    Check(run_until(3000, [&] { return m.Peek(kState) == S_DOCKING; }), "lined up and slow: into the slot, docking");
    m.Run(500 * kMs);
    shot("tube");
    Check(run_until(3000, [&] { return m.Peek(kState) == S_STATION; }) && m.Peek(kShield) == 255 &&
              m.Peek(kEnergy) == 255,
          "docked: the station's screens, repaired");
    m.Run(500 * kMs);
    shot("market");
    // The market: buy a ton of food, sell it back
    m.Poke(kStock, 10);
    const int cr0 = credits();
    press2(11);                                          // R1: buy
    const int cr1 = credits();
    Check(m.Peek(kCargo) == 1 && m.Peek(kStock) == 9 && cr1 < cr0,
          "R1: a ton of food bought (" + std::to_string(cr0 - cr1) + " tenths of a credit)");
    press2(15);                                          // SQUARE: sell
    Check(m.Peek(kCargo) == 0 && credits() == cr0, "SQUARE: sold back, the credits as they were");
    // Equipment: a fuel scoop (200.0)
    press2(5);                                           // RIGHT: the next page
    Check(m.Peek(kPage) == 1, "RIGHT: the equipment page");
    press2(11);
    Check(m.Peek(kScoop) == 0 && credits() == cr0, "100 credits: not enough for a fuel scoop");
    m.Poke(kCredits + 0, 0x00);                          // 1000.0 credits
    m.Poke(kCredits + 1, 0x00);
    m.Poke(kCredits + 2, 0x01);
    m.Poke(kCredits + 3, 0x00);
    press2(11);
    Check(m.Peek(kScoop) == 1 && credits() == 8000, "with 1000: the fuel scoop fitted, 800.0 left");
    m.Run(200 * kMs);
    shot("equipment");
    // Launch
    press2(3);                                           // START
    Check(run_until(500, [&] { return m.Peek(kState) == S_LAUNCH; }), "START: launching");
    Check(run_until(3000, [&] { return m.Peek(kState) == S_PLAY; }) && coord(0, 2) < 0,
          "out of the tube: flying, the station behind us (z " + std::to_string(coord(0, 2)) + ")");
    m.Run(300 * kMs);
    shot("launched");
    // Scooping a canister (of ore) ahead
    clear_pirates();
    m.Poke(kType + 5, T_CARGO);
    m.Poke(kShape + 5, SH_CANISTER);
    m.Poke(kTmr + 5, 3);                                 // O_TMR: what's in it (ORE)
    set_coord(5, 0, 0);
    set_coord(5, 1, 0);
    set_coord(5, 2, 300);
    {
        const int a[9] = {-16384, 0, 0, 0, 16384, 0, 0, 0, -16384};
        set_arrows(5, a);
    }
    m.Poke(kSpd + 5, 0);                                 // (O_SPD: it drifts, no engine)
    set_speed(0x0600);
    const bool gone = run_until(1500, [&] { return m.Peek(kType + 5) == T_NONE; });
    Check(gone && m.Peek(kCargo + 3) == 1, "a canister ahead, a fuel scoop fitted: scooped (1 t of ore; scoop " +
                                               std::to_string(m.Peek(kScoop)) + ", gone " + std::to_string(gone) +
                                               ", z " + std::to_string(coord(5, 2)) + ")");
    dock_computer();
    Check(run_until(3000, [&] { return m.Peek(kState) == S_STATION; }), "docked again");

    // ---- Milestone 3: the galaxy ----
    m.Run(300 * kMs);
    Check(m.Peek(kCurSys) == 0 && m.Peek(kFuel) == 70, "at HAVEN, a full tank (7.0 light years)");
    int prices0[10];
    for (int g = 0; g < 10; ++g) prices0[g] = bcd(m.Peek(kPriceL + g), m.Peek(kPriceH + g));
    press2(5);                                           // RIGHT x 3: the chart
    press2(5);
    press2(5);
    Check(m.Peek(kPage) == 3, "RIGHT, RIGHT, RIGHT: the chart");
    press2(6);                                           // DOWN: the nearest system
    press2(11);                                          // R1: the course
    const int dest = m.Peek(kDest), dd = m.Peek(kDestD);
    Check(dest != 0 && dd > 0 && dd <= 70, "DOWN, R1: a course to the nearest system (" + std::to_string(dest) +
                                               ", " + std::to_string(dd / 10) + "." + std::to_string(dd % 10) +
                                               " light years)");
    m.Run(300 * kMs);
    shot("chart");
    press2(3);                                           // START: launch
    Check(run_until(3000, [&] { return m.Peek(kState) == S_PLAY; }), "launched");
    m.Run(200 * kMs);
    Check(m.Peek(kType + 1) == T_PLANET && coord(1, 2) < coord(0, 2), "... the planet behind us, past the station");
    press2(10);                                          // L1, the station just behind: no jump
    Check(m.Peek(kHypT) == 0 && m.Peek(kState) == S_PLAY, "L1 next to the station: the drive won't start");
    clear_pirates();
    place_station(0, 0, -6000, 0.0);                     // (far behind us now)
    m.Poke(kStimer, 250);
    press2(10);                                          // L1: the countdown
    Check(m.Peek(kHypT) > 100, "L1 away from the station: the countdown (" + std::to_string(m.Peek(kHypT)) + ")");
    Check(run_until(4000, [&] { return m.Peek(kState) == S_HYPER; }), "... 3 seconds: into hyperspace");
    m.Run(600 * kMs);
    shot("hyperspace");
    const bool arrived = run_until(4000, [&] { return m.Peek(kState) == S_PLAY; });
    Check(arrived && m.Peek(kCurSys) == dest && m.Peek(kFuel) == 70 - dd && m.Peek(kType) == T_STATION &&
              m.Peek(kType + 1) == T_PLANET,
          "arrived: in system " + std::to_string(m.Peek(kCurSys)) + ", fuel " + std::to_string(m.Peek(kFuel)) +
              ", its station and planet");
    m.Run(500 * kMs);
    shot("arrived");
    {
        const int px = planet_pixels();
        Check(px > 300, "... its planet drawn (" + std::to_string(px) + " pixels)");
    }
    dock_computer();
    Check(run_until(3000, [&] { return m.Peek(kState) == S_STATION; }), "docked in the new system");
    m.Run(300 * kMs);
    int differ = 0;
    for (int g = 0; g < 10; ++g) differ += bcd(m.Peek(kPriceL + g), m.Peek(kPriceH + g)) != prices0[g];
    Check(differ >= 5, "its own prices (" + std::to_string(differ) + " of 10 differ from HAVEN's)");
    shot("market2");
    press2(5);                                           // RIGHT: equipment; DOWN x 2: fuel; R1: fill
    press2(6);
    press2(6);
    const int crf = credits();
    press2(11);
    Check(m.Peek(kFuel) == 70 && crf - credits() == dd * 2,
          "the tank filled: " + std::to_string(crf - credits()) + " tenths of a credit");
    shot("fuel");
    key(0x29, 60);                                       // ESC on the station: the title
    Check(run_until(500, [&] { return m.Peek(kState) == S_TITLE; }), "ESC at the station: the title");
    key(0x28, 60);                                       // (a game again, to leave it as before)
    run_until(500, [&] { return m.Peek(kState) == S_PLAY; });
    key(0x29, 60);
    Check(run_until(500, [&] { return m.Peek(kState) == S_TITLE; }), "ESC: the title again");
    key(0x29, 60);
    const bool basic = run_until(3000, [&] { return m.Serial().TakeReceived().find("READY.") != std::string::npos; });
    Check(basic, "ESC on the title: back to BASIC");

    std::printf(g_failures ? "STARLANE: %d FAILED\n" : "STARLANE: all passed\n", g_failures);
    return g_failures ? 1 : 0;
}
