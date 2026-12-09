// ============================================================================
// Mirage 64 — the SD card and the DOS (sim/test/sd_test.cpp)
// ============================================================================
// `make test-sd`. The real ROM, through the real SPI pins, on card images made
// by the PC-side FAT32 code — and every card checked by it afterwards (FAT
// chains, both FAT copies, FSInfo's free count). Run on two kinds of card:
//
//   64 MB, 512-byte clusters    (many clusters: chains cross FAT blocks; a
//                                directory has to grow past its first cluster)
//   2100 MB, 32 KB clusters     (like a 4-32 GB card formatted by a PC)
// ============================================================================
#include <cstdio>
#include <cstdlib>
#include <fstream>
#include <iterator>
#include <random>
#include <string>
#include <vector>

#include "fat32.h"
#include "machine.h"

// make test runs the quick version; make test-full (TEST_FULL=1) all of it
static const bool kFull = std::getenv("TEST_FULL") != nullptr;
static int g_failures = 0;
static std::string g_last;   // what BASIC said last (shown when a check fails)
static void Check(bool ok, const std::string& what) {
    std::printf("  %s  %s\n", ok ? "ok  " : "FAIL", what.c_str());
    if (!ok) {
        ++g_failures;
        if (std::getenv("SD_DEBUG")) std::printf("------ BASIC said:\n%s\n------\n", g_last.c_str());
    }
}

static std::vector<uint8_t> ReadPcFile(const std::string& path) {
    std::ifstream f(path, std::ios::binary);
    return std::vector<uint8_t>(std::istreambuf_iterator<char>(f), std::istreambuf_iterator<char>());
}

// Type a line; collect what comes back until READY. (and quiet).
static std::string Type(Machine& m, const std::string& line, int max_ms = 20000) {
    m.Serial().Send(line + "\r");
    std::string heard;
    int quiet = 0;
    for (int ms = 0; ms < max_ms; ms += 5) {
        m.Run(25'175 * 5);
        const std::string more = m.Serial().TakeReceived();
        heard += more;
        quiet = more.empty() ? quiet + 5 : 0;
        // (a program line, "10 ...", is stored without a READY.: then quiet is enough)
        const bool program_line = !line.empty() && line[0] >= '0' && line[0] <= '9';
        if ((program_line || heard.find("READY.") != std::string::npos) && quiet >= 30 && !m.Serial().Queued()) break;
    }
    g_last += heard;
    if (g_last.size() > 3000) g_last.erase(0, g_last.size() - 3000);
    return heard;
}

static bool Has(const std::string& s, const std::string& what) { return s.find(what) != std::string::npos; }

static std::string CardCheck(const std::string& image) {
    FileDevice dev;
    if (!dev.Open(image)) return "can't open";
    Fat32 fs(dev);
    if (!fs.Mount()) return fs.Error();
    return fs.Check();
}

static void RunCard(const std::string& image, const char* label, int megabytes, int cluster_kb) {
    std::printf("Card: %s\n", label);
    std::string err;
    if (!CreateCardImage(image, megabytes, &err, cluster_kb)) { Check(false, "create the card: " + err); return; }
    {
        FileDevice dev;
        dev.Open(image);
        Fat32 fs(dev);
        fs.Mount();
        fs.WriteFile("/HELLO.BAS", ReadPcFile("sw/examples/hello.bas"));
        fs.WriteFile("/HELLO_MC.PRG", ReadPcFile("build/examples/hello_mc.prg"));
        fs.MakeDir("/GAMES");
    }
    char arg0[] = "sd_test", arg1[] = "--sd";
    std::vector<char> path(image.begin(), image.end());
    path.push_back(0);
    char* argv[] = {arg0, arg1, path.data(), nullptr};
    Machine m(3, argv);
    m.Reset();
    m.RunUntilReady();                  // (until BASIC says READY.)
    m.Serial().TakeReceived();
    m.Poke(0xD601, 0);                                          // (plain RAM: no effect on the CPU speed)
    // quick: the DOS at 25 MHz (8x fewer clocks for the same work); make test-full: at the power-on 3.15 MHz
    if (!kFull) Type(m, "POKE 54785,3");

    // ---- Reading what the PC put there ----------------------------------------------
    std::string out = Type(m, "DIR");
    Check(Has(out, "HELLO.BAS     98") && Has(out, "HELLO_MC.PRG  60") && Has(out, "GAMES         <DIR>") &&
              Has(out, "KB FREE"),
          "DIR lists the PC's files, sizes, the directory, free space");
    Type(m, "LOAD \"HELLO\"");
    out = Type(m, "RUN");
    Check(std::count(out.begin(), out.end(), '!') == 12, "LOAD \"HELLO\" (no .PRG: the .BAS listing) and RUN it");
    out = Type(m, "RUN \"HELLO_MC.PRG\"");
    Check(Has(out, "HELLO FROM MACHINE CODE AT $C000!"), "RUN \"HELLO_MC.PRG\": loaded at $C000 and started");

    // ---- Saving: tokenized, text --------------------------------------------------------
    Type(m, "SAVE \"HI\"");
    Type(m, "SAVE \"HI.BAS\"");
    {
        FileDevice dev;
        dev.Open(image);
        Fat32 fs(dev);
        fs.Mount();
        std::vector<uint8_t> prg, bas;
        fs.ReadFile("/HI.PRG", prg);
        fs.ReadFile("/HI.BAS", bas);
        Check(prg.size() > 2 && prg[0] == 0x01 && prg[1] == 0x04, "SAVE \"HI\": HI.PRG, tokenized, loads at $0401");
        Check(bas == ReadPcFile("sw/examples/hello.bas"), "SAVE \"HI.BAS\": the listing == hello.bas, byte for byte");
    }
    Type(m, "NEW");
    Type(m, "LOAD \"HI\"");
    out = Type(m, "LIST");
    Check(Has(out, " 30 PRINT TAB(I*2);\"HELLO, MIRAGE 64!\""), "NEW, LOAD \"HI\" (the .PRG): LIST shows it back");

    // ---- A big file: many clusters, across FAT blocks -----------------------------------------
    std::mt19937 rng(64);
    std::vector<uint8_t> big(kFull ? 0x7800 : 0x2000);           // 30 KB at $1000 (quick: 8 KB, 16 clusters)
    for (auto& b : big) b = uint8_t(rng());
    for (size_t i = 0; i < big.size(); ++i) m.Poke(uint16_t(0x1000 + i), big[i]);
    Type(m, "SAVE \"GAMES/BIG\",4096," + std::to_string(0x1000 + big.size()), 60000);
    {
        FileDevice dev;
        dev.Open(image);
        Fat32 fs(dev);
        fs.Mount();
        std::vector<uint8_t> f;
        fs.ReadFile("/GAMES/BIG.PRG", f);
        Check(f.size() == big.size() + 2 && f[0] == 0x00 && f[1] == 0x10 && std::equal(big.begin(), big.end(), f.begin() + 2),
              "SAVE \"GAMES/BIG\",4096," + std::to_string(0x1000 + big.size()) + ": " + std::to_string(big.size() / 1024) +
              " KB, read on the PC side byte for byte");
    }
    for (size_t i = 0; i < big.size(); ++i) m.Poke(uint16_t(0x1000 + i), 0);
    out = Type(m, "LOAD \"GAMES/BIG.PRG\"", 60000);
    char loaded[40];
    std::snprintf(loaded, sizeof loaded, "LOADED $1000-$%04X", unsigned(0x1000 + big.size()));
    bool same = Has(out, loaded);
    for (size_t i = 0; i < big.size() && same; ++i) same = m.Peek(uint16_t(0x1000 + i)) == big[i];
    Check(same, std::string("LOAD it back into cleared memory: identical (") + loaded + ")");
    {
        FileDevice dev;                                          // the PC writes, the 6502 reads (raw, to an address)
        dev.Open(image);
        Fat32 fs(dev);
        fs.Mount();
        std::vector<uint8_t> data(3000);
        for (auto& b : data) b = uint8_t(rng());
        fs.WriteFile("/GAMES/DATA.BIN", data);
        Type(m, "LOAD \"GAMES/DATA.BIN\",49152");
        bool ok = true;
        for (size_t i = 0; i < data.size() && ok; ++i) ok = m.Peek(uint16_t(0xC000 + i)) == data[i];
        Check(ok, "a PC-written data file, LOAD \"GAMES/DATA.BIN\",49152: raw, byte for byte");
    }

    // ---- Directories --------------------------------------------------------------------
    Type(m, "MKDIR \"MANY\"");
    Type(m, "CD \"MANY\"");
    for (int i = 1; i <= 20; ++i) Type(m, "SAVE \"F" + std::to_string(i) + "\"");
    out = Type(m, "DIR");
    Check(Has(out, "F1.PRG") && Has(out, "F20.PRG"), "MKDIR, CD, 20 files saved in it (a directory longer than one block)");
    Type(m, "CD \"/\"");
    out = Type(m, "DEL \"MANY\"");
    Check(Has(out, "?DIRECTORY NOT EMPTY ERROR"), "DEL of a full directory: ?DIRECTORY NOT EMPTY ERROR");
    for (int i = 1; i <= 20; ++i) Type(m, "DEL \"MANY/F" + std::to_string(i) + ".PRG\"");
    out = Type(m, "DEL \"MANY\"");
    const std::string listing = Type(m, "DIR");                 // (only the listing: the echo says MANY too)
    Check(!Has(out, "ERROR") && !Has(listing, "MANY"), "DEL the 20 files, then the empty directory");
    out = Type(m, "REN \"HI.BAS\",\"HELLO2.BAS\"");
    const std::string after = Type(m, "DIR");
    Check(!Has(out, "ERROR") && Has(after, "HELLO2.BAS") && !Has(after, "HI.BAS"), "REN \"HI.BAS\",\"HELLO2.BAS\"");

    // ---- Errors ---------------------------------------------------------------------------------
    Check(Has(Type(m, "LOAD \"NOPE\""), "?FILE NOT FOUND ERROR"), "LOAD \"NOPE\": ?FILE NOT FOUND ERROR");
    Check(Has(Type(m, "MKDIR \"GAMES\""), "?FILE EXISTS ERROR"), "MKDIR \"GAMES\" again: ?FILE EXISTS ERROR");
    Check(Has(Type(m, "SAVE \"TOOLONGNAME\""), "?BAD FILE NAME ERROR"), "SAVE \"TOOLONGNAME\": ?BAD FILE NAME ERROR (8.3)");
    Type(m, "10 LOAD \"NOPE\"");
    Check(Has(Type(m, "RUN"), "?FILE NOT FOUND ERROR IN  10"),        // (Microsoft: two spaces, a sign position)
          "in a program: ?FILE NOT FOUND ERROR IN 10");
    Type(m, "NEW");

    // ---- No card, then the card back -----------------------------------------------------------
    m.Sd().Eject();
    m.SyncCardDetect();
    Check(Has(Type(m, "DIR"), "?NO CARD ERROR"), "eject the card: DIR -> ?NO CARD ERROR");
    m.Sd().Insert(image);
    m.SyncCardDetect();
    Check(Has(Type(m, "DIR"), "HELLO2.BAS"), "insert it again: DIR works");

    // ---- BOOT: autostart at power-on -------------------------------------------------------------
    {
        FileDevice dev;
        dev.Open(image);
        Fat32 fs(dev);
        fs.Mount();
        const std::string boot = "10 PRINT \"BOOTED FROM THE CARD\"\n";
        fs.WriteFile("/BOOT.BAS", std::vector<uint8_t>(boot.begin(), boot.end()));
    }
    m.Reset();
    std::string heard;
    for (int i = 0; i < 600 && !Has(heard, "BOOTED FROM THE CARD"); ++i) {
        m.Run(25'175 * 5);
        heard += m.Serial().TakeReceived();
    }
    Check(Has(heard, "RUN\"BOOT\"") && Has(heard, "BOOTED FROM THE CARD"), "BOOT.BAS on the card: power on -> RUN\"BOOT\" -> it runs");

    const std::string report = CardCheck(image);
    Check(report.empty(), "the card is consistent afterwards (FAT chains, FAT copies, FSInfo)" +
                              (report.empty() ? std::string() : ": " + report));
}

int main() {
    const char* tmp = std::getenv("TMPDIR");
    const std::string dir = tmp ? tmp : "/tmp";
    RunCard(dir + "/mirage64_sd_test_small.img", "64 MB, 512-byte clusters", 64, 0);
    if (kFull)   // (quick: the small card only; the big one takes ~35 s of machine time)
        RunCard(dir + "/mirage64_sd_test_big.img", "2100 MB, 32 KB clusters (like a PC-formatted card)", 2100, 32);
    std::remove((dir + "/mirage64_sd_test_small.img").c_str());
    std::remove((dir + "/mirage64_sd_test_big.img").c_str());
    std::printf(g_failures ? "FAIL (%d)\n" : "PASS\n", g_failures);
    return g_failures ? 1 : 0;
}
