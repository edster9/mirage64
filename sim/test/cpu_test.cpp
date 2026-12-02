// ============================================================================
// Mirage 64 — CPU test runner (sim/test/cpu_test.cpp)
// ============================================================================
// Runs a "test build" of the Mirage 64 (same hardware; RAM preloaded with a
// test program, CPU at full speed) until the program traps, then checks the
// trap address against the expected success address.
//
//   cpu_test --expect 3469 [--max-cycles N]
//
// Exit code 0 = PASS, 1 = FAIL — so `make test-cpu` can be used in scripts.
// ============================================================================
#include <chrono>
#include <cstdio>
#include <cstdlib>
#include <string>

#include "machine.h"

int main(int argc, char** argv) {
    unsigned expect = 0;
    uint64_t max_cycles = 500'000'000;
    for (int i = 1; i < argc; ++i) {
        std::string a = argv[i];
        if (a == "--expect" && i + 1 < argc) expect = unsigned(std::strtoul(argv[++i], nullptr, 16));
        else if (a == "--max-cycles" && i + 1 < argc) max_cycles = std::strtoull(argv[++i], nullptr, 10);
    }

    Machine m(argc, argv);
    m.Reset();
    std::printf("Running... (CPU at %.2f MHz, SPEED=%d)\n", kCpuHz[m.CpuSpeed()] / 1e6, m.CpuSpeed());

    const auto t0 = std::chrono::steady_clock::now();
    const Machine::TrapResult r = m.RunUntilTrap(max_cycles);
    const double secs = std::chrono::duration<double>(std::chrono::steady_clock::now() - t0).count();

    std::printf("%s at $%04X after %llu instructions, %llu CPU cycles\n",
                r.trapped ? "Trapped" : "Gave up (no trap)", r.pc,
                (unsigned long long)r.instructions, (unsigned long long)r.cpu_cycles);
    std::printf("  = %.2f s on a real Mirage 64 at 25.2 MHz, %.2f s at 3.15 MHz;  simulated in %.2f s\n",
                r.cpu_cycles / kCpuHz[3], r.cpu_cycles / kCpuHz[0], secs);

    const bool pass = r.trapped && r.pc == expect;
    std::printf("%s\n", pass ? "PASS" : "FAIL");
    return pass ? 0 : 1;
}
