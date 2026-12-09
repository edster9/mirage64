// ============================================================================
// Mirage 64 — Zork on the Mirage 64 (sim/test/zork_test.cpp)
// ============================================================================
// `make test-zork`. Puts the interpreter (build/zmachine/zork.prg) and the
// story files on a card, runs it, and plays: the commands below are typed over
// the serial port, the way you'd type them on a terminal. The same commands go
// to the reference Z-machine (sim/tools/zref.h) with the same random seed. The
// two must print EXACTLY the same text; at the first difference the test
// shows both, side by side.
//
// Also checked: the status line on the screen's top row, SAVE and RESTORE (a
// file on the card), VERIFY (the checksum), and QUIT (back to BASIC, READY.).
//
//   make test-zork                          Zork I, II and III, the openings (--quick): side by side
//   make test-zork-full                     ... Zork I's long walk below
//   ./build/test/bin/zork_test --story 2 [--quick]   one of them
//   ZORK_SHOT=file.ppm                      a picture of the screen at the end
// ============================================================================
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <string>
#include <vector>

#include "fat32.h"
#include "machine.h"
#include "zref.h"

static int g_failures = 0;
static void Check(bool ok, const std::string& what) {
    std::printf("  %s  %s\n", ok ? "ok  " : "FAIL", what.c_str());
    if (!ok) ++g_failures;
}

static constexpr uint64_t kMs = 25'175;
static constexpr uint16_t kSeedAddr = 0x07F0, kTestAddr = 0x07F2;   // (zmachine.s: ZSEED, ZTEST)
static constexpr uint16_t kSeed = 0x2B67;

static std::vector<uint8_t> ReadFile(const std::string& path) {
    std::vector<uint8_t> d;
    if (FILE* f = std::fopen(path.c_str(), "rb")) {
        int c;
        while ((c = std::fgetc(f)) != EOF) d.push_back(uint8_t(c));
        std::fclose(f);
    }
    return d;
}

// Run until the serial output ends with `tail` and nothing more comes for a while
static bool RunUntil(Machine& m, std::string& got, const std::string& tail, int max_ms) {
    int quiet = 0;
    for (int t = 0; t < max_ms; t += 20) {
        m.Run(kMs * 20);
        const std::string s = m.Serial().TakeReceived();
        got += s;
        quiet = s.empty() ? quiet + 20 : 0;
        if (quiet >= 60 && got.size() >= tail.size() && got.compare(got.size() - tail.size(), tail.size(), tail) == 0)
            return true;
    }
    return false;
}

static std::string Visible(const std::string& s) {
    std::string r;
    for (char c : s) {
        if (c == '\r') continue;
        if (c == '\n') r += "\\n";
        else if (uint8_t(c) < 32 || uint8_t(c) > 126) { char b[8]; std::snprintf(b, sizeof b, "<%02X>", uint8_t(c)); r += b; }
        else r += c;
    }
    return r;
}

// The first difference between the two transcripts: -1 if none
static long FirstDiff(const std::string& a, const std::string& b) {
    const size_t n = std::min(a.size(), b.size());
    for (size_t i = 0; i < n; ++i) if (a[i] != b[i]) return long(i);
    return a.size() == b.size() ? -1 : long(n);
}

int main(int argc, char** argv) {
    int story = 1;
    bool quick = false;
    for (int i = 1; i < argc; ++i) {
        if (!std::strcmp(argv[i], "--story") && i + 1 < argc) story = std::atoi(argv[i + 1]);
        if (!std::strcmp(argv[i], "--quick")) quick = true;
    }
    if (story < 1 || story > 3) story = 1;
    const char sn = char('0' + story);

    // A walk through the start of each game (wrong turns and all: everything must match)
    std::vector<std::string> cmds;
    if (quick && story == 1)            // the opening: two rooms, SAVE, a move, RESTORE (back), the checksum
        cmds = {"open mailbox", "read leaflet", "north", "east", "open window", "enter", "save", "",
                "west", "take lamp", "restore", "", "look", "$verify", "score"};
    else if (quick)
        cmds = {"look", "$verify"};
    else if (story == 1)
        cmds = {"open mailbox", "read leaflet", "drop leaflet", "north", "east", "open window", "enter",
                "take all", "west", "take lamp", "move rug", "open trap door", "turn on lamp",
                "save", "", "down", "south", "east", "examine painting", "take painting", "north", "up",
                "restore", "", "look", "inventory", "$verify", "xyzzy", "hello sailor", "score"};
    else
        cmds = {"look", "inventory", "north", "south", "east", "west", "examine me", "score", "$verify"};

    // ---- The card ---------------------------------------------------------------------
    const std::string image = std::string("build/test/zork_card") + sn + ".img";   // (one each: they run side by side)
    const std::string story_path = std::string("third_party/zork/zork") + sn + ".z3";
    const std::vector<uint8_t> story_data = ReadFile(story_path);
    {
        std::string err;
        if (!CreateCardImage(image, 64, &err)) Check(false, "make a card: " + err);
        FileDevice dev;
        dev.Open(image);
        Fat32 fs(dev);
        fs.Mount();
        fs.WriteFile("/ZORK.PRG", ReadFile("build/zmachine/zork.prg"));
        fs.MakeDir("/ZORK");
        for (int i = 1; i <= 3; ++i)
            fs.WriteFile(std::string("/ZORK/ZORK") + char('0' + i) + ".Z3",
                         ReadFile(std::string("third_party/zork/zork") + char('0' + i) + ".z3"));
    }
    std::vector<char> path(image.begin(), image.end());
    path.push_back(0);
    char a1[] = "--sd";
    std::vector<char*> av(argv, argv + 1);
    av.push_back(a1);
    av.push_back(path.data());
    av.push_back(nullptr);
    Machine m(int(av.size()) - 1, av.data());
    m.Reset();
    m.RunUntilReady();                  // (until BASIC says READY.)
    m.Serial().TakeReceived();

    // ---- The reference ----------------------------------------------------------------
    std::string ref_out, ref_status;
    {
        size_t next = 0;
        ZRef z(story_data, kSeed);
        z.story_no = sn;
        z.input = [&](std::string& line) {
            if (next >= cmds.size()) return false;
            line = cmds[next++];
            return true;
        };
        try {
            z.Run();
        } catch (const std::exception& e) {
            Check(false, std::string("the reference: ") + e.what());
        }
        ref_out = z.out;
        ref_status = z.status;
    }

    // ---- The Mirage 64 ----------------------------------------------------------------
    std::printf("Zork %d on the Mirage 64 (the reference Z-machine alongside)\n", story);
    std::string got;
    m.Serial().Send("RUN \"ZORK\"\r");
    Check(RunUntil(m, got, "QUIT)? ", 3000), "RUN \"ZORK\": the menu");
    m.Poke(kSeedAddr, kSeed & 0xFF);                 // a known random seed; no [MORE] prompts
    m.Poke(uint16_t(kSeedAddr + 1), kSeed >> 8);
    m.Poke(kTestAddr, 1);
    got.clear();
    const uint64_t c0 = m.Cycles();
    m.Serial().Send(std::string(1, sn));
    const bool started = RunUntil(m, got, "\n>", 20000);
    Check(started, "the story loads; the first prompt");
    std::printf("    loading + the first move: %.2f s (simulated)\n", double(m.Cycles() - c0) / (kMs * 1000.0));
    const size_t ff = got.find('\f');
    std::string mir = ff == std::string::npos ? got : got.substr(ff + 2);   // (after FF LF: the game's own text)

    size_t sent = 0;
    for (const auto& c : cmds) {
        if (!started) break;
        const uint64_t t0 = m.Cycles();
        m.Serial().Send(c + "\r");
        std::string part;
        // the next prompt: ">" after a move; "? " after SAVE/RESTORE's file name question
        const std::string want = (c == "save" || c == "restore") ? "? " : ">";
        if (!RunUntil(m, part, want, 20000)) {
            mir += part;
            Check(false, "no prompt after \"" + c + "\"");
            break;
        }
        mir += part;
        ++sent;
        if (std::getenv("ZORK_DEBUG"))
            std::printf("    \"%s\": %.2f s\n", c.c_str(), double(m.Cycles() - t0) / (kMs * 1000.0));
    }
    // The end: the reference stopped asking after the last command; so did we
    const long d = FirstDiff(mir, ref_out);
    if (d >= 0 && size_t(d) < std::min(mir.size(), ref_out.size())) {
        const size_t from = size_t(std::max(0L, d - 160));
        std::printf("    first difference at character %ld:\n      Mirage 64: %s\n      reference: %s\n", d,
                    Visible(mir.substr(from, 240)).c_str(), Visible(ref_out.substr(from, 240)).c_str());
    }
    Check(d < 0 || size_t(d) >= std::min(mir.size(), ref_out.size()),
          "the same text as the reference (" + std::to_string(mir.size()) + " characters, " +
              std::to_string(sent) + " commands)");
    Check(mir.size() + 1 >= ref_out.size(), "... all of it (" + std::to_string(ref_out.size()) + " from the reference)");
    if (story == 1) {
        Check(mir.find("Your score is") != std::string::npos, "the score");
        Check(mir.find("Ok.") != std::string::npos, "SAVE: Ok.");
        Check(mir.find("Kitchen") != std::string::npos && mir.find("Living Room") != std::string::npos, "rooms");
    }
    Check(mir.find("The disk is correct.") != std::string::npos, "$VERIFY: the checksum is right");

    // ---- The status line: the screen's top row ------------------------------------------
    {
        const unsigned row = m.Peek(0xD009) & 31;
        std::string st;
        for (int c = 0; c < 80; ++c) st += char(PeekVram(m, row * 256u + unsigned(c) * 2));
        const uint8_t color = PeekVram(m, row * 256u + 1);
        std::printf("    status line: [%s]\n", st.c_str());
        Check(st == ref_status && color == 0xE6, "the status line (top row, reversed colors) matches the reference");
    }
    if (const char* shot = std::getenv("ZORK_SHOT")) m.SaveScreenshot(shot);

    // ---- SAVE left a file; QUIT goes back to BASIC --------------------------------------
    {
        FileDevice dev;
        dev.Open(image);
        Fat32 fs(dev);
        std::vector<uint8_t> sav;
        const bool have = story == 1 && fs.Mount() && fs.ReadFile("/ZORK1.SAV", sav);
        if (story == 1)
            Check(have && sav.size() > 3 && sav[0] == 'M' && sav[1] == 'Z' && sav[2] == '3',
                  "SAVE wrote /ZORK1.SAV (" + std::to_string(sav.size()) + " bytes)");
    }
    std::string bye;
    m.Serial().Send("quit\r");
    RunUntil(m, bye, ">", 3000);                      // "Do you wish to leave the game? (Y is affirmative): >"
    m.Serial().Send("y\r");
    RunUntil(m, bye, "READY.\r\n", 4000);
    Check(bye.find("READY.") != std::string::npos && m.Peek(0xD604) == 0 && m.Peek(0xD605) == 0 &&
              m.Peek(0xD601) == 0,
          "QUIT: back to BASIC (READY.), the BASIC ROM back, RAMBANK 0, the speed as it was");

    std::printf(g_failures ? "FAIL (%d)\n" : "PASS\n", g_failures);
    return g_failures ? 1 : 0;
}
