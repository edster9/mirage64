// ============================================================================
// Mirage 64 — where does a 6502 program spend its time? (sim/test/prof6502.cpp)
// ============================================================================
//   make prof6502 PRG=build/demos/spin3d.prg AS=/DEMOS/SPIN3D.PRG [KEYS="  "] [MS=3000]
//
// Puts the program on a fresh card, boots, types RUN "<AS>" (then KEYS, e.g.
// spaces to pick SPIN3D's third test), lets it settle for a second, then counts
// for MS milliseconds of machine time which routine the CPU is in, clock by clock:
// the program counter is looked up in the program's label file (the .lbl next to
// the .prg; local @labels are folded into the routine they belong to). Cycles
// where the CPU is held waiting (for the video chip or the banked RAM) are
// counted apart, against the routine that was waiting.
// ============================================================================
#include <algorithm>
#include <cstring>
#include <cstdio>
#include <cstdlib>
#include <map>
#include <string>
#include <vector>

#include "fat32.h"
#include "machine.h"

static constexpr uint64_t kMs = 25'175;

static std::vector<uint8_t> ReadFile(const std::string& path) {
    std::vector<uint8_t> d;
    if (FILE* f = std::fopen(path.c_str(), "rb")) {
        int c;
        while ((c = std::fgetc(f)) != EOF) d.push_back(uint8_t(c));
        std::fclose(f);
    }
    return d;
}

int main(int argc, char** argv) {
    if (argc < 3) {
        std::fprintf(stderr, "usage: prof6502 PROGRAM.prg /CARD/PATH.PRG [keys] [ms]\n");
        return 2;
    }
    const std::string prg = argv[1], as = argv[2];
    const std::string keys = argc > 3 ? argv[3] : "";
    const int ms = argc > 4 ? std::atoi(argv[4]) : 3000;

    // The routines: global labels from the .lbl file, sorted by address
    std::vector<std::pair<unsigned, std::string>> labels;
    {
        std::string lbl = prg.substr(0, prg.size() - 4) + ".lbl";
        FILE* f = std::fopen(lbl.c_str(), "r");
        if (!f) { std::fprintf(stderr, "no %s\n", lbl.c_str()); return 1; }
        char line[256];
        while (std::fgets(line, sizeof line, f)) {
            unsigned addr = 0;
            char sym[200];
            if (std::sscanf(line, "al %x .%199s", &addr, sym) == 2 && !std::strchr(sym, '@') &&
                addr >= 0x0200 && addr < 0xA000)
                labels.push_back({addr, sym});
        }
        std::fclose(f);
        std::sort(labels.begin(), labels.end());
    }

    // A card with the program on it
    const std::string image = "build/test/prof6502_card.img";
    {
        std::string err;
        if (!CreateCardImage(image, 64, &err)) { std::fprintf(stderr, "card: %s\n", err.c_str()); return 1; }
        FileDevice dev;
        dev.Open(image);
        Fat32 fs(dev);
        fs.Mount();
        const size_t slash = as.rfind('/');
        if (slash != std::string::npos && slash > 0) fs.MakeDir(as.substr(0, slash));
        fs.WriteFile(as, ReadFile(prg));
    }
    std::vector<char> path(image.begin(), image.end());
    path.push_back(0);
    char a1[] = "--sd";
    std::vector<char*> av{argv[0], a1, path.data(), nullptr};
    Machine m(int(av.size()) - 1, av.data());
    m.Reset();
    m.Run(kMs * 1500);
    std::string run = "RUN \"" + as.substr(as[0] == '/' ? 1 : 0);
    run = run.substr(0, run.size() - 4) + "\"\r";        // (without .PRG)
    m.Serial().Send(run + keys);
    m.Run(kMs * 3000);                                   // load, start, settle

    std::map<std::string, uint64_t> busy, held;
    uint64_t total = 0, total_held = 0;
    const auto* r = m.Root();
    for (uint64_t t = 0; t < kMs * uint64_t(ms); ++t) {
        m.Tick();
        const unsigned pc = r->system_top__DOT__cpu__DOT__PC;
        auto it = std::upper_bound(labels.begin(), labels.end(), std::make_pair(pc, std::string("\x7f")));
        const std::string& name = (it == labels.begin()) ? std::string("(rom/other)") : std::prev(it)->second;
        const std::string& who = (pc >= 0xA000 || pc < 0x0200) ? std::string("(rom/other)") : name;
        if (r->system_top__DOT__cpu_ce) { ++busy[who]; ++total; }
        else if (r->system_top__DOT__video_hold || r->system_top__DOT__xmem_hold) {
            ++held[who]; ++total_held;
        }
    }
    std::vector<std::pair<uint64_t, std::string>> rows;
    for (auto& [k, v] : busy) rows.push_back({v + held[k], k});
    std::sort(rows.rbegin(), rows.rend());
    std::printf("%s: %d ms, %llu CPU cycles run, %llu held\n", prg.c_str(), ms,
                (unsigned long long)total, (unsigned long long)total_held);
    std::printf("  %%      cycles   held  routine\n");
    for (auto& [v, k] : rows) {
        if (v * 1000 < (total + total_held)) continue;      // under 0.1%
        std::printf("%5.1f %10llu %6llu  %s\n", 100.0 * double(v) / double(total + total_held),
                    (unsigned long long)busy[k], (unsigned long long)held[k], k.c_str());
    }
    std::printf("serial: %s\n", m.Serial().TakeReceived().c_str());
    return 0;
}
