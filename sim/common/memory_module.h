// ============================================================================
// Mirage 64 — the memory module, simulated at its plug (sim/common/memory_module.h)
// ============================================================================
// The banked RAM (2 MB) lives outside the computer, on a memory module: on the
// Primer 25K, the SDRAM module. In the lab bench this is the module: it watches
// the xm_* pins (rtl/mem/xmem.v) and answers like a real one, a few clocks later
// (`latency`), so the CPU's waiting is exercised exactly as on the board.
//
//   xm_req held -> after `latency` clocks: the access, and xm_ack for one clock
// ============================================================================
#pragma once

#include <cstdint>
#include <vector>

struct MemoryModule {
    static constexpr uint32_t kBytes = 1u << 21;     // 2 MB: banks 0..255 of 8 KB
    std::vector<uint8_t> mem = std::vector<uint8_t>(kBytes, 0);
    int latency = 3;          // clocks from the request to the answer (SDRAM at 25 MHz: ~3-5)
    uint64_t accesses = 0;

    // One clock, after the rising edge. Returns xm_ack for the next edge; a read's
    // byte goes into rdata.
    bool Clock(bool req, bool we, uint32_t addr, uint8_t wdata, uint8_t& rdata) {
        if (ack_) {                                  // (the ack is one clock long; then
            ack_ = false;                            //  xmem has dropped its request)
            return false;
        }
        if (!req) return false;
        if (wait_ < 0) wait_ = latency > 0 ? latency - 1 : 0;   // a new request
        if (wait_ > 0) {
            --wait_;
            return false;
        }
        uint8_t& cell = mem[addr & (kBytes - 1)];
        if (we) cell = wdata;
        else rdata = cell;
        ++accesses;
        wait_ = -1;
        ack_ = true;
        return true;
    }

  private:
    int wait_ = -1;           // clocks left for the access under way (-1: none)
    bool ack_ = false;
};
