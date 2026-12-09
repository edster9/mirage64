// ============================================================================
// Mirage 64 — serial console, BASIC and monitor test (sim/test/serial_test.cpp)
// ============================================================================
// `make test-serial`. Runs the real hardware with the real ROMs and checks,
// only through the pins (plus read-only debug probes):
//
//   1. BASIC: boots, computes, stores and runs programs, Ctrl-C stops a
//      program, GET and INPUT read keys, errors, SYS to the monitor and back
//   2. the monitor: a scripted session gives exactly the expected answers
//   3. the receive FIFO: bytes the CPU doesn't read pile up, in order, up to
//      256; beyond that they're dropped and OVERRUN is set
//   4. the debugger can look at the UART registers without taking a byte
//   5. baud-rate tolerance: how far off can the PC's baud rate be?
// ============================================================================
#include <cstdio>
#include <cstdlib>
#include <string>
#include <vector>

#include "machine.h"

static int g_failures = 0;

// make test runs the quick version; make test-full (TEST_FULL=1) all of it
static const bool kFull = std::getenv("TEST_FULL") != nullptr;
static void Check(bool ok, const char* what) {
    std::printf("  %s  %s\n", ok ? "ok  " : "FAIL", what);
    if (!ok) ++g_failures;
}

// Compare a whole answer, and show both on a mismatch.
static void Expect(const std::string& got, const std::string& expect, const char* what) {
    Check(got == expect, what);
    if (got != expect) std::printf("        expected [%s]\n        got      [%s]\n", expect.c_str(), got.c_str());
}

static void ExpectHas(const std::string& got, const std::string& part, const char* what) {
    const bool ok = got.find(part) != std::string::npos;
    Check(ok, what);
    if (!ok) std::printf("        missing  [%s]\n        in       [%s]\n", part.c_str(), got.c_str());
}

// Run until the Mirage 64 has sent nothing for `quiet_ms` of hardware time
// (or `max_ms` passed). Returns what it sent, with CRs removed.
// `wait_first`: don't count silence before the first byte (BASIC's cold start
// is silent for ~0.4 s while it measures the memory).
static std::string RunUntilQuiet(Machine& m, double quiet_ms = 20, double max_ms = 3000, bool wait_first = false) {
    std::string out;
    const uint64_t slice = 25'175, quiet = uint64_t(quiet_ms * 25'175), max = uint64_t(max_ms * 25'175);
    uint64_t silent = 0, total = 0;
    bool heard = !wait_first;
    while (total < max && (silent < quiet || !heard || m.Serial().Queued() > 0)) {
        m.Run(slice);
        total += slice;
        const std::string got = m.Serial().TakeReceived();
        if (!got.empty()) heard = true;
        silent = got.empty() ? silent + slice : 0;
        for (char ch : got) if (ch != '\r') out += ch;
    }
    return out;
}

// Power on and wait for BASIC's READY. (it prints a blank line, then measures
// the memory silently for ~0.4 s, then the banner).
static std::string Boot(Machine& m) {
    m.Reset();
    std::string out;
    for (int i = 0; i < 100 && out.find("READY.\n") == std::string::npos; ++i) out += RunUntilQuiet(m, 20, 100);
    return out;
}

// Type a line and return the 6502's whole answer (its echo included).
static std::string Type(Machine& m, const std::string& line) {
    m.Serial().Send(line + "\r");
    return RunUntilQuiet(m);
}

static void TestBasic(int argc, char** argv) {
    std::printf("BASIC:\n");
    Machine m(argc, argv);
    Expect(Boot(m), "\nMIRAGE 64 BASIC V1.0\nCOPYRIGHT 1977 BY MICROSOFT CO.\n 38655 BYTES FREE\n\nREADY.\n",
           "boot banner: 38655 bytes free ($0400-$9AFF, measured; the DOS has $9B00-$9FFF)");

    Expect(Type(m, "PRINT 2+3*4, SQR(2), 1/3"), "PRINT 2+3*4, SQR(2), 1/3\n 14            1.41421356    .333333333 \n\nREADY.\n",
           "arithmetic with 9-digit floating point (commas: 14-column zones)");
    Expect(Type(m, "PRINT \"AB\";TAB(10);\"X\""), "PRINT \"AB\";TAB(10);\"X\"\nAB        X\n\nREADY.\n",
           "TAB() (needs CONFIG_NULL: it resets BASIC's column counter at each line end)");
    Expect(Type(m, "print \"Lower\"; len(\"abc\")"), "PRINT \"Lower\"; LEN(\"abc\")\nLower 3 \n\nREADY.\n",
           "lowercase: uppercased, except inside quotes");
    // The machine says who built it and its clock (sysctl $D603 ID, $D606 BUILD, $D607 CLOCK):
    // the simulator: ID $64 = 100, BUILD 0, CLOCK 252 (25.175 MHz in units of 100 kHz)
    // (three PEEKs take BASIC longer than Type's 20 ms of quiet at the power-on speed)
    m.Serial().Send("PRINT PEEK(54787);PEEK(54790);PEEK(54791)\r");
    Expect(RunUntilQuiet(m, 200), "PRINT PEEK(54787);PEEK(54790);PEEK(54791)\n 100  0  252 \n\nREADY.\n",
           "ID, BUILD and CLOCK registers");

    Type(m, "10 FOR I=1 TO 3");
    Type(m, "20 PRINT I;I*I");
    Type(m, "30 NEXT");
    Expect(Type(m, "LIST"), "LIST\n\n 10 FOR I=1 TO 3\n 20 PRINT I;I*I\n 30 NEXT\nREADY.\n", "LIST");
    Expect(Type(m, "RUN"), "RUN\n 1  1 \n 2  4 \n 3  9 \n\nREADY.\n", "RUN");

    Expect(Type(m, "PRINT 1/0"), "PRINT 1/0\n\n?DIVISION BY ZERO ERROR\nREADY.\n", "error message");
    Expect(Type(m, "GOTO 99"), "GOTO 99\n\n?UNDEF'D STATEMENT ERROR\nREADY.\n", "error message");
    ExpectHas(Type(m, "A$=\"AB\"+\"CD\":PRINT A$;FRE(0)"), "ABCD-", "strings, FRE() (negative above 32767, like a C64)");

    // Ctrl-C stops a running program, which shows the line it was on.
    Type(m, "NEW");
    Type(m, "10 GOTO 10");
    m.Serial().Send("RUN\r");
    RunUntilQuiet(m, 50);
    const uint16_t curlin = uint16_t(m.Peek(0x89) | m.Peek(0x8A) << 8);   // CURLIN: the line BASIC is on
    char what[96];
    std::snprintf(what, sizeof what, "RUN: the loop is running (BASIC is on line %u)", curlin);
    Check(curlin == 10, what);
    m.Serial().Send("\x03");
    // (Two spaces after IN: " IN " + the number's sign position. Authentic 1977 Microsoft.)
    Expect(RunUntilQuiet(m), "\nBREAK IN  10\nREADY.\n", "Ctrl-C: BREAK IN 10");
    Check(!(ReadUart(m).status & 0x08), "INTR flag cleared");
    Expect(Type(m, ""), "\n", "the Ctrl-C byte itself is ignored by the line editor");

    // GET doesn't wait: the program spins until a key arrives. Ctrl-C checks
    // must not eat that key (they use the UART's INTR flag, not the FIFO).
    Type(m, "NEW");
    Type(m, "10 GET K$:IF K$=\"\" GOTO 10");
    Type(m, "20 PRINT \"GOT \";K$");
    m.Serial().Send("RUN\r");
    RunUntilQuiet(m, 50);
    m.Serial().Send("Q");
    ExpectHas(RunUntilQuiet(m), "GOT Q", "GET receives a key while the program runs");

    Type(m, "NEW");
    Type(m, "10 INPUT \"NAME\";N$:PRINT \"HI \";N$");
    m.Serial().Send("RUN\r");
    RunUntilQuiet(m);
    ExpectHas(Type(m, "ada"), "HI ADA", "INPUT reads a line");

    // To the monitor and back; the program survives.
    Type(m, "NEW");
    Type(m, "10 PRINT \"STILL HERE\"");
    ExpectHas(Type(m, "SYS 65522"), "MIRAGE 64 MONITOR", "SYS 65522 enters the monitor");
    ExpectHas(Type(m, "A003R"), "READY.", "A003R returns to BASIC");
    ExpectHas(Type(m, "RUN"), "STILL HERE", "the program was kept");
    ExpectHas(Type(m, "SAVE \"X\""), "?NO CARD ERROR", "SAVE with no SD card in the socket: ?NO CARD ERROR");
}

// Paste a 50-line program at full speed. BASIC needs longer to store a line
// than the next one takes to arrive; only flow control (RTS/CTS) saves it.
static void TestPaste(int argc, char** argv) {
    std::printf("Pasting a program (2.4 KB at full speed):\n");
    for (bool flow : {true, false}) {
        Machine m(argc, argv);
        m.Serial().flow_control = flow;
        Boot(m);
        std::string prog;
        for (int i = 1; i <= 50; ++i)
            prog += std::to_string(i * 10) + " PRINT \"LINE NUMBER " + std::to_string(i) + " OF THE PASTED PROGRAM\"\r";
        m.Serial().Send(prog);
        RunUntilQuiet(m, 50, 5000);
        const bool overrun = ReadUart(m).status & 0x10;
        const std::string out = Type(m, "RUN");
        int lines = 0;
        for (size_t p = 0; (p = out.find("OF THE PASTED", p)) != std::string::npos; ++p) ++lines;
        char what[120];
        if (flow) {
            std::snprintf(what, sizeof what, "with RTS/CTS flow control: all 50 lines arrive (RUN printed %d), no overrun "
                          "(adapter paused %.0f ms)", lines, m.Serial().flow_pauses / kClockHz * 1000);
            Check(lines == 50 && !overrun, what);
        } else {
            std::snprintf(what, sizeof what, "without flow control: OVERRUN, the program is damaged (RUN printed %d of 50)",
                          lines);
            Check(overrun && lines < 50, what);
        }
    }
}

static void TestMonitor(int argc, char** argv) {
    std::printf("Monitor session:\n");
    Machine m(argc, argv);
    Boot(m);
    Expect(Type(m, "SYS 65522"), "SYS 65522\n\nMIRAGE 64 MONITOR\n? = HELP   A003R = BACK TO BASIC\n*",
           "SYS 65522: monitor banner and prompt");

    // ROM contents change with every build: build the expected text from the ROM itself.
    char vec[64];
    std::snprintf(vec, sizeof vec, "fffa.ffff\nFFFA: %02X %02X %02X %02X %02X %02X\n*", m.Peek(0xFFFA), m.Peek(0xFFFB),
                  m.Peek(0xFFFC), m.Peek(0xFFFD), m.Peek(0xFFFE), m.Peek(0xFFFF));
    std::string vec_up = vec;
    for (size_t i = 0; i < 9; ++i) vec_up[i] = char(std::toupper(vec_up[i]));   // the echo is uppercased

    struct Step { const char* type; std::string expect; };
    const Step steps[] = {
        {"fffa.ffff", vec_up},                                          // lowercase accepted; the CPU vectors
        {"FFE3", "FFE3\nFFE3: 4C\n*"},                                  // jump table: JMP
        {"0300: A9 41 20 E3 FF 60", "0300: A9 41 20 E3 FF 60\n0300: 00\n*"},  // shows the old byte
        {"0300.0305", "0300.0305\n0300: A9 41 20 E3 FF 60\n*"},
        {"0300R", "0300R\n0300: A9\nA\n*"},                             // runs, RTS comes back
        {"D600: 5A", "D600: 5A\nD600: 00\n*"},                          // LEDs ...
        {"12345", "12345\n2345: AA\n*"},   // only the last 4 digits count; $AA = left by BASIC's memory test
        {"G", "G\n?\n*"},                                               // unknown command
    };
    for (const Step& st : steps) {
        char what[96];
        std::snprintf(what, sizeof what, "%-26s", st.type);
        Expect(Type(m, st.type), st.expect, what);
    }
    Check(m.Leds() == 0x5A, "D600: 5A lit the LEDs (memory-mapped I/O)");

    // Editing keys: "E00", BS, BS, "0", DEL, "1" -> "E1"; then ESC cancels a line.
    ExpectHas(Type(m, "E00\x08\x08" "0\x7F" "1"), "00E1: ", "backspace and delete edit the line");
    m.Serial().Send("0300\x1B");
    Expect(RunUntilQuiet(m), "0300\\\n*", "escape cancels the line");
}

static void TestFifo(int argc, char** argv) {
    std::printf("Receive FIFO and OVERRUN:\n");
    Machine m(argc, argv);
    Boot(m);
    Type(m, "SYS 65522");
    // A program that never reads the UART: JMP to itself.
    Type(m, "0300: 4C 00 03");
    m.Serial().Send("0300R\r");
    RunUntilQuiet(m);
    UartView u = ReadUart(m);
    Check(u.rx_waiting == 0 && !(u.status & 0x80), "busy CPU, nothing sent yet: RX FIFO empty, RX_READY=0");

    std::string burst;
    for (int i = 0; i < 300; ++i) burst += char('A' + i % 26);
    m.Serial().Send(burst);
    RunUntilQuiet(m, 5, 200);
    u = ReadUart(m);
    char what[96];
    std::snprintf(what, sizeof what, "flow control: the PC pauses at 192 bytes waiting (have %d, %zu held back)",
                  u.rx_waiting, m.Serial().Queued());
    Check(u.rx_waiting == 192 && m.Serial().Paused() && !(u.status & 0x10), what);

    // Now a PC that ignores flow control: the FIFO fills up and bytes are lost.
    m.Serial().flow_control = false;
    RunUntilQuiet(m, 5);
    u = ReadUart(m);
    std::snprintf(what, sizeof what, "without flow control: 256 kept (have %d)", u.rx_waiting);
    Check(u.rx_waiting == 256, what);
    Check((u.status & 0x80) != 0, "RX_READY = 1");
    Check((u.status & 0x10) != 0, "OVERRUN = 1 (44 bytes were dropped)");
    Check(u.rx_front == 'A', "the oldest byte is first in line");

    // The debugger may look as often as it likes: nothing is taken.
    for (int i = 0; i < 10; ++i) (void)m.Peek(0xD100);
    Check(ReadUart(m).rx_waiting == 256 && m.Peek(0xD100) == 'A', "debugger Peek($D100) doesn't remove bytes");

    // Ctrl-C gets through even when the FIFO is full.
    m.Serial().Send("\x03");
    RunUntilQuiet(m, 5);
    Check((ReadUart(m).status & 0x08) != 0, "INTR = 1 after Ctrl-C, even with a full FIFO");
    Check(m.Serial().framing_errors == 0, "no framing errors");
}

static void TestBaudTolerance(int argc, char** argv) {
    std::printf("Baud-rate tolerance (the PC end set to the wrong speed):\n");
    std::printf("  PC baud   off by   what came back\n");
    // (quick: the rates that must work, and 5% off; make test-full also shows 3% and where it fails: 8%)
    const std::vector<double> pcts = kFull ? std::vector<double>{-8.0, -5.0, -3.0, -2.0, 0.0, 2.0, 3.0, 5.0, 8.0}
                                           : std::vector<double>{-5.0, -2.0, 0.0, 2.0, 5.0};
    for (double pct : pcts) {
        Machine m(argc, argv);
        m.Serial().SetBaud(kClockHz, kSerialBaud * (1 + pct / 100));
        Boot(m);                                // (the banner may already be garbled)
        const std::string got = Type(m, "PRINT 6*7");
        const bool ok = got.find("PRINT 6*7\n 42") != std::string::npos;
        std::string shown;
        for (char ch : got) shown += (ch >= 0x20 && ch < 0x7F) ? ch : '.';
        std::printf("  %6.0f   %+4.0f%%    %-6s [%s]  framing errors %llu\n", m.Serial().Baud(), pct,
                    ok ? "OK" : "bad", shown.substr(0, 26).c_str(), (unsigned long long)m.Serial().framing_errors);
        if (pct >= -2 && pct <= 2) Check(ok, "within 2% must work");
    }
}

int main(int argc, char** argv) {
    // --part N: one section only (make test runs them side by side): 1 BASIC, 2 pasting,
    // 3 the monitor, 4 the FIFO, 5 baud-rate tolerance; none: all of them
    int part = 0;
    for (int i = 1; i + 1 < argc; ++i) if (std::string(argv[i]) == "--part") part = std::atoi(argv[i + 1]);
    if (part == 0 || part == 1) TestBasic(argc, argv);
    if (part == 0 || part == 2) TestPaste(argc, argv);
    if (part == 0 || part == 3) TestMonitor(argc, argv);
    if (part == 0 || part == 4) TestFifo(argc, argv);
    if (part == 0 || part == 5) TestBaudTolerance(argc, argv);
    std::printf(g_failures ? "FAIL (%d)\n" : "PASS\n", g_failures);
    return g_failures ? 1 : 0;
}
