// ============================================================================
// Mirage 64 — interrupts (sim/test/irq_test.cpp)
// ============================================================================
// `make test-irq`. Checks, at the pins and probes, clock by clock:
//
//   - the video chip requests a RASTER interrupt exactly when the line before
//     the chosen one ends (beam x = 640), and VSYNC when line 479 ends
//   - the CPU answers: it enters the kernel's handler (via $FFFE) a few cycles
//     later; the power-on handler acknowledges, so the line goes quiet again
//   - the timer's interrupt; a handler of our own through CINV ($0314); BRK
//     through CBINV ($0316); BASIC goes on working throughout
//   - BARS.PRG: raster bars with clean edges at 25.2 MHz, ragged ones at
//     12.6 MHz (the interrupt's latency, made visible), and off again
// ============================================================================
#include <algorithm>
#include <cstdio>
#include <cstdlib>
#include <set>
#include <string>
#include <vector>

#include "fat32.h"
#include "machine.h"

static int g_failures = 0;
static void Check(bool ok, const std::string& what) {
    std::printf("  %s  %s\n", ok ? "ok  " : "FAIL", what.c_str());
    if (!ok) ++g_failures;
}
static std::string Fmt(const char* f, long a = 0, long b = 0, long c = 0) {
    char buf[200];
    std::snprintf(buf, sizeof buf, f, a, b, c);
    return buf;
}

static constexpr uint64_t kMs = 25'175;       // master clocks per millisecond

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

static std::vector<uint8_t> ReadFile(const char* path) {
    std::vector<uint8_t> d;
    if (FILE* f = std::fopen(path, "rb")) {
        int c;
        while ((c = std::fgetc(f)) != EOF) d.push_back(uint8_t(c));
        std::fclose(f);
    }
    return d;
}

static int Label(const char* path, const char* name) {   // "al 00F275 .irq"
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

struct Probe {
    Machine& m;
    bool Irq() const { return m.Root()->system_top__DOT__cpu_irq; }
    unsigned X() const { return m.Root()->system_top__DOT__video__DOT__timing__DOT__x; }
    unsigned Y() const { return m.Root()->system_top__DOT__video__DOT__timing__DOT__y; }
    unsigned Pc() const { return m.Cpu().ab; }   // (the address bus: the opcode fetch)
};

// Run clock by clock for `clocks`; where does the IRQ line rise, and how many CPU
// cycles later does the CPU fetch from `handler`?
struct Rise { int x = -1, y = -1, latency = -1, count = 0, entries = 0; };
static Rise Watch(Machine& m, uint64_t clocks, unsigned handler) {
    Probe p{m};
    Rise r;
    bool was = p.Irq(), in_handler = false;
    int cycles_since = -1;
    for (uint64_t i = 0; i < clocks; ++i) {
        m.Run(1);
        const bool now = p.Irq();
        if (now && !was) {
            if (r.count++ == 0) { r.x = int(p.X()); r.y = int(p.Y()); cycles_since = 0; }
        }
        was = now;
        if (m.Root()->system_top__DOT__cpu_ce) {
            if (cycles_since >= 0) ++cycles_since;
            const bool at = p.Pc() == handler;
            if (at && !in_handler) {
                ++r.entries;
                if (r.latency < 0 && cycles_since >= 0) r.latency = cycles_since;
            }
            in_handler = at;
        }
    }
    return r;
}

int main(int argc, char** argv) {
    const int irq_entry = Label("build/sw/rom.lbl", "irq");
    Check(irq_entry > 0, Fmt("the kernel's interrupt entry: $%04lX (build/sw/rom.lbl)", irq_entry));

    // ---- The SD card: BARS.PRG -------------------------------------------------
    const std::string image = "build/test/irq_card.img";
    {
        std::string err;
        if (!CreateCardImage(image, 64, &err)) Check(false, "make a card: " + err);
        FileDevice dev;
        dev.Open(image);
        Fat32 fs(dev);
        fs.Mount();
        fs.WriteFile("/BARS.PRG", ReadFile("build/examples/bars.prg"));
        fs.WriteFile("/HILLS.PRG", ReadFile("build/examples/hills.prg"));
        fs.WriteFile("/BALLS.PRG", ReadFile("build/examples/balls.prg"));
    }
    std::vector<char> path(image.begin(), image.end());
    path.push_back(0);
    char a1[] = "--sd";
    std::vector<char*> av(argv, argv + argc);
    av.push_back(a1);
    av.push_back(path.data());
    av.push_back(nullptr);
    Machine m(int(av.size()) - 1, av.data());
    m.Reset();
    m.RunUntilReady();                  // (until BASIC says READY.)
    m.Serial().TakeReceived();
    const unsigned cinv0 = m.Peek(0x0314) | m.Peek(0x0315) << 8;

    // ---- 1. The video chip's interrupts, at the pins ----------------------------
    std::printf("Video interrupts (VIC-II registers: $D012 raster line, $D019 ISR, $D01A IEN)\n");
    Type(m, "POKE 53266,100:POKE 53265,0:POKE 53274,1");   // raster line 100, RASTER on
    Rise r = Watch(m, kClocksPerFrame * 10, unsigned(irq_entry));
    // (x 641: the flag is a register, set by the clock edge at x = 640, so it shows one clock later.)
    Check(r.y == 99 && r.x == 641, Fmt("RASTER 100: requested when line 99's picture ends (x %ld, y %ld)", r.x, r.y));
    Check(r.latency >= 7 && r.latency <= 16,
          Fmt("the CPU enters the handler %ld cycles later (finish the instruction + 7)", r.latency));
    Check(r.count == 10 && r.entries == 10, Fmt("once per picture: %ld requests, %ld handler entries in 10 frames", r.count, r.entries));
    Check(m.Root()->system_top__DOT__video__DOT__isr == 0 && !m.Root()->system_top__DOT__cpu_irq,
          "the power-on handler acknowledged it: the line is quiet (no endless interrupts)");

    Type(m, "POKE 53266,44:POKE 53265,128");               // line 300 = 256 + 44: bit 8 in $D011 bit 7
    r = Watch(m, kClocksPerFrame, unsigned(irq_entry));
    Check(r.y == 299 && r.x == 641, Fmt("RASTER 300 (bit 8 in $D011): line %ld, x %ld", r.y, r.x));

    Type(m, "POKE 53274,8");                                // VSYNC only
    r = Watch(m, kClocksPerFrame * 3, unsigned(irq_entry));
    Check(r.y == 479 && r.x == 641 && r.count == 3, Fmt("VSYNC: when line 479 ends (y %ld, x %ld), %ld in 3 frames", r.y, r.x, r.count));
    Type(m, "POKE 53274,0");

    // ---- 2. The timer's interrupt -----------------------------------------------
    std::printf("Timer interrupt ($DC0D bit 7 = 1: mask on)\n");
    Type(m, "POKE 56324,124:POKE 56325,38:POKE 56333,129:POKE 56334,17");   // 9852+1 ticks = 10 ms
    r = Watch(m, kMs * 100, unsigned(irq_entry));
    Check(r.entries >= 9 && r.entries <= 11, Fmt("latch 9852: %ld interrupts in 100 ms (10)", r.entries));
    const std::string heard = Type(m, "PRINT 6*7");
    Check(heard.find("42") != std::string::npos, "BASIC works on while they come (PRINT 6*7: 42)");
    Type(m, "POKE 56334,0:POKE 56333,1");                   // stop, mask off
    r = Watch(m, kMs * 30, unsigned(irq_entry));
    Check(r.entries == 0, "mask off: no more");

    // ---- 3. Handlers of our own: CINV and CBINV ---------------------------------
    std::printf("Our own handlers\n");
    // $C000: BRK, (a byte BRK skips), RTS                 -> SYS 49152
    // $C010: INC $C020 / JMP IRQ_RETURN                    (CBINV: BRK)
    // $C030: INC $C040 / LDA #1 / STA $D019 / JMP IRQ_RETURN (CINV: count RASTER interrupts)
    const uint8_t code[] = {0x00, 0xEA, 0x60};
    const uint8_t brk_h[] = {0xEE, 0x20, 0xC0, 0x4C, 0xB0, 0xFF};
    const uint8_t irq_h[] = {0xEE, 0x40, 0xC0, 0xA9, 0x01, 0x8D, 0x19, 0xD0, 0x4C, 0xB0, 0xFF};
    for (size_t i = 0; i < sizeof code; ++i) m.Poke(uint16_t(0xC000 + i), code[i]);
    for (size_t i = 0; i < sizeof brk_h; ++i) m.Poke(uint16_t(0xC010 + i), brk_h[i]);
    for (size_t i = 0; i < sizeof irq_h; ++i) m.Poke(uint16_t(0xC030 + i), irq_h[i]);
    m.Poke(0xC020, 0);
    m.Poke(0xC040, 0);
    Type(m, "POKE 790,16:POKE 791,192:SYS 49152");
    Check(m.Peek(0xC020) == 1, "BRK -> $FFFE -> the kernel sees B set -> CBINV -> our handler, and back");
    Type(m, "POKE 788,48:POKE 789,192:POKE 53266,200:POKE 53265,0:POKE 53274,1");
    m.Run(kMs * 1000);
    const int counted = m.Peek(0xC040);
    Check(counted >= 59 && counted <= 61, Fmt("CINV -> our handler: %ld RASTER interrupts in 1 s (60)", counted));
    // C64 handlers often acknowledge with INC $D019 (Day 9): the real 6502 writes the old value
    // first, which clears the flag; ours writes once ($81 -> $82), so the chip must see it too.
    m.Poke(0xC033, 0xEE);                                  // INC $D019 instead of LDA #1 / STA $D019
    m.Poke(0xC034, 0x19);
    m.Poke(0xC035, 0xD0);
    m.Poke(0xC036, 0xEA);                                  // NOP
    m.Poke(0xC037, 0xEA);
    m.Poke(0xC040, 0);
    m.Run(kMs * 1000);
    const int counted_inc = m.Peek(0xC040);
    Check(counted_inc >= 59 && counted_inc <= 61,
          Fmt("... acknowledged with INC $D019 (C64 style): %ld in 1 s (60, not an endless stream)", counted_inc));
    // $D02F ISRSET (Day 9): 1s set flags (SPRCOL here: no sprites, so nothing else sets it)
    const std::string isrset = Type(m, "POKE 53274,0:POKE 53295,4:PRINT PEEK(53273) AND 4:POKE 53273,4");
    Check(isrset.find(" 4 ") != std::string::npos && !(m.Peek(0xD019) & 4), "$D02F sets a flag ($D019 bit 2), writing $D019 clears it");
    Type(m, "POKE 53274,0:POKE 788," + std::to_string(cinv0 & 255) + ":POKE 789," + std::to_string(cinv0 >> 8));

    // ---- 3b. Timer 2 ($DD00) on the NMI pin (Day 9), through NMINV ($0318) ----------
    std::printf("Timer 2: NMI\n");
    // $C050: INC $C060 / BIT $DD0D (acknowledge) / RTI      (NMINV: count NMIs)
    const uint8_t nmi_h[] = {0xEE, 0x60, 0xC0, 0x2C, 0x0D, 0xDD, 0x40};
    for (size_t i = 0; i < sizeof nmi_h; ++i) m.Poke(uint16_t(0xC050 + i), nmi_h[i]);
    const int nminv0 = m.Peek(0x0318) | m.Peek(0x0319) << 8;
    Type(m, "POKE 792,80:POKE 793,192:POKE 56580,216:POKE 56581,3");       // (BASIC lines: under ~70 characters)
    Type(m, "POKE 56589,129:POKE 56590,17");                                 // 984+1 ticks: 1 ms
    m.Poke(0xC060, 0);
    m.Run(kMs * 100);
    const int nmis = m.Peek(0xC060);
    Check(nmis >= 98 && nmis <= 102, Fmt("timer A, latch 984: %ld NMIs in 100 ms (100)", nmis));
    Check(Type(m, "PRINT 6*7").find("42") != std::string::npos, "BASIC works on while 1,000 NMIs a second come");
    // Timer B counts timer A's run-outs (CRB bits 6-5 = 10): latch 9 = every 10th, its flag = ICR bit 1
    Type(m, "POKE 56589,1:POKE 56582,9:POKE 56583,0");
    Type(m, "POKE 56589,130:POKE 56591,81");
    m.Poke(0xC060, 0);
    m.Run(kMs * 100);
    const int nmis_b = m.Peek(0xC060);
    Check(nmis_b >= 9 && nmis_b <= 11, Fmt("timer B counting A's run-outs (every 10th): %ld NMIs in 100 ms (10)", nmis_b));
    Type(m, "POKE 56590,0:POKE 56591,0:POKE 56589,3");     // both stop, masks off
    m.Poke(0xC060, 0);
    m.Run(kMs * 30);
    Check(m.Peek(0xC060) == 0 && !m.Root()->system_top__DOT__cia2_nmi, "masks off: no more, the NMI pin low");
    Type(m, "POKE 792," + std::to_string(nminv0 & 255) + ":POKE 793," + std::to_string(nminv0 >> 8));

    // ---- 3c. RESTORE (Page Up, Day 9): out of anything ----------------------------
    // A program that hangs with both ROMs off (the 6510 port on, $01 = $35) and timer 2
    // holding the NMI line up, unacknowledged: Page Up must still bring back READY.
    std::printf("RESTORE (Page Up)\n");
    // $C070: its own NMI vector in the RAM under the kernel ROM ($FFFA -> the JMP *, which never
    // acknowledges) / LDA #$40 / STA BANK (the port on) / LDA #$35 / STA $01 (ROMs off) / $C083: JMP *
    const uint8_t hang[] = {0xA9, 0x83, 0x8D, 0xFA, 0xFF, 0xA9, 0xC0, 0x8D, 0xFB, 0xFF,
                            0xA9, 0x40, 0x8D, 0x04, 0xD6, 0xA9, 0x35, 0x85, 0x01, 0x4C, 0x83, 0xC0};
    for (size_t i = 0; i < sizeof hang; ++i) m.Poke(uint16_t(0xC070 + i), hang[i]);
    Type(m, "POKE 56580,100:POKE 56581,0:POKE 56589,129:POKE 56590,17");   // NMIs, never acknowledged
    m.Serial().Send("SYS 49264\r");
    m.Run(kMs * 300);
    const bool hung = m.Root()->system_top__DOT__bank == 0x43 && m.Root()->system_top__DOT__cia2_nmi;
    m.Serial().TakeReceived();
    m.Key(0x4B, true);                                      // Page Up
    m.Run(kMs * 20);
    m.Key(0x4B, false);
    std::string said;
    for (int t = 0; t < 2000 && said.find("READY.") == std::string::npos; ++t) {
        m.Run(kMs);
        said += m.Serial().TakeReceived();
    }
    Check(hung, "a program hangs with the ROMs off ($01 = $35, BANK $43) and timer 2's NMI line stuck high");
    Check(said.find("READY.") != std::string::npos && m.Root()->system_top__DOT__bank == 0 &&
              !m.Root()->system_top__DOT__cia2_nmi && !m.Root()->system_top__DOT__restore,
          "Page Up (RESTORE): the ROMs on, the NMI taken anyway, READY. (timer 2 quiet, the flag cleared)");
    Check(Type(m, "PRINT 6*7").find("42") != std::string::npos, "BASIC works on after RESTORE");
    Type(m, "POKE 792," + std::to_string(nminv0 & 255) + ":POKE 793," + std::to_string(nminv0 >> 8));

    // ---- 4. BARS ------------------------------------------------------------------
    std::printf("BARS.PRG (raster bars)\n");
    const unsigned speed0 = m.Root()->system_top__DOT__cpu_speed;
    Type(m, "RUN \"BARS\"");
    m.Run(kClocksPerFrame * 4);
    const auto& mon = m.Monitor();
    auto line_colors = [&](int y) {
        std::set<uint32_t> c;
        for (int x = 0; x < mon.Width(); ++x) c.insert(mon.Frame()[size_t(y) * mon.Width() + x]);
        return c;
    };
    // Text pixels have the foreground color: the background is every other color.
    const uint32_t fg = [&] {
        const auto* r = m.Root();
        const unsigned lo = r->system_top__DOT__video__DOT__pal[14] & 0xFF, hi = r->system_top__DOT__video__DOT__pal[14] >> 8;
        return 0xFF000000u | (hi * 17) << 16 | (lo >> 4) * 17 << 8 | (lo & 15) * 17;
    }();
    auto backgrounds = [&](int y) {
        std::set<uint32_t> c = line_colors(y);
        c.erase(fg);
        return c;
    };
    std::set<uint32_t> band;
    int mixed = 0;
    for (int y = 112; y < 368; ++y) {
        const auto b = backgrounds(y);
        if (b.size() > 1) ++mixed;
        band.insert(b.begin(), b.end());
    }
    const unsigned ien = m.Root()->system_top__DOT__video__DOT__ien;
    Check(ien == 9 && band.size() >= 20, Fmt("RUN \"BARS\": RASTER + VSYNC on (IEN %ld); %ld colors in the band", ien, long(band.size())));
    Check(mixed == 0, Fmt("25.2 MHz: every line one background color, clean edges (%ld lines change mid-line)", mixed));
    Check(backgrounds(50).size() == 1 && backgrounds(400) == backgrounds(50), "above and below the band: the plain background");
    Check(Type(m, "PRINT 6*7").find("42") != std::string::npos, "BASIC works on, bars and all");

    Type(m, "POKE 54785,2");                                // 12.6 MHz: 2 pixels per CPU cycle
    m.Run(kClocksPerFrame * 2);
    mixed = 0;
    for (int y = 112; y < 368; ++y) mixed += backgrounds(y).size() > 1;
    Check(mixed > 20, Fmt("12.6 MHz: the color changes mid-line on %ld lines: the latency, visible", mixed));
    Type(m, "POKE 54785,3");

    Type(m, "RUN \"BARS\"");                                // again: off
    m.Run(kClocksPerFrame * 2);
    const unsigned cinv = m.Peek(0x0314) | m.Peek(0x0315) << 8;
    std::set<uint32_t> all;
    for (int y = 112; y < 368; ++y) {
        const auto b = backgrounds(y);
        all.insert(b.begin(), b.end());
    }
    Check(m.Root()->system_top__DOT__video__DOT__ien == 0 && cinv == cinv0 && all == backgrounds(50) &&
              m.Root()->system_top__DOT__cpu_speed == speed0,
          "RUN \"BARS\" again: interrupts off, CINV and the background color back");

    // ---- 5. HILLS: layers + scrolling + raster interrupts ---------------------------
    std::printf("HILLS.PRG (a tile layer, scrolled per band by raster interrupts)\n");
    {
        const std::string heard = Type(m, "RUN \"HILLS\"");
        const bool ready = heard.find("READY.") != std::string::npos;
        if (!ready) {
            const CpuState c = m.Cpu();
            std::printf("    no READY: PC $%04X A $%02X X $%02X Y $%02X S $%02X; heard: %s\n", c.pc, c.a, c.x, c.y, c.s, heard.c_str());
        }
        Check(ready && heard.find("HILLS: LAYERS") != std::string::npos, "RUN \"HILLS\": tiles made, back to BASIC");
        const auto* r = m.Root();
        Check(r->system_top__DOT__video__DOT__l_config[0] == 0x3A && r->system_top__DOT__video__DOT__ien == 9,
              "layer 0: 4-bit tiles at 320x240; RASTER + VSYNC on");
        // One picture, clock by clock: layer 0's HSCROLL as each band's first line starts being drawn
        m.Run(kClocksPerFrame * 60);                         // (a second: the bands have drifted apart)
        std::set<unsigned> scrolls;
        unsigned at_top = 0, at_mountains = 0, at_hills = 0;
        for (uint64_t i = 0; i < kClocksPerFrame; ++i) {
            m.Run(1);
            const unsigned y = r->system_top__DOT__video__DOT__timing__DOT__y, x = r->system_top__DOT__video__DOT__timing__DOT__x;
            const unsigned hs = r->system_top__DOT__video__DOT__l_hscroll[0];
            if (x == 0 && y == 524) at_top = hs;             // (line 0 is drawn during line 524)
            if (x == 0 && y == 143) at_mountains = hs;       // line 144: the mountains' first
            if (x == 0 && y == 303) at_hills = hs;           // line 304: the hills' first
            scrolls.insert(hs);
        }
        Check(at_top != at_mountains && at_mountains != at_hills && at_top != at_hills,
              Fmt("three bands, three scroll positions as their lines are drawn: %ld, %ld, %ld", at_top, at_mountains, at_hills));
        Check(Type(m, "PRINT 6*7").find("42") != std::string::npos, "BASIC works on in front of it");
        Type(m, "RUN \"HILLS\"");
        Check(r->system_top__DOT__video__DOT__l_config[0] == 0 && r->system_top__DOT__video__DOT__ien == 0 &&
                  (m.Peek(0x0314) | m.Peek(0x0315) << 8) == cinv0 && m.Peek(0xFF) == 0x6E,
              "RUN \"HILLS\" again: layer 0 off, interrupts off, the text's colors back");
    }

    // ---- 6. BALLS: sprites, moved by VSYNC, collisions counted on the LEDs --------------
    std::printf("BALLS.PRG (32 sprites)\n");
    {
        const std::string heard = Type(m, "RUN \"BALLS\"");
        const auto* r = m.Root();
        Check(heard.find("BALLS: 32 SPRITES") != std::string::npos && r->system_top__DOT__video__DOT__spr_ctrl == 3,
              "RUN \"BALLS\": sprites on (320x240), back to BASIC");
        const uint8_t x0 = m.Peek(0xCC00), y0 = m.Peek(0xCC40);   // ball 0's X and Y (its variables)
        const uint8_t sx0 = PeekVram(m, 0x1F802);
        m.Run(kClocksPerFrame * 30);
        Check(m.Peek(0xCC00) != x0 || m.Peek(0xCC40) != y0, "the balls move (VSYNC interrupt)");
        // (the variable may already be one move ahead of the sprite: it's written at the next VSYNC)
        Check(std::abs(PeekVram(m, 0x1F802) - m.Peek(0xCC00)) <= 2 && PeekVram(m, 0x1F802) != sx0,
              "... by writing X and Y into the sprites' attributes ($1F800)");
        for (int f = 0; f < 240 && m.Leds() == 0; f += 10)  // up to 4 seconds: until balls touch
            m.Run(kClocksPerFrame * 10);
        Check(m.Leds() > 0, Fmt("collisions (SPRCOL) counted on the LEDs: %ld", m.Leds()));
        Check(Type(m, "PRINT 6*7").find("42") != std::string::npos, "BASIC works on, balls and all");
        Type(m, "RUN \"BALLS\"");
        Check(r->system_top__DOT__video__DOT__spr_ctrl == 0 && r->system_top__DOT__video__DOT__ien == 0 &&
                  (m.Peek(0x0314) | m.Peek(0x0315) << 8) == cinv0 && m.Peek(0xFF) == 0x6E,
              "RUN \"BALLS\" again: sprites off, interrupts off, the text's colors back");
    }

    std::printf(g_failures ? "FAIL (%d)\n" : "PASS\n", g_failures);
    return g_failures ? 1 : 0;
}
