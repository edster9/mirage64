// ============================================================================
// Mirage 64 — the 16-bit memory module against a simulated W9825G6KH
// (sim/test/sdram16_test.cpp)
// ============================================================================
// `make test-sdram16`. boards/primer25k/sdram16.v serves the video memory (the
// video chip asks up to once per 25.2 MHz clock; answers come back in order,
// later) and the banked RAM (one access at a time, xmem.v's way) from one SDRAM
// at 50.4 MHz. This drives both at once, with random reads and writes (bytes of
// the same 16-bit word, same rows, other rows, other banks), and checks:
//   every answer is the byte written last, in the order asked;
//   the simulated chip saw no broken datasheet rule; refreshes keep coming;
//   how fast: answers per computer clock when busy, and how long they take.
// ============================================================================
#include <cstdio>
#include <cstdlib>
#include <deque>
#include <vector>

#include "Vsdram16_tb.h"

static int g_failures = 0;
static void Check(bool ok, const char* what) {
    std::printf("  %s  %s\n", ok ? "ok  " : "FAIL", what);
    if (!ok) ++g_failures;
}

int main() {
    Vsdram16_tb t;
    uint64_t clocks = 0;
    // One computer clock = two controller clocks, rising together
    auto tick = [&] {
        t.clk = 1; t.clk2 = 1; t.eval();
        t.clk2 = 0; t.eval();
        t.clk = 0; t.clk2 = 1; t.eval();
        t.clk2 = 0; t.eval();
        ++clocks;
    };
    t.reset = 1; t.vm_req = 0; t.xm_req = 0;
    for (int i = 0; i < 8; ++i) tick();
    t.reset = 0;
    for (int i = 0; i < 7000; ++i) tick();          // the chip's power-up (200 us)

    std::vector<uint8_t> vref(1 << 17, 0), xref(1 << 21, 0);
    std::vector<bool> vknown(1 << 17, false), xknown(1 << 21, false);
    srand(2026);
    // The video side reads like the video chip: three streams taking turns (a
    // layer's map, its tiles' rows, a sprite's rows), each in order, jumping
    // now and then (the next map row, another tile, another sprite).
    struct Stream { uint32_t at, left; };
    Stream st[3] = {{0x00000, 0}, {0x04000, 0}, {0x10000, 0}};
    auto next_addr = [&](int k) {
        Stream& s = st[k];
        if (s.left == 0) {
            if (k == 0) { s.at = (uint32_t(rand()) % 64) * 256; s.left = 160; }                 // a map row
            else if (k == 1) { s.at = 0x04000 + (uint32_t(rand()) % 512) * 32 + (rand() % 8) * 4; s.left = 4; }  // a tile row
            else { s.at = 0x10000 + (uint32_t(rand()) % 64) * 512 + (rand() % 16) * 32; s.left = 32; }  // a sprite row
        }
        --s.left;
        return (s.at++) % (1u << 17);
    };
    int turn = 0;
    struct Want { uint8_t v; uint64_t at; bool known; uint32_t addr; };
    std::deque<Want> want;
    long vreads = 0, vwrites = 0, vbad = 0, xreads = 0, xwrites = 0, xbad = 0;
    uint64_t lat_sum = 0, lat_max = 0, busy_clocks = 0, answered_busy = 0;
    bool xbusy = false; uint32_t xaddr = 0; bool xwe = false; uint8_t xdata = 0;

    for (int n = 0; n < 400000; ++n) {
        // the banked RAM: now and then an access, held until its ack
        if (!xbusy && rand() % 40 == 0) {
            xbusy = true; xaddr = uint32_t(rand()) % (1u << 21); xwe = !xknown[xaddr] || rand() % 2;
            xdata = uint8_t(rand());
            t.xm_req = 1; t.xm_we = xwe; t.xm_addr = xaddr; t.xm_wdata = xdata;
        }
        // the video side: busy stretches (a request every clock) and quiet ones
        const bool busy = (n / 3000) % 3 != 2;
        const bool ask = busy || rand() % 8 == 0;
        const uint32_t va = ask ? next_addr(turn) : 0;
        if (ask) turn = (turn + 1) % 3;
        const bool vwe = rand() % 5 == 0;
        const uint8_t vd = uint8_t(rand());
        t.vm_req = ask; t.vm_we = vwe; t.vm_addr = va; t.vm_wdata = vd;
        t.eval();
        const bool taken = ask && t.vm_ready;
        tick();
        if (busy) ++busy_clocks;
        if (taken) {
            if (vwe) { vref[va] = vd; vknown[va] = true; ++vwrites; }
            else want.push_back({vref[va], clocks, vknown[va], va});
        }
        if (t.vm_rvalid) {
            if (busy) ++answered_busy;
            if (want.empty()) { if (++vbad <= 5) std::printf("    an answer nobody asked for\n"); }
            else {
                const Want w = want.front(); want.pop_front(); ++vreads;
                const uint64_t lat = clocks - w.at; lat_sum += lat; if (lat > lat_max) lat_max = lat;
                if (w.known && t.vm_rdata != w.v && ++vbad <= 5)
                    std::printf("    video $%05X: got $%02X, expected $%02X\n", w.addr, t.vm_rdata, w.v);
            }
        }
        if (xbusy && t.xm_ack) {
            if (xwe) { xref[xaddr] = xdata; xknown[xaddr] = true; ++xwrites; }
            else { ++xreads; if (xknown[xaddr] && t.xm_rdata != xref[xaddr] && ++xbad <= 5)
                std::printf("    banked $%06X: got $%02X, expected $%02X\n", xaddr, t.xm_rdata, xref[xaddr]); }
            xbusy = false; t.xm_req = 0;
        }
    }
    t.vm_req = 0;
    for (int i = 0; i < 200 && !want.empty(); ++i) {
        tick();
        if (t.vm_rvalid) { want.pop_front(); ++vreads; }
    }
    std::printf("  %llu clocks (%.1f ms at 25.2 MHz)\n", (unsigned long long)clocks, clocks / 25200.0);
    std::printf("  video: %ld reads, %ld writes; banked RAM: %ld reads, %ld writes\n", vreads, vwrites, xreads, xwrites);
    std::printf("  when busy: %.2f video answers per clock; an answer takes %.1f clocks on average, %llu at most\n",
                double(answered_busy) / double(busy_clocks), double(lat_sum) / double(vreads ? vreads : 1),
                (unsigned long long)lat_max);
    std::printf("  the chip saw %u READs, %u WRITEs, %u REFRESHes\n", t.n_reads, t.n_writes, t.n_refreshes);
    Check(want.empty(), "every video read is answered");
    Check(vbad == 0, "video: every byte is the one written last, in the order asked");
    Check(xbad == 0, "banked RAM: every byte reads back as written, alongside the video traffic");
    Check(t.errors == 0, "the simulated W9825G6KH saw no broken datasheet rule");
    Check(t.n_refreshes >= (clocks * 2 / 380.0) * 0.97, "refreshes keep coming (one per 380 controller clocks)");
    std::printf(g_failures ? "FAIL (%d)\n" : "PASS\n", g_failures);
    return g_failures ? 1 : 0;
}
