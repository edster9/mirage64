// ============================================================================
// Mirage 64 — the core engine's graphics, pixel by pixel (sim/test/engine_test.cpp)
// ============================================================================
// `make test-engine`. Puts the engine (sw/engine/engine.s, at $8000) and a small
// driver ($C000) into the simulated machine's memory, fills the driver's list
// with hundreds of random calls (lines with ends far off the screen, boxes and
// fills cut by the edges, circles crossing them, points), runs them with one
// SYS from BASIC, and compares all 76,800 pixels of the bitmap in video memory
// with a C++ model of the same algorithms. Then the same for each kind alone, so
// that a difference says which routine it is in.
// ============================================================================
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <random>
#include <string>
#include <vector>

#include <cmath>

#include "fat32.h"
#include "machine.h"

static int g_failures = 0;
static void Check(bool ok, const std::string& what) {
    std::printf("  %s  %s\n", ok ? "ok  " : "FAIL", what.c_str());
    if (!ok) ++g_failures;
}
static constexpr uint64_t kMs = 25'175;
static constexpr int W = 320, H = 240;
static constexpr uint32_t kBitmap = 0x02000;

// ---- The model ------------------------------------------------------------------------
static uint8_t g_pix[W * H];
static void Pset(long x, long y, int c) {
    if (x >= 0 && x < W && y >= 0 && y < H) g_pix[y * W + x] = uint8_t(c);
}
static void LineOnScreen(int x0, int y0, int x1, int y1, int c) {
    if (x1 < x0) { std::swap(x0, x1); std::swap(y0, y1); }
    int dx = x1 - x0;
    const bool up = y1 < y0;
    const int ady = up ? y0 - y1 : y1 - y0;
    if (dx >= 256) {
        const int mx = (x0 + x1) >> 1, my = (y0 + y1) >> 1;
        LineOnScreen(x0, y0, mx, my, c);
        LineOnScreen(mx, my, x1, y1, c);
        return;
    }
    if (dx >= ady) {
        int err = dx >> 1, x = x0, y = y0;
        for (int i = 0; i <= dx; ++i) {
            Pset(x, y, c);
            ++x;
            err -= ady;
            if (err < 0) { err += dx; y += up ? -1 : 1; }
        }
    } else {
        if (up) { std::swap(x0, x1); std::swap(y0, y1); }
        dx = x1 - x0;
        const bool left = dx < 0;
        const int adx = left ? -dx : dx;
        int err = ady >> 1, x = x0, y = y0;
        for (int i = 0; i <= ady; ++i) {
            Pset(x, y, c);
            ++y;
            err -= adx;
            if (err < 0) { err += ady; x += left ? -1 : 1; }
        }
    }
}
static int Outcode(long x, long y) {
    int o = 0;
    if (x < 0) o |= 1; else if (x >= W) o |= 2;
    if (y < 0) o |= 4; else if (y >= H) o |= 8;
    return o;
}
static int16_t Mid(int16_t a, int16_t b) { return int16_t(int16_t(uint16_t(a) + uint16_t(b)) >> 1); }
static bool Small(int d) { return d == 0 || d == 1 || d == -1; }
static void Clip(int16_t x0, int16_t y0, int16_t x1, int16_t y1, int c, int depth) {
    const int a = Outcode(x0, y0), b = Outcode(x1, y1);
    if (a & b) return;
    if (!(a | b)) { LineOnScreen(x0, y0, x1, y1, c); return; }
    if (Small(int16_t(x1 - x0)) && Small(int16_t(y1 - y0))) { Pset(x0, y0, c); Pset(x1, y1, c); return; }
    if (depth >= 24) return;
    const int16_t mx = Mid(x0, x1), my = Mid(y0, y1);
    Clip(x0, y0, mx, my, c, depth + 1);
    Clip(mx, my, x1, y1, c, depth);         // (the engine pops it back at the same depth)
}
static bool Rect(int x0, int y0, int x1, int y1, int* l, int* t, int* r, int* b) {
    if (x1 < x0) std::swap(x0, x1);
    if (y1 < y0) std::swap(y0, y1);
    if (x1 < 0 || y1 < 0 || x0 >= W || y0 >= H) return false;
    *l = std::max(x0, 0); *t = std::max(y0, 0); *r = std::min(x1, W - 1); *b = std::min(y1, H - 1);
    return true;
}
static void Fill(int x0, int y0, int x1, int y1, int c) {
    int l, t, r, b;
    if (!Rect(x0, y0, x1, y1, &l, &t, &r, &b)) return;
    for (int y = t; y <= b; ++y)
        for (int x = l; x <= r; ++x) g_pix[y * W + x] = uint8_t(c);
}
static void Box(int x0, int y0, int x1, int y1, int c) {
    int l, t, r, b;
    if (!Rect(x0, y0, x1, y1, &l, &t, &r, &b)) return;
    Clip(x0, y0, x1, y0, c, 0);
    Clip(x0, y1, x1, y1, c, 0);
    Clip(x0, y0, x0, y1, c, 0);
    Clip(x1, y0, x1, y1, c, 0);
}
static void Circle(int cx, int cy, int r, int c) {
    if (r > 255) return;
    int x = r, y = 0, err = 1 - r;
    while (x >= y) {
        const int pts[8][2] = {{x, y}, {-x, y}, {-x, -y}, {x, -y}, {y, x}, {-y, x}, {-y, -x}, {y, -x}};
        for (auto& p : pts) Pset(cx + p[0], cy + p[1], c);
        ++y;
        if (err < 0) err += 2 * y + 1;
        else { --x; err += 2 * (y - x) + 1; }
    }
}

// ---- The machine ----------------------------------------------------------------------
static std::vector<uint8_t> ReadFile(const char* path) {
    std::vector<uint8_t> d;
    if (FILE* f = std::fopen(path, "rb")) {
        int ch;
        while ((ch = std::fgetc(f)) != EOF) d.push_back(uint8_t(ch));
        std::fclose(f);
    }
    return d;
}
static void LoadPrg(Machine& m, const char* path) {
    const std::vector<uint8_t> d = ReadFile(path);
    if (d.size() < 3) { std::printf("missing %s\n", path); std::exit(1); }
    const uint16_t at = uint16_t(d[0] | d[1] << 8);
    for (size_t i = 2; i < d.size(); ++i) m.Poke(uint16_t(at + i - 2), d[i]);
}
struct Call { int entry, a; int x0, y0, x1, y1, c, r; };
enum { INIT = 0, CLS = 1, PLOT = 2, LINE = 3, BOX = 4, FILL = 5, CIRCLE = 6 };

static void Model(const Call& k) {
    switch (k.entry) {
    case INIT: if (k.a) std::memset(g_pix, 0, sizeof g_pix); break;
    case CLS: std::memset(g_pix, k.c, sizeof g_pix); break;
    case PLOT: Pset(int16_t(k.x0), int16_t(k.y0), k.c); break;
    case LINE: Clip(int16_t(k.x0), int16_t(k.y0), int16_t(k.x1), int16_t(k.y1), k.c, 0); break;
    case BOX: Box(k.x0, k.y0, k.x1, k.y1, k.c); break;
    case FILL: Fill(k.x0, k.y0, k.x1, k.y1, k.c); break;
    case CIRCLE: Circle(k.x0, k.y0, k.r, k.c); break;
    }
}
static bool RunCalls(Machine& m, const std::vector<Call>& calls) {
    uint16_t at = 0xC100;
    for (const Call& k : calls) {
        const int v[] = {k.x0, k.y0, k.x1, k.y1};
        m.Poke(at++, uint8_t(k.entry));
        m.Poke(at++, uint8_t(k.a));
        for (int i : v) { m.Poke(at++, uint8_t(i)); m.Poke(at++, uint8_t(i >> 8)); }
        m.Poke(at++, uint8_t(k.c));
        m.Poke(at++, uint8_t(k.r));
        m.Poke(at++, uint8_t(k.r >> 8));
        if (at > 0xCF00) { std::printf("too many calls\n"); std::exit(1); }
    }
    m.Poke(at, 0xFF);
    m.Serial().TakeReceived();
    m.Serial().Send("SYS 49152\r");
    std::string got;
    for (int i = 0; i < 400 && got.find("READY.") == std::string::npos; ++i) {
        m.Run(kMs * 10);
        got += m.Serial().TakeReceived();
    }
    return got.find("READY.") != std::string::npos;
}
static int Compare(Machine& m, const char* what) {
    int bad = 0, first = -1;
    for (int i = 0; i < W * H; ++i)
        if (PeekVram(m, kBitmap + uint32_t(i)) != g_pix[i]) { if (first < 0) first = i; ++bad; }
    if (bad)
        std::printf("    %s: %d pixels differ; first at (%d,%d): machine %d, model %d\n", what, bad, first % W,
                    first / W, PeekVram(m, kBitmap + uint32_t(first)), g_pix[first]);
    return bad;
}

int main(int argc, char** argv) {
    Machine m(argc, argv);
    m.Reset();
    m.RunUntilReady();                  // (until BASIC says READY.)
    LoadPrg(m, "build/engine/engine.prg");
    LoadPrg(m, "build/engine/engine_drive.prg");
    std::mt19937 rng(64);
    auto R = [&](int lo, int hi) { return int(std::uniform_int_distribution<int>(lo, hi)(rng)); };
    auto coord = [&](int span) {                     // mostly on the screen, sometimes far off
        const int k = R(0, 9);
        return k < 7 ? R(-20, span + 20) : k < 9 ? R(-2000, span + 2000) : R(-16000, 16000);
    };
    std::printf("The core engine, version 1: graphics\n");

    // INIT, CLS
    std::vector<Call> calls = {{INIT, 1, 0, 0, 0, 0, 0, 0}};
    for (const Call& k : calls) Model(k);
    Check(RunCalls(m, calls), "INIT runs (SYS 49152 comes back to READY.)");
    Check(Compare(m, "INIT") == 0 && m.Root()->system_top__DOT__video__DOT__l_config[0] == 0x3F,
          "INIT: the bitmap clear, layer 0 = 8-bit bitmap 320x240");
    calls = {{CLS, 0, 0, 0, 0, 0, 37, 0}};
    for (const Call& k : calls) Model(k);
    RunCalls(m, calls);
    Check(Compare(m, "CLS") == 0, "CLS: all 76,800 pixels in color 37");

    struct Kind { int entry; const char* name; int n; };
    const Kind kinds[] = {{PLOT, "PLOT", 250}, {LINE, "LINE", 250}, {BOX, "BOX", 80}, {FILL, "FILL", 60},
                          {CIRCLE, "CIRCLE", 80}};
    for (const Kind& kd : kinds) {
        calls.clear();
        for (int i = 0; i < kd.n; ++i) {
            Call k{kd.entry, 0, coord(W), coord(H), coord(W), coord(H), R(1, 255), R(0, 200)};
            if (kd.entry == CIRCLE) { k.x0 = R(-150, W + 150); k.y0 = R(-150, H + 150); }
            if (kd.entry == FILL && R(0, 1)) { k.x1 = k.x0 + R(-60, 60); k.y1 = k.y0 + R(-40, 40); }
            calls.push_back(k);
        }
        for (const Call& k : calls) Model(k);
        const bool ran = RunCalls(m, calls);
        const int bad = Compare(m, kd.name);
        Check(ran && bad == 0, std::string(kd.name) + ": " + std::to_string(kd.n) +
                                   " random calls (on, across and far off the screen), every pixel as the model");
    }
    Check(m.Peek(0x8000) == 0x4C, "the entry table is still there (nothing drew into memory)");

    // ---- The graphics BASIC: the engine's first client --------------------------------
    std::printf("The graphics BASIC (GBASIC.PRG: installed with SYS 30720)\n");
    LoadPrg(m, "build/engine/gbasic.prg");
    std::string said;
    // type a line; run until BASIC says READY. (a program line: until its echo has gone
    // quiet), at most `ms`
    auto type = [&](const std::string& line, int ms = 60) {
        m.Serial().Send(line + "\r");
        const bool program_line = !line.empty() && line[0] >= '0' && line[0] <= '9';
        std::string here;
        int quiet = 0;
        for (int t = 0; t < ms; t += 5) {
            m.Run(kMs * 5);
            const std::string more = m.Serial().TakeReceived();
            here += more;
            quiet = more.empty() ? quiet + 5 : 0;
            if (quiet >= 15 && !m.Serial().Queued() &&
                (here.find("READY.") != std::string::npos || (program_line && here.size() > line.size()))) break;
        }
        said += here;
    };
    said.clear();
    type("SYS 30720", 300);
    Check(said.find("GRAPHICS BASIC V2") != std::string::npos, "SYS 30720 installs it: \"GRAPHICS BASIC V2\"");
    // a program of random drawing statements (many reaching off the screen), and BASIC's own
    // variables and strings, which must survive hundreds of engine calls (zero page put aside)
    std::vector<std::string> prog = {"10 GRAPHICS 1:A$=\"MIRAGE\":B=1234.5", "20 CLS"};
    std::memset(g_pix, 0, sizeof g_pix);
    int gc = 1;
    for (int i = 0; i < 40; ++i) {
        const int k = R(0, 4), c = R(1, 255);
        const int x0 = coord(W), y0 = coord(H), x1 = coord(W), y1 = coord(H), r = R(0, 120);
        char line[160];
        const int n = 30 + i * 10;
        switch (k) {
        case 0: std::snprintf(line, sizeof line, "%d PLOT %d,%d,%d", n, x0, y0, c); Pset(int16_t(x0), int16_t(y0), c); break;
        case 1: std::snprintf(line, sizeof line, "%d LINE %d,%d,%d,%d,%d", n, x0, y0, x1, y1, c);
                Clip(int16_t(x0), int16_t(y0), int16_t(x1), int16_t(y1), c, 0); break;
        case 2: std::snprintf(line, sizeof line, "%d COLOR %d:BOX %d,%d,%d,%d", n, c, x0, y0, x1, y1);
                gc = c; Box(x0, y0, x1, y1, gc); break;
        case 3: std::snprintf(line, sizeof line, "%d FILL %d,%d,%d,%d", n, x0, y0, x0 + R(-50, 50), y0 + R(-40, 40));
                { int fx1, fy1; std::sscanf(std::strrchr(line, ' ') + 1, "%*d,%*d,%d,%d", &fx1, &fy1);
                  Fill(x0, y0, fx1, fy1, gc); } break;
        default: std::snprintf(line, sizeof line, "%d CIRCLE %d,%d,%d,%d", n, R(-100, W + 100), R(-100, H + 100), r, c);
                { int cx, cy; std::sscanf(std::strchr(line, 'E') + 2, "%d,%d", &cx, &cy); Circle(cx, cy, r, c); } break;
        }
        prog.push_back(line);
    }
    prog.push_back("990 FOR I=1 TO 100:PLOT I,0,9:NEXT:PRINT \"OK \";A$;B;LEN(A$+\"64\")");
    for (int i = 1; i <= 100; ++i) Pset(i, 0, 9);
    for (const std::string& l : prog) type(l, 40);
    said.clear();
    type("LIST", 1500);
    bool listed = true;
    for (const std::string& l : prog)
        if (said.find(" " + l + "\r") == std::string::npos && said.find(" " + l + "\n") == std::string::npos) {
            std::printf("    not listed back: %s\n", l.c_str());
            listed = false;
            break;
        }
    Check(listed, "LIST gives back all " + std::to_string(prog.size()) + " lines exactly as typed (the new keywords too)");
    said.clear();
    type("RUN", 3000);
    Check(said.find("OK MIRAGE 1234.5  8") != std::string::npos,
          "RUN: BASIC's variables and strings intact after the engine calls (\"OK MIRAGE 1234.5  8\")");
    Check(Compare(m, "BASIC") == 0, "RUN: every pixel as the model (40 random statements, CLS, COLOR, a loop)");
    said.clear();
    type("PRINT PAD(1):CIRCLE 1,2,3:PLOT 70000,1", 300);
    Check(said.find("?ILLEGAL QUANTITY ERROR") != std::string::npos && said.find(" 0 ") != std::string::npos,
          "PAD(1) gives 0 (no button); a coordinate of 70000: ?ILLEGAL QUANTITY ERROR");
    said.clear();
    type("NEW", 200);
    type("10 PRINT \"PLAIN\":LINE 1,1,2,2", 60);
    type("RUN", 500);
    Check(said.find("PLAIN") != std::string::npos, "NEW keeps it installed (only a cold start removes it)");

    // ---- Version 2 (Day 9): games in BASIC -------------------------------------------
    std::printf("The graphics BASIC, version 2: sprites, input, sound\n");
    type("NEW", 200);
    said.clear();
    // image 1: a 16 x 16 picture, two rows given (the rest stays as it was: 0)
    type("SPRDEF 1,0,\".123456789ABCDEF\":SPRDEF 1,15,\"F\"", 200);
    type("SPRITE 0,100,50,1", 200);
    uint8_t at[8];
    for (int i = 0; i < 8; ++i) at[i] = PeekVram(m, 0x1F800 + uint32_t(i));
    Check(at[0] == 4 && at[1] == 0x0B && at[2] == 100 && at[3] == 0 && at[4] == 50 && at[5] == 0 && at[6] == 8 && at[7] == 0x50,
          "SPRITE 0,100,50,1: its attributes (image 1 at $16080, 4 bits, x 100, y 50, between the layers, 16 x 16)");
    Check(PeekVram(m, 0x16080) == 0x01 && PeekVram(m, 0x16081) == 0x23 && PeekVram(m, 0x16087) == 0xEF &&
              PeekVram(m, 0x16080 + 15 * 8) == 0xF0 && PeekVram(m, 0x16080 + 15 * 8 + 1) == 0x00,
          "SPRDEF 1,row,\".123..F\": the pixels into video memory (short rows: the rest see-through)");
    said.clear();
    type("SPRITE 1,110,60:PRINT HIT(0,1)", 300);          // (BASIC lines: under ~70 characters)
    type("SPRITE 1,200,60:PRINT HIT(0,1)", 300);
    type("SPRITE 1:PRINT HIT(1,0)", 300);
    Check(said.find(" 1 \r") != std::string::npos && said.find("HIT(1,0)\r\n 0 ") != std::string::npos &&
              said.find("200,60:PRINT HIT(0,1)\r\n 0 ") != std::string::npos,
          "HIT: overlapping 1, apart 0, hidden 0");
    m.Key(0x50, true);                                  // left arrow held ...
    m.Key(0x2C, true);                                  // ... and space
    said.clear();
    type("PRINT JOY(1);KEY(44);KEY(4)", 300);
    m.Key(0x50, false);
    m.Key(0x2C, false);
    Check(said.find(" 20  1  0") != std::string::npos, "JOY(1) with the left arrow and space: 4 + 16 = 20; KEY(44) 1, KEY(4) 0");
    type("VOLUME 9:SOUND 1,48,2,5", 200);
    auto* r = m.Root();
    const int freq = r->system_top__DOT__sid__DOT__r[0] | r->system_top__DOT__sid__DOT__r[1] << 8;
    Check(freq == 17822 / 4 && r->system_top__DOT__sid__DOT__r[4] == 0x21 && r->system_top__DOT__sid__DOT__r[5] == 5 &&
              (r->system_top__DOT__sid__DOT__r[24] & 15) == 9,
          "SOUND 1,48,2,5: middle C (" + std::to_string(freq) + "), sawtooth, gate on, fading in 5; VOLUME 9");
    type("LOCATE 12,7:PRINT \"MIRAGE\";", 200);
    const int scroll = m.Peek(0xF7);                    // (after: the echo may have scrolled the screen)
    const uint32_t cellat = uint32_t(((12 + scroll) & 31) * 256 + 7 * 2);
    Check(PeekVram(m, cellat) == 'M' && PeekVram(m, cellat + 10) == 'E', "LOCATE 12,7: PRINT writes there");
    type("PALETTE 200,15,8,1", 200);
    Check(PeekVram(m, 0x1F000 + 400) == 0x81 && PeekVram(m, 0x1F000 + 401) == 0x0F, "PALETTE 200,15,8,1: color 200 = $F81");
    const int f0 = m.Peek(0xD00E);
    type("FOR I=1 TO 30:VSYNC:NEXT", 1500);
    const int frames = (m.Peek(0xD00E) - f0) & 255;
    Check(frames >= 30 && frames <= 34, "VSYNC x 30: 30 pictures went by (" + std::to_string(frames) + ")");

    // ---- Sampled sound (version 2, Day 9): BLOAD + SAMPLE, from the graphics BASIC ---------
    // TONE.SMP (sw/tools/wav2smp.py --tone 500): one second of a 500 Hz sine, 8,010 samples a
    // second, 4 bits each. Loaded from the card into banked RAM, played by timer 2's NMIs
    // writing the sound chip's volume while BASIC runs on.
    {
        std::printf("Sampled sound (version 2): SAMPLE\n");
        const std::string image = "build/test/engine_card.img";
        std::string err;
        if (!CreateCardImage(image, 64, &err)) Check(false, "make a card: " + err);
        {
            FileDevice dev;
            dev.Open(image);
            Fat32 fs(dev);
            fs.Mount();
            std::vector<uint8_t> tone;
            if (FILE* f = std::fopen("build/samples/tone.smp", "rb")) {
                int c;
                while ((c = std::fgetc(f)) != EOF) tone.push_back(uint8_t(c));
                std::fclose(f);
            }
            fs.WriteFile("/TONE.SMP", tone);
        }
        char a0[] = "engine_test", a1[] = "--sd";
        std::vector<char> path(image.begin(), image.end());
        path.push_back(0);
        char* av[] = {a0, a1, path.data(), nullptr};
        Machine s(3, av);
        s.Reset();
        s.RunUntilReady();
        s.Serial().TakeReceived();
        LoadPrg(s, "build/engine/gbasic.prg");
        auto say = [&](const std::string& line, int ms) {
            s.Serial().Send(line + "\r");
            std::string here;
            for (int t = 0; t < ms && here.find("READY.") == std::string::npos; ++t) {
                s.Run(kMs);
                here += s.Serial().TakeReceived();
            }
            return here;
        };
        Check(say("SYS 30720", 300).find("GRAPHICS BASIC V2") != std::string::npos, "the graphics BASIC, on a machine with a card");
        const std::string loaded = say("SAMPLE \"TONE.SMP\",20", 8000);
        Check(loaded.find("READY.") != std::string::npos && loaded.find("ERROR") == std::string::npos,
              "SAMPLE \"TONE.SMP\",20: from the card into banked RAM (bank 20)");
        std::vector<int16_t> sound, part;
        say("SAMPLE 20", 200);
        const bool playing = s.Root()->system_top__DOT__cia2__DOT__start;
        s.Run(100 * kMs);                                 // (settle: the output stage's high-pass)
        s.TakeAudio(part);
        const std::string meanwhile = say("PRINT 6*7", 300);
        s.TakeAudio(part);                                // (what came while BASIC worked: not counted)
        for (int t = 0; t < 500; ++t) {
            s.Run(kMs);
            s.TakeAudio(part);
            sound.insert(sound.end(), part.begin(), part.end());
        }
        double mean = 0, rms = 0;
        for (int16_t v : sound) mean += v;
        mean /= double(sound.empty() ? 1 : sound.size());
        for (int16_t v : sound) rms += (v - mean) * (v - mean);
        rms = std::sqrt(rms / double(sound.empty() ? 1 : sound.size()));
        // half-waves, counted with hysteresis (a 4-bit step sitting at the middle mustn't count twice)
        int crossings = 0, side = 0;
        for (int16_t v : sound) {
            const double d = v - mean;
            if (d > rms * 0.5 && side <= 0) { crossings += side < 0; side = 1; }
            if (d < -rms * 0.5 && side >= 0) { crossings += side > 0; side = -1; }
        }
        Check(playing && std::abs(crossings - 500) <= 6 && rms > 500,
              "SAMPLE 20: a 500 Hz tone at the audio pins (" + std::to_string(crossings) + " half-waves in 0.5 s, RMS " +
                  std::to_string(int(rms)) + ")");
        Check(meanwhile.find("42") != std::string::npos, "BASIC works on while it plays (PRINT 6*7)");
        s.Run(700 * kMs);
        Check(!s.Root()->system_top__DOT__cia2__DOT__start, "it stops by itself at the end (timer 2 stopped)");
        const std::string missing = say("SAMPLE \"NOPE.SMP\",20", 3000);
        Check(missing.find("?FILE NOT FOUND ERROR") != std::string::npos, "SAMPLE \"NOPE.SMP\",20: ?FILE NOT FOUND ERROR");
    }

    std::printf(g_failures ? "FAILED: %d\n" : "All engine checks passed.\n", g_failures);
    if (argc > 1) {                                  // a picture of the result
        FILE* f = std::fopen(argv[1], "wb");
        std::fprintf(f, "P6\n%d %d\n255\n", W, H);
        for (int i = 0; i < W * H; ++i) {
            const uint8_t c = PeekVram(m, kBitmap + uint32_t(i));
            const uint8_t rgb[3] = {uint8_t(c * 7), uint8_t(c * 13), uint8_t(c * 29)};
            std::fwrite(rgb, 1, 3, f);
        }
        std::fclose(f);
    }
    return g_failures ? 1 : 0;
}
