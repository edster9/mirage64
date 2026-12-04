// ============================================================================
// Mirage 64 — video chip test (sim/test/video_test.cpp)
// ============================================================================
// `make test-video`. Runs the real hardware and ROMs, drives everything from
// BASIC over the serial port, and checks the picture that arrives at the
// virtual VGA monitor — every pixel of it.
//
// The heart of it is a REFERENCE RENDERER: ~20 lines of C++ that compute what
// each pixel should be, straight from the rules in rtl/video/video.v (text map
// -> font -> palette), using the chip's own memories. If the hardware's
// pipeline, fetcher, line buffer, timing or the monitor's sync handling were
// off by even one pixel, the frames wouldn't match.
// ============================================================================
#include <algorithm>
#include <cstdio>
#include <cstdlib>
#include <set>
#include <string>
#include <vector>

#include "machine.h"

static int g_failures = 0;

static void Check(bool ok, const std::string& what) {
    std::printf("  %s  %s\n", ok ? "ok  " : "FAIL", what.c_str());
    if (!ok) ++g_failures;
}

// ---- Driving the machine through the serial port --------------------------------
static void RunMs(Machine& m, double ms) { m.Run(uint64_t(ms * 25'175)); m.Serial().TakeReceived(); }

// Type a line, then wait until BASIC answers READY. (BASIC is slow at 3 MHz:
// printing 40 numbered lines takes about half a second.)
static void Type(Machine& m, const std::string& line) {
    m.Serial().Send(line + "\r");
    std::string heard;
    for (int i = 0; i < 1000 && heard.find("READY.") == std::string::npos; ++i) {
        m.Run(25'175 * 5);
        heard += m.Serial().TakeReceived();
    }
    RunMs(m, 50);                          // a few more frames: the picture shows the final state
}

static void Boot(Machine& m) {
    m.Reset();
    RunMs(m, 1200);                        // memory test (~0.4 s) + banner
}

// ---- The reference renderer ----------------------------------------------------------
static uint32_t PaletteRgb(const Machine& m, int idx) {
    const uint8_t lo = PeekVram(m, 0x1F000 + 2 * uint32_t(idx)), hi = PeekVram(m, 0x1F001 + 2 * uint32_t(idx));
    const uint32_t r = hi & 15, g = lo >> 4, b = lo & 15;
    return (r * 17) << 16 | (g * 17) << 8 | (b * 17);
}

static uint32_t ExpectedPixel(const Machine& m, int x, int y) {
    const bool mode40 = ReadVideoRegister(m, 8) & 1;
    const int col = mode40 ? x / 16 : x / 8, px = mode40 ? (x / 2) % 8 : x % 8;
    const int row = y / 16, line = y % 16;
    const uint32_t map = uint32_t(ReadVideoRegister(m, 13) & 15) << 13;
    const uint32_t cell = map + uint32_t((row + ReadVideoRegister(m, 9)) & 31) * 256 + uint32_t(col) * 2;
    const uint8_t ch = PeekVram(m, cell), colors = PeekVram(m, cell + 1);
    const bool on = (PeekVram(m, 0x1E000 + uint32_t(ch) * 16 + uint32_t(line)) >> (7 - px)) & 1;
    return PaletteRgb(m, on ? (colors & 15) : (colors >> 4));
}

// ---- Layers (Phase 10b): the same idea, from the rules in rtl/video/layer.v --------
static uint8_t Reg(const Machine& m, int r) { return ReadVideoRegister(m, r); }

// What the layers read: video memory itself. (At $1E000-$1FFFF the CPU's ports see the
// chip's font and palette instead; the layers see the memory underneath, which only they
// read. So maps, tiles and bitmaps belong in $00000-$1DFFF.)
static uint8_t RawVram(const Machine& m, uint32_t a) { return m.Root()->system_top__DOT__vram__DOT__mem[a & 0x1FFFF]; }

// Layer L's palette index at screen pixel (x, y); 0 = transparent.
static uint8_t LayerIndex(const Machine& m, int L, int x, int y) {
    const int b = 48 + 8 * L;                                 // $D030 / $D038
    const int cfg = Reg(m, b), mode = cfg & 3;
    if (mode == 0) return 0;
    const int depth = cfg >> 2 & 3, bpp = 1 << depth;
    const int sx = x >> (cfg >> 4 & 1), sy = y >> (cfg >> 5 & 1);
    const uint32_t tilebase = uint32_t(Reg(m, b + 3)) << 9;
    auto pixel = [&](uint32_t addr, int i) {                  // pixel i at addr, the leftmost in the top bits
        const int bit = i * bpp;
        const uint8_t byte = RawVram(m, addr + uint32_t(bit / 8));
        return (byte >> (8 - bpp - bit % 8)) & ((1 << bpp) - 1);
    };
    auto color = [&](int v, int pal) { return uint8_t(depth == 3 ? v : v ? pal * 16 + v : 0); };
    if (mode == 3) {                                          // bitmap
        const int width = (cfg & 0x10) ? 320 : 640;
        return color(pixel(tilebase + uint32_t(sy) * uint32_t(width * bpp / 8), sx), Reg(m, b + 5) >> 4);
    }
    const int tw = (mode == 2 && (cfg & 0x40)) ? 16 : 8, th = (mode == 1 || (cfg & 0x80)) ? 16 : 8;
    const int msz = Reg(m, b + 1), mapw = 32 << (msz & 3), maph = 32 << (msz >> 2 & 3);
    const int hs = Reg(m, b + 4) | (Reg(m, b + 5) & 3) << 8, vs = Reg(m, b + 6) | (Reg(m, b + 7) & 3) << 8;
    const int px = (sx + hs) % (mapw * tw), py = (sy + vs) % (maph * th);
    const uint32_t entry = (uint32_t(Reg(m, b + 2)) << 9) + uint32_t((py / th) * mapw + px / tw) * 2;
    const uint8_t m0 = RawVram(m, entry), m1 = RawVram(m, entry + 1);
    if (mode == 1) {                                          // text: the font, fg / bg
        const bool on = (PeekVram(m, 0x1E000 + uint32_t(m0) * 16 + uint32_t(py % 16)) >> (7 - px % 8)) & 1;
        return uint8_t(on ? (m1 & 15) : (m1 >> 4));
    }
    int tx = px % tw, ty = py % th;                           // tiles: flips, then the tile's row
    if (m1 & 4) tx = tw - 1 - tx;
    if (m1 & 8) ty = th - 1 - ty;
    const int rowbytes = tw * bpp / 8;
    const uint32_t row = tilebase + uint32_t(m0 | (m1 & 3) << 8) * uint32_t(rowbytes * th) + uint32_t(ty * rowbytes);
    return color(pixel(row, tx), m1 >> 4);
}

static int LayeredMismatches(const Machine& m, int* first_x = nullptr, int* first_y = nullptr) {
    const auto& frame = m.Monitor().Frame();
    const bool text1 = (Reg(m, 56) & 3) == 1;
    const int cw = (Reg(m, 56) & 0x10) ? 16 : 8, cx = Reg(m, 10), cy = Reg(m, 11);
    int bad = 0;
    for (int y = 0; y < 480; ++y)
        for (int x = 0; x < 640; ++x) {
            if (text1 && x / cw == cx && y / 16 == cy) continue;   // (the cursor blinks)
            const uint8_t i1 = LayerIndex(m, 1, x, y), i0 = LayerIndex(m, 0, x, y);
            const uint32_t want = PaletteRgb(m, i1 ? i1 : i0 ? i0 : Reg(m, 32));
            if ((frame[size_t(y) * 640 + size_t(x)] & 0xFFFFFF) != want && bad++ == 0 && first_x) {
                *first_x = x;
                *first_y = y;
            }
        }
    return bad;
}

static void CheckLayers(Machine& m, const std::string& what) {
    RunMs(m, 50);
    int fx = -1, fy = -1;
    const int bad = LayeredMismatches(m, &fx, &fy);
    if (bad && std::getenv("LAYER_DEBUG")) {
        std::printf("    first: x %d y %d: layer1 %d layer0 %d backdrop %d; frame %06X; bad pixels per line:", fx, fy,
                    LayerIndex(m, 1, fx, fy), LayerIndex(m, 0, fx, fy), Reg(m, 32),
                    m.Monitor().Frame()[size_t(fy) * 640 + size_t(fx)] & 0xFFFFFF);
        for (int y = 0; y < 480; ++y) {
            int n = 0;
            for (int x = 0; x < 640; ++x) {
                const uint8_t i1 = LayerIndex(m, 1, x, y), i0 = LayerIndex(m, 0, x, y);
                n += (m.Monitor().Frame()[size_t(y) * 640 + size_t(x)] & 0xFFFFFF) != PaletteRgb(m, i1 ? i1 : i0 ? i0 : Reg(m, 32));
            }
            if (n) std::printf(" %d:%d", y, n);
        }
        std::printf("\n    regs:");
        for (int r = 48; r < 64; ++r) std::printf(" %02X", Reg(m, r));
        std::printf("\n");
    }
    Check(bad == 0, what + " — picture = reference" +
                        (bad ? " (" + std::to_string(bad) + " pixels differ, first at " + std::to_string(fx) + "," +
                                   std::to_string(fy) + ")"
                             : ""));
}

// Video memory gets its contents the way a program's would: through port 0, by a
// little 6502 routine (at $C000) that copies pages of RAM ($2000 up) to it.
static void WriteVram(Machine& m, uint32_t vaddr, std::vector<uint8_t> data) {
    static const uint8_t copy[] = {
        0xAD, 0xF1, 0xC0, 0x8D, 0x00, 0xD0,   // LDA $C0F1 / STA ADDR_L
        0xAD, 0xF2, 0xC0, 0x8D, 0x01, 0xD0,   // LDA $C0F2 / STA ADDR_M
        0xAD, 0xF3, 0xC0, 0x09, 0x10, 0x8D, 0x02, 0xD0,   // LDA $C0F3 / ORA #$10 (step 1) / STA ADDR_H
        0xAD, 0xF0, 0xC0, 0x8D, 0x21, 0xC0,   // LDA $C0F0 / STA $C021 (the page to copy from)
        0xAE, 0xF4, 0xC0, 0xA0, 0x00,         // LDX $C0F4 (pages) / LDY #0
        0xB9, 0x00, 0x20, 0x8D, 0x03, 0xD0,   // $C01F: LDA $2000,Y / STA DATA
        0xC8, 0xD0, 0xF7,                     // INY / BNE $C01F
        0xEE, 0x21, 0xC0, 0xCA, 0xD0, 0xF1,   // INC $C021 / DEX / BNE $C01F
        0x60};                                // RTS
    for (size_t i = 0; i < sizeof copy; ++i) m.Poke(uint16_t(0xC000 + i), copy[i]);
    data.resize((data.size() + 255) & ~size_t(255));
    for (size_t done = 0; done < data.size(); done += 0x4000) {
        const size_t n = std::min<size_t>(0x4000, data.size() - done);
        for (size_t i = 0; i < n; ++i) m.Poke(uint16_t(0x2000 + i), data[done + i]);
        const uint32_t a = vaddr + uint32_t(done);
        m.Poke(0xC0F0, 0x20);
        m.Poke(0xC0F1, uint8_t(a));
        m.Poke(0xC0F2, uint8_t(a >> 8));
        m.Poke(0xC0F3, uint8_t(a >> 16 & 1));
        m.Poke(0xC0F4, uint8_t(n / 256));
        Type(m, "SYS 49152");
    }
}

// POKE registers from BASIC (lines kept short: BASIC's input line holds ~70 characters),
// then make sure every one took.
static bool Pokes(Machine& m, const std::vector<std::pair<int, int>>& regs) {
    std::string line;
    for (const auto& [a, v] : regs) {
        const std::string p = "POKE " + std::to_string(a) + "," + std::to_string(v);
        if (line.size() + p.size() + 1 > 60) {
            Type(m, line);
            line.clear();
        }
        line += (line.empty() ? "" : ":") + p;
    }
    if (!line.empty()) Type(m, line);
    bool ok = true;
    for (const auto& [a, v] : regs) {
        const int want = (a & 0x3F) == 53 || (a & 0x3F) == 61 ? (v & 0xF3) : (a & 0x3F) == 49 || (a & 0x3F) == 57 ? (v & 15)
                                                                     : (a & 0x3F) == 55 || (a & 0x3F) == 63 ? (v & 3) : v;
        if (Reg(m, a & 0x3F) != want) {
            std::printf("    register $%04X = %d, not %d\n", a, Reg(m, a & 0x3F), want);
            ok = false;
        }
    }
    return ok;
}

static std::vector<uint8_t> Random(size_t n, uint32_t seed) {
    std::vector<uint8_t> v(n);
    for (auto& b : v) {
        seed = seed * 1664525u + 1013904223u;
        b = uint8_t(seed >> 24);
    }
    return v;
}

// Compare the monitor's last complete frame with the reference (skipping the
// cursor's cell: it blinks). Returns the number of wrong pixels.
static int FrameMismatches(const Machine& m) {
    const auto& frame = m.Monitor().Frame();
    const bool mode40 = ReadVideoRegister(m, 8) & 1;
    const int cw = mode40 ? 16 : 8, cx = ReadVideoRegister(m, 10), cy = ReadVideoRegister(m, 11);
    int bad = 0;
    for (int y = 0; y < 480; ++y)
        for (int x = 0; x < 640; ++x) {
            if (x / cw == cx && y / 16 == cy) continue;
            if ((frame[size_t(y) * 640 + size_t(x)] & 0xFFFFFF) != ExpectedPixel(m, x, y)) ++bad;
        }
    return bad;
}

static void CheckFrame(Machine& m, const std::string& what) {
    RunMs(m, 50);                          // a few complete frames with the current contents
    const int bad = FrameMismatches(m);
    Check(bad == 0, what + " — picture = reference" + (bad ? " (" + std::to_string(bad) + " pixels differ)" : ""));
}

int main(int argc, char** argv) {
    Machine m(argc, argv);
    std::printf("Video chip:\n");
    Boot(m);
    const MonitorStatus st = m.Monitor().Status();
    Check(st.state == MonitorStatus::Locked && m.Monitor().Width() == 640 && m.Monitor().Height() == 480,
          "the monitor locks on: " + st.Describe());

    std::vector<std::string> text = ScreenText(m);
    Check(text[1] == "MIRAGE 64 BASIC V1.0" && text[3] == " 38655 BYTES FREE" && text[5] == "READY.",
          "boot screen text: banner, bytes free, READY.");
    CheckFrame(m, "boot screen");

    // The cursor blinks: its cell alternates between two looks.
    const auto cursor_sum = [&] {
        const auto& f = m.Monitor().Frame();
        uint64_t sum = 0;
        for (int y = 6 * 16; y < 7 * 16; ++y) for (int x = 0; x < 8; ++x) sum += f[size_t(y) * 640 + size_t(x)] & 0xFFFFFF;
        return sum;
    };
    std::set<uint64_t> looks;
    for (int i = 0; i < 8; ++i) { looks.insert(cursor_sum()); RunMs(m, 100); }
    Check(looks.size() == 2, "the cursor blinks (row 6, column 0)");

    // ---- The data port: read the font through ADDR/DATA ----------------------
    // ADDR = $1E000 + 'A'*16 + 4 = $1E414, step 1: the 'A' glyph's rows 4 and 5.
    Type(m, "POKE 53248,20:POKE 53249,228:POKE 53250,17:A=PEEK(53251):B=PEEK(53251)");
    Type(m, "PRINT A;B");
    char want[32];
    std::snprintf(want, sizeof want, " %d  %d", PeekVram(m, 0x1E414), PeekVram(m, 0x1E415));
    text = ScreenText(m);
    bool found = false;
    for (const auto& line : text) found |= line == want;
    Check(found, std::string("reading the font through the data port gives its bytes:") + want);
    Check(ReadVideoRegister(m, 0) == 0x16, "ADDR stepped on by 1 per read (now $1E416)");
    const uint8_t before = ReadVideoRegister(m, 0);
    for (int i = 0; i < 5; ++i) (void)m.Peek(0xD003);
    Check(ReadVideoRegister(m, 0) == before, "the debugger's Peek($D003) doesn't step ADDR");

    // ---- Writing the palette through the port: blue background -> dark red ----
    Type(m, "POKE 53248,12:POKE 53249,240:POKE 53250,17:POKE 53251,0:POKE 53251,8");
    Check(PaletteRgb(m, 6) == 0x880000, "palette entry 6 (the background) is now dark red");
    CheckFrame(m, "after changing the palette");

    // ---- Redefining a character: '@' becomes a solid box with a hole --------------
    Type(m, "POKE 53248,0:POKE 53249,228:POKE 53250,17");                 // $1E400 = '@'*16
    Type(m, "FOR I=0 TO 15:POKE 53251,255+24*(I>4 AND I<11):NEXT:PRINT \"@@@\"");
    Check(PeekVram(m, 0x1E400) == 0xFF && PeekVram(m, 0x1E406) == 0xE7, "'@' glyph rewritten through the port");
    CheckFrame(m, "with the redefined '@'");

    // ---- Scrolling: 40 more lines -------------------------------------------------
    Type(m, "FOR I=1 TO 40:PRINT \"SCROLL LINE\";I:NEXT");
    text = ScreenText(m);
    Check(ReadVideoRegister(m, 9) != 0, "hardware scrolling in use (SCROLL = " + std::to_string(ReadVideoRegister(m, 9)) + ")");
    Check(text[26] == "SCROLL LINE 40" && text[28] == "READY.", "the last lines are at the bottom of the screen");
    CheckFrame(m, "after scrolling");

    // ---- 40 columns -------------------------------------------------------------
    Type(m, "POKE 53256,1:PRINT CHR$(12);\"FORTY COLUMNS\"");
    text = ScreenText(m);
    Check(text[0] == "FORTY COLUMNS", "40-column mode + clear screen (CHR$(12))");
    CheckFrame(m, "40 columns (pixels doubled sideways)");

    // ---- Colors from BASIC: POKE 255 = text color -------------------------------
    Type(m, "POKE 53256,0:POKE 255,30:PRINT CHR$(12);\"WHITE BACKGROUND\"");
    Check(PeekVram(m, 0x00001) == 30, "POKE 255,30 colors the next characters (light blue on white)");
    CheckFrame(m, "80 columns again, new colors");

    // ---- The Phase 1 test pattern is still in there ----------------------------------
    Type(m, "POKE 53256,128");
    RunMs(m, 50);
    const auto& f = m.Monitor().Frame();
    Check((f[240 * 640 + 40] & 0xFFFFFF) == 0xFFFFFF && (f[240 * 640 + 600] & 0xFFFFFF) == 0x000000,
          "MODE bit 7 shows the color-bar test pattern (white ... black)");

    // ---- Layers (Phase 10b) --------------------------------------------------------
    // Random tiles, maps and bitmaps; every mode drawn, compared pixel by pixel with the
    // reference renderer above. The text layer's background is made transparent (color 0)
    // so layer 0 shows through it.
    std::printf("Layers ($D030 layer 0, $D038 layer 1, $D020 backdrop):\n");
    Type(m, "POKE 53256,0:POKE 255,14:PRINT CHR$(12);\"LAYERS\"");
    CheckLayers(m, "text with a transparent background (layer 0 off: the backdrop, black)");
    WriteVram(m, 0x04000, Random(0x2000, 1));                 // maps: 8 KB at $04000 (MAPBASE 32)
    WriteVram(m, 0x08000, Random(0x2000, 2));                 // tiles: 8 KB at $08000 (TILEBASE 64)
    // (layer 0: 53296 CONFIG, 53297 MAPSIZE, 53298 MAPBASE, 53299 TILEBASE, 53300/1 HSCROLL, 53302/3 VSCROLL)
    // tiles, 4 bits per pixel, 8x8, map 64x32, pixels doubled both ways (320x240), scrolled 13/7
    Check(Pokes(m, {{53297, 1}, {53298, 32}, {53299, 64}, {53300, 13}, {53302, 7}, {53296, 2 | 2 << 2 | 0x30}}),
          "registers set");
    CheckLayers(m, "layer 0: 4-bit tiles 8x8, 320x240, scrolled (13, 7), flips + palette offsets");
    WriteVram(m, 0x0A000, Random(0x4000, 3));
    // tiles, 2 bits per pixel, 16x16, map 32x32, 640x480, scrolled 300/100
    Check(Pokes(m, {{53297, 0}, {53299, 80}, {53300, 44}, {53301, 1}, {53302, 100}, {53296, 2 | 1 << 2 | 0xC0}}),
          "registers set");
    CheckLayers(m, "layer 0: 2-bit tiles 16x16, 640x480, scrolled (300, 100)");
    WriteVram(m, 0x10000, Random(38400, 4));
    // a bitmap: 320x240, 4 bits per pixel, palette offset 3
    Check(Pokes(m, {{53299, 128}, {53300, 0}, {53301, 3 << 4}, {53302, 0}, {53296, 3 | 2 << 2 | 0x30}}), "registers set");
    CheckLayers(m, "layer 0: bitmap 320x240, 4 bits per pixel, palette offset 3");
    WriteVram(m, 0x08000, Random(0x8000, 5));
    // tiles, 8 bits per pixel, 8 wide x 16 tall, map 64x64, 320x240
    Check(Pokes(m, {{53297, 5}, {53299, 64}, {53300, 5}, {53301, 0}, {53302, 33}, {53296, 2 | 3 << 2 | 0xB0}}),
          "registers set");
    CheckLayers(m, "layer 0: 8-bit tiles 8x16, map 64x64, 320x240, scrolled (5, 33)");
    // a busy mix that still fits in a line: 2-bit 8x8 tiles at 640x480 (4 bytes per 8 pixels)
    // under the 80-column text (2 bytes per 8 pixels, + the font)
    Check(Pokes(m, {{53297, 1}, {53300, 3}, {53302, 9}, {53296, 2 | 1 << 2}}), "registers set");
    CheckLayers(m, "layer 0: 2-bit tiles 8x8 at 640x480 under 80-column text (a busy line)");
    // two graphics layers: layer 1 = 4-bit tiles (holes show layer 0), layer 0 = a 640x480
    // 1-bit bitmap (palette offset 5), the backdrop (color 2) where both are 0
    WriteVram(m, 0x10000, Random(38400, 6));
    Type(m, "PRINT CHR$(12)");                                // (no scrolling now: the kernel's SCROLL = layer 1's VSCROLL)
    Check(Pokes(m, {{53280, 2}, {53299, 128}, {53301, 5 << 4}, {53300, 0}, {53302, 0}, {53296, 3},
                    {53305, 1}, {53306, 32}, {53307, 64}, {53308, 77}, {53310, 200}, {53304, 2 | 2 << 2 | 0x30}}),
          "registers set");
    CheckLayers(m, "two graphics layers + the backdrop: tiles over a 1-bit bitmap");
    // back to plain text
    Type(m, "PRINT CHR$(12)");
    Check(Pokes(m, {{53304, 1}, {53305, 2}, {53306, 0}, {53307, 0}, {53308, 0}, {53310, 0}, {53296, 0}, {53280, 0}}),
          "registers set");
    Type(m, "POKE 255,110:PRINT CHR$(12);\"TEXT AGAIN\"");
    CheckLayers(m, "layer 1 back to text, layer 0 off");

    std::printf(g_failures ? "FAIL (%d)\n" : "PASS\n", g_failures);
    return g_failures ? 1 : 0;
}
