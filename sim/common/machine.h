// ============================================================================
// Mirage 64 — the virtual machine on the lab bench (sim/common/machine.h)
// ============================================================================
// Machine = the Verilated hardware (Vsystem_top) + everything plugged into its
// pins (a VGA monitor, 3 switches) + the debugger's view of its insides
// (probes declared in rtl/mirage64.vlt). Shared by the native and the browser
// (WebAssembly) front-ends; they only differ in how they draw and loop.
//
// Debugging features (all simulation-only — they freeze/inspect the WHOLE board):
//   - instruction boundaries + execution history (last 256 instructions)
//   - breakpoints (stop before an instruction runs) and watchpoints (stop when
//     the CPU reads/writes an address range)
//   - stepping: clock, CPU cycle, instruction, step over (JSR), step out (RTS)
//   - a logic analyzer recording key signals on every clock
//   - memory peek (as the CPU sees it, I/O included) and poke (debug back door)
// ============================================================================
#pragma once

#include <cstdint>
#include <deque>
#include <string>
#include <type_traits>
#include <utility>
#include <vector>

#include "Vsystem_top.h"
#include "Vsystem_top___024root.h"   // internal signals made public by rtl/mirage64.vlt
#include "logic_analyzer.h"
#include "gamepads.h"
#include "memory_module.h"
#include "sd_card.h"
#include "serial_port.h"
#include "vga_monitor.h"
#include "verilated.h"

#if VM_TRACE_FST
#include "verilated_fst_c.h"      // compressed waveforms (needs liblz4-dev)
using WaveWriter = VerilatedFstC;
#elif VM_TRACE
#include "verilated_vcd_c.h"      // plain-text waveforms
using WaveWriter = VerilatedVcdC;
#endif

// The real hardware's system clock (VGA 640x480@60 pixel clock).
constexpr double kClockHz = 25'175'000.0;
// Clocks in one video frame (800 x 525) — handy for "step one frame".
constexpr uint64_t kClocksPerFrame = 800 * 525;
constexpr uint32_t kBankedMask = MemoryModule::kBytes - 1;   // banked RAM: 2 MB (on the memory module)

// CPU clock for each SPEED register setting (master clock / 8, 4, 2, 1).
constexpr double kCpuHz[4] = {kClockHz / 8, kClockHz / 4, kClockHz / 2, kClockHz};

// The serial console's speed (must match CLKS_PER_BIT in rtl/io/uart.v, within ~2%).
constexpr double kSerialBaud = 115200.0;

// A snapshot of the 6502's registers, read through the debug probes.
struct CpuState {
    uint16_t pc = 0;      // program counter (Arlet core: address of the NEXT byte to fetch)
    uint8_t a = 0, x = 0, y = 0, s = 0;
    uint8_t p = 0;        // status register: N V - B D I Z C
    uint8_t state = 0;    // the core's internal micro-step (12 = DECODE)
    uint16_t ab = 0;      // address bus right now
};

// One completed CPU bus cycle: what address, read or write, which byte.
struct BusCycle {
    uint16_t addr = 0;
    uint8_t data = 0;
    bool write = false;
};

// One line of execution history: an instruction, with the registers as they
// were when it started (i.e. after the previous instruction had finished).
struct InstrRecord {
    uint16_t pc = 0;
    uint8_t a = 0, x = 0, y = 0, s = 0, p = 0;
    uint64_t cpu_cycle = 0;
};

// Watchpoint: stop when the CPU reads and/or writes an address in [lo, hi].
struct Watch {
    bool enabled = true;
    uint16_t lo = 0, hi = 0;
    bool on_read = false, on_write = true;
};

struct StopConditions {
    std::vector<uint16_t> breakpoints;   // stop BEFORE an instruction at one of these runs
    std::vector<Watch> watches;
    bool Empty() const { return breakpoints.empty() && watches.empty(); }
};

// Why did the machine stop?
struct StopEvent {
    enum Kind { None, Breakpoint, WatchRead, WatchWrite, StepDone, Timeout } kind = None;
    uint16_t pc = 0;        // instruction involved
    uint16_t addr = 0;      // for watchpoints: the address accessed
    uint8_t value = 0;      // ... and the byte read/written
    std::string Describe() const;
};

// ---------------------------------------------------------------------------
// Skipping the falling-edge eval() (performance pass, measured ~15% faster)
// ---------------------------------------------------------------------------
// Nothing in the Mirage 64 happens on the clock's FALLING edge, but Verilator
// needs an eval() there anyway: it finds a rising edge by comparing clk with
// the value it remembered at the previous eval(). We can instead set that
// remembered value to 0 ourselves and call eval() once per clock.
// The remembered values are Verilator internals, so this only switches on if
// they exist under these names (a newer Verilator may rename them: then the
// normal two eval() calls are used, automatically). Waveform builds keep both
// edges, since the falling edge belongs in the picture.
template <typename R, typename = void>
struct CanSkipFallingEdge : std::false_type {};
template <typename R>
struct CanSkipFallingEdge<R, std::void_t<decltype(std::declval<R&>().__Vtrigprevexpr___TOP__clk__0),
                                         decltype(std::declval<R&>().__Vtrigprevexpr___TOP__clk__1)>>
    : std::bool_constant<!VM_TRACE> {};

class Machine {
public:
    Machine(int argc, char** argv);
    ~Machine();
    Machine(const Machine&) = delete;
    Machine& operator=(const Machine&) = delete;

    // Hold reset for a few clocks, then release (the reset button).
    void Reset();

    // ------------------------------------------------------------------------
    // One clock cycle, then let everything on the pins react.
    // ------------------------------------------------------------------------
    inline void Tick() {
        top_->clk = 0;
        if constexpr (CanSkipFallingEdge<Vsystem_top___024root>::value) {
            root_->__Vtrigprevexpr___TOP__clk__0 = 0;    // "clk was 0 at the last eval()"
            root_->__Vtrigprevexpr___TOP__clk__1 = 0;
        } else {
            top_->eval();
        }
        Dump();
        // Sample the CPU bus BEFORE the rising edge: these are the values of the
        // CPU cycle that this edge completes.
        const bool cpu_moves = root_->system_top__DOT__cpu_ce;
        uint16_t bus_addr = 0;
        bool bus_we = false;
        uint8_t bus_dout = 0;
        if (cpu_moves) {
            bus_addr = root_->system_top__DOT__cpu_addr;
            bus_we = root_->system_top__DOT__cpu_we;
            bus_dout = root_->system_top__DOT__cpu_dout;
            ++chip_activity_[root_->system_top__DOT__rd_src & 15];  // which chip the decoder selected
        }
        vram_busy_ += root_->system_top__DOT__vram_req;             // video memory in use this clock
        top_->clk = 1;
        top_->eval();         // rising edge: all `always @(posedge clk)` blocks run
        ++cycles_;
        Dump();
        if (cpu_moves) CpuStepped(bus_addr, bus_we, bus_dout);
        // The sound: a 16-bit sample on the audio pins, 48,000 times a second.
        if (top_->audio_valid) PushAudio(int16_t(top_->audio_sample));
        // The virtual USB-serial adapter watches uart_tx and drives uart_rx.
        top_->uart_rx = serial_.Clock(top_->uart_tx, !top_->uart_rts_n);
        // The virtual SD card watches the SPI pins and answers on MISO.
        top_->sd_miso = sd_.Clock(top_->sd_cs_n, top_->sd_sck, top_->sd_mosi);
        // The two virtual gamepads answer on DAT.
        top_->pad_dat = pads_.Clock(top_->pad_att_n, top_->pad_clk, top_->pad_cmd);
        // The memory module (the banked RAM) answers on xm_ack / xm_rdata.
        top_->xm_ack = xmem_.Clock(top_->xm_req, top_->xm_we, top_->xm_addr, top_->xm_wdata, top_->xm_rdata);
        // Key events onto the keyboard pins: a one-clock pulse each, a little apart.
        if (top_->key_valid) top_->key_valid = 0;
        else if (!keys_.empty() && ++key_gap_ >= kKeyGap) PresentKey();
        if (la_.enabled) RecordLogicAnalyzer();
        monitor_.Sample(top_->vga_hsync, top_->vga_vsync,
                        top_->vga_r, top_->vga_g, top_->vga_b);
    }

    // ---- Performance measurements only (--bench): the model without the lab bench.
    // The clock and eval() exactly as Tick() does them, nothing else.
    void EvalOnlyClocks(uint64_t n) {
        for (uint64_t i = 0; i < n; ++i) {
            top_->clk = 0;
            if constexpr (CanSkipFallingEdge<Vsystem_top___024root>::value) {
                root_->__Vtrigprevexpr___TOP__clk__0 = 0;
                root_->__Vtrigprevexpr___TOP__clk__1 = 0;
            } else {
                top_->eval();
            }
            top_->clk = 1;
            top_->eval();
        }
        cycles_ += n;
    }
    // eval() with no input changed: Verilator's fixed cost per call.
    void IdleEvals(uint64_t n) {
        for (uint64_t i = 0; i < n; ++i) top_->eval();
    }

    void Run(uint64_t n) {
        for (uint64_t i = 0; i < n; ++i) Tick();
    }

    // ---- Stepping ------------------------------------------------------------
    static constexpr uint8_t kStateDecode = 12;
    // Run master clocks until the CPU has advanced exactly once (8/4/2/1 clocks).
    void StepCpuCycle();
    // While paused: run on through the clocks where the CPU is frozen, up to the
    // clock on which its current bus cycle completes. The CPU does not move.
    // (At 3.15 MHz the 6502 advances on every 8th clock; on the 7 between, its
    // address outputs are still forming, e.g. $D1D1 on the way to $D101. The
    // hardware only uses them on the cpu_ce clock — and so should the Schematic.)
    void SettleToCpuEdge() {
        for (int i = 0; i < 16 && !root_->system_top__DOT__cpu_ce; ++i) Tick();
    }
    // Run until the next instruction boundary (see CpuStepped for the definition).
    void StepInstruction();
    // Like StepInstruction, but a JSR runs the whole subroutine. Stops early at
    // breakpoints/watchpoints in `sc`.
    StopEvent StepOver(const StopConditions& sc);
    // Run until the current subroutine returns (RTS/RTI back to the caller).
    StopEvent StepOut(const StopConditions& sc);

    // Run up to `max_clocks`, stopping early at a breakpoint or watchpoint.
    StopEvent RunWithStops(uint64_t max_clocks, const StopConditions& sc);

    // Run until the CPU "traps": executes the same instruction address several
    // times in a row (JMP * or a branch to itself) — how 6502 test programs say
    // "done" or "failed here". Gives up after max_cpu_cycles.
    struct TrapResult {
        bool trapped = false;
        uint16_t pc = 0;
        uint64_t cpu_cycles = 0, instructions = 0;
    };
    TrapResult RunUntilTrap(uint64_t max_cpu_cycles);

    // ---- Pins ----------------------------------------------------------------
    void SetSwitches(uint8_t sw) { top_->sw = sw & 7; }
    uint8_t Switches() const { return top_->sw; }
    bool Led() const { return top_->led; }
    uint8_t Leds() const { return top_->leds; }
    uint64_t Cycles() const { return cycles_; }
    const VgaMonitor& Monitor() const { return monitor_; }
    // The keyboard: queue key events (USB HID codes: 4 = A ... 40 = Enter; SDL's
    // scancodes are the same numbers). They reach the pins one at a time.
    void Key(uint8_t code, bool down) { keys_.push_back({code, down}); }
    size_t KeysQueued() const { return keys_.size(); }
    // The USB-serial adapter plugged into the UART pins (type to it, read from it).
    // The SD card socket: Sd().Insert(image) / Sd().Eject(). The card-detect pin
    // follows (call SyncCardDetect() after inserting/ejecting).
    SdCard& Sd() { return sd_; }
    // The two gamepads on the PMOD pins: Pads().buttons[0] = pad 1 (1 = pressed).
    Gamepads& Pads() { return pads_; }
    const Gamepads& Pads() const { return pads_; }
    MemoryModule& Xmem() { return xmem_; }            // the banked RAM's memory module
    const MemoryModule& Xmem() const { return xmem_; }
    const SdCard& Sd() const { return sd_; }
    void SyncCardDetect() { top_->sd_cd_n = sd_.Present() ? 0 : 1; }

    SerialPort& Serial() { return serial_; }
    // After a reset: run until BASIC has printed READY. (the memory test, ~0.5 s at the
    // power-on speed), plus a few ms for the cursor; at most max_ms. Returns what came
    // over the serial port. (Tests: instead of a fixed wait.)
    std::string RunUntilReady(int max_ms = 3000);
    const SerialPort& Serial() const { return serial_; }

    // The sound: the samples from the audio pins since the last call (48,000
    // per simulated second; at most ~10 s are kept if nobody takes them).
    void TakeAudio(std::vector<int16_t>& out) {
        out.clear();
        out.swap(audio_);
    }
    static constexpr int kAudioRate = 48000;
    uint64_t audio_samples = 0;       // all samples so far

    // ---- Debug view (simulation only) ----------------------------------------
    CpuState Cpu() const;
    uint64_t CpuCycles() const { return cpu_cycles_; }
    // Schematic tab: per chip, how many CPU cycles the address decoder selected it
    // (index = the decoder's rd_src code: 0 RAM, 1 kernel ROM, 2 sysctl, 3 UART,
    // 4 BASIC ROM, 5 video, 6 keyboard, 7 nothing), and clocks the video memory was busy.
    uint64_t ChipActivity(int src) const { return chip_activity_[src & 15]; }
    uint64_t VramBusy() const { return vram_busy_; }
    // Tests: make the simulated video memory slow and busy (rtl/video/vram.v): it says
    // "not now" at random and answers reads 1-16 clocks late, still in order. The
    // picture must not change.
    void SetVramStress(bool on) { root_->system_top__DOT__vram__DOT__stress = on; }
    uint64_t Instructions() const { return instructions_; }
    uint16_t InstrPc() const { return instr_pc_; }    // instruction now executing
    uint8_t CpuSpeed() const { return root_->system_top__DOT__cpu_speed; }
    const BusCycle& LastBus() const { return completed_bus_; }
    uint64_t BusSerial() const { return bus_serial_; }   // +1 per completed bus cycle

    // What the CPU would read at `addr`, without side effects: ROM, RAM, and the
    // I/O registers' current values ($FF where nothing answers — "open bus").
    uint8_t Peek(uint16_t addr) const;
    // Debug back door: change a byte of RAM (or of a ROM chip's contents).
    // Like a hardware debugger writing memory behind the CPU's back. Writes to
    // the I/O page go to the RAM underneath, not to the registers.
    void Poke(uint16_t addr, uint8_t value);

    // Execution history: the last kHistory instructions (oldest first).
    static constexpr size_t kHistory = 256;
    std::vector<InstrRecord> History(size_t n) const;

    LogicAnalyzer& Analyzer() { return la_; }
    const LogicAnalyzer& Analyzer() const { return la_; }

    Vsystem_top___024root* Root() const { return root_; }   // probes (read-only use!)
    Vsystem_top* Top() const { return top_; }               // the pins (tests: watch the wires)

    // Save the monitor's current picture as a PPM image file.
    bool SaveScreenshot(const std::string& path) const;

#if VM_TRACE
    // Waveform recording (only in builds made with --trace-fst/--trace-vcd, e.g. mirage64-wave).
    void StartWaveform(const std::string& path);
    void StopWaveform();
#endif

private:
    // Called once per CPU cycle, right after the rising edge that completed it.
    void CpuStepped(uint16_t addr, bool we, uint8_t dout);
    void PushAudio(int16_t s) {
        if (audio_.size() >= size_t(kAudioRate) * 10) audio_.erase(audio_.begin(), audio_.begin() + kAudioRate);
        audio_.push_back(s);
        ++audio_samples;
    }
    void RecordLogicAnalyzer();
    bool CheckWatches(const StopConditions& sc, StopEvent& ev) const;

    inline void Dump() {
#if VM_TRACE
        // Time in picoseconds: one master clock = 39,722 ps (25.175 MHz).
        if (wave_) wave_->dump(uint64_t(cycles_) * 39722 + (top_->clk ? 0 : 19861));
#endif
    }

    VerilatedContext* ctx_;
    Vsystem_top* top_;
    Vsystem_top___024root* root_;
    VgaMonitor monitor_{kClockHz};
    SerialPort serial_{kClockHz, kSerialBaud};
    SdCard sd_;
    Gamepads pads_;
    MemoryModule xmem_;
    std::vector<int16_t> audio_;

    struct KeyEvent { uint8_t code; bool down; };
    std::deque<KeyEvent> keys_;
    int key_gap_ = 0;
    static constexpr int kKeyGap = 256;            // clocks between events (~10 us)
    void PresentKey() {
        top_->key_code = keys_.front().code;
        top_->key_down = keys_.front().down;
        top_->key_valid = 1;
        keys_.pop_front();
        key_gap_ = 0;
    }
    LogicAnalyzer la_;

    uint64_t cycles_ = 0;
    uint64_t cpu_cycles_ = 0;
    uint64_t chip_activity_[16] = {};
    uint64_t vram_busy_ = 0;
    uint64_t instructions_ = 0;
    uint16_t instr_pc_ = 0;

    // Instruction boundary tracking (see CpuStepped).
    bool in_decode_ = false;
    uint16_t decode_pc_ = 0;

    // The last completed CPU bus cycle (with its data).
    BusCycle completed_bus_;
    uint64_t bus_serial_ = 0;      // +1 per completed bus cycle

    // Execution history ring.
    InstrRecord history_[kHistory];
    size_t history_head_ = 0;

#if VM_TRACE
    WaveWriter* wave_ = nullptr;
#endif
};

// Headless tools (no window): used by `--bench`, `--screenshot`, `--trace`.
int RunBenchmark(int argc, char** argv, int switches);
// `type`: text typed into the serial port first ("\n" = Enter), e.g. a BASIC session.
int RunWav(int argc, char** argv, const std::string& path, double seconds, const std::string& type);
int RunScreenshot(int argc, char** argv, const std::string& path, int frames, int switches,
                  const std::string& type = "");
int RunTrace(int argc, char** argv, int n, int switches);
// What the debugger can see inside the UART (for the panels; no side effects).
struct UartView {
    uint8_t status = 0;          // STATUS register as the CPU would read it now
    int rx_waiting = 0;          // bytes in the receive FIFO
    int tx_waiting = 0;          // bytes in the transmit FIFO
    uint8_t rx_front = 0;        // the byte a read of DATA would return
};
UartView ReadUart(const Machine& m);
// The video chip's register `reg` (0..31) as the CPU would read it, without
// side effects; and a byte of its video memory (17-bit address: map, font, palette).
uint8_t ReadVideoRegister(const Machine& m, int reg);
uint8_t PeekVram(const Machine& m, uint32_t addr);
// Which key types this ASCII character on a US keyboard: USB HID code, and
// whether Shift is needed ('\n' = Enter). False if no key types it.
bool AsciiToKey(char ch, uint8_t& code, bool& shift);
// The keyboard controller's register `reg` (0..63) as the CPU would read it.
uint8_t ReadKeyboardRegister(const Machine& m, int reg);
// The sound chip, seen from inside: every register as written (the CPU can't
// read most of them back), each voice's envelope level and waveform output.
struct SidView {
    uint8_t reg[25] = {};
    uint8_t env[3] = {};
    uint16_t wave[3] = {};
    bool model_8580 = false;
};
SidView ReadSid(const Machine& m);
// The sound chip's register `reg` (0..31) / the timer's (0..15) as the CPU would read them.
uint8_t ReadSidRegister(const Machine& m, int reg);
uint8_t ReadTimerRegister(const Machine& m, int reg);
struct TimerView {
    uint16_t latch = 0, count = 0;
    bool start = false, one_shot = false, flag = false, mask = false;
};
TimerView ReadTimer(const Machine& m);
// The text on the screen right now, read from video memory (30 rows; 80 or 40
// columns, following MODE and SCROLL). Non-ASCII characters become '.'.
std::vector<std::string> ScreenText(const Machine& m);
