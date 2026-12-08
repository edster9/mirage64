// ============================================================================
// Mirage 64 — the board's computer with its memory module, simulated whole
// (sim/test/board_sys_test.cpp)
// ============================================================================
// `make test-board-sys`. The Primer 25K build keeps the video memory and the
// banked RAM on the SDRAM module (VRAM_EXTERNAL, boards/primer25k/sdram16.v).
// This runs exactly that, with the simulated Winbond chip, at both clocks: it
// boots BASIC, then types over the serial port (the line editor reads each line
// back from the screen: from video memory, in the SDRAM) and checks the answers.
// ============================================================================
#include <cstdio>
#include <string>

#include "Vboard_sys_tb.h"

static int g_failures = 0;
static void Check(bool ok, const std::string& what) {
    std::printf("  %s  %s\n", ok ? "ok  " : "FAIL", what.c_str());
    if (!ok) ++g_failures;
}

static const int kBit = 219;                       // clocks per serial bit (115,200 baud)

int main() {
    Vboard_sys_tb t;
    uint64_t clocks = 0;
    std::string out;
    // serial out: a tiny receiver
    int rx_state = -1, rx_count = 0, rx_bit = 0; uint8_t rx_byte = 0; int last_tx = 1;
    // serial in: bits to send, one per kBit clocks
    std::string tx_bits; size_t tx_pos = 0; int tx_count = 0;
    t.uart_rx = 1;
    auto tick = [&] {
        t.clk = 1; t.clk2 = 1; t.eval();
        t.clk2 = 0; t.eval();
        t.clk = 0; t.clk2 = 1; t.eval();
        t.clk2 = 0; t.eval();
        ++clocks;
        const int tx = t.uart_tx;
        if (rx_state < 0) { if (last_tx && !tx) { rx_state = 0; rx_count = kBit / 2; } }
        else if (--rx_count == 0) {
            rx_count = kBit;
            if (rx_state == 0) { rx_bit = 0; rx_byte = 0; rx_state = 1; }
            else if (rx_bit < 8) { rx_byte |= uint8_t(tx << rx_bit); if (++rx_bit == 8) rx_state = 2; }
            else { out += char(rx_byte); rx_state = -1; }
        }
        last_tx = tx;
        if (tx_pos < tx_bits.size()) {
            t.uart_rx = tx_bits[tx_pos] == '1';
            if (++tx_count == kBit) { tx_count = 0; ++tx_pos; }
        } else t.uart_rx = 1;
    };
    auto send = [&](const std::string& s) {
        for (unsigned char c : s) {
            tx_bits += '0';
            for (int i = 0; i < 8; ++i) tx_bits += ((c >> i) & 1) ? '1' : '0';
            tx_bits += "11";
        }
    };
    auto run_until = [&](const std::string& what, uint64_t max) {
        const size_t from = out.size();
        for (uint64_t i = 0; i < max; ++i) {
            tick();
            if (out.find(what, from) != std::string::npos) return true;
        }
        return false;
    };

    t.reset = 1;
    for (int i = 0; i < 20; ++i) tick();
    t.reset = 0;
    std::printf("Board build, simulated whole (video memory + banked RAM on the SDRAM):\n");
    const bool booted = run_until("READY.", 40000000);
    Check(booted, "BASIC boots (the banner and READY. over serial)");
    for (int i = 0; i < 200000; ++i) tick();
    send("PRINT 6*7\r");
    const bool answered = run_until(" 42", 20000000);
    Check(answered, "PRINT 6*7 answers 42 (the line read back from the screen, in video memory)");
    std::string tail = out.size() > 200 ? out.substr(out.size() - 200) : out;
    for (char& c : tail) if (c == '\r') c = ' ';
    std::printf("    serial: ...%s\n", tail.c_str());
    std::printf("  %llu clocks; the chip saw %u READs, %u WRITEs, %u REFRESHes\n",
                (unsigned long long)clocks, t.n_reads, t.n_writes, t.n_refreshes);
    Check(t.errors == 0, "the simulated W9825G6KH saw no broken datasheet rule");
    std::printf(g_failures ? "FAIL (%d)\n" : "PASS\n", g_failures);
    return g_failures ? 1 : 0;
}
