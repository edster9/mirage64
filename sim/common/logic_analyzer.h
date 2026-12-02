// ============================================================================
// Mirage 64 — in-app logic analyzer (sim/common/logic_analyzer.h)
// ============================================================================
// A real logic analyzer clips onto signals and records their values on every
// clock into a memory, so you can look back at what happened. This one records
// a fixed set of interesting signals on EVERY master clock into a ring buffer
// (the oldest samples get overwritten), so after a breakpoint you can scroll
// back and see the clocks that led up to it ("pre-trigger" in analyzer terms).
//
// 1,048,576 samples x 8 bytes = 8 MB  ->  the last ~2.5 video frames.
// ============================================================================
#pragma once

#include <cstdint>
#include <vector>

// One sample = the state of the probed signals right after one rising edge.
struct LaSample {
    uint16_t addr;       // CPU address bus
    uint8_t din;         // CPU data in (read bus)
    uint8_t dout;        // CPU data out (write bus)
    uint8_t state;       // CPU core micro-state (12 = DECODE)
    uint8_t flags;       // bit flags, see below
    uint16_t rgb;        // VGA color: 0x0RGB, 4 bits each
};
static_assert(sizeof(LaSample) == 8, "keep samples small");

enum LaFlag : uint8_t {
    LA_CE = 1 << 0,      // cpu_ce: the CPU moves on the next edge
    LA_WE = 1 << 1,      // cpu_we: this CPU cycle is a write
    LA_HSYNC = 1 << 2,   // vga_hsync pin
    LA_VSYNC = 1 << 3,   // vga_vsync pin
    LA_RESET = 1 << 4,   // reset input
    LA_LED = 1 << 5,     // heartbeat LED
    LA_UART_TX = 1 << 6, // uart_tx pin (Mirage 64 -> PC)
    LA_UART_RX = 1 << 7, // uart_rx pin (PC -> Mirage 64)
};

class LogicAnalyzer {
public:
    static constexpr size_t kCapacity = size_t(1) << 20;

    LogicAnalyzer() : buf_(kCapacity) {}

    bool enabled = true;

    inline void Record(const LaSample& s) {
        buf_[head_] = s;
        head_ = (head_ + 1) & (kCapacity - 1);
        ++count_;
    }

    // How many samples are stored (up to kCapacity).
    size_t Size() const { return count_ < kCapacity ? size_t(count_) : kCapacity; }
    uint64_t TotalRecorded() const { return count_; }
    // age 0 = newest sample, age 1 = one clock earlier, ...
    const LaSample& Ago(size_t age) const { return buf_[(head_ - 1 - age) & (kCapacity - 1)]; }
    void Clear() { head_ = 0; count_ = 0; }

private:
    std::vector<LaSample> buf_;
    size_t head_ = 0;
    uint64_t count_ = 0;
};
