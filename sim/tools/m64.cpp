// ============================================================================
// Mirage 64 — m64, the PC-side tool (sim/tools/m64.cpp)
// ============================================================================
// Phase 8: working on SD card IMAGES (the lab bench's card, or a real card
// copied to a file). Phase 8b adds Mirage Link: the same commands, talking to
// a running Mirage 64 (simulated or real) over its serial port.
//
//   m64 img new   CARD.img [MB [KB]]     a new, empty FAT32 card (default 64 MB; KB = cluster size)
//   m64 img ls    CARD.img [DIR]         list a directory
//   m64 img put   CARD.img FILE [PATH]   copy a PC file onto the card
//   m64 img get   CARD.img PATH [FILE]   copy a file off the card
//   m64 img mkdir CARD.img PATH
//   m64 img rm    CARD.img PATH          a file or an empty directory
//   m64 img ren   CARD.img PATH NEWNAME
//   m64 img check CARD.img               a consistency check (like fsck)
//
// Names on the card are 8.3 (PACMAN.PRG): FAT32's short names.
// ============================================================================
#include <cstdio>
#include <fstream>
#include <iterator>
#include <string>
#include <vector>

#include "fat32.h"

static int Usage() {
    std::fprintf(stderr,
                 "usage: m64 img new   CARD.img [MB [CLUSTER_KB]]\n"
                 "       m64 img ls    CARD.img [DIR]\n"
                 "       m64 img put   CARD.img FILE [PATH]\n"
                 "       m64 img get   CARD.img PATH [FILE]\n"
                 "       m64 img mkdir CARD.img PATH\n"
                 "       m64 img rm    CARD.img PATH\n"
                 "       m64 img ren   CARD.img PATH NEWNAME\n"
                 "       m64 img check CARD.img\n");
    return 2;
}

static std::string BaseName(const std::string& p) {
    const size_t s = p.find_last_of("/\\");
    return s == std::string::npos ? p : p.substr(s + 1);
}

int main(int argc, char** argv) {
    if (argc < 4 || std::string(argv[1]) != "img") return Usage();
    const std::string cmd = argv[2], image = argv[3];
    const std::string a = argc > 4 ? argv[4] : "", b = argc > 5 ? argv[5] : "";

    if (cmd == "new") {
        std::string err;
        const int mb = a.empty() ? 64 : std::stoi(a);
        if (!CreateCardImage(image, mb, &err, b.empty() ? 0 : std::stoi(b))) { std::fprintf(stderr, "m64: %s\n", err.c_str()); return 1; }
        std::printf("%s: a new %d MB FAT32 card\n", image.c_str(), mb < 40 ? 40 : mb);
        return 0;
    }

    FileDevice dev;
    if (!dev.Open(image)) { std::fprintf(stderr, "m64: can't open %s\n", image.c_str()); return 1; }
    Fat32 fs(dev);
    if (!fs.Mount()) { std::fprintf(stderr, "m64: %s: %s\n", image.c_str(), fs.Error().c_str()); return 1; }
    auto fail = [&]() { std::fprintf(stderr, "m64: %s\n", fs.Error().c_str()); return 1; };

    if (cmd == "ls") {
        std::vector<Fat32::Entry> list;
        if (!fs.List(a.empty() ? "/" : a, list)) return fail();
        for (const auto& e : list) {
            if (e.dir) std::printf("  %-12s  <DIR>\n", e.name.c_str());
            else std::printf("  %-12s  %8u\n", e.name.c_str(), e.size);
        }
        std::printf("%zu entries, %llu KB free\n", list.size(), (unsigned long long)(fs.FreeBytes() / 1024));
    } else if (cmd == "put" && !a.empty()) {
        std::ifstream in(a, std::ios::binary);
        if (!in) { std::fprintf(stderr, "m64: can't read %s\n", a.c_str()); return 1; }
        std::vector<uint8_t> data((std::istreambuf_iterator<char>(in)), std::istreambuf_iterator<char>());
        std::string dest = b.empty() ? "/" + BaseName(a) : b;
        Fat32::Entry st;
        if (!b.empty() && (b.back() == '/' || (fs.Stat(b, st) && st.dir))) dest = b + "/" + BaseName(a);
        if (!fs.WriteFile(dest, data)) return fail();
        std::printf("%s -> %s (%zu bytes)\n", a.c_str(), dest.c_str(), data.size());
    } else if (cmd == "get" && !a.empty()) {
        std::vector<uint8_t> data;
        if (!fs.ReadFile(a, data)) return fail();
        const std::string out = b.empty() ? BaseName(a) : b;
        std::ofstream f(out, std::ios::binary);
        f.write(reinterpret_cast<const char*>(data.data()), std::streamsize(data.size()));
        std::printf("%s -> %s (%zu bytes)\n", a.c_str(), out.c_str(), data.size());
    } else if (cmd == "mkdir" && !a.empty()) {
        if (!fs.MakeDir(a)) return fail();
    } else if (cmd == "rm" && !a.empty()) {
        if (!fs.Remove(a)) return fail();
    } else if (cmd == "ren" && !b.empty()) {
        if (!fs.Rename(a, b)) return fail();
    } else if (cmd == "check") {
        const std::string report = fs.Check();
        if (!report.empty()) { std::printf("%s", report.c_str()); return 1; }
        std::printf("%s: OK (%llu KB free, %u-byte clusters)\n", image.c_str(),
                    (unsigned long long)(fs.FreeBytes() / 1024), fs.ClusterBytes());
    } else {
        return Usage();
    }
    return 0;
}
