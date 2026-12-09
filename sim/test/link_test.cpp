// ============================================================================
// Mirage 64 — Mirage Link (sim/test/link_test.cpp)
// ============================================================================
// `make test-link`. The PC-side client (sim/common/link_client.cpp, the same
// code m64 uses) talks to the real ROM through the real serial pins: packets
// bit by bit through the virtual USB-serial adapter, files through the DOS
// onto a card image, which the PC-side FAT32 code reads and checks afterwards.
// Also: a BREAK resets the board, and stops a BOOT.BAS from starting.
// ============================================================================
#include <algorithm>
#include <cstdlib>
#include <cstdio>
#include <fstream>
#include <iterator>
#include <random>
#include <string>
#include <vector>

#include "fat32.h"
#include "link_client.h"
#include "machine.h"

// make test runs the quick version; make test-full (TEST_FULL=1) all of it
static const bool kFull = std::getenv("TEST_FULL") != nullptr;
static int g_failures = 0;
static void Check(bool ok, const std::string& what) {
    std::printf("  %s  %s\n", ok ? "ok  " : "FAIL", what.c_str());
    if (!ok) ++g_failures;
}
static bool Has(const std::string& s, const std::string& what) { return s.find(what) != std::string::npos; }

static std::vector<uint8_t> ReadPcFile(const std::string& path) {
    std::ifstream f(path, std::ios::binary);
    return std::vector<uint8_t>(std::istreambuf_iterator<char>(f), std::istreambuf_iterator<char>());
}

// The transport for tests: straight into the simulated adapter. Waiting means
// running the simulation, so timeouts are in SIMULATED time.
class MachineTransport : public LinkTransport {
public:
    explicit MachineTransport(Machine& m) : m_(m) {}
    bool Write(const uint8_t* p, size_t n) override {
        if (std::getenv("LINK_DEBUG")) {
            std::printf("    >>");
            for (size_t i = 0; i < n && i < 24; ++i) std::printf(" %02X", p[i]);
            std::printf(n > 24 ? " ... (%zu)\n" : "\n", n);
        }
        m_.Serial().Send(std::string(reinterpret_cast<const char*>(p), n));
        return true;
    }
    int Read(uint8_t* p, size_t n, int timeout_ms) override {
        for (int ms = 0; in_.empty() && ms < timeout_ms; ++ms) {
            m_.Run(25'175);
            in_ += m_.Serial().TakeReceived();
        }
        const size_t k = std::min(n, in_.size());
        std::copy(in_.begin(), in_.begin() + long(k), p);
        if (std::getenv("LINK_DEBUG") && k) {
            std::printf("    <<");
            for (size_t i = 0; i < k && i < 24; ++i) std::printf(" %02X", p[i]);
            std::printf(k > 24 ? " ... (%zu)\n" : "\n", k);
        }
        in_.erase(0, k);
        return int(k);
    }
    bool Break() override {
        m_.Serial().SendBreak(uint32_t(kClockHz * 0.010));      // 10 ms
        return true;
    }
    // What the Mirage 64 printed (outside of packets), after running a while (or until
    // `until` has come, and 20 ms more).
    std::string Output(int ms, const char* until = nullptr) {
        for (int i = 0; i < ms; ++i) {
            m_.Run(25'175);
            in_ += m_.Serial().TakeReceived();
            if (until && in_.find(until) != std::string::npos) {
                m_.Run(25'175 * 20);
                in_ += m_.Serial().TakeReceived();
                break;
            }
        }
        std::string s;
        s.swap(in_);
        return s;
    }

private:
    Machine& m_;
    std::string in_;
};

int main() {
    const std::string image = "build/test/link_card.img";
    std::string err;
    if (!CreateCardImage(image, 64, &err, 0)) { std::printf("FAIL: create the card: %s\n", err.c_str()); return 1; }
    {
        FileDevice dev;
        dev.Open(image);
        Fat32 fs(dev);
        fs.Mount();
        fs.WriteFile("/HELLO.BAS", ReadPcFile("sw/examples/hello.bas"));
        fs.WriteFile("/HELLO_MC.PRG", ReadPcFile("build/examples/hello_mc.prg"));
    }
    char arg0[] = "link_test", arg1[] = "--sd";
    std::vector<char> path(image.begin(), image.end());
    path.push_back(0);
    char* argv[] = {arg0, arg1, path.data(), nullptr};
    Machine m(3, argv);
    m.Reset();
    m.RunUntilReady();                  // (until BASIC says READY.)
    m.Serial().TakeReceived();

    MachineTransport t(m);
    LinkClient link(t);
    std::printf("Mirage Link: the three packets\n");
    Check(link.Hello(), "hello: the ID register reads $64");
    std::vector<uint8_t> got;
    Check(link.ReadMem(0xFFFC, 2, got) && got.size() == 2 && got[0] == m.Peek(0xFFFC) && got[1] == m.Peek(0xFFFD),
          "R: the reset vector, as the CPU sees it");
    std::mt19937 rng(8);
    std::vector<uint8_t> block(700);
    for (auto& v : block) v = uint8_t(rng());
    bool same = link.WriteMem(0xC000, block);
    for (size_t i = 0; i < block.size(); ++i) same = same && m.Peek(uint16_t(0xC000 + i)) == block[i];
    Check(same, "W: 700 bytes into $C000 (4 packets), all there");
    Check(link.ReadMem(0xC000, block.size(), got) && got == block, "R: and read back, the same");
    // A routine of our own: TXA, CLC, ADC #1, TAY, SEC, RTS  (Y = X + 1, C = 1)
    LinkClient::Regs r;
    Check(link.WriteMem(0xC100, {0x8A, 0x18, 0x69, 0x01, 0xA8, 0x38, 0x60}) && link.Call(0xC100, 0, 41, 0, &r) &&
              r.y == 42 && r.Carry(),
          "C: a routine gets A, X, Y; its registers come back (Y = 42, carry set)");
    Check(link.Call(0xFFB6, 4, 0, 0, &r) && link.ReadMem(uint16_t(r.a | r.x << 8), 14, got) &&
              std::string(got.begin(), got.end()) == "FILE NOT FOUND",
          "C: K_ERRMSG through the jump table: error 4 = \"FILE NOT FOUND\"");

    std::printf("Packets that go wrong\n");
    {
        // A wrong checksum: status 1, and nothing is called.
        // (Escaped like the real thing: the length 3 goes as DLE, 3 XOR $20.)
        const uint8_t bad[] = {0x01, 'C', 0x00, 0xC1, 0x10, 0x23, 0, 41, 0, 0x00};
        t.Write(bad, sizeof bad);
        uint8_t ans[4] = {};
        int n = 0;
        while (n < 4) {
            const int r = t.Read(ans + n, size_t(4 - n), 2000);
            if (r <= 0) break;
            n += r;
        }
        Check(n == 4 && ans[0] == 0x01 && ans[1] == 1 && ans[2] == 0 && ans[3] == 1,
              "a damaged packet: the answer is status 1");
        // Half a packet: the 6502 gives up after ~0.3 s, then listens again.
        const uint8_t half[] = {0x01, 'R', 0x02, 0xD6};
        t.Write(half, sizeof half);
        t.Output(600);
        Check(link.Hello(1), "half a packet: abandoned after a timeout; the next one works");
    }

    std::printf("Files on the SD card\n");
    std::vector<LinkClient::Entry> list;
    uint32_t free_kb = 0;
    bool ok = link.List("", list, &free_kb) && list.size() == 2 && list[0].name == "HELLO.BAS" &&
              list[0].size == 98 && list[1].name == "HELLO_MC.PRG" && free_kb > 60000;
    Check(ok, "ls: the PC's two files, sizes, free space (" + std::to_string(free_kb) + " KB)");
    Check(link.MkDir("GAMES"), "mkdir GAMES");
    std::vector<uint8_t> big(kFull ? 20000 : 3000);   // (quick: still 15 packets)
    for (auto& v : big) v = uint8_t(rng());
    const uint64_t c0 = m.Cycles();
    size_t last_progress = 0;
    const bool put_ok = link.Put("GAMES/BIG.BIN", big, [&](size_t done, size_t) { last_progress = done; });
    const double seconds = double(m.Cycles() - c0) / kClockHz;
    char speed[80];
    std::snprintf(speed, sizeof speed, "%.1f s simulated, %.1f KB/s", seconds, big.size() / 1024.0 / seconds);
    if (!put_ok) std::printf("    (%s)\n", link.Error().c_str());
    Check(put_ok && last_progress == big.size(), "put: " + std::to_string(big.size()) + " bytes to GAMES/BIG.BIN (" + std::string(speed) + ")");
    {
        FileDevice dev;
        dev.Open(image);
        Fat32 fs(dev);
        fs.Mount();
        std::vector<uint8_t> on_card;
        Check(fs.ReadFile("/GAMES/BIG.BIN", on_card) && on_card == big, "  the PC reads the card: byte for byte");
    }
    const uint64_t c1 = m.Cycles();
    const bool get_ok = link.Get("GAMES/BIG.BIN", got);
    const double get_s = double(m.Cycles() - c1) / kClockHz;
    std::snprintf(speed, sizeof speed, "%.1f s simulated, %.1f KB/s", get_s, big.size() / 1024.0 / get_s);
    Check(get_ok && got == big, "get: it back again, byte for byte (" + std::string(speed) + ")");
    Check(link.Get("HELLO.BAS", got) && got == ReadPcFile("sw/examples/hello.bas"), "get: a short file (98 bytes)");
    Check(link.Put("EMPTY.TXT", {}) && link.Get("EMPTY.TXT", got) && got.empty(), "put + get: an empty file");
    ok = !link.Get("NOPE.PRG", got) && link.Error() == "FILE NOT FOUND";
    Check(ok, "get NOPE.PRG: " + link.Error());
    ok = !link.Put("BAD..NAME.TOOLONG", {1, 2, 3}) && Has(link.Error(), "BAD FILE NAME");
    Check(ok, "put to a bad name: " + link.Error());
    Check(link.Rename("EMPTY.TXT", "NOTHING.TXT") && link.Delete("NOTHING.TXT"), "ren EMPTY.TXT NOTHING.TXT, rm it");
    ok = !link.Delete("GAMES") && link.Error() == "DIRECTORY NOT EMPTY";
    Check(ok, "rm GAMES: " + link.Error());
    Check(link.ChDir("GAMES") && link.List("", list, nullptr) && list.size() == 1 && list[0].name == "BIG.BIN" &&
              link.ChDir(".."),
          "cd GAMES, ls there, cd ..");
    m.Poke(0x9BFA, 1);                                           // DOS_MODE: "a file is open"
    ok = !link.Put("X.BIN", {1}) && Has(link.Error(), "using the SD card");
    Check(ok, "while a program has a file open: refused (" + link.Error() + ")");
    m.Poke(0x9BFA, 0);

    std::printf("Ctrl-C bytes on the wire\n");
    {
        // A BASIC program waiting in a GET loop: the link is served there too.
        link.Type("10 GET A$:IF A$=\"\" THEN 10");
        link.Type("20 PRINT \"GOT \";A$");
        link.Type("RUN");
        t.Output(300);
        std::vector<uint8_t> nasty(600);
        for (size_t i = 0; i < nasty.size(); ++i) nasty[i] = i % 3 == 0 ? 0x03 : i % 3 == 1 ? 0x10 : uint8_t(i);
        const bool put = link.Put("CTRLC.BIN", nasty) && link.Get("CTRLC.BIN", got) && got == nasty;
        const std::string said = t.Output(300);
        Check(put && !Has(said, "BREAK"), "a file of $03/$10 bytes, while a program waits in GET: it arrives, no BREAK");
        link.Type("X");                                          // (GET takes the X: the program ends)
        const std::string end = t.Output(500);
        Check(Has(end, "GOT X"), "  the program was still running: it GETs a typed X");
        link.Delete("CTRLC.BIN");
    }

    std::printf("Typing, running, reset\n");
    t.Output(50);
    {
        const bool typed = link.Type("RUN \"HELLO_MC.PRG\"");
        const std::string said = t.Output(1500, "READY.");
        Check(typed && Has(said, "HELLO FROM MACHINE CODE AT $C000!"), "type RUN \"HELLO_MC.PRG\": it runs");
    }
    link.Type("10 GOTO 10");
    link.Type("RUN");                                            // (typed after the first line is taken)
    t.Output(300);
    Check(!link.Hello(1, 500), "a program that never asks for input: no answer (in half a second)");
    Check(link.Reset(), "reset (a BREAK): listening again");
    Check(link.Put("BOOT.BAS", {'1', '0', ' ', 'P', 'R', 'I', 'N', 'T', ' ', '"', 'B', 'O', 'O', 'T', 'E', 'D', '"', '\n'}),
          "put BOOT.BAS (10 PRINT \"BOOTED\")");
    m.Reset();                                                   // the reset button: BOOT.BAS runs
    Check(Has(t.Output(2500, "BOOTED"), "BOOTED"), "reset button: BOOT.BAS starts by itself");
    t.Output(100);
    Check(link.Reset() && !Has(t.Output(1500), "BOOTED"),   // (the full wait: BOOT.BAS would come after READY.)
          "reset over the link: BOOT.BAS does NOT start");
    Check(link.Delete("BOOT.BAS"), "rm BOOT.BAS");

    const std::string report = [&] {
        FileDevice dev;
        dev.Open(image);
        Fat32 fs(dev);
        return fs.Mount() ? fs.Check() : fs.Error();
    }();
    Check(report.empty(), "the card is consistent afterwards" + (report.empty() ? "" : ": " + report));
    std::printf("  (%llu packets, %llu retried)\n", (unsigned long long)link.packets, (unsigned long long)link.retries);

    std::printf(g_failures ? "FAIL (%d)\n" : "PASS\n", g_failures);
    return g_failures ? 1 : 0;
}
