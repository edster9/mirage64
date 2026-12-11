// ============================================================================
// Mirage 64 — sim/common/machine.cpp
// ============================================================================
#include "machine.h"

#include "wav.h"

#include <chrono>
#include <cstdio>
#include <cstdlib>

Machine::Machine(int argc, char** argv) {
    ctx_ = new VerilatedContext;
    ctx_->commandArgs(argc, argv);
#if VM_TRACE
    ctx_->traceEverOn(true);          // must be set before the model is built
#endif
    top_ = new Vsystem_top{ctx_};
    root_ = top_->rootp;
    top_->clk = 0;
    top_->reset = 0;
    top_->sw = 0;
    top_->uart_rx = 1;               // an idle serial line is high
    top_->pad_dat = 1;               // no pad pulling DAT low: high
    top_->key_valid = 0;
    // --sd FILE: an SD card image in the socket (no option: the socket is empty).
    for (int i = 1; i + 1 < argc; ++i)
        if (std::string(argv[i]) == "--sd" && !sd_.Insert(argv[i + 1]))
            std::fprintf(stderr, "SD card: can't open %s\n", argv[i + 1]);
    SyncCardDetect();
}

std::string Machine::RunUntilReady(int max_ms) {
    std::string heard;
    for (int ms = 0; ms < max_ms; ms += 10) {
        Run(25'175 * 10);
        heard += serial_.TakeReceived();
        if (heard.find("READY.") != std::string::npos) {
            Run(25'175 * 20);
            heard += serial_.TakeReceived();
            break;
        }
    }
    return heard;
}

Machine::~Machine() {
    // MIRAGE_SIMTIME=1: how much machine time this run simulated (tests: where the time goes)
    if (std::getenv("MIRAGE_SIMTIME"))
        std::fprintf(stderr, "[simulated %.2f s of the machine]\n", double(cycles_) / 25'175'000.0);
#if VM_TRACE
    StopWaveform();
#endif
    top_->final();
    delete top_;
    delete ctx_;
}

void Machine::Reset() {
    top_->reset = 1;
    for (int i = 0; i < 4; ++i) Tick();
    top_->reset = 0;
    in_decode_ = false;
}

// ----------------------------------------------------------------------------
// Called once per CPU cycle, right after the rising edge that completed it.
// ----------------------------------------------------------------------------
void Machine::CpuStepped(uint16_t addr, bool we, uint8_t dout) {
    ++cpu_cycles_;

    // 1. The bus cycle that just finished. For a read, the memory latched the
    //    byte on this very edge, so it's on the CPU's data-in bus right now.
    completed_bus_.addr = addr;
    completed_bus_.write = we;
    completed_bus_.data = we ? dout : root_->system_top__DOT__cpu_din;
    ++bus_serial_;

    // 2. Instruction boundaries. Arlet's core fetches an opcode and enters
    //    DECODE; during that DECODE cycle it ALSO writes the previous
    //    instruction's result into A/X/Y/S. So the clean boundary — where the
    //    previous instruction is completely finished and the new one is underway —
    //    is the edge that LEAVES the DECODE cycle. That's where we count an
    //    instruction, record history, and stop for breakpoints.
    if (in_decode_) {
        in_decode_ = false;
        instr_pc_ = decode_pc_;
        ++instructions_;
        const CpuState c = Cpu();
        InstrRecord& h = history_[history_head_];
        h = InstrRecord{instr_pc_, c.a, c.x, c.y, c.s, c.p, cpu_cycles_};
        history_head_ = (history_head_ + 1) % kHistory;
    }
    if (root_->system_top__DOT__cpu__DOT__state == kStateDecode) {
        in_decode_ = true;
        decode_pc_ = uint16_t(root_->system_top__DOT__cpu__DOT__PC - 1);  // PC is one past the opcode
    }
}

void Machine::RecordLogicAnalyzer() {
    LaSample s;
    s.addr = root_->system_top__DOT__cpu_addr;
    s.din = root_->system_top__DOT__cpu_din;
    s.dout = root_->system_top__DOT__cpu_dout;
    s.state = root_->system_top__DOT__cpu__DOT__state;
    s.flags = uint8_t((root_->system_top__DOT__cpu_ce ? LA_CE : 0) | (root_->system_top__DOT__cpu_we ? LA_WE : 0) |
                      (top_->vga_hsync ? LA_HSYNC : 0) | (top_->vga_vsync ? LA_VSYNC : 0) |
                      (top_->reset ? LA_RESET : 0) | (top_->led ? LA_LED : 0) |
                      (top_->uart_tx ? LA_UART_TX : 0) | (top_->uart_rx ? LA_UART_RX : 0));
    s.rgb = uint16_t(top_->vga_r << 8 | top_->vga_g << 4 | top_->vga_b);
    la_.Record(s);
}

// ----------------------------------------------------------------------------
// Stepping and running with stop conditions
// ----------------------------------------------------------------------------
void Machine::StepCpuCycle() {
    const uint64_t target = cpu_cycles_ + 1;
    while (cpu_cycles_ < target) Tick();
}

void Machine::StepInstruction() {
    const uint64_t i0 = instructions_;
    for (int guard = 0; guard < 32 && instructions_ == i0; ++guard) StepCpuCycle();
}

bool Machine::CheckWatches(const StopConditions& sc, StopEvent& ev) const {
    const BusCycle& b = completed_bus_;
    for (const Watch& w : sc.watches) {
        if (!w.enabled || b.addr < w.lo || b.addr > w.hi) continue;
        if (b.write ? w.on_write : w.on_read) {
            ev.kind = b.write ? StopEvent::WatchWrite : StopEvent::WatchRead;
            ev.pc = instr_pc_;
            ev.addr = b.addr;
            ev.value = b.data;
            return true;
        }
    }
    return false;
}

StopEvent Machine::RunWithStops(uint64_t max_clocks, const StopConditions& sc) {
    StopEvent ev;
    for (uint64_t i = 0; i < max_clocks; ++i) {
        const uint64_t i0 = instructions_, b0 = bus_serial_;
        Tick();
        if (instructions_ != i0) {
            for (uint16_t bp : sc.breakpoints) {
                if (bp == instr_pc_) {
                    ev.kind = StopEvent::Breakpoint;
                    ev.pc = instr_pc_;
                    return ev;
                }
            }
        }
        if (bus_serial_ != b0 && !sc.watches.empty() && CheckWatches(sc, ev)) return ev;
    }
    return ev;   // kind None: ran the full amount
}

// Run instruction by instruction until `done()` says so, a breakpoint/watchpoint
// hits, or we give up (an endless loop inside a subroutine, for instance).
template <typename Done>
static StopEvent RunUntilBoundary(Machine& m, const StopConditions& sc, Done done) {
    constexpr uint64_t kMaxClocks = 200'000'000;   // ~8 s of hardware time
    StopEvent ev;
    uint64_t clocks = 0;
    while (clocks < kMaxClocks) {
        const uint64_t c0 = m.Cycles();
        ev = m.RunWithStops(1, sc);
        clocks += m.Cycles() - c0;
        if (ev.kind != StopEvent::None) return ev;
        if (done()) {
            ev.kind = StopEvent::StepDone;
            ev.pc = m.InstrPc();
            return ev;
        }
    }
    ev.kind = StopEvent::Timeout;
    ev.pc = m.InstrPc();
    return ev;
}

StopEvent Machine::StepOver(const StopConditions& sc) {
    const uint16_t here = instr_pc_;
    if (Peek(here) != 0x20) {                    // not a JSR: same as Step instruction
        StepInstruction();
        StopEvent ev;
        ev.kind = StopEvent::StepDone;
        ev.pc = instr_pc_;
        return ev;
    }
    // JSR: run until the instruction after it (here + 3) starts, at the same
    // stack depth (so a recursive call back into here+3 doesn't fool us).
    const uint16_t after = uint16_t(here + 3);
    const uint8_t sp = Cpu().s;
    uint64_t seen = instructions_;
    return RunUntilBoundary(*this, sc, [&] {
        if (instructions_ == seen) return false;
        seen = instructions_;
        return instr_pc_ == after && Cpu().s == sp;
    });
}

StopEvent Machine::StepOut(const StopConditions& sc) {
    // Done when the previous instruction was RTS/RTI and the stack is now
    // shallower than when we started: we've returned to the caller.
    const uint8_t sp0 = Cpu().s;
    uint16_t prev = instr_pc_;
    uint64_t seen = instructions_;
    return RunUntilBoundary(*this, sc, [&] {
        if (instructions_ == seen) return false;
        seen = instructions_;
        const uint8_t op = Peek(prev);
        prev = instr_pc_;
        return (op == 0x60 || op == 0x40) && Cpu().s > sp0;
    });
}

Machine::TrapResult Machine::RunUntilTrap(uint64_t max_cpu_cycles) {
    TrapResult r;
    const uint64_t c0 = cpu_cycles_, i0 = instructions_;
    uint64_t seen = instructions_;
    uint16_t last_pc = 0xFFFF;
    int repeats = 0;
    while (cpu_cycles_ - c0 < max_cpu_cycles) {
        Tick();
        if (instructions_ == seen) continue;          // no new instruction this clock
        seen = instructions_;
        if (instr_pc_ == last_pc) {
            if (++repeats >= 3) { r.trapped = true; break; }
        } else {
            last_pc = instr_pc_;
            repeats = 0;
        }
    }
    r.pc = instr_pc_;
    r.cpu_cycles = cpu_cycles_ - c0;
    r.instructions = instructions_ - i0;
    return r;
}

// ----------------------------------------------------------------------------
// Debug view
// ----------------------------------------------------------------------------
CpuState Machine::Cpu() const {
    CpuState c;
    c.pc = root_->system_top__DOT__cpu__DOT__PC;
    // Arlet's core keeps A, S, X, Y in one little register file: index 0=A 1=S 2=X 3=Y
    c.a = root_->system_top__DOT__cpu__DOT__AXYS[0];
    c.s = root_->system_top__DOT__cpu__DOT__AXYS[1];
    c.x = root_->system_top__DOT__cpu__DOT__AXYS[2];
    c.y = root_->system_top__DOT__cpu__DOT__AXYS[3];
    // The flags are separate 1-bit registers; pack them like the real P register.
    // Bits 5 and 4 ("-" and "B") don't physically exist in a 6502; shown as 1 by convention.
    c.p = uint8_t(root_->system_top__DOT__cpu__DOT__N << 7 | root_->system_top__DOT__cpu__DOT__V << 6 |
                  0x30 | root_->system_top__DOT__cpu__DOT__D << 3 | root_->system_top__DOT__cpu__DOT__I << 2 |
                  root_->system_top__DOT__cpu__DOT__Z << 1 | root_->system_top__DOT__cpu__DOT__C);
    c.state = root_->system_top__DOT__cpu__DOT__state;
    c.ab = root_->system_top__DOT__cpu__DOT__AB;
    return c;
}

uint8_t Machine::Peek(uint16_t addr) const {
    const uint8_t bank = root_->system_top__DOT__bank;       // sysctl BANK: a ROM may be switched off
    if (addr >= 0xE000 && !(bank & 2)) return root_->system_top__DOT__rom__DOT__mem[addr - 0xE000];
    if ((addr & 0xE000) == 0xA000 && !(bank & 1)) return root_->system_top__DOT__basic_rom__DOT__mem[addr - 0xA000];
    const uint8_t ram_bank = root_->system_top__DOT__ram_bank;   // RAMBANK: the window shows banked RAM
    if ((addr & 0xE000) == 0xA000 && ram_bank)
        return xmem_.mem[(uint32_t(ram_bank) << 13 | (addr & 0x1FFF)) & kBankedMask];
    if ((addr & 0xF000) == 0xD000) {                 // I/O page: show what the CPU would read
        if ((addr & 0xFF00) == 0xD000) return ReadVideoRegister(*this, addr & 0x3F);
        if ((addr & 0xFF00) == 0xD200) return ReadKeyboardRegister(*this, addr & 0x3F);
        if ((addr & 0xFF00) == 0xD100) {             // UART (2 registers, mirrored)
            // Look inside instead of reading through the bus: a bus read of
            // DATA would remove the byte from the FIFO.
            const UartView u = ReadUart(*this);
            return (addr & 1) ? u.status : u.rx_front;
        }
        if ((addr & 0xFF00) == 0xD600) {             // sysctl (8 registers, mirrored)
            switch (addr & 7) {
                case 0: return top_->leds;
                case 1: return root_->system_top__DOT__cpu_speed;
                case 2: return top_->sw;
                case 3: return 0x64;
                case 4: return bank;
                case 5: return root_->system_top__DOT__ram_bank;
                default: return 0;
            }
        }
        if ((addr & 0xFF00) == 0xD400) return ReadSidRegister(*this, addr & 0x1F);
        if ((addr & 0xFF00) == 0xDC00) return ReadTimerRegister(*this, addr & 0x0F);
        if ((addr & 0xFF00) == 0xD700) {             // gamepads (16 registers, mirrored)
            const auto* g = root_;
            if (addr & 8) return g->system_top__DOT__gamepad__DOT__stick[addr & 7];   // (Day 9) the sticks
            switch (addr & 7) {
                case 0: return uint8_t(g->system_top__DOT__gamepad__DOT__buttons[0]);
                case 1: return uint8_t(g->system_top__DOT__gamepad__DOT__buttons[0] >> 8);
                case 2: return uint8_t(g->system_top__DOT__gamepad__DOT__buttons[1]);
                case 3: return uint8_t(g->system_top__DOT__gamepad__DOT__buttons[1] >> 8);
                case 4: return g->system_top__DOT__gamepad__DOT__present;
                case 5: return g->system_top__DOT__gamepad__DOT__id[0];
                case 6: return g->system_top__DOT__gamepad__DOT__id[1];
                default: return 0;
            }
        }
        return 0xFF;                                 // nothing answers: open bus
    }
    return root_->system_top__DOT__ram__DOT__mem[addr];
}

void Machine::Poke(uint16_t addr, uint8_t value) {
    const uint8_t ram_bank = root_->system_top__DOT__ram_bank;
    if ((addr & 0xE000) == 0xA000 && ram_bank && (root_->system_top__DOT__bank & 1)) {
        xmem_.mem[(uint32_t(ram_bank) << 13 | (addr & 0x1FFF)) & kBankedMask] = value;
        return;
    }
    if (addr >= 0xE000) root_->system_top__DOT__rom__DOT__mem[addr - 0xE000] = value;
    else if ((addr & 0xE000) == 0xA000) root_->system_top__DOT__basic_rom__DOT__mem[addr - 0xA000] = value;
    else root_->system_top__DOT__ram__DOT__mem[addr] = value;
}

uint8_t ReadVideoRegister(const Machine& m, int reg) {
    const Vsystem_top___024root* r = m.Root();
    const unsigned y = r->system_top__DOT__video__DOT__timing__DOT__y;
    const uint32_t a0 = r->system_top__DOT__video__DOT__port0__DOT__addr, a1 = r->system_top__DOT__video__DOT__port1__DOT__addr;
    switch (reg) {
        case 0: return uint8_t(a0);
        case 1: return uint8_t(a0 >> 8);
        case 2: return uint8_t(r->system_top__DOT__video__DOT__port0__DOT__step_code << 4 | (a0 >> 16 & 1));
        case 3: return r->system_top__DOT__video__DOT__port0__DOT__data0;   // what a read would return (no side effect)
        case 4: return uint8_t(a1);
        case 5: return uint8_t(a1 >> 8);
        case 6: return uint8_t(r->system_top__DOT__video__DOT__port1__DOT__step_code << 4 | (a1 >> 16 & 1));
        case 7: return r->system_top__DOT__video__DOT__port1__DOT__data0;
        case 8: return uint8_t(r->system_top__DOT__video__DOT__test_mode << 7 | (r->system_top__DOT__video__DOT__l_config[1] >> 4 & 1));
        case 9: return uint8_t(r->system_top__DOT__video__DOT__l_vscroll[1] >> 4 & 31);
        case 10: return r->system_top__DOT__video__DOT__cur_x;
        case 11: return r->system_top__DOT__video__DOT__cur_y;
        case 12: return uint8_t(r->system_top__DOT__video__DOT__cur_under << 2 | r->system_top__DOT__video__DOT__cur_blink << 1 |
                                r->system_top__DOT__video__DOT__cur_on);
        case 13: return uint8_t(r->system_top__DOT__video__DOT__l_mapbase[1] >> 4);
        case 14: return r->system_top__DOT__video__DOT__frame_count;
        case 15: return uint8_t(y);
        case 16: return uint8_t(y >> 8 & 3);
        case 17: return uint8_t((y >> 8 & 1) << 7);
        case 18: return uint8_t(y);
        case 25: {                                    // ISR (bit 7: an enabled one is waiting)
            const unsigned isr = r->system_top__DOT__video__DOT__isr, ien = r->system_top__DOT__video__DOT__ien;
            return uint8_t((isr & ien ? 0x80 : 0) | isr);
        }
        case 26: return r->system_top__DOT__video__DOT__ien;
        case 30: return r->system_top__DOT__video__DOT__sprites__DOT__collided;
        case 32: return r->system_top__DOT__video__DOT__backdrop;
        case 33: return r->system_top__DOT__video__DOT__spr_ctrl;
        default: break;
    }
    if (reg >= 48) {                                  // the layers: $D030-$D037, $D038-$D03F
        const int l = (reg >> 3) & 1;
        switch (reg & 7) {
            case 0: return r->system_top__DOT__video__DOT__l_config[l];
            case 1: return r->system_top__DOT__video__DOT__l_mapsize[l];
            case 2: return r->system_top__DOT__video__DOT__l_mapbase[l];
            case 3: return r->system_top__DOT__video__DOT__l_tilebase[l];
            case 4: return uint8_t(r->system_top__DOT__video__DOT__l_hscroll[l]);
            case 5: return uint8_t(r->system_top__DOT__video__DOT__l_bmppal[l] << 4 | (r->system_top__DOT__video__DOT__l_hscroll[l] >> 8));
            case 6: return uint8_t(r->system_top__DOT__video__DOT__l_vscroll[l]);
            default: return uint8_t(r->system_top__DOT__video__DOT__l_vscroll[l] >> 8);
        }
    }
    switch (reg) {
        default: return 0;
    }
}

uint8_t PeekVram(const Machine& m, uint32_t addr) {
    const Vsystem_top___024root* r = m.Root();
    addr &= 0x1FFFF;
    if ((addr & 0x1F000) == 0x1E000) return r->system_top__DOT__video__DOT__font_mem[addr & 0xFFF];
    if ((addr & 0x1FE00) == 0x1F800)                 // sprite attributes (inside the chip)
        return uint8_t(r->system_top__DOT__video__DOT__sprites__DOT__attr[(addr >> 2) & 127] >> (8 * (addr & 3)));
    if ((addr & 0x1FE00) == 0x1F000)
        return (addr & 1) ? uint8_t(r->system_top__DOT__video__DOT__pal[(addr >> 1) & 0xFF] >> 8)
                          : uint8_t(r->system_top__DOT__video__DOT__pal[(addr >> 1) & 0xFF]);
    return r->system_top__DOT__vram__DOT__mem[addr];
}

std::vector<std::string> ScreenText(const Machine& m) {
    const int cols = (ReadVideoRegister(m, 8) & 1) ? 40 : 80;
    const uint32_t map = uint32_t(ReadVideoRegister(m, 13) & 0x0F) << 13;
    const int scroll = ReadVideoRegister(m, 9);
    std::vector<std::string> rows;
    for (int r = 0; r < 30; ++r) {
        std::string line;
        const uint32_t row_addr = map + uint32_t((r + scroll) & 31) * 256;
        for (int c = 0; c < cols; ++c) {
            const uint8_t ch = PeekVram(m, row_addr + uint32_t(c) * 2);
            line += (ch >= 0x20 && ch < 0x7F) ? char(ch) : '.';
        }
        while (!line.empty() && line.back() == ' ') line.pop_back();
        rows.push_back(line);
    }
    return rows;
}

bool AsciiToKey(char ch, uint8_t& code, bool& shift) {
    static const std::string plain = "-=[]\\#;'`,./", shifted = "_+{}|~:\"~<>?", digits_shifted = ")!@#$%^&*(";
    shift = false;
    if (ch >= 'a' && ch <= 'z') { code = uint8_t(0x04 + ch - 'a'); return true; }
    if (ch >= 'A' && ch <= 'Z') { code = uint8_t(0x04 + ch - 'A'); shift = true; return true; }
    if (ch >= '1' && ch <= '9') { code = uint8_t(0x1E + ch - '1'); return true; }
    if (ch == '0') { code = 0x27; return true; }
    if (ch == ' ') { code = 0x2C; return true; }
    if (ch == '\n') { code = 0x28; return true; }
    size_t i = digits_shifted.find(ch);
    if (i != std::string::npos) { code = uint8_t(i == 0 ? 0x27 : 0x1E + i - 1); shift = true; return true; }
    if ((i = plain.find(ch)) != std::string::npos) { code = uint8_t(0x2D + i); return true; }
    if ((i = shifted.find(ch)) != std::string::npos) { code = uint8_t(0x2D + i); shift = true; return true; }
    return false;
}

uint8_t ReadKeyboardRegister(const Machine& m, int reg) {
    const Vsystem_top___024root* r = m.Root();
    auto held_byte = [&](int i) { return uint8_t(r->system_top__DOT__keyboard__DOT__held[i & 31]); };
    const unsigned w = r->system_top__DOT__keyboard__DOT__wptr, rd = r->system_top__DOT__keyboard__DOT__rptr;
    const unsigned front = r->system_top__DOT__keyboard__DOT__fifo[rd & 15];
    if (reg >= 0x10 && reg < 0x30) return held_byte(reg - 0x10);
    switch (reg) {
        case 0: return uint8_t((w != rd) << 7 | r->system_top__DOT__keyboard__DOT__overrun << 4 |
                               r->system_top__DOT__keyboard__DOT__intr << 3);
        case 1: return uint8_t(front);
        case 2: return uint8_t(front >> 16 & 3);
        case 3: return held_byte(0xE0 / 8);
        case 4: return r->system_top__DOT__keyboard__DOT__repeat_on;
        case 5: return uint8_t(front >> 8);
        default: return 0;
    }
}

UartView ReadUart(const Machine& m) {
    const Vsystem_top___024root* r = m.Root();
    UartView u;
    u.status = r->system_top__DOT__uart__DOT__status;
    const unsigned rw = r->system_top__DOT__uart__DOT__rx_fifo__DOT__wptr,
                   rr = r->system_top__DOT__uart__DOT__rx_fifo__DOT__rptr,
                   tw = r->system_top__DOT__uart__DOT__tx_fifo__DOT__wptr,
                   tr = r->system_top__DOT__uart__DOT__tx_fifo__DOT__rptr;
    u.rx_waiting = int((rw - rr) & 0x1FF);
    u.tx_waiting = int((tw - tr) & 0x1F);              // (a 16-byte FIFO: 5-bit pointers)
    u.rx_front = u.rx_waiting ? r->system_top__DOT__uart__DOT__rx_fifo__DOT__g_block__DOT__mem[rr & 0xFF]
                              : r->system_top__DOT__uart__DOT__rx_fifo__DOT__dout;
    return u;
}

std::vector<InstrRecord> Machine::History(size_t n) const {
    const size_t have = instructions_ < kHistory ? size_t(instructions_) : kHistory;
    if (n > have) n = have;
    std::vector<InstrRecord> out;
    out.reserve(n);
    for (size_t i = n; i > 0; --i) out.push_back(history_[(history_head_ + kHistory - i) % kHistory]);
    return out;
}

std::string StopEvent::Describe() const {
    char buf[128];
    switch (kind) {
        case None: return "";
        case Breakpoint: std::snprintf(buf, sizeof buf, "Breakpoint at $%04X", pc); break;
        case WatchRead:
            std::snprintf(buf, sizeof buf, "Watchpoint: read $%02X from $%04X (instruction at $%04X)", value, addr, pc);
            break;
        case WatchWrite:
            std::snprintf(buf, sizeof buf, "Watchpoint: wrote $%02X to $%04X (instruction at $%04X)", value, addr, pc);
            break;
        case StepDone: std::snprintf(buf, sizeof buf, "Stepped to $%04X", pc); break;
        case Timeout: std::snprintf(buf, sizeof buf, "Gave up stepping at $%04X (no return?)", pc); break;
    }
    return buf;
}

// PPM ("portable pixmap") is the simplest image format there is:
// a text header "P6 <width> <height> 255" followed by raw R,G,B bytes.
bool Machine::SaveScreenshot(const std::string& path) const {
    FILE* f = std::fopen(path.c_str(), "wb");
    if (!f) return false;
    const int w = monitor_.Width(), h = monitor_.Height();
    std::fprintf(f, "P6\n%d %d\n255\n", w, h);
    for (uint32_t px : monitor_.Frame()) {
        const unsigned char rgb[3] = {uint8_t(px >> 16), uint8_t(px >> 8), uint8_t(px)};
        std::fwrite(rgb, 1, 3, f);
    }
    std::fclose(f);
    return true;
}

#if VM_TRACE
void Machine::StartWaveform(const std::string& path) {
    StopWaveform();
    wave_ = new WaveWriter;
    top_->trace(wave_, 99);       // 99 = record signals up to 99 levels deep (all of them)
    wave_->open(path.c_str());
}

void Machine::StopWaveform() {
    if (!wave_) return;
    wave_->close();
    delete wave_;
    wave_ = nullptr;
}
#endif

// ----------------------------------------------------------------------------
// Headless tools
// ----------------------------------------------------------------------------

// `--bench [--switches N]`: simulate 3 seconds of hardware time, no window, and report speed.
int RunBenchmark(int argc, char** argv, int switches) {
    Machine m(argc, argv);
    m.SetSwitches(uint8_t(switches));
    m.Reset();
    // --short: a quick run (the training workload for profile-guided optimization, `make sim`).
    bool quick = false;
    for (int i = 1; i < argc; ++i) quick |= std::string(argv[i]) == "--short";
    const uint64_t n = uint64_t(kClockHz * (quick ? 0.5 : 3.0));
    auto measure = [&](const char* what) {
        const uint64_t cpu0 = m.CpuCycles();
        const auto t0 = std::chrono::steady_clock::now();
        m.Run(n);
        const double secs = std::chrono::duration<double>(std::chrono::steady_clock::now() - t0).count();
        const double hz = double(n) / secs;
        std::printf("  %-44s %5.2f MHz  (%3.0f%% of real)   %6.1f ns per clock   CPU advanced on %3.0f%% of clocks\n",
                    what, hz / 1e6, 100.0 * hz / kClockHz, 1e9 / hz, 100.0 * double(m.CpuCycles() - cpu0) / double(n));
        return 1e9 / hz;
    };

    // The same running machine, measured in several ways (changed only through
    // its pins: typing over the serial port, like a person would).
    std::printf("Simulation speed (master clock; real hardware = 25.175 MHz), BASIC at READY:\n");
    m.Run(uint64_t(kClockHz * 1.5));                               // boot to READY.
    const double ns_slow = measure("CPU at 3.15 MHz (power-on), analyzer on");
    m.Serial().Send("POKE 54785,3\r");                             // CPU speed: 25 MHz
    m.Run(uint64_t(kClockHz * 0.3));
    const double ns_fast = measure("CPU at 25.2 MHz (POKE 54785,3), analyzer on");
    m.Analyzer().enabled = false;
    const double ns_nola = measure("CPU at 25.2 MHz, analyzer off");
    std::printf("  -> the CPU working on every clock instead of every 8th: %+.1f ns per clock (%+.0f%%)\n",
                ns_fast - ns_slow, 100.0 * (ns_fast - ns_slow) / ns_slow);
    std::printf("  -> the logic analyzer recording every clock: %.1f ns per clock (%.0f%%)\n", ns_fast - ns_nola,
                100.0 * (ns_fast - ns_nola) / ns_fast);
    // Where does a clock's time go? (Verilator alone vs. our per-clock work.)
    if (!quick) {
        auto t0 = std::chrono::steady_clock::now();
        m.EvalOnlyClocks(n);
        const double ns_eval = std::chrono::duration<double>(std::chrono::steady_clock::now() - t0).count() * 1e9 / double(n);
        t0 = std::chrono::steady_clock::now();
        m.IdleEvals(n);
        const double ns_idle = std::chrono::duration<double>(std::chrono::steady_clock::now() - t0).count() * 1e9 / double(n);
        std::printf("  breakdown at 25 MHz, analyzer off: %.1f ns per clock =\n", ns_nola);
        std::printf("      %5.1f ns  Verilator: %s\n", ns_eval,
                    CanSkipFallingEdge<Vsystem_top___024root>::value ? "one eval() (rising edge; the falling one is skipped)"
                                                                      : "two eval() calls (falling + rising edge)");
        std::printf("      %5.1f ns     of which: an eval() where nothing changed (fixed cost per call)\n", ns_idle);
        std::printf("      %5.1f ns  lab bench per clock (monitor, serial, keys, bus probes)\n", ns_nola - ns_eval);
    }
    std::printf("Monitor: %s   (%llu frames shown)   LEDs=$%02X   PC=$%04X\n",
                m.Monitor().Status().Describe().c_str(), (unsigned long long)m.Monitor().Status().frames, m.Leds(),
                m.Cpu().pc);
    return 0;
}

// `--trace N [--switches S]`: a logic analyzer on the CPU bus. Prints the first
// N CPU bus cycles after reset: address, read or write, the data byte, and the
// registers right after that cycle.
int RunTrace(int argc, char** argv, int n, int switches) {
    Machine m(argc, argv);
    m.SetSwitches(uint8_t(switches));
    std::printf("cycle  addr  R/W data   PC    A  X  Y  SP  state\n");
    m.Reset();
    uint64_t serial = m.BusSerial();
    int printed = 0;
    while (printed < n) {
        m.Tick();
        if (m.BusSerial() == serial) continue;     // the CPU didn't move this clock
        serial = m.BusSerial();
        const BusCycle& b = m.LastBus();
        const CpuState c = m.Cpu();
        std::printf("%5d  %04X   %c  %02X    %04X  %02X %02X %02X  %02X   %2d\n", printed, b.addr,
                    b.write ? 'W' : 'R', b.data, c.pc, c.a, c.x, c.y, c.s, c.state);
        ++printed;
    }
    return 0;
}

// `--screenshot FILE.ppm [--frames N] [--switches N] [--type TEXT]`: run N frames, save the picture.
int RunScreenshot(int argc, char** argv, const std::string& path, int frames, int switches,
                  const std::string& type) {
    Machine m(argc, argv);
    m.SetSwitches(uint8_t(switches));
    m.Reset();
    std::string keys;                       // Enter = CR, as a terminal sends it
    for (char ch : type) keys += (ch == '\n') ? '\r' : ch;
    m.Serial().Send(keys);                  // flow control holds it back while the 6502 is busy
    m.Run(kClocksPerFrame * uint64_t(frames));
    std::printf("Monitor: %s\n", m.Monitor().Status().Describe().c_str());
    if (!m.SaveScreenshot(path)) {
        std::fprintf(stderr, "Could not write %s\n", path.c_str());
        return 1;
    }
    std::printf("Saved %s\n", path.c_str());
    return 0;
}

// Record the sound: run headless for `seconds` of SIMULATED time (as fast as
// this PC can) and save exactly what came out of the audio pins as a WAV file.
// `type` is typed over serial first (e.g. RUN"SIDPLAY" and a file name).
int RunWav(int argc, char** argv, const std::string& path, double seconds, const std::string& type) {
    Machine m(argc, argv);
    m.Reset();
    std::string keys;
    for (char ch : type) keys += (ch == '\n') ? '\r' : ch;
    m.Serial().Send(keys);
    std::vector<int16_t> all, part;
    const uint64_t total = uint64_t(seconds * kClockHz);
    const auto t0 = std::chrono::steady_clock::now();
    for (uint64_t done = 0; done < total; done += kClocksPerFrame) {
        m.Run(kClocksPerFrame);
        m.TakeAudio(part);
        all.insert(all.end(), part.begin(), part.end());
        const std::string said = m.Serial().TakeReceived();
        std::fwrite(said.data(), 1, said.size(), stderr);       // (what the Mirage 64 printed)
    }
    const double wall = std::chrono::duration<double>(std::chrono::steady_clock::now() - t0).count();
    const std::vector<uint8_t> wav = MakeWav(all, Machine::kAudioRate);
    FILE* f = std::fopen(path.c_str(), "wb");
    if (!f || std::fwrite(wav.data(), 1, wav.size(), f) != wav.size()) {
        std::fprintf(stderr, "Could not write %s\n", path.c_str());
        if (f) std::fclose(f);
        return 1;
    }
    std::fclose(f);
    std::printf("\nSaved %s: %.1f s of sound (%zu samples), simulated in %.1f s\n", path.c_str(),
                double(all.size()) / Machine::kAudioRate, all.size(), wall);
    return 0;
}

SidView ReadSid(const Machine& m) {
    const Vsystem_top___024root* r = m.Root();
    SidView v;
    for (int i = 0; i < 25; ++i) v.reg[i] = r->system_top__DOT__sid__DOT__r[i];
    for (int i = 0; i < 3; ++i) {
        v.env[i] = r->system_top__DOT__sid__DOT__env[i];
        v.wave[i] = r->system_top__DOT__sid__DOT__wave[i];
    }
    v.model_8580 = r->system_top__DOT__sid__DOT__model_8580;
    return v;
}

uint8_t ReadSidRegister(const Machine& m, int reg) {
    const SidView v = ReadSid(m);
    switch (reg) {
        case 25: case 26: return 0xFF;                    // paddles: none
        case 27: return uint8_t(v.wave[2] >> 4);         // OSC3
        case 28: return v.env[2];                        // ENV3
        case 29: return v.model_8580 ? 1 : 0;
        default: return 0;                               // write-only registers read as 0
    }
}

TimerView ReadTimer(const Machine& m) {
    const Vsystem_top___024root* r = m.Root();
    TimerView t;
    t.latch = r->system_top__DOT__timer__DOT__latch;
    t.count = r->system_top__DOT__timer__DOT__count;
    t.start = r->system_top__DOT__timer__DOT__start;
    t.one_shot = r->system_top__DOT__timer__DOT__one_shot;
    t.flag = r->system_top__DOT__timer__DOT__flag;
    t.mask = r->system_top__DOT__timer__DOT__mask;
    return t;
}

uint8_t ReadTimerRegister(const Machine& m, int reg) {
    const TimerView t = ReadTimer(m);
    switch (reg) {
        case 4: return uint8_t(t.count);
        case 5: return uint8_t(t.count >> 8);
        case 13: return uint8_t((t.flag && t.mask ? 0x80 : 0) | (t.flag ? 1 : 0));   // (Peek doesn't clear it)
        case 14: return uint8_t((t.one_shot ? 8 : 0) | (t.start ? 1 : 0));
        default: return 0;
    }
}
