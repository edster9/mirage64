// ============================================================================
// Mirage 64 — MIRAGE PATROL plays itself (sim/test/game_test.cpp)
// ============================================================================
// `make test-game`. Loads the game from a card, and plays it with the simulated
// gamepads (the way you would, through the PS2 pins): START, fly, fire. Checks
// that the world works: the title, sprites in video memory, enemies arriving,
// shots hitting them (the score goes up), the ship being hit, game over, and
// SELECT going back to BASIC with everything as it was.
// ============================================================================
#include <cstdio>
#include <cstdlib>
#include <string>
#include <vector>

#include "fat32.h"
#include "machine.h"

// make test runs the quick version; make test-full (TEST_FULL=1) all of it
static const bool kFull = std::getenv("TEST_FULL") != nullptr;
static int g_failures = 0;
static void Check(bool ok, const std::string& what) {
    std::printf("  %s  %s\n", ok ? "ok  " : "FAIL", what.c_str());
    if (!ok) ++g_failures;
}
static std::string Fmt(const char* f, long a = 0, long b = 0, long c = 0) {
    char buf[200];
    std::snprintf(buf, sizeof buf, f, a, b, c);
    return buf;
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

static int Label(const char* path, const char* name) {
    FILE* f = std::fopen(path, "r");
    if (!f) return -1;
    char line[200];
    int found = -1;
    const std::string want = std::string(".") + name;
    while (std::fgets(line, sizeof line, f)) {
        unsigned addr = 0;
        char sym[160];
        if (std::sscanf(line, "al %x %159s", &addr, sym) == 2 && want == sym) found = int(addr);
    }
    std::fclose(f);
    return found;
}

// Hold buttons for some time (1 = pressed; pad 1)
static void Hold(Machine& m, uint16_t buttons, int ms) {
    m.Pads().buttons[0] = buttons;
    m.Run(kMs * uint64_t(ms));
}

static unsigned Bcd(const Machine& m, uint16_t addr) {   // 3 BCD bytes, lowest first
    unsigned v = 0;
    for (int i = 2; i >= 0; --i) {
        const uint8_t b = m.Peek(uint16_t(addr + i));
        v = v * 100 + (b >> 4) * 10 + (b & 15);
    }
    return v;
}

enum : uint16_t {
    SELECT = 1 << 0, START = 1 << 3, UP = 1 << 4, RIGHT = 1 << 5, DOWN = 1 << 6, LEFT = 1 << 7,
    CROSS = 1 << 14, SQUARE = 1 << 15
};

int main(int argc, char** argv) {
    const std::string image = "build/test/game_card.img";
    {
        std::string err;
        if (!CreateCardImage(image, 64, &err)) Check(false, "make a card: " + err);
        FileDevice dev;
        dev.Open(image);
        Fat32 fs(dev);
        fs.Mount();
        fs.MakeDir("/GAMES");
        fs.WriteFile("/GAMES/PATROL.PRG", ReadFile("build/games/patrol.prg"));
    }
    std::vector<char> path(image.begin(), image.end());
    path.push_back(0);
    char a1[] = "--sd";
    std::vector<char*> av(argv, argv + argc);
    av.push_back(a1);
    av.push_back(path.data());
    av.push_back(nullptr);
    Machine m(int(av.size()) - 1, av.data());
    m.Reset();
    m.RunUntilReady();                  // (until BASIC says READY.)
    m.Serial().TakeReceived();
    const unsigned cinv0 = m.Peek(0x0314) | m.Peek(0x0315) << 8;
    const int img_ship = Label("build/games/patrol.lbl", "img_ship");

    std::printf("MIRAGE PATROL: the title\n");
    m.Serial().Send("RUN \"GAMES/PATROL\"\r");
    m.Run(kMs * 1500);                                   // loading, making the landscape
    const auto* r = m.Root();
    Check(m.Peek(0x10) == 0 && r->system_top__DOT__video__DOT__spr_ctrl == 3 &&
              r->system_top__DOT__video__DOT__l_config[0] == 0x3A,
          "the title: sprites on (320x240), layer 0 tiles, state 0");
    bool image_ok = img_ship > 0;
    for (int i = 0; i < 256 && image_ok; ++i)
        if (m.Root()->system_top__DOT__vram__DOT__mem[0x12000 + i] != m.Peek(uint16_t(img_ship + i))) {
            std::printf("    image byte %d: video memory $%02X, program $%02X\n", i,
                        m.Root()->system_top__DOT__vram__DOT__mem[0x12000 + i], m.Peek(uint16_t(img_ship + i)));
            image_ok = false;
        }
    Check(image_ok, "the ship's picture is in video memory at $12000");
    std::printf("    sprite 0: ");
    for (int i = 0; i < 8; ++i) std::printf("%02X ", PeekVram(m, 0x1F800 + uint32_t(i)));
    std::printf("\n");

    // ---- Play ----------------------------------------------------------------------------
    std::printf("Playing (the pads)\n");
    Hold(m, START, 100);
    Hold(m, 0, 100);
    Check(m.Peek(0x10) == 1 && m.Peek(0x1A) == 3, "START: playing, 3 ships");
    const uint8_t y0 = m.Peek(0x19);
    Hold(m, UP, 300);
    Check(m.Peek(0x19) < y0, Fmt("UP: the ship climbs (Y %ld -> %ld)", y0, m.Peek(0x19)));
    // Fire, moving up and down, for a while: enemies come, some are shot
    unsigned shots_seen = 0, enemies_seen = 0;
    for (int t = 0; t < 60 && m.Peek(0x10) == 1; ++t) {
        Hold(m, uint16_t(CROSS | ((t / 6) % 2 ? UP : DOWN)), 250);
        for (int i = 0; i < 6; ++i) shots_seen += m.Peek(uint16_t(0x0420 + i));
        if (std::getenv("GAME_DEBUG") && t % 8 == 0) {
            std::printf("    t%d ship (%d,%d) shots:", t, m.Peek(0x17) | m.Peek(0x18) << 8, m.Peek(0x19));
            for (int i = 0; i < 6; ++i)
                if (m.Peek(uint16_t(0x0420 + i)))
                    std::printf(" (%d,%d)", m.Peek(uint16_t(0x0426 + i)) | m.Peek(uint16_t(0x042C + i)) << 8, m.Peek(uint16_t(0x0432 + i)));
            std::printf("  enemies:");
            for (int i = 0; i < 12; ++i)
                if (m.Peek(uint16_t(0x0440 + i)))
                    std::printf(" [%d t%d (%d,%d) hp%d]", m.Peek(uint16_t(0x0440 + i)), m.Peek(uint16_t(0x044C + i)),
                                int16_t(m.Peek(uint16_t(0x0458 + i)) | m.Peek(uint16_t(0x0464 + i)) << 8), m.Peek(uint16_t(0x0470 + i)),
                                m.Peek(uint16_t(0x0494 + i)));
            std::printf("\n");
        }
        for (int i = 0; i < 12; ++i) enemies_seen += m.Peek(uint16_t(0x0440 + i)) != 0;
        if (!kFull && t >= 8 && Bcd(m, 0x20) > 0) break;     // (quick: until the first hit, 2 s at least)
    }
    if (const char* shot = std::getenv("GAME_SHOT")) {      // (a picture of the game, for the lesson)
        if (FILE* f = std::fopen(shot, "wb")) {
            const auto& fr = m.Monitor().Frame();
            std::fprintf(f, "P6\n640 480\n255\n");
            for (uint32_t p : fr) {
                const uint8_t rgb[3] = {uint8_t(p >> 16), uint8_t(p >> 8), uint8_t(p)};
                std::fwrite(rgb, 1, 3, f);
            }
            std::fclose(f);
        }
    }
    const unsigned score = Bcd(m, 0x20);
    Check(shots_seen > 0, Fmt("CROSS: shots fly (%ld seen)", shots_seen));
    Check(enemies_seen > 0, Fmt("enemies arrive (%ld seen)", enemies_seen));
    Check(score > 0, Fmt("shots hit enemies: score %ld", score));
    // Stop flying and firing: the enemies win sooner or later (quick: with one ship left)
    if (!kFull) m.Poke(0x1A, 1);
    for (int t = 0; t < 120 && m.Peek(0x10) != 2 && m.Peek(0x10) != 0; ++t) Hold(m, 0, 500);
    Check(m.Peek(0x1A) == 0, kFull ? "hit three times: no ships left" : "hit (one ship left for the quick test): no ships left");
    for (int t = 0; t < 20 && m.Peek(0x10) != 0; ++t) Hold(m, 0, 500);
    Check(m.Peek(0x10) == 0 && Bcd(m, 0x23) >= score, Fmt("game over, back to the title; high score %ld", Bcd(m, 0x23)));

    // ---- Back to BASIC ---------------------------------------------------------------------
    std::printf("SELECT: back to BASIC\n");
    Hold(m, SELECT, 100);
    std::string heard;
    for (int t = 0; t < 1500 && heard.find("READY.") == std::string::npos; t += 50) {   // (until READY.)
        Hold(m, 0, 50);
        heard += m.Serial().TakeReceived();
    }
    Hold(m, 0, 50);
    heard += m.Serial().TakeReceived();
    Check(heard.find("READY.") != std::string::npos && r->system_top__DOT__video__DOT__spr_ctrl == 0 &&
              r->system_top__DOT__video__DOT__l_config[0] == 0 && r->system_top__DOT__video__DOT__ien == 0 &&
              (m.Peek(0x0314) | m.Peek(0x0315) << 8) == cinv0 && m.Peek(0xD418) == 0,
          "READY.; sprites, layer 0, interrupts and sound off; the vector as it was");

    std::printf(g_failures ? "FAIL (%d)\n" : "PASS\n", g_failures);
    return g_failures ? 1 : 0;
}
