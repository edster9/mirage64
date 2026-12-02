// ============================================================================
// Mirage 64 — serial port + monitor test (sim/test/serial_test.cpp)
// ============================================================================
// `make test-serial`. Runs the real hardware with the real ROM and checks,
// only through the pins (plus read-only debug probes):
//
//   1. the monitor: a scripted session gives exactly the expected answers
//   2. the receive FIFO: bytes the CPU doesn't read pile up, in order, up to
//      256; beyond that they're dropped and OVERRUN is set
//   3. the debugger can look at the UART registers without taking a byte
//   4. baud-rate tolerance: how far off can the PC's baud rate be?
// ============================================================================
#include <cstdio>
#include <string>

#include "machine.h"

static int g_failures = 0;

static void Check(bool ok, const char* what) {
    std::printf("  %s  %s\n", ok ? "ok  " : "FAIL", what);
    if (!ok) ++g_failures;
}

// Run until the Mirage 64 has sent nothing for `quiet_ms` of hardware time
// (or `max_ms` passed). Returns what it sent, with CRs removed.
static std::string RunUntilQuiet(Machine& m, double quiet_ms = 20, double max_ms = 3000) {
    std::string out;
    const uint64_t slice = 25'175, quiet = uint64_t(quiet_ms * 25'175), max = uint64_t(max_ms * 25'175);
    uint64_t silent = 0, total = 0;
    while (total < max && (silent < quiet || m.Serial().Queued() > 0)) {
        m.Run(slice);
        total += slice;
        const std::string got = m.Serial().TakeReceived();
        silent = got.empty() ? silent + slice : 0;
        for (char ch : got) if (ch != '\r') out += ch;
    }
    return out;
}

// Type a line and return the 6502's whole answer (its echo included).
static std::string Type(Machine& m, const std::string& line) {
    m.Serial().Send(line + "\r");
    return RunUntilQuiet(m);
}

static void TestMonitor(int argc, char** argv) {
    std::printf("Monitor session:\n");
    Machine m(argc, argv);
    m.Reset();
    const std::string banner = RunUntilQuiet(m);
    Check(banner == "\nMIRAGE 64 MONITOR\n? = HELP\n*", "boot banner and prompt");

    struct Step { const char* type; const char* expect; };
    const Step steps[] = {
        {"e000", "E000\nE000: 78\n*"},                                  // lowercase accepted
        {"E000.E007", "E000.E007\nE000: 78 D8 A2 FF 9A A9 00 8D\n*"},
        {"0300: A9 41 20 E3 FF 60", "0300: A9 41 20 E3 FF 60\n0300: 00\n*"},  // shows the old byte
        {"0300.0305", "0300.0305\n0300: A9 41 20 E3 FF 60\n*"},
        {"0300R", "0300R\n0300: A9\nA\n*"},                             // runs, RTS comes back
        {"D600: 5A", "D600: 5A\nD600: 00\n*"},                          // LEDs ...
        {"12345", "12345\n2345: 00\n*"},                                // only the last 4 digits count
        {"G", "G\n?\n*"},                                               // unknown command
    };
    for (const Step& st : steps) {
        const std::string got = Type(m, st.type);
        char what[96];
        std::snprintf(what, sizeof what, "%-26s", st.type);
        Check(got == st.expect, what);
        if (got != st.expect) std::printf("        expected [%s]\n        got      [%s]\n", st.expect, got.c_str());
    }
    Check(m.Leds() == 0x5A, "D600: 5A lit the LEDs (memory-mapped I/O)");

    // Editing keys: "E00", BS, BS, "0", DEL, "1" -> "E1"; then ESC cancels a line.
    const std::string edited = Type(m, "E00\x08\x08" "0\x7F" "1");
    Check(edited.find("00E1: 00") != std::string::npos, "backspace and delete edit the line");
    m.Serial().Send("0300\x1B");
    Check(RunUntilQuiet(m) == "0300\\\n*", "escape cancels the line");
}

static void TestFifo(int argc, char** argv) {
    std::printf("Receive FIFO and OVERRUN:\n");
    Machine m(argc, argv);
    m.Reset();
    RunUntilQuiet(m);
    // A program that never reads the UART: JMP to itself.
    Type(m, "0300: 4C 00 03");
    m.Serial().Send("0300R\r");
    RunUntilQuiet(m);
    UartView u = ReadUart(m);
    Check(u.rx_waiting == 0 && !(u.status & 0x80), "busy CPU, nothing sent yet: RX FIFO empty, RX_READY=0");

    std::string burst;
    for (int i = 0; i < 300; ++i) burst += char('A' + i % 26);
    m.Serial().Send(burst);
    RunUntilQuiet(m, 5);
    u = ReadUart(m);
    char what[96];
    std::snprintf(what, sizeof what, "300 bytes sent, CPU not reading: 256 kept (have %d)", u.rx_waiting);
    Check(u.rx_waiting == 256, what);
    Check((u.status & 0x80) != 0, "RX_READY = 1");
    Check((u.status & 0x10) != 0, "OVERRUN = 1 (44 bytes were dropped)");
    Check(u.rx_front == 'A', "the oldest byte is first in line");

    // The debugger may look as often as it likes: nothing is taken.
    for (int i = 0; i < 10; ++i) (void)m.Peek(0xD100);
    Check(ReadUart(m).rx_waiting == 256 && m.Peek(0xD100) == 'A', "debugger Peek($D100) doesn't remove bytes");
    Check(m.Serial().framing_errors == 0, "no framing errors");
}

static void TestBaudTolerance(int argc, char** argv) {
    std::printf("Baud-rate tolerance (the PC end set to the wrong speed):\n");
    std::printf("  PC baud   off by   what came back\n");
    for (double pct : {-8.0, -5.0, -3.0, -2.0, 0.0, 2.0, 3.0, 5.0, 8.0}) {
        Machine m(argc, argv);
        m.Serial().SetBaud(kClockHz, kSerialBaud * (1 + pct / 100));
        m.Reset();
        RunUntilQuiet(m);                       // (the banner may already be garbled)
        const std::string got = Type(m, "E000");
        const bool ok = got.find("E000: 78") != std::string::npos;
        std::string shown;
        for (char ch : got) shown += (ch >= 0x20 && ch < 0x7F) ? ch : '.';
        std::printf("  %6.0f   %+4.0f%%    %-6s [%s]  framing errors %llu\n", m.Serial().Baud(), pct,
                    ok ? "OK" : "bad", shown.substr(0, 30).c_str(), (unsigned long long)m.Serial().framing_errors);
        if (pct >= -2 && pct <= 2) Check(ok, "within 2% must work");
    }
}

int main(int argc, char** argv) {
    TestMonitor(argc, argv);
    TestFifo(argc, argv);
    TestBaudTolerance(argc, argv);
    std::printf(g_failures ? "FAIL (%d)\n" : "PASS\n", g_failures);
    return g_failures ? 1 : 0;
}
