// ============================================================================
// Mirage 64 — serial console in your Linux terminal (sim/native/term_mode.cpp)
// ============================================================================
//   ./build/native/mirage64 --term            interactive: type to the 6502
//   ./build/native/mirage64 --term < script   scripted: one line at a time
//   ./build/native/mirage64 --serve           no window, no keyboard: just the
//                                             Mirage 64 for m64 (Mirage Link) until
//                                             Ctrl+C; its serial output is printed
//   ... --fast                                 don't hold the clock to real time
//   ... --sd CARD.img                          with an SD card
//   ... --link-port N / --no-link              Mirage Link's TCP port (default 6464)
//   ... --min-seconds S                        scripted: run at least S seconds (machine time)
//
// No window: your terminal window becomes the Mirage 64's serial terminal,
// exactly as if you'd run `screen /dev/ttyUSB0 115200` with the real board on
// a USB-serial cable. Keys go through the virtual adapter into the uart_rx pin;
// whatever the 6502 sends out of uart_tx appears here.
//
// Interactive mode switches the terminal to "raw-ish" mode: keys are passed on
// as you press them (not after Enter) and are NOT echoed locally — the 6502
// echoes them, like every serial console. Ctrl+C quits.
//
// Interactive and --serve: m64 can connect (Mirage Link, see link_server.h);
// while it's connected, the 6502's output goes to m64, not here.
//
// Scripted mode (stdin is a file or pipe) types the script one line at a time,
// waiting until the 6502 has been quiet for a moment before the next line —
// like a person who waits for the prompt. Typing faster than the 6502 reads
// would overflow its 256-byte receive FIFO during long listings. It waits for
// the computer's first output before typing (BASIC needs ~0.4 s to start), and
// exits once the script is done and the 6502 has gone quiet.
// ============================================================================
#ifdef _WIN32
// (Windows build: no POSIX terminal control. Use the lab bench's Serial terminal.)
#include <cstdio>
int RunTerminal(int, char**, bool, bool) {
    std::fprintf(stderr, "--term isn't available in the Windows build: use the lab bench's Serial terminal\n");
    return 1;
}
#else
#include <poll.h>
#include <termios.h>
#include <unistd.h>

#include <chrono>
#include <csignal>
#include <cstdio>
#include <cstdlib>
#include <string>
#include <thread>
#include <vector>

#include "link_server.h"
#include "machine.h"

static volatile std::sig_atomic_t g_stop = 0;
static void OnSigint(int) { g_stop = 1; }

int RunTerminal(int argc, char** argv, bool fast, bool serve) {
    Machine m(argc, argv);
    m.Reset();
    // --min-seconds S (scripted): keep running at least S seconds of machine time,
    // for programs that go quiet for a while between reports (SPIN3D: one a test).
    double min_seconds = 0;
    for (int i = 1; i + 1 < argc; ++i)
        if (std::string(argv[i]) == "--min-seconds") min_seconds = std::atof(argv[i + 1]);

    const bool tty_in = !serve && isatty(STDIN_FILENO), tty_out = isatty(STDOUT_FILENO);

    // Mirage Link (interactive and --serve): m64 reaches the virtual adapter over TCP.
    LinkServer link;
    if (tty_in || serve) {
        int port = LinkServer::kDefaultPort;
        for (int i = 1; i < argc; ++i) {
            const std::string a = argv[i];
            if (a == "--no-link") port = 0;
            else if (a == "--link-port" && i + 1 < argc) port = std::atoi(argv[++i]);
        }
        std::string err;
        if (port > 0 && !link.Listen(port, &err)) std::fprintf(stderr, "[Mirage Link off: %s]\r\n", err.c_str());
        else if (serve && port > 0) std::fprintf(stderr, "[Mirage 64 running. Mirage Link: localhost:%d. Ctrl+C quits.]\n", port);
    }
    termios saved{};
    if (tty_in) {
        tcgetattr(STDIN_FILENO, &saved);
        termios raw = saved;
        raw.c_lflag &= tcflag_t(~(ICANON | ECHO));   // per key, no local echo (Ctrl+C still quits)
        tcsetattr(STDIN_FILENO, TCSANOW, &raw);
        std::fprintf(stderr, "[Mirage 64 serial console, %.0f baud 8N1. Ctrl+C quits.]\r\n", kSerialBaud);
    }
    std::signal(SIGINT, OnSigint);
    std::signal(SIGTERM, OnSigint);

    // Scripted mode: read the whole script now, then type it line by line.
    std::vector<std::string> script;
    size_t next_line = 0;
    if (!tty_in) {
        std::string all, line;
        char buf[4096];
        for (ssize_t n; (n = read(STDIN_FILENO, buf, sizeof buf)) > 0;) all.append(buf, size_t(n));
        for (char ch : all) {
            if (ch == '\n') { script.push_back(line + '\r'); line.clear(); }
            else if (ch != '\r') line += ch;
        }
        if (!line.empty()) script.push_back(line + '\r');
    }

    constexpr uint64_t kSlice = 25'175 * 2;                  // 2 ms of hardware time per step
    const uint64_t kLineQuiet = uint64_t(kClockHz * 0.02);   // scripted: 20 ms of silence = ready
    const uint64_t kDoneQuiet = uint64_t(kClockHz * 0.5);    // scripted: 0.5 s of silence = done
    const uint64_t kBootWait = uint64_t(kClockHz * 5);       // scripted: wait up to 5 s for the first output
    uint64_t quiet = 0;                                       // clocks since the 6502 last sent anything
    bool heard = false;                                       // has it said anything yet? (booted)
    auto t0 = std::chrono::steady_clock::now();
    const uint64_t c0 = m.Cycles();

    while (!g_stop) {
        // 1. Keyboard (or script, or m64) -> the virtual adapter -> uart_rx pin
        link.Poll(m.Serial(), uint32_t(kClockHz * 0.010));
        if (serve) {
            // (nothing typed here)
        } else if (tty_in) {
            pollfd p{STDIN_FILENO, POLLIN, 0};
            if (poll(&p, 1, 0) > 0) {
                char buf[256];
                const ssize_t n = read(STDIN_FILENO, buf, sizeof buf);
                if (n <= 0) break;
                std::string keys(buf, size_t(n));
                for (char& ch : keys) if (ch == '\n') ch = '\r';   // Enter -> CR, what terminals send
                m.Serial().Send(keys);
            }
        } else if (m.Serial().Queued() == 0 && quiet >= (heard ? kLineQuiet : kBootWait)) {
            if (next_line == script.size()) {
                if (quiet >= kDoneQuiet && double(m.Cycles() - c0) / kClockHz >= min_seconds)
                    break;                                   // script done, 6502 quiet: finished
            } else {
                m.Serial().Send(script[next_line++]);
                quiet = 0;
            }
        }

        // 2. Run the hardware
        m.Run(kSlice);

        // 3. uart_tx pin -> the adapter -> m64 if it's connected, else this terminal
        std::string out = m.Serial().TakeReceived();
        if (link.Deliver(out)) out.clear();
        if (out.empty()) {
            quiet += kSlice;
        } else {
            quiet = 0;
            // Booted = it has printed real text. (BASIC sends a blank line the moment
            // it starts, THEN tests the memory silently for ~0.4 s.)
            for (char ch : out) if (ch > ' ') heard = true;
            if (!tty_out) {                                  // into a file: plain Unix line ends
                std::string clean;
                for (char ch : out) if (ch != '\r') clean += ch;
                out.swap(clean);
            }
            std::fwrite(out.data(), 1, out.size(), stdout);
            std::fflush(stdout);
        }

        // 4. Hold to real time (a real 6502 can't print faster than real time either)
        if (!fast) {
            const double sim_s = double(m.Cycles() - c0) / kClockHz;
            const double wall_s = std::chrono::duration<double>(std::chrono::steady_clock::now() - t0).count();
            if (sim_s > wall_s) std::this_thread::sleep_for(std::chrono::duration<double>(sim_s - wall_s));
        }
    }

    if (tty_in) tcsetattr(STDIN_FILENO, TCSANOW, &saved);
    std::fputs("\n", stdout);
    if (m.Serial().framing_errors)
        std::fprintf(stderr, "(%llu framing errors)\n", (unsigned long long)m.Serial().framing_errors);
    return 0;
}
#endif  // _WIN32
