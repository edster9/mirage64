// ============================================================================
// Mirage 64 — the SDRAM controller against a simulated W9825G6KH (sim/test/sdram_test.cpp)
// ============================================================================
// `make test-sdram`. Drives the controller's memory-module plug (xm_*) the way
// xmem.v does, with random reads and writes all over the 16 MB address range
// (and dense ones in the banked RAM's 2 MB), idle stretches in between (so the
// refreshes happen while nothing else does, and while accesses do). Every byte
// read must be the one written last; the model must count no broken rule.
// ============================================================================
#include <cstdio>
#include <cstdlib>
#include <unordered_map>
#include <vector>

#include "Vsdram_tb.h"

static int g_failures = 0;
static void Check(bool ok, const char* what) {
    std::printf("  %s  %s\n", ok ? "ok  " : "FAIL", what);
    if (!ok) ++g_failures;
}

int main() {
    Vsdram_tb t;
    uint64_t clocks = 0;
    auto tick = [&] { t.clk = 0; t.eval(); t.clk = 1; t.eval(); ++clocks; };
    t.reset = 1; t.xm_req = 0;
    for (int i = 0; i < 4; ++i) tick();
    t.reset = 0;

    std::unordered_map<uint32_t, uint8_t> ref;    // what each byte should hold
    srand(2026);
    // A pool of addresses (so they're read again): most in the banked RAM's 2 MB,
    // some anywhere in the 16 MB, some neighbours (same row, next row, other bank)
    std::vector<uint32_t> pool;
    for (int i = 0; i < 6000; ++i) {
        const uint32_t a = i % 5 ? uint32_t(rand()) % (1u << 21) : uint32_t(rand()) & 0xFFFFFF;
        pool.push_back(a);
        pool.push_back((a + 1) & 0xFFFFFF);
        pool.push_back((a + 512) & 0xFFFFFF);
        pool.push_back((a + 2048) & 0xFFFFFF);
    }
    long reads = 0, writes = 0, bad = 0, timeouts = 0, longest = 0;
    for (int n = 0; n < 200000; ++n) {
        // an access, as xmem does it: hold the request until the ack
        const uint32_t addr = pool[size_t(rand()) % pool.size()];
        const bool we = !ref.count(addr) || rand() % 3 == 0;
        const uint8_t data = uint8_t(rand());
        t.xm_req = 1; t.xm_we = we; t.xm_addr = addr; t.xm_wdata = data;
        int waited = 0;
        do { tick(); ++waited; } while (!t.xm_ack && waited < 20000);
        if (!t.xm_ack) { ++timeouts; break; }
        tick();                                    // (xmem drops the request at the ack)
        t.xm_req = 0;
        if (waited > longest) longest = waited;
        if (we) { ref[addr] = data; ++writes; }
        else {
            ++reads;
            if (t.xm_rdata != ref[addr] && ++bad <= 5)
                std::printf("    read $%06X: got $%02X, expected $%02X (clock %llu)\n", addr, t.xm_rdata, ref[addr],
                            (unsigned long long)clocks);
        }
        if (rand() % 50 == 0) for (int i = rand() % 600; i > 0; --i) tick();   // idle a while
    }
    std::printf("  %llu clocks (%.1f ms at 25.2 MHz): %ld writes, %ld reads; the longest access took %ld clocks\n",
                (unsigned long long)clocks, clocks / 25200.0, writes, reads, longest);
    std::printf("  the chip saw %u READs, %u WRITEs, %u REFRESHes\n", t.n_reads, t.n_writes, t.n_refreshes);
    Check(timeouts == 0, "every access is answered");
    Check(bad == 0, "every byte reads back as written (random addresses, 16 MB)");
    Check(t.errors == 0, "the simulated W9825G6KH saw no broken datasheet rule");
    const double expect_refresh = clocks / 190.0;
    Check(t.n_refreshes >= expect_refresh * 0.98, "refreshes keep coming (one per 190 clocks), busy or idle");
    std::printf(g_failures ? "FAIL (%d)\n" : "PASS\n", g_failures);
    return g_failures ? 1 : 0;
}
