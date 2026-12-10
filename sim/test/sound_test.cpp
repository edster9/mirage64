// ============================================================================
// Mirage 64 — the sound chip, the timer, ROMs off (sim/test/sound_test.cpp)
// ============================================================================
// `make test-sound`. BASIC programs the sound chip through the serial port, the
// way a user would (POKE 54272+...), and the test listens at the audio pins:
// 48,000 samples per simulated second, exactly what the FPGA will send to HDMI.
// It measures pitch, waveform shapes, envelope timing against the real SID's
// tables, the filter, the volume register, and checks the C64-style timer and
// the BANK register (ROMs off).
// ============================================================================
#include <algorithm>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <string>
#include <vector>

#include "fat32.h"
#include "machine.h"

// make test runs the quick version; make test-full (TEST_FULL=1) all of it
static const bool kFull = std::getenv("TEST_FULL") != nullptr;
static int g_failures = 0;
static void Check(bool ok, const std::string& what) {
    std::printf("  %s  %s\n", ok ? "ok  " : "FAIL", what.c_str());
    if (!ok) ++g_failures;
}
static std::string Fmt(const char* f, double a, double b = 0) {
    char buf[160];
    std::snprintf(buf, sizeof buf, f, a, b);
    return buf;
}

static constexpr uint64_t kMs = 25'175;       // master clocks per millisecond

static std::vector<uint8_t> ReadFile(const char* path) {
    std::vector<uint8_t> d;
    if (FILE* f = std::fopen(path, "rb")) {
        int c;
        while ((c = std::fgetc(f)) != EOF) d.push_back(uint8_t(c));
        std::fclose(f);
    }
    return d;
}

// An address from an ld65 label file ("al 001343 .bar"); -1 if missing.
static int Label(const char* path, const char* name) {
    FILE* f = std::fopen(path, "r");
    if (!f) return -1;
    char line[200];
    int found = -1;
    const std::string want = std::string(".") + name;
    while (std::fgets(line, sizeof line, f)) {
        unsigned addr = 0;
        char sym[160];
        if (std::sscanf(line, "al %x %159s", &addr, sym) == 2 && want == sym) found = int(addr);
    }
    std::fclose(f);
    return found;
}

// Type a line of BASIC; wait for READY.
static std::string Type(Machine& m, const std::string& line) {
    m.Serial().Send(line + "\r");
    std::string heard;
    for (int ms = 0; ms < 5000; ms += 2) {
        m.Run(kMs * 2);
        heard += m.Serial().TakeReceived();
        if (heard.find("READY.") != std::string::npos && !m.Serial().Queued()) break;
    }
    return heard;
}

// Run for `ms` and return the samples that came out of the audio pins.
static std::vector<int16_t> Listen(Machine& m, int ms) {
    std::vector<int16_t> all, part;
    m.TakeAudio(part);                         // (forget the old ones)
    for (int i = 0; i < ms; ++i) {
        m.Run(kMs);
        m.TakeAudio(part);
        all.insert(all.end(), part.begin(), part.end());
    }
    return all;
}

// Frequency from upward zero crossings (interpolated between samples).
static double Frequency(const std::vector<int16_t>& s) {
    double mean = 0;
    for (int16_t v : s) mean += v;
    mean /= double(s.size());
    double first = -1, last = -1;
    int n = 0;
    bool armed = false;
    const double hyst = 200;
    for (size_t i = 1; i < s.size(); ++i) {
        const double a = s[i - 1] - mean, b = s[i] - mean;
        if (a < -hyst) armed = true;
        if (armed && a < 0 && b >= 0) {
            const double t = double(i - 1) + (-a) / (b - a);
            if (first < 0) first = t;
            last = t;
            ++n;
            armed = false;
        }
    }
    return n > 1 ? double(Machine::kAudioRate) * (n - 1) / (last - first) : 0.0;
}

static double Rms(const std::vector<int16_t>& s) {
    double mean = 0, sq = 0;
    for (int16_t v : s) mean += v;
    mean /= double(s.size());
    for (int16_t v : s) sq += (v - mean) * (v - mean);
    return std::sqrt(sq / double(s.size()));
}

static double FractionAboveMean(const std::vector<int16_t>& s) {
    double mean = 0;
    for (int16_t v : s) mean += v;
    mean /= double(s.size());
    size_t n = 0;
    for (int16_t v : s) n += v > mean;
    return double(n) / double(s.size());
}

int main(int argc, char** argv) {
    // --part N: only one of the machines (make test runs them side by side):
    // 1 the chips, 2 SIDPLAY + DEMO.SID, 3 SIDPLAY + DEMO_IRQ.SID, 4 SIDPLAY + DIGI.SID; none: all
    int part = 0;
    for (int i = 1; i + 1 < argc; ++i) if (std::string(argv[i]) == "--part") part = std::atoi(argv[i + 1]);
    if (part == 0 || part == 1) {
    Machine m(argc, argv);
    m.Reset();
    m.RunUntilReady();                  // (until BASIC says READY.)
    m.Serial().TakeReceived();

    std::printf("Sound chip ($D400 = 54272)\n");
    std::vector<int16_t> s = Listen(m, 50);
    Check(s.size() > 2350 && s.size() < 2450, Fmt("48,000 samples per second (%.0f in 50 ms)", double(s.size())));
    Check(Rms(s) < 2, "silent at power-on");

    // Voice 1: 440 Hz (FREQ 7493 = $1D45), sawtooth, full volume, attack 0, sustain 15.
    // (BASIC lines hold ~70 characters: two lines.)
    Type(m, "POKE 54296,15:POKE 54277,0:POKE 54278,240");
    Type(m, "POKE 54272,69:POKE 54273,29:POKE 54276,33");
    Listen(m, 30);
    s = Listen(m, 250);
    double f = Frequency(s);
    Check(std::fabs(f - 440.0) < 0.3, Fmt("FREQ 7493, sawtooth: %.2f Hz (an A: 440)", f));
    Check(Rms(s) > 3000, Fmt("  loud enough: RMS %.0f", Rms(s)));
    Type(m, "POKE 54273,58");                                // FREQ $3A45 = 14917: 876 Hz
    Listen(m, 10);
    f = Frequency(Listen(m, 150));
    Check(std::fabs(f - 14917 * 985248.0 / 16777216.0) < 0.5, Fmt("FREQ 14917: %.2f Hz (expected %.2f)", f, 14917 * 985248.0 / 16777216.0));
    Type(m, "POKE 54273,29:POKE 54276,17");                  // triangle
    Listen(m, 10);
    s = Listen(m, 150);
    Check(std::fabs(Frequency(s) - 440.0) < 0.3 && std::fabs(FractionAboveMean(s) - 0.5) < 0.03,
          Fmt("triangle: %.2f Hz, symmetric (%.2f above the middle)", Frequency(s), FractionAboveMean(s)));
    Type(m, "POKE 54274,0:POKE 54275,4:POKE 54276,65");      // pulse, width $400 = 25%
    Listen(m, 10);
    s = Listen(m, 150);
    double duty = FractionAboveMean(s);
    Check(std::fabs(duty - 0.75) < 0.03 || std::fabs(duty - 0.25) < 0.03, Fmt("pulse, width $400: %.0f%% / %.0f%% (25%%)", duty * 100, 100 - duty * 100));
    Type(m, "POKE 54273,200:POKE 54276,129");                // noise (FREQ high: a wide hiss)
    Listen(m, 10);
    s = Listen(m, 150);
    const double noise_rms = Rms(s);
    Check(noise_rms > 3000 && Frequency(s) > 5000, Fmt("noise: RMS %.0f, %.0f crossings/s", noise_rms, Frequency(s)));

    std::printf("Filter\n");
    Type(m, "POKE 54295,1:POKE 54293,0:POKE 54294,8:POKE 54296,31");   // voice 1 -> low-pass, cutoff 64
    Listen(m, 20);
    const double lp_low = Rms(Listen(m, 100));
    Type(m, "POKE 54294,255");                                          // cutoff 2047
    Listen(m, 20);
    const double lp_high = Rms(Listen(m, 100));
    Check(lp_low < noise_rms * 0.25 && lp_high > lp_low * 3,
          Fmt("noise through the low-pass: cutoff 64 -> RMS %.0f, cutoff 2047 -> %.0f", lp_low, lp_high));
    Type(m, "POKE 54296,79:POKE 54294,8");                              // high-pass, low cutoff
    Listen(m, 20);
    const double hp = Rms(Listen(m, 100));
    Check(hp > lp_low * 3, Fmt("... through the high-pass at cutoff 64: RMS %.0f", hp));
    Type(m, "POKE 54295,0:POKE 54296,15:POKE 54276,0");                 // filter off, voice off

    std::printf("Envelopes (voice 3, read back at ENV3 = 54300)\n");
    // Time from the moment the level starts to move until it reaches `target`, in 0.1 ms.
    auto envelope_time = [&](const std::string& line, int from, int target) {
        m.Serial().Send(line + "\r");
        int start = -1;
        for (int t = 0; t < 40000; ++t) {
            m.Run(kMs / 10);
            const int level = m.Peek(0xD41C);
            if (start < 0 && level != from) start = t;
            if (start >= 0 && level == target) return t - start;
        }
        return -1;
    };
    Type(m, "POKE 54291,128:POKE 54292,246:POKE 54286,0:POKE 54287,20");   // A 8, D 0, S 15, R 6
    // Attack 8: a step every 392 SID clocks. From the first step to 255: 254 x 392 = 99,568 clocks = 101.06 ms.
    const int attack = envelope_time("POKE 54290,17", 0, 255);
    Check(std::abs(attack - 1011) <= 2, Fmt("attack 8: 1 -> 255 in %.1f ms (the SID: 254 x 392 clocks = 101.06)", attack / 10.0));
    Type(m, "");
    // Release 6: 267 clocks per step, the steps 2-30 times further apart at low levels: ~205 ms.
    const int release = envelope_time("POKE 54290,16", 255, 0);
    Check(std::abs(release - 2050) < 30, Fmt("release 6: 255 -> 0 in %.1f ms (the SID: ~205; datasheet: 204)", release / 10.0));
    Type(m, "");
    m.Run(kMs * 50);
    Check(m.Peek(0xD41C) == 0, "  and stays at 0");
    Type(m, "POKE 54291,0:POKE 54292,160:POKE 54290,17");               // attack 0, sustain 10
    m.Run(kMs * 100);
    Check(m.Peek(0xD41C) == 0xAA, Fmt("decay 0 to sustain 10: level %.0f (170 = $AA)", m.Peek(0xD41C)));
    Type(m, "POKE 54290,16");

    std::printf("Volume and samples\n");
    Type(m, "POKE 54296,0");
    Listen(m, 150);                                                      // (the click of switching off fades)
    Check(Rms(Listen(m, 50)) < 2, "volume 0: silence");
    // The 6581's DC offset: flipping the volume makes a click (that's how C64 tunes play drums).
    m.Serial().Send("FOR I=1 TO 200:POKE 54296,15:POKE 54296,0:NEXT\r");
    const std::vector<int16_t> d6581 = Listen(m, 150);
    Type(m, "");
    Type(m, "POKE 54301,1");                                             // 8580
    m.Serial().Send("FOR I=1 TO 200:POKE 54296,15:POKE 54296,0:NEXT\r");
    const std::vector<int16_t> d8580 = Listen(m, 150);
    Type(m, "");
    Type(m, "POKE 54301,0");
    Check(Rms(d6581) > 1000 && Rms(d8580) < Rms(d6581) / 8,
          Fmt("volume clicks: 6581 RMS %.0f, 8580 RMS %.0f (much quieter, like the real chips)", Rms(d6581), Rms(d8580)));

    std::printf("The C64 clock\n");
    Type(m, "POKE 54296,15:POKE 54277,0:POKE 54278,240:POKE 54788,128");
    Type(m, "POKE 54272,69:POKE 54273,29:POKE 54276,33");
    Listen(m, 20);
    f = Frequency(Listen(m, 200));
    Check(std::fabs(f - 7493 * 1022727.0 / 16777216.0) < 0.3, Fmt("NTSC (BANK bit 7): FREQ 7493 = %.2f Hz (expected %.2f)", f, 7493 * 1022727.0 / 16777216.0));
    Type(m, "POKE 54788,0:POKE 54276,32");

    std::printf("Timer ($DC00 = 56320)\n");
    // One-shot, latch 9852: runs out after 9853 C64 clocks = 10.0 ms.
    Type(m, "POKE 56324,124:POKE 56325,38");
    m.Serial().Send("POKE 56334,9\r");                     // START + ONE-SHOT
    int run_out = -1, started = -1;
    for (int t = 0; t < 3000; ++t) {
        m.Run(kMs / 10);
        if (started < 0 && (m.Peek(0xDC0E) & 1)) started = t;
        if (started >= 0 && (m.Peek(0xDC0D) & 1)) { run_out = t - started; break; }
    }
    Type(m, "");
    Check(run_out >= 98 && run_out <= 102, Fmt("one-shot, latch 9852: ran out after %.1f ms (10.0)", run_out / 10.0));
    std::string out = Type(m, "PRINT PEEK(56333);PEEK(56333);PEEK(56334)");
    Check(out.find(" 1  0  8") != std::string::npos, "ICR reads 1, then 0 (reading clears it); one-shot stopped (CRA=8)");
    // Continuous, latch 19704 (50 Hz): in 1 ms the counter moves 985 C64 clocks.
    Type(m, "POKE 56324,248:POKE 56325,76:POKE 56334,17");
    const int c0 = m.Peek(0xDC04) | m.Peek(0xDC05) << 8;
    m.Run(kMs);
    const int c1 = m.Peek(0xDC04) | m.Peek(0xDC05) << 8;
    const int moved = (c0 - c1 + 19705) % 19705;
    Check(std::abs(moved - 985) <= 1, Fmt("continuous: the counter moves %.0f per ms (985.2: the C64 clock)", moved));

    std::printf("ROMs off (BANK = 54788)\n");
    // Machine code (BASIC itself lives in the BASIC ROM: it can't switch that off under its own feet):
    //   LDA #1 / STA $D604 / LDA $A000 / STA $C100 / LDA #0 / STA $D604 / LDA $A000 / STA $C101 / RTS
    const uint8_t code[] = {0xA9, 0x01, 0x8D, 0x04, 0xD6, 0xAD, 0x00, 0xA0, 0x8D, 0x00, 0xC1, 0xA9, 0x00,
                            0x8D, 0x04, 0xD6, 0xAD, 0x00, 0xA0, 0x8D, 0x01, 0xC1, 0x60};
    for (size_t i = 0; i < sizeof code; ++i) m.Poke(uint16_t(0xC000 + i), code[i]);
    Type(m, "POKE 40960,123:SYS 49152");
    Check(m.Peek(0xC100) == 123 && m.Peek(0xC101) == m.Root()->system_top__DOT__basic_rom__DOT__mem[0],
          Fmt("$A000 with BASIC off: %.0f (the RAM under it); on again: the ROM's %.0f", m.Peek(0xC100), m.Peek(0xC101)));

    // ---- Banked RAM (Phase 11): RAMBANK $D605, the window $A000-$BFFF --------------------
    std::printf("Banked RAM (RAMBANK $D605, window $A000-$BFFF)\n");
    Type(m, "POKE 54789,0:POKE 40960,77");                  // bank 0: the main RAM under the ROM
    Type(m, "FOR B=1 TO 255:POKE 54789,B:POKE 40960,B:POKE 49151,255-B:NEXT:POKE 54789,0");
    {
        bool all = true;
        const auto& mem = m.Xmem().mem;                     // (the memory module, at the xm_* pins)
        for (uint32_t b = 1; b < 256; ++b)
            if (mem[b << 13] != b || mem[(b << 13) | 0x1FFF] != 255 - b) all = false;
        Check(all && m.Root()->system_top__DOT__ram__DOT__mem[0xA000] == 77,
              "255 banks written from BASIC (with the ROM on: writes go to the bank); bank 0 = main RAM");
    }
    //   BASIC off, RAMBANK 5: read $A000 and $BFFF; RAMBANK 0: $A000; BASIC on, RAMBANK 0
    const uint8_t bank_code[] = {0xA9, 0x01, 0x8D, 0x04, 0xD6, 0xA9, 0x05, 0x8D, 0x05, 0xD6, 0xAD, 0x00, 0xA0,
                                 0x8D, 0x00, 0xC1, 0xAD, 0xFF, 0xBF, 0x8D, 0x01, 0xC1, 0xA9, 0x00, 0x8D, 0x05,
                                 0xD6, 0xAD, 0x00, 0xA0, 0x8D, 0x02, 0xC1, 0xA9, 0x00, 0x8D, 0x04, 0xD6, 0x60};
    for (size_t i = 0; i < sizeof bank_code; ++i) m.Poke(uint16_t(0xC000 + i), bank_code[i]);
    Type(m, "SYS 49152");
    Check(m.Peek(0xC100) == 5 && m.Peek(0xC101) == 250 && m.Peek(0xC102) == 77,
          Fmt("the CPU reads bank 5 through the window: $A000 = %.0f, $BFFF = %.0f; bank 0: 77", m.Peek(0xC100), m.Peek(0xC101)));

    }   // (part 1)

    // ---- SIDPLAY with the demo tune, from an SD card -------------------------------------
    // Twice: demo.sid (a PLAY routine, called 50 times a second), and demo_irq.sid, the same
    // tune the way many C64 tunes are made: no PLAY; INIT starts the timer and installs an
    // interrupt handler at $0314 that ends with JMP $EA31. SIDPLAY then acts as the interrupt.
    const std::string image = "build/test/sound_card" + std::to_string(part) + ".img";   // (one each: side by side)
    {
        std::string err;
        if (!CreateCardImage(image, 64, &err)) Check(false, "make a card: " + err);
        FileDevice dev;
        dev.Open(image);
        Fat32 fs(dev);
        fs.Mount();
        fs.WriteFile("/SIDPLAY.PRG", ReadFile("build/apps/sidplay.prg"));
        fs.MakeDir("/MUSIC");
        fs.WriteFile("/MUSIC/DEMO.SID", ReadFile("build/music/demo.sid"));
        fs.WriteFile("/MUSIC/DEMO_IRQ.SID", ReadFile("build/music/demo_irq.sid"));
        fs.WriteFile("/MUSIC/DIGI.SID", ReadFile("build/music/digi.sid"));
    }
    // The menu lists /MUSIC in the directory's order: DEMO.SID first, DEMO_IRQ.SID second.
    struct Tune { const char* file; const char* lbl; const char* title; int part; int down; };
    // Part 4 (Day 9): DIGI.SID, 4-bit samples through timer 2's NMI (no "bar": the pitch is measured)
    for (const Tune& tune : {Tune{"MUSIC/DEMO", "build/music/demo.lbl", "First Light", 2, 0},
                             Tune{"MUSIC/DEMO_IRQ", "build/music/demo_irq.lbl", "First Light (interrupt)", 3, 1},
                             Tune{"MUSIC/DIGI", nullptr, "Sampled Sound", 4, 2}}) {
        if (part != 0 && part != tune.part) continue;
        std::printf("SIDPLAY + %s.SID\n", tune.file);
        char a0[] = "sound_test", a1[] = "--sd";
        std::vector<char> path(image.begin(), image.end());
        path.push_back(0);
        char* av[] = {a0, a1, path.data(), nullptr};
        Machine p(3, av);
        p.Reset();
        p.RunUntilReady();                  // (until BASIC says READY.)
        p.Serial().TakeReceived();
        const uint16_t cinv = uint16_t(p.Peek(0x0314) | p.Peek(0x0315) << 8);   // the kernel's handler
        p.Serial().Send("RUN \"SIDPLAY\"\r");
        // The menu: its list on the serial port too ("A First Light", "B First Light (interrupt)")
        auto menu = [&](std::string& said) {
            for (int t = 0; t < 3000 && said.find("B First Light (interrupt)\r\n") == std::string::npos; ++t) {
                p.Run(kMs);
                said += p.Serial().TakeReceived();
            }
            const bool ok = said.find("A First Light\r\nB First Light (interrupt)\r\n") != std::string::npos;
            if (!ok) std::printf("  (it said: %s)\n", said.substr(0, 300).c_str());
            return ok;
        };
        std::string said;
        Check(menu(said), "RUN \"SIDPLAY\": the menu lists /MUSIC's two tunes by title");
        for (int i = 0; i < tune.down; ++i) {           // the down arrow, then Enter
            p.Serial().Send("\x1F");
            p.Run(20 * kMs);
        }
        p.Serial().Send("\r");
        const uint16_t nminv = uint16_t(p.Peek(0x0318) | p.Peek(0x0319) << 8);   // (the kernel's)
        if (!tune.lbl) {
            // Sampled sound: 16 samples a wave, 8,010 a second (latch 122) = a 500.6 Hz tone,
            // made by NMIs writing the volume register. Count its zero crossings for 1 s.
            for (int t = 0; t < 5000 && said.find("  SONG ") == std::string::npos; ++t) {
                p.Run(kMs);
                said += p.Serial().TakeReceived();
            }
            std::vector<int16_t> sound, part;
            p.Run(200 * kMs);                              // (settle: the output stage's high-pass)
            p.TakeAudio(part);
            for (int t = 0; t < 1000; ++t) {
                p.Run(kMs);
                p.TakeAudio(part);
                sound.insert(sound.end(), part.begin(), part.end());
            }
            double mean = 0;
            for (int16_t v : sound) mean += v;
            mean /= double(sound.size() ? sound.size() : 1);
            int crossings = 0;
            for (size_t i = 1; i < sound.size(); ++i) crossings += (sound[i - 1] < mean) != (sound[i] < mean);
            Check(said.find(tune.title) != std::string::npos && said.find("AT $1000-$1") != std::string::npos,
                  std::string("chosen in the menu, ") + tune.file + ": title, loaded at $1000");
            Check(std::abs(crossings / 2 - 500) <= 5, Fmt("NMIs from timer 2 write samples to the volume: a %.0f Hz tone (500.6)", crossings / 2));
            Check(Rms(sound) > 500, Fmt("... loud enough to hear: RMS %.0f (the 6581's DC offset)", Rms(sound)));
        } else {
        // The tune's sequencer counts bars in its variable "bar" (from the label file).
        const int bar_addr = Label(tune.lbl, "bar");
        int changes[4] = {-1, -1, -1, -1}, n = 0, last = -1;
        std::vector<int16_t> sound, part;
        const int bars = kFull ? 4 : 2;            // (quick: one whole bar, between two changes)
        for (int t = 0; t < 7000 && n < bars; ++t) {
            p.Run(kMs);
            said += p.Serial().TakeReceived();
            p.TakeAudio(part);
            sound.insert(sound.end(), part.begin(), part.end());
            const int bar = p.Peek(uint16_t(bar_addr));
            if (said.find("  SONG ") != std::string::npos && bar != last) {   // (after INIT: the player says SONG)
                if (last >= 0) changes[n++] = t;
                last = bar;
            }
        }
        Check(bar_addr > 0 && said.find(tune.title) != std::string::npos && said.find("AT $1000-$1") != std::string::npos,
              std::string("chosen in the menu, ") + tune.file + ": title, author, loaded at $1000");
        // A bar = 16 steps x 6 calls of PLAY = 96 beats; at 50.12 per second (PAL frames: 19656 C64 clocks) = 1915 ms.
        const int bar_ms = kFull ? (n >= 3 ? (changes[2] - changes[0]) / 2 : -1) : (n >= 2 ? changes[1] - changes[0] : -1);
        Check(std::abs(bar_ms - 1915) <= 3, Fmt("50 beats a second: a bar lasts %.0f ms (96 calls = 1915)", bar_ms));
        Check(Rms(sound) > 1500, Fmt("it makes sound: RMS %.0f", Rms(sound)));
        }
        p.Serial().Send("Q");                         // Q: back to the menu (loaded again), the tune still chosen ...
        said.clear();
        const bool back = menu(said);                 // (first: the message below reads the menu's state)
        Check(back && p.Peek(0x07) == tune.down && p.Peek(0xD418) == 0,
              Fmt("Q: silence, back to the menu, on the same tune (%.0f)", p.Peek(0x07)));
        p.Serial().Send("Q");                         // ... and Q again: BASIC
        said.clear();
        for (int t = 0; t < 3000 && said.find("READY.") == std::string::npos; ++t) {
            p.Run(kMs);
            said += p.Serial().TakeReceived();
        }
        const uint16_t cinv_after = uint16_t(p.Peek(0x0314) | p.Peek(0x0315) << 8);
        const uint16_t nminv_after = uint16_t(p.Peek(0x0318) | p.Peek(0x0319) << 8);
        Check(said.find("READY.") != std::string::npos && p.Peek(0xD418) == 0 && cinv_after == cinv &&
                  nminv_after == nminv && !p.Root()->system_top__DOT__timer__DOT__mask &&
                  !p.Root()->system_top__DOT__cia2__DOT__mask && p.Peek(0xD00C) == 3,
              "Q in the menu: back to BASIC; the interrupt vectors, the timers' interrupts, the blinking cursor as before");
    }

    std::printf(g_failures ? "FAIL (%d)\n" : "PASS\n", g_failures);
    return g_failures ? 1 : 0;
}
