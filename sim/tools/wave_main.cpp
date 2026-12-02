// ============================================================================
// Mirage 64 — full waveform recorder (sim/tools/wave_main.cpp)
// ============================================================================
// Records EVERY signal in the hardware (every wire and register of every
// module) for a stretch of clocks, into an FST file for GTKWave or Surfer.
// (FST = GTKWave's compressed format, 10-50x smaller than plain-text VCD.)
//
// This program is built separately with Verilator's --trace-fst, because
// trace support slows the model by ~13% even when not recording — the normal
// lab bench doesn't pay that price.
//
// It works because the simulation is DETERMINISTIC: same switches + same
// number of clocks = exactly the same state. So "record clocks 1,000,000 to
// 1,020,000" always captures exactly the same events.
//
//   mirage64-wave [--out FILE.fst] [--switches S]
//                 [--skip CLOCKS | --at-pc HEX]   where to start recording
//                 [--clocks N]                    how long to record (default 20000)
//                 [--from-reset]                  include the reset itself
// ============================================================================
#include <cstdio>
#include <cstdlib>
#include <string>

#include "machine.h"

int main(int argc, char** argv) {
    std::string out = "build/wave/capture.fst";
    uint64_t skip = 0, clocks = 20000;
    long at_pc = -1;
    int switches = 0;
    bool from_reset = false;
    for (int i = 1; i < argc; ++i) {
        std::string a = argv[i];
        if (a == "--out" && i + 1 < argc) out = argv[++i];
        else if (a == "--skip" && i + 1 < argc) skip = std::strtoull(argv[++i], nullptr, 10);
        else if (a == "--clocks" && i + 1 < argc) clocks = std::strtoull(argv[++i], nullptr, 10);
        else if (a == "--at-pc" && i + 1 < argc) at_pc = std::strtol(argv[++i], nullptr, 16);
        else if (a == "--switches" && i + 1 < argc) switches = std::atoi(argv[++i]);
        else if (a == "--from-reset") from_reset = true;
    }

    Machine m(argc, argv);
    m.SetSwitches(uint8_t(switches));
    if (from_reset) m.StartWaveform(out);
    m.Reset();

    // Fast-forward (not recorded) to where the interesting part starts.
    if (at_pc >= 0) {
        StopConditions sc;
        sc.breakpoints.push_back(uint16_t(at_pc));
        const StopEvent ev = m.RunWithStops(500'000'000, sc);
        if (ev.kind != StopEvent::Breakpoint) {
            std::fprintf(stderr, "never reached $%04lX\n", at_pc);
            return 1;
        }
    } else {
        m.Run(skip);
    }

    const uint64_t start = m.Cycles();
    if (!from_reset) m.StartWaveform(out);
    m.Run(clocks);
    m.StopWaveform();

    std::printf("Recorded clocks %llu .. %llu (%.1f us of hardware time) into %s\n",
                (unsigned long long)start, (unsigned long long)m.Cycles(), clocks / kClockHz * 1e6, out.c_str());
    std::printf("Open it with:   gtkwave %s sim/tools/mirage64.gtkw\n", out.c_str());
    return 0;
}
