// ============================================================================
// Mirage 64 — record the sound chip's samples with their exact clocks (sim/test/audio_rec.cpp)
// ============================================================================
//   audio_rec PROGRAM.prg /CARD/PATH.PRG SECONDS OUT.txt [KEYS]
//
// Boots the simulated machine with the program on a card, types RUN "<path>"
// (then KEYS), lets it settle, then records SECONDS of sound: one line per
// sample, "clocks since the previous sample, sample" (the sample as the sound
// chip put it on the audio pins). `make test-hdmi-sound` feeds this recording to
// the HDMI encoder, to check that the real music comes out of HDMI unchanged.
// ============================================================================
#include <cstdio>
#include <cstdlib>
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
    if (argc < 5) {
        std::fprintf(stderr, "usage: audio_rec PROGRAM.prg /CARD/PATH.PRG SECONDS OUT.txt [KEYS]\n");
        return 2;
    }
    const std::string prg = argv[1], as = argv[2], out = argv[4];
    const double seconds = std::atof(argv[3]);
    const std::string keys = argc > 5 ? argv[5] : "";
    const std::string image = "build/test/audio_rec_card.img";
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
    m.RunUntilReady();                  // (until BASIC says READY.)
    std::string run = "RUN \"" + as.substr(as[0] == '/' ? 1 : 0);
    run = run.substr(0, run.size() - 4) + "\"\r";
    m.Serial().Send(run + keys);
    m.Run(kMs * 3000);

    FILE* f = std::fopen(out.c_str(), "w");
    if (!f) { std::fprintf(stderr, "can't write %s\n", out.c_str()); return 1; }
    const auto* r = m.Root();
    uint64_t since = 0, n = 0;
    int lo = 0, hi = 0;
    for (uint64_t t = 0; t < uint64_t(seconds * 1000) * kMs; ++t) {
        m.Tick();
        ++since;
        if (r->system_top__DOT__audio_valid) {
            const int s = int16_t(r->system_top__DOT__audio_sample);
            std::fprintf(f, "%llu %d\n", (unsigned long long)since, s);
            since = 0;
            ++n;
            if (s < lo) lo = s;
            if (s > hi) hi = s;
        }
    }
    std::fclose(f);
    std::printf("%s: %llu samples in %.1f s (%.0f a second), from %d to %d\n", out.c_str(),
                (unsigned long long)n, seconds, n / seconds, lo, hi);
    return 0;
}
