// ============================================================================
// Mirage 64 — loading and saving programs (sim/test/programs_test.cpp)
// ============================================================================
// `make test-programs`. What File > Open / drag-and-drop / File > Save program
// do, tested on the machine without a window:
//
//   .bas examples are typed in over serial and RUN correctly
//   File > Save program's LIST catcher gives back exactly the file that was loaded
//   a .prg goes into memory and SYS starts it
//   files that can't be loaded are refused with a clear message
// ============================================================================
#include <cstdio>
#include <cstdlib>
#include <fstream>
#include <iterator>
#include <sstream>
#include <string>
#include <vector>

#include "machine.h"
#include "programs.h"

static int g_failures = 0;
static void Check(bool ok, const std::string& what) {
    std::printf("  %s  %s\n", ok ? "ok  " : "FAIL", what.c_str());
    if (!ok) ++g_failures;
}

static std::vector<uint8_t> ReadFile(const std::string& path) {
    std::ifstream f(path, std::ios::binary);
    return std::vector<uint8_t>(std::istreambuf_iterator<char>(f), std::istreambuf_iterator<char>());
}

// Send bytes over serial; return everything the Mirage 64 says until it is READY.
// again (`readies` times) and quiet.
static std::string Talk(Machine& m, const std::string& bytes, int readies = 1) {
    if (!bytes.empty()) m.Serial().Send(bytes);
    std::string heard;
    auto count = [&] {
        int n = 0;
        for (size_t p = 0; (p = heard.find("READY.", p)) != std::string::npos; ++p) ++n;
        return n;
    };
    for (int i = 0; i < 3000 && (count() < readies || m.Serial().Queued()); ++i) {
        m.Run(25'175 * 5);
        heard += m.Serial().TakeReceived();
    }
    // Then until it has been quiet for a while (echo and answers trail the typing).
    const int quiet_ms = readies ? 60 : 400;
    for (int quiet = 0, i = 0; quiet < quiet_ms && i < 2000; ++i) {
        m.Run(25'175 * 5);
        const std::string more = m.Serial().TakeReceived();
        heard += more;
        quiet = more.empty() ? quiet + 5 : 0;
    }
    return heard;
}

static int Count(const std::string& hay, const std::string& needle) {
    int n = 0;
    for (size_t p = 0; (p = hay.find(needle, p)) != std::string::npos; ++p) ++n;
    return n;
}

int main(int argc, char** argv) {
    Machine m(argc, argv);
    m.Reset();
    m.RunUntilReady();                  // (until BASIC says READY.)
    m.Serial().TakeReceived();

    // ---- .bas: typed in, then RUN ----------------------------------------------------
    std::printf("BASIC listings (.bas):\n");
    const std::vector<uint8_t> hello = ReadFile("sw/examples/hello.bas");
    LoadedProgram p = LoadProgramFile("sw/examples/hello.bas", hello);
    Check(p.ok && p.type_text.rfind("NEW\r", 0) == 0 && p.message.find("4 lines") != std::string::npos,
          "hello.bas is a listing to type in, after NEW (" + p.message + ")");
    Talk(m, p.type_text, 1);                       // (NEW answers READY.; program lines are stored silently)
    std::string out = Talk(m, "RUN\r");
    Check(Count(out, "HELLO, MIRAGE 64!") == 12, "RUN prints HELLO, MIRAGE 64! 12 times");

    // ---- Save program: the LIST comes back as the same file --------------------------------
    std::printf("Save program (LIST, caught over serial):\n");
    ListingCatcher catcher;
    const std::string list_cmd = catcher.Start();
    m.Serial().Send(list_cmd);
    bool done = false;
    for (int i = 0; i < 2000 && !done; ++i) {
        m.Run(25'175 * 5);
        done = catcher.Feed(m.Serial().TakeReceived());
    }
    const std::string original(hello.begin(), hello.end());
    Check(done && catcher.Text() == original, "the caught listing == hello.bas, byte for byte");

    // ---- The other BASIC examples run without errors -------------------------------------
    for (const char* name : {"sw/examples/colours.bas", "sw/examples/guess.bas"}) {
        p = LoadProgramFile(name, ReadFile(name));
        Talk(m, p.type_text, 1);
        m.Serial().Send(catcher.Start());
        done = false;
        for (int i = 0; i < 2000 && !done; ++i) {
            m.Run(25'175 * 5);
            done = catcher.Feed(m.Serial().TakeReceived());
        }
        const std::vector<uint8_t> file = ReadFile(name);
        Check(done && catcher.Text() == std::string(file.begin(), file.end()),
              std::string(name).substr(12) + ": typed in and listed back unchanged (BASIC accepted every line)");
    }
    out = Talk(m, "RUN\r", 0);                    // guess.bas: asks for a number
    out += Talk(m, "50\r", 0);
    Check(out.find("I'M THINKING OF A NUMBER") != std::string::npos &&
              (out.find("HIGHER") != std::string::npos || out.find("LOWER") != std::string::npos ||
               out.find("YES!") != std::string::npos),
          "guess.bas runs and answers a guess");
    out = Talk(m, "\x03", 1);                       // Ctrl+C at the INPUT prompt
    // (Microsoft's INPUT treats an empty answer as "stop quietly", like END: READY.)
    Check(out.find("READY.") != std::string::npos && out.find("REDO") == std::string::npos,
          "Ctrl+C at INPUT's prompt stops the program (back to READY.)");

    // ---- .prg: into memory, then SYS ---------------------------------------------------
    std::printf("Machine code (.prg):\n");
    p = LoadProgramFile("build/examples/hello_mc.prg", ReadFile("build/examples/hello_mc.prg"));
    Check(p.ok && p.start == 0xC000 && !p.pokes.empty() && p.type_text.empty(),
          "hello_mc.prg goes to $C000 (" + p.message + ")");
    for (const auto& [addr, value] : p.pokes) m.Poke(addr, value);
    out = Talk(m, "SYS 49152\r");
    Check(out.find("HELLO FROM MACHINE CODE AT $C000!") != std::string::npos &&
              out.find("ABCDEFGHIJKLMNOPQRSTUVWXYZ") != std::string::npos,
          "SYS 49152 runs it: the message and A-Z, then back to BASIC");

    // ---- Refusals ------------------------------------------------------------------------
    std::printf("Files that can't be loaded:\n");
    p = LoadProgramFile("rom.prg", {0x00, 0xE0, 0xEA});
    Check(!p.ok && p.message.find("isn't free RAM") != std::string::npos, "a .prg aimed at the kernel ROM ($E000) is refused");
    p = LoadProgramFile("io.prg", {0xF0, 0xCF, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17});
    Check(!p.ok, "a .prg running from $CFF0 into the I/O page is refused");
    p = LoadProgramFile("short.prg", {0x00, 0xC0});
    Check(!p.ok, "a .prg with no program after the address is refused");
    p = LoadProgramFile("photo.jpg", {0xFF, 0xD8, 0xFF, 0xE0});
    Check(!p.ok && p.message.find("unknown kind of file") != std::string::npos, "a picture is refused (unknown kind of file)");

    std::printf(g_failures ? "FAIL (%d)\n" : "PASS\n", g_failures);
    return g_failures ? 1 : 0;
}
