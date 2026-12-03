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
#include <cstdio>
#include <set>
#include <string>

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
    Check(text[1] == "MIRAGE 64 BASIC V1.0" && text[3] == " 39935 BYTES FREE" && text[5] == "READY.",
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

    std::printf(g_failures ? "FAIL (%d)\n" : "PASS\n", g_failures);
    return g_failures ? 1 : 0;
}
