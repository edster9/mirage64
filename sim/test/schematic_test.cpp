// ============================================================================
// Mirage 64 — is the Schematic tab telling the truth? (sim/test/schematic_test.cpp)
// ============================================================================
// `make test-schematic`. The drawing comes from the Verilog, but the titles,
// address ranges and activity codes come from rtl/schematic.toml, written by a
// person. This test runs BASIC cycle by cycle and checks the drawing against
// what the hardware actually does:
//
//   - on every CPU cycle, the chip the address decoder selects (its rd_src
//     output) is the chip whose address range on the schematic holds the address
//     (sampled on the clock where the cycle completes, as the paused tab shows it)
//   - the live values the tab shows are the hardware's (LEDs, address bus)
//   - the activity counters (the glow) count the right chips
// ============================================================================
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <string>
#include <vector>

#include "machine.h"
#include "schematic_data.h"

using namespace sch;

static int g_failures = 0;
static void Check(bool ok, const std::string& what) {
    std::printf("  %s  %s\n", ok ? "ok  " : "FAIL", what.c_str());
    if (!ok) ++g_failures;
}

static int NetIndex(const char* name) {
    for (int i = 0; i < int(std::size(kNets)); ++i)
        if (std::strcmp(kNets[i].name, name) == 0) return i;
    std::printf("no net %s\n", name);
    std::exit(1);
}

// "$0000-$9FFF, $C000-$CFFF" -> does it contain addr?
static bool InRange(const char* range, unsigned addr) {
    std::string r = range;
    size_t pos = 0;
    while (pos < r.size()) {
        unsigned lo = 0, hi = 0;
        if (std::sscanf(r.c_str() + pos, " $%x-$%x", &lo, &hi) == 2 && addr >= lo && addr <= hi) return true;
        const size_t comma = r.find(',', pos);
        if (comma == std::string::npos) break;
        pos = comma + 1;
    }
    return false;
}

// Which box (chip) does the schematic say answers this address? -1 = none.
static int BoxForAddress(unsigned addr) {
    for (int i = 0; i < int(std::size(kBoxes)); ++i)
        if (kBoxes[i].kind == kChip && kBoxes[i].range && InRange(kBoxes[i].range, addr)) return i;
    return -1;
}

static void Type(Machine& m, const std::string& line) {
    m.Serial().Send(line + "\r");
    std::string heard;
    for (int i = 0; i < 400 && heard.find("READY.") == std::string::npos; ++i) {
        m.Run(25'175 * 5);
        heard += m.Serial().TakeReceived();
    }
}

int main(int argc, char** argv) {
    Machine m(argc, argv);
    m.Reset();
    m.RunUntilReady();                  // (until BASIC says READY.)
    m.Serial().TakeReceived();
    std::vector<uint32_t> v(std::size(kNets));

    // ---- 1. Live values: what the tab shows is what the hardware has ------------
    std::printf("Live values:\n");
    Type(m, "POKE 54784,165");             // LEDs = %10100101
    SampleNets(m.Root(), v.data());
    Check(v[NetIndex("leds")] == 165 && m.Leds() == 165, "the leds net shows 165 after POKE 54784,165 (as the LEDs do)");
    SampleNets(m.Root(), v.data());
    Check(v[NetIndex("cpu_addr")] == m.Cpu().ab, "the address bus value is the CPU's address output");

    // ---- 2. Every CPU cycle: the selected chip is the one the drawing says --------
    std::printf("Address ranges on the schematic vs. the address decoder:\n");
    const int addr_net = NetIndex("cpu_addr"), src_net = NetIndex("rd_src");
    const int bank_net = NetIndex("bank"), rambank_net = NetIndex("ram_bank");
    // (Two lines: BASIC's input line holds ~70 characters. The UART is read at 53513 = $D109,
    // its STATUS: reading DATA would take the next line's first character out of its FIFO.)
    m.Serial().Send("PRINT PEEK(54785);PEEK(53760);PEEK(53513);PEEK(54529);PEEK(54299)\r");
    m.Serial().Send("PRINT PEEK(56324);PEEK(55044);PEEK(54016):FOR I=1 TO 20:PRINT I;:NEXT\r");
    m.Serial().Send("PRINT PEEK(55318);PEEK(56580)\r");           // (the blitter's STATUS, $D816; timer 2, $DD04)
    // (the banked RAM only answers with the BASIC ROM off: a little routine at $C000 reads it)
    const uint8_t bank_code[] = {0xA9, 0x01, 0x8D, 0x04, 0xD6, 0xA9, 0x05, 0x8D, 0x05, 0xD6, 0xAD, 0x00, 0xA0,
                                 0xA9, 0x00, 0x8D, 0x05, 0xD6, 0x8D, 0x04, 0xD6, 0x60};
    for (size_t i = 0; i < sizeof bank_code; ++i) m.Poke(uint16_t(0xC000 + i), bank_code[i]);
    m.Serial().Send("SYS 49152\r");
    int mismatches = 0, cycles = 0;
    bool seen[16] = {};
    std::string first_bad;
    for (int i = 0; i < 1'500'000; ++i) {
        m.StepCpuCycle();
        m.SettleToCpuEdge();               // (as the lab bench does when paused)
        SampleNets(m.Root(), v.data());
        const unsigned addr = v[size_t(addr_net)], src = v[size_t(src_net)];
        int box = BoxForAddress(addr);
        // The window $A000-$BFFF (BANK bit 0 = BASIC ROM off): RAMBANK 0 = main RAM, else banked RAM
        if ((addr & 0xE000) == 0xA000 && (v[size_t(bank_net)] & 1))
            for (int b = 0; b < int(std::size(kBoxes)); ++b)
                if (!std::strcmp(kBoxes[b].id, v[size_t(rambank_net)] ? "xmem" : "ram")) box = b;
        const int expect = box >= 0 ? kBoxes[box].activity : 7;   // 7 = "nothing there"
        seen[src & 15] = true;
        ++cycles;
        if (int(src) != expect && ++mismatches == 1) {
            char buf[120];
            std::snprintf(buf, sizeof buf, " (first: $%04X -> decoder %u, drawing %s)", addr, src,
                          box >= 0 ? kBoxes[box].id : "nothing");
            first_bad = buf;
        }
    }
    Check(mismatches == 0, std::to_string(cycles) + " CPU cycles: decoder's choice == chip holding that address on the schematic" +
                               first_bad);
    std::string missing;
    for (int i = 0; i < int(std::size(kBoxes)); ++i)
        if (kBoxes[i].kind == kChip && kBoxes[i].activity >= 0 && kBoxes[i].activity < 16 && !seen[kBoxes[i].activity])
            missing += std::string(" ") + kBoxes[i].id;
    Check(missing.empty(), "every chip on the address bus was addressed during the run" +
                               (missing.empty() ? std::string() : " (never:" + missing + ")"));

    // ---- 3. Activity counters (the glow) ------------------------------------------
    std::printf("Activity (glow):\n");
    uint64_t before[16];
    for (int i = 0; i < 16; ++i) before[i] = m.ChipActivity(i);
    const uint64_t vram0 = m.VramBusy();
    Type(m, "FOR I=1 TO 30:PRINT \"GLOW\";:NEXT");
    uint64_t total = 0;
    for (int i = 0; i < 16; ++i) total += m.ChipActivity(i) - before[i];
    Check(total > 0 && m.ChipActivity(5) > before[5], "printing makes the video chip glow (CPU cycles on $D0xx)");
    Check(m.VramBusy() > vram0, "video memory is busy (the picture is fetched every line)");
    Check(m.ChipActivity(4) > before[4] && m.ChipActivity(0) > before[0], "BASIC ROM and RAM are busy running the loop");

    std::printf(g_failures ? "FAIL (%d)\n" : "PASS\n", g_failures);
    return g_failures ? 1 : 0;
}
