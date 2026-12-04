// ============================================================================
// Mirage 64 — simulation speed, measured on real workloads (sim/test/bench_main.cpp)
// ============================================================================
// `make speed`: how fast the model runs (master clock, MHz) in three situations:
//
//   idle     BASIC at READY, CPU at 25 MHz (the lab bench's --bench)
//   basic    BASIC running a loop that prints (CPU, video memory writes, scrolling)
//   game     MIRAGE PATROL playing: two layers, 27 sprites, raster splits, music
//
// Only the model (Verilator + the pins' C++ helpers): no window, no lab bench.
// `make prof` builds the same with gprof and Verilator's --prof-cfuncs and shows
// which parts of the Verilog cost the most (build/prof/report.txt).
// ============================================================================
#include <chrono>
#include <cstdio>
#include <cstdlib>
#include <string>
#include <vector>

#include "fat32.h"
#include "machine.h"

// ---- A tiny sampling profiler (make prof): a timer interrupts the program ~1000
// times a second of CPU time and notes where it was; sw/tools/prof_report.py turns
// the addresses into function names (with --prof-cfuncs: Verilog source lines).
#ifdef SAMPLE_PROFILE
#include <csignal>
#include <sys/time.h>
#include <ucontext.h>
static std::vector<uintptr_t>* g_samples;
static bool g_sampling = false;
static void OnProfTimer(int, siginfo_t*, void* ctx) {
    if (!g_sampling) return;
    const auto* uc = static_cast<const ucontext_t*>(ctx);
    if (g_samples->size() < g_samples->capacity()) g_samples->push_back(uintptr_t(uc->uc_mcontext.gregs[REG_RIP]));
}
static void StartSampling() {
    static std::vector<uintptr_t> samples;
    samples.reserve(2'000'000);
    g_samples = &samples;
    struct sigaction sa = {};
    sa.sa_sigaction = OnProfTimer;
    sa.sa_flags = SA_SIGINFO | SA_RESTART;
    sigaction(SIGPROF, &sa, nullptr);
    itimerval t = {{0, 1000}, {0, 1000}};
    setitimer(ITIMER_PROF, &t, nullptr);
}
static void SaveSamples() {
    FILE* f = std::fopen(std::getenv("PROF_OUT") ? std::getenv("PROF_OUT") : "samples.txt", "w");
    if (!f) return;
    // (the load address: this function's runtime address vs. its symbol, see the script)
    std::fprintf(f, "anchor %p\n", (void*)&SaveSamples);
    for (uintptr_t a : *g_samples) std::fprintf(f, "%lx\n", (unsigned long)a);
    std::fclose(f);
}
#endif

static constexpr uint64_t kMs = 25'175;

static std::vector<uint8_t> ReadFile(const char* path) {
    std::vector<uint8_t> d;
    if (FILE* f = std::fopen(path, "rb")) {
        int c;
        while ((c = std::fgetc(f)) != EOF) d.push_back(uint8_t(c));
        std::fclose(f);
    }
    return d;
}

static void TypeWait(Machine& m, const std::string& line, int ms = 3000) {
    m.Serial().Send(line + "\r");
    std::string heard;
    for (int t = 0; t < ms && heard.find("READY.") == std::string::npos; t += 5) {
        m.Run(kMs * 5);
        heard += m.Serial().TakeReceived();
    }
}

// Run `seconds` of simulated time; return master-clock MHz
static double Measure(Machine& m, double seconds) {
    const auto t0 = std::chrono::steady_clock::now();
    const uint64_t clocks = uint64_t(seconds * 25'175'000.0);
#ifdef SAMPLE_PROFILE
    g_sampling = true;
#endif
    m.Run(clocks);
#ifdef SAMPLE_PROFILE
    g_sampling = false;
#endif
    const double wall = std::chrono::duration<double>(std::chrono::steady_clock::now() - t0).count();
    return double(clocks) / wall / 1e6;
}

int main(int argc, char** argv) {
    std::string only = argc > 1 && argv[argc - 1][0] != '-' && argv[argc - 1][0] != '+' ? argv[argc - 1] : "";
    const double secs = std::getenv("SPEED_SECONDS") ? std::atof(std::getenv("SPEED_SECONDS")) : 2.0;

    const std::string image = "build/test/speed_card.img";
    {
        std::string err;
        CreateCardImage(image, 64, &err);
        FileDevice dev;
        dev.Open(image);
        Fat32 fs(dev);
        fs.Mount();
        fs.MakeDir("/GAMES");
        fs.WriteFile("/GAMES/PATROL.PRG", ReadFile("build/games/patrol.prg"));
    }
    std::vector<char> path(image.begin(), image.end());
    path.push_back(0);
    char a0[] = "speed", a1[] = "--sd";
    char* av[] = {a0, a1, path.data(), nullptr};

#ifdef SAMPLE_PROFILE
    StartSampling();
#endif
    std::printf("Simulation speed (master clock; real hardware = 25.175 MHz), %.1f s each:\n", secs);
    double total = 0;
    int n = 0;
    auto report = [&](const char* name, double mhz) {
        std::printf("  %-8s %6.2f MHz  (%4.1f%% of real)\n", name, mhz, 100.0 * mhz / 25.175);
        std::fflush(stdout);
        total += mhz;
        ++n;
    };

    if (only.empty() || only == "idle" || only == "basic") {
        Machine m(3, av);
        m.Reset();
        m.Run(kMs * 1300);
        m.Serial().TakeReceived();
        TypeWait(m, "POKE 54785,3");
        if (only.empty() || only == "idle") report("idle", Measure(m, secs));
        if (only.empty() || only == "basic") {
            m.Serial().Send("FOR I=1 TO 100000:PRINT I;\"MIRAGE 64 \";:NEXT\r");
            m.Run(kMs * 50);
            report("basic", Measure(m, secs));
        }
    }
    if (only.empty() || only == "game") {
        Machine m(3, av);
        m.Reset();
        m.Run(kMs * 1300);
        m.Serial().TakeReceived();
        m.Serial().Send("RUN \"GAMES/PATROL\"\r");
        m.Run(kMs * 1500);
        m.Pads().buttons[0] = 1 << 3;                   // START
        m.Run(kMs * 100);
        m.Pads().buttons[0] = (1 << 14) | (1 << 4);     // fire, climb
        m.Run(kMs * 200);
        const bool playing = m.Peek(0x10) == 1;
        report(playing ? "game" : "game(?)", Measure(m, secs));
    }
    if (n > 1) std::printf("  average  %6.2f MHz\n", total / n);
#ifdef SAMPLE_PROFILE
    SaveSamples();
#endif
    return 0;
}
