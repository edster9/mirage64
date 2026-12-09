// ============================================================================
// Mirage 64 — keyboard + screen editor test (sim/test/keyboard_test.cpp)
// ============================================================================
// `make test-keyboard`. Types through the keyboard pins (key_valid, key_code,
// key_down: USB HID codes), exactly as the lab bench does with your PC's
// keyboard, and reads the result off the screen (video memory).
// ============================================================================
#include <cstdio>
#include <string>

#include "machine.h"

static int g_failures = 0;

static void Check(bool ok, const std::string& what) {
    std::printf("  %s  %s\n", ok ? "ok  " : "FAIL", what.c_str());
    if (!ok) ++g_failures;
}

// ---- USB HID key codes ----------------------------------------------------------
enum : uint8_t {
    K_ENTER = 0x28, K_ESC = 0x29, K_BACKSPACE = 0x2A, K_SPACE = 0x2C, K_CAPS = 0x39,
    K_RIGHT = 0x4F, K_LEFT = 0x50, K_DOWN = 0x51, K_UP = 0x52,
    K_LCTRL = 0xE0, K_LSHIFT = 0xE1,
};

static bool KeyFor(char ch, uint8_t& code, bool& shift) { return AsciiToKey(ch, code, shift); }

// (what the serial port said since the last Line(): READY. may come while keys are still settling)
static std::string g_heard;
static void RunMs(Machine& m, double ms) { m.Run(uint64_t(ms * 25'175)); g_heard += m.Serial().TakeReceived(); }

static void Settle(Machine& m, double ms = 30) {
    for (int i = 0; i < 1000 && m.KeysQueued(); ++i) RunMs(m, 1);
    RunMs(m, ms);
}

static void Tap(Machine& m, uint8_t code, int times = 1) {
    for (int i = 0; i < times; ++i) {
        m.Key(code, true);
        m.Key(code, false);
        Settle(m, 15);                     // a person doesn't type faster than the 6502 reads
    }
}

// Type text on the keyboard ("\n" = Enter), like a (fast) person.
static void TypeKeys(Machine& m, const std::string& text) {
    for (char ch : text) {
        uint8_t code;
        bool shift;
        if (!KeyFor(ch, code, shift)) continue;
        if (shift) m.Key(K_LSHIFT, true);
        m.Key(code, true);
        m.Key(code, false);
        if (shift) m.Key(K_LSHIFT, false);
        Settle(m, 4);
    }
}

// Type a line + Enter, then wait for BASIC's READY. (BASIC is slow at 3 MHz).
static void Line(Machine& m, const std::string& text) {
    g_heard.clear();
    TypeKeys(m, text + "\n");
    if (!text.empty() && text[0] >= '0' && text[0] <= '9') { RunMs(m, 30); return; }   // a program line: stored, no READY.
    for (int i = 0; i < 1000 && g_heard.find("READY.") == std::string::npos; ++i) RunMs(m, 5);
    RunMs(m, 20);
}

static bool ScreenHas(const Machine& m, const std::string& line) {
    for (const auto& l : ScreenText(m)) if (l == line) return true;
    return false;
}

int main(int argc, char** argv) {
    Machine m(argc, argv);
    m.Reset();
    m.RunUntilReady();                  // (until BASIC says READY.)

    std::printf("Typing on the keyboard:\n");
    Line(m, "print 6*7");
    Check(ScreenHas(m, "PRINT 6*7") && ScreenHas(m, " 42"), "PRINT 6*7 typed on the keyboard -> 42 (lowercase became uppercase)");
    Line(m, "print \"Mixed Case\"");
    Check(ScreenHas(m, "Mixed Case"), "Shift + letters; inside quotes lowercase stays");

    // ---- The screen editor: change a listed line in place ----------------------
    std::printf("Screen editor:\n");
    Line(m, "10 print \"old\"");
    Line(m, "list");
    // The screen now ends:   [ 10 PRINT "OLD"] [READY.] [cursor row]
    Tap(m, K_UP, 2);                       // onto the listed line
    Tap(m, K_RIGHT, 11);                   // onto the O of OLD
    TypeKeys(m, "NEW");                    // overwrite it
    Check(ScreenHas(m, " 10 PRINT \"NEW\""), "arrow keys + overtyping changed the listed line on the screen");
    Tap(m, K_ENTER);                       // BASIC takes the line under the cursor
    Tap(m, K_DOWN);                        // past READY., to an empty row
    Line(m, "run");
    const auto t = ScreenText(m);
    bool ran_new = false;
    for (size_t i = 0; i + 1 < t.size(); ++i) ran_new |= (t[i] == "RUN" && t[i + 1] == "NEW");
    Check(ran_new, "Enter on the edited line stored it: RUN prints NEW");

    // ---- A line longer than the screen wraps; Enter reads all of it -------------
    Line(m, "poke 53256,1:print chr$(12)");          // 40 columns, clear
    Line(m, "print \"wrapped line, 40 columns:\";12345*2");
    const std::string typed = "PRINT \"wrapped line, 40 columns:\";12345*2";
    Check(ScreenHas(m, typed.substr(0, 40)) && ScreenHas(m, typed.substr(40)) &&
          ScreenHas(m, "wrapped line, 40 columns: 24690"),
          "a 50-character line wraps onto 2 rows and is read back whole (line links)");
    Line(m, "poke 53256,0:print chr$(12)");

    // ---- Backspace and Escape ----------------------------------------------------
    TypeKeys(m, "print 12");
    Tap(m, K_BACKSPACE);
    Line(m, "3");
    Check(ScreenHas(m, " 13"), "Backspace erases (PRINT 12, Backspace, 3 -> 13)");

    // ---- Ctrl+C stops a program ------------------------------------------------------
    std::printf("Control keys:\n");
    Line(m, "new");
    TypeKeys(m, "10 goto 10\nrun\n");
    RunMs(m, 100);
    m.Key(K_LCTRL, true); m.Key(0x06, true); m.Key(0x06, false); m.Key(K_LCTRL, false);
    Settle(m, 100);
    Check(ScreenHas(m, "BREAK IN  10"), "Ctrl+C on the keyboard: BREAK IN 10");

    // ---- GET reads keys while a program runs; arrows give cursor codes ---------
    Line(m, "new");
    TypeKeys(m, "10 get k$:if k$=\"\" goto 10\n20 print \"code\";asc(k$)\nrun\n");
    RunMs(m, 100);
    Tap(m, K_UP);
    RunMs(m, 200);
    Check(ScreenHas(m, "code 30"), "GET + the Up arrow key -> code 30 (CH_UP)");

    // ---- Typematic: a held key repeats --------------------------------------------
    m.Key(0x1B, true);                     // hold X ...
    Settle(m, 900);                        // 0.5 s delay + ~0.4 s of repeats at 30/s
    m.Key(0x1B, false);
    Settle(m, 50);
    std::string row;
    for (const auto& l : ScreenText(m)) if (l.find("XXX") != std::string::npos) row = l;
    Check(row.size() >= 10 && row.size() <= 18, "holding X for 0.9 s typed " + std::to_string(row.size()) +
                                                 " X's (1 + repeats at 30/s after 0.5 s)");
    Tap(m, K_ESC);

    // ---- Key state for games: modifiers and the 256 "held" bits ---------------------
    m.Key(K_LSHIFT, true);
    m.Key(0x04, true);                     // hold Shift + A
    Settle(m, 5);
    Check(ReadKeyboardRegister(m, 3) == 0x02, "MODS shows left Shift held");
    Check(ReadKeyboardRegister(m, 0x10) & (1 << 4), "KEYS: key 4 (A) is held (bit 4 of $D210)");
    m.Key(0x04, false);
    m.Key(K_LSHIFT, false);
    Settle(m, 5);
    Check(ReadKeyboardRegister(m, 3) == 0 && !(ReadKeyboardRegister(m, 0x10) & 0x10), "... and released again");
    Tap(m, K_ESC);

    // ---- Caps Lock -----------------------------------------------------------------
    Tap(m, K_CAPS);
    Line(m, "print \"caps\"");
    Tap(m, K_CAPS);
    Check(ScreenHas(m, "CAPS"), "Caps Lock: letters inside quotes come out uppercase");

    std::printf(g_failures ? "FAIL (%d)\n" : "PASS\n", g_failures);
    return g_failures ? 1 : 0;
}
