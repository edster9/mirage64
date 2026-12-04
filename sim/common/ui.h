// ============================================================================
// Mirage 64 — lab bench panels (sim/common/ui.h)
// ============================================================================
// The Dear ImGui panels, shared by the native and browser builds.
// The panels never touch the Machine directly: they read a Snapshot (what the
// machine is doing) and edit Controls (what the user wants). That boundary is
// shaped like a debug protocol: one day the same panels could talk to the real
// FPGA through a debug link, by filling the same Snapshot from the hardware.
// ============================================================================
#pragma once

#include <cstdint>
#include <string>
#include <utility>
#include <vector>

#include "disasm.h"
#include "imgui.h"
#include "logic_analyzer.h"
#include "machine.h"
#include "terminal.h"
#include "vga_monitor.h"

// Something the SD card panel wants done to the card (carried out by the
// simulation thread when the Mirage 64 isn't using the card).
struct SdRequest {
    enum Kind { Refresh, ChangeDir, Put, Get, MakeDir, Remove, Eject, Insert, NewCard } kind = Refresh;
    std::string path;                 // on the card (or: the image file, for Insert)
    std::vector<uint8_t> data;        // Put: the file's bytes
};
struct SdEntry {
    std::string name;
    uint32_t size = 0;
    bool dir = false;
};

// What the user wants (written by the panels).
struct UiControls {
    // Clock
    bool running = true;          // clock running?
    bool throttle = true;         // limit to real hardware speed?
    bool reset_pressed = false;   // reset button clicked this frame (one-shot)
    int switches = 0;             // the 3 board switches (0..7)

    // One-shot step requests (only meaningful while paused)
    uint64_t step_clocks = 0;     // master clocks
    int step_cpu = 0;             // CPU cycles
    int step_instr = 0;           // whole instructions
    int step_over = 0;            // instruction, but run through JSR subroutines
    int step_out = 0;             // run until the current subroutine returns

    // Stop conditions
    StopConditions stops;         // breakpoints + watchpoints

    // Memory viewer / editor
    uint16_t mem_addr = 0x0200;
    std::vector<std::pair<uint16_t, uint8_t>> pokes;   // one-shot memory writes

    // Logic analyzer view
    bool la_enabled = true;
    int la_span = 512;            // samples (master clocks) visible
    int la_offset = 0;            // how far back from the newest sample the view ends

    // Video
    bool show_live_frame = true;  // when paused: show the half-drawn frame + beam

    // Computer view: just the Mirage 64's screen, filling the window (else: the lab bench)
    bool computer_view = false;

    // Lab bench layout (remembered in the layout file)
    int video_scale = 2;          // VGA monitor: 1, 2, 3 = whole-number scale; 0 = fit the panel
    float ui_scale = 1.0f;        // interface size (text and widgets): 1.0 = 100%
    bool show_monitor = true, show_terminal = true, show_board = true, show_cpu = true, show_tools = true,
         show_schematic = true;
    // Schematic tab
    bool sch_live = true;          // colour wires by their logic values, show bus values
    bool sch_planned = true;       // show chips of later phases (dashed)
    bool sch_activity = true;      // chips glow by how busy they are
    bool fit_monitor_request = false;   // one-shot: size the monitor panel to the picture
    bool reset_layout = false;          // one-shot: View > Reset layout

    // Gamepads (Phase 10d): the keyboard can play pad 1 (F9); the mouse holds buttons down
    bool pad_keys = false;              // keyboard -> pad 1 (those keys then don't reach the Mirage 64)
    uint16_t pad_held[2] = {0, 0};      // buttons held by keys
    uint16_t pad_click[2] = {0, 0};     // buttons held by the mouse (on the board panel's pads)

    // Keyboard: while the VGA monitor panel has focus, your keys are the Mirage 64's
    bool keyboard_capture = false;                         // set by the monitor panel each frame
    std::vector<std::pair<uint8_t, bool>> key_events;      // one-shot: (USB HID code, pressed)

    // SD card panel
    std::vector<SdRequest> sd_requests;   // one-shot

    // Serial terminal
    std::string serial_in;        // one-shot: typed/pasted bytes to send to the Mirage 64
    bool serial_flow_control = true;   // the adapter obeys the Mirage 64's RTS ("pause!") wire
};

// What the machine is doing (read by the panels).
struct UiSnapshot {
    uint64_t cycles = 0;          // master clock cycles
    bool led = false;             // heartbeat LED
    uint8_t leds = 0;             // the 8 CPU-controlled LEDs
    double speed_hz = 0;          // measured simulation speed (master clock)
    MonitorStatus monitor;
    int beam_x = -1, beam_y = -1; // beam position on the picture

    CpuState cpu;                 // 6502 registers (debug probes)
    uint64_t cpu_cycles = 0;
    uint8_t cpu_speed = 0;        // SPEED register 0..3
    double cpu_hz = 0;            // measured CPU cycles per real second
    uint64_t instructions = 0;
    uint16_t instr_pc = 0;        // address of the instruction now executing
    std::vector<DisasmLine> disasm;    // listing from instr_pc onward
    BusCycle last_bus;

    uint16_t mem_base = 0;        // memory viewer: 256 bytes from mem_base
    uint8_t mem[256] = {};

    std::vector<InstrRecord> history;  // oldest first
    std::vector<std::string> history_text;

    std::vector<LaSample> la;     // logic analyzer window, oldest first
    uint64_t la_newest_clock = 0; // clock number of the newest sample in the buffer
    size_t la_stored = 0;         // samples available to scroll through

    UartView uart;                // the UART's registers and FIFOs
    uint8_t video_regs[64] = {};  // the video chip's registers $D000-$D03F (no side effects)
    unsigned video_raster = 0;    // the raster interrupt's line (write-only on the bus)
    // Interrupts (Phase 10)
    bool irq_line = false, irq_timer = false, irq_video = false;   // the IRQ line, and who pulls it
    uint16_t cinv = 0, cbinv = 0; // the kernel's RAM vectors ($0314 IRQ, $0316 BRK)
    uint16_t palette[256] = {};   // 0x0RGB
    uint16_t pad_read[2] = {0, 0};          // the gamepads' buttons as the chip last read them ($D700)
    uint8_t pad_present = 0;
    uint8_t sprite_attr[512] = {};          // the 64 sprites' attributes ($1F800)
    std::vector<uint8_t> sprite_image[64];  // each shown sprite's image (from video memory)
    uint8_t font[4096] = {};      // 256 characters x 16 rows
    uint64_t serial_sent = 0, serial_received = 0, serial_errors = 0;
    size_t serial_queued = 0;     // typed bytes the adapter hasn't sent yet
    bool serial_paused = false;   // ... because the Mirage 64 asked it to pause (RTS)

    // SD card (the panel's view of it)
    bool sd_present = false;
    std::string sd_image;              // the image file in the socket
    uint64_t sd_megabytes = 0, sd_reads = 0, sd_writes = 0, sd_free_kb = 0;
    // The sound chip, the timer, BANK (Phase 9)
    SidView sid;
    TimerView timer;
    uint8_t bank = 0;
    // Mirage Link (the virtual adapter offered to m64 over TCP)
    std::string link_status;
    bool link_connected = false;
    std::string sd_dir = "/";          // the directory listed
    std::vector<SdEntry> sd_list;
    std::string sd_message;            // what the last panel action did
    uint64_t sd_message_serial = 0;
    std::string sd_got_name;           // Get: a file to save on the PC ...
    std::vector<uint8_t> sd_got_data;
    uint64_t sd_got_serial = 0;        // (+1 per file)

    // Schematic tab
    std::vector<uint32_t> net_values;  // every net of the motherboard (generated table order)
    uint64_t chip_activity[16] = {};   // CPU cycles each chip was selected (Machine::ChipActivity)
    uint64_t vram_busy = 0;            // clocks the video memory was busy

    StopEvent last_stop;          // why the machine last stopped by itself
    uint64_t stop_serial = 0;     // +1 per stop (breakpoint, watchpoint, step done)
};

// ---- Shared by both front-ends ----------------------------------------------------
// Carry out step requests and memory pokes. Returns a stop event if a step
// finished or a breakpoint/watchpoint fired (kind None otherwise).
StopEvent ApplyRequests(Machine& m, UiControls& c);
// Run while "Running": honours breakpoints/watchpoints. Returns the stop event.
StopEvent RunMachine(Machine& m, const UiControls& c, uint64_t clocks);
// Copy the machine's state into a snapshot (everything except the measured
// speeds speed_hz / cpu_hz, which the GUI computes from cycle counts over time).
void FillSnapshot(const Machine& m, const UiControls& c, UiSnapshot& s, const Symbols* syms);
// Load labels (build/sw/rom.lbl) and hardware names (sw/include/mirage64.inc).
void LoadSymbols(Symbols& syms, const std::string& rom_lbl, const std::string& inc_file);

// ---- Platform hooks (set by each front-end) ---------------------------------------------
// The panels ask for these; native and browser do them differently.
struct UiPlatform {
    // Show a file chooser. purpose 0: a program to open (-> OpenProgram()),
    // 1: a file for the SD card (-> SdAddFile()). nullptr: the built-in file browser (native).
    void (*choose_file)(int purpose) = nullptr;
    // Save bytes as a file on the PC (browser: a download). nullptr: the built-in file browser.
    void (*save_file)(const std::string& name, const std::vector<uint8_t>& data) = nullptr;
    // Paste the PC's clipboard into the Mirage 64 (browser: asynchronous). nullptr: SDL's clipboard.
    void (*paste)() = nullptr;
    void (*toggle_fullscreen)() = nullptr;
    // Folders with example programs (.bas, .prg), listed in File > Examples.
    std::vector<std::string> example_dirs;
};
void SetUiPlatform(const UiPlatform& p);
// The PC's loudspeaker (owned by the front-end; Tools > Sound chip controls it). nullptr: none.
class AudioOut;
void SetUiAudio(AudioOut* audio);
void ToolsDevFullWindow(bool on);     // developer option (screenshots): Tools fills the window

// ---- Programs in and out ------------------------------------------------------------------
// A file arrived (dropped on the window, chosen, an example): load it into the
// Mirage 64 (see programs.h) and say what happened.
void OpenProgram(const std::string& name, const std::vector<uint8_t>& bytes, UiControls& c);
// Type text into the Mirage 64 (a paste), through the serial port (flow-controlled).
void PasteText(const char* text, UiControls& c);
// A PC file for the SD card: added to the directory the SD card panel shows.
void SdAddFile(const std::string& name, const std::vector<uint8_t>& data, UiControls& c);
// What the Mirage 64 sent over serial this frame (for File > Save program). Call once per frame.
void UiSerialReceived(const std::string& received);
// A short message for the user (shown for a few seconds in the menu bar / Computer view).
void UiStatus(const std::string& message);

// ---- Everything at once ------------------------------------------------------------------
// The Computer view (just the screen) or the lab bench (menu + all panels).
void DrawUi(ImTextureID texture, int w, int h, const UiSnapshot& s, Terminal& term, UiControls& c,
            const Symbols* syms);

// ---- Panels ---------------------------------------------------------------------------
// The scalable interface font (crisp at any size): for drawings that zoom.
ImFont* UiVectorFont();
void DrawBoardPanel(UiControls& c, const UiSnapshot& s);
void DrawCpuPanel(UiControls& c, const UiSnapshot& s, const Symbols* syms);
void DrawToolsPanel(UiControls& c, const UiSnapshot& s, const Symbols* syms);   // tabs
// Select a Tools tab from code (0 Memory, 1 History, 2 Logic analyzer, 3 Breakpoints, 4 Video chip, 5 SD card).
void SelectToolsTab(int tab);
// The VGA monitor: `texture` holds the picture (w x h), drawn at c.video_scale.
// When paused with "show frame in progress", a crosshair marks the beam.
void DrawMonitorPanel(ImTextureID texture, int w, int h, const UiSnapshot& s, bool paused_live, UiControls& c);
// Your PC's keyboard -> the Mirage 64's keyboard pins. Call for every SDL event:
// while the monitor panel has focus (c.keyboard_capture), key presses/releases
// become key events (SDL scancodes are USB HID codes). When it loses focus,
// keys still held are released, so none gets stuck.
void ForwardKeyEvent(const union SDL_Event& ev, UiControls& c);
// Give the monitor panel keyboard focus on the next frame (developer option --ui-keys).
void FocusMonitorPanel();
// The serial terminal: talks to the UART; what you type goes into c.serial_in.
void DrawTerminalPanel(const UiSnapshot& s, Terminal& term, UiControls& c);

// ---- Window, layout and settings --------------------------------------------------
// Where the main (SDL) window was, so the next start can put it back.
struct WindowPlacement {
    bool valid = false;            // false = nothing saved yet
    int x = 0, y = 0, w = 0, h = 0;
    bool maximized = false;
};
// Docking on, dark style, the two fonts. Call once after ImGui::CreateContext().
void InitUiStyle();
// Interface size (1.0 = 100%). Call every frame before NewFrame (cheap if unchanged).
void ApplyUiScale(float scale);
// A first guess for the interface size from the screen height (1080 lines = 100%).
float SuggestedUiScale(int display_h);
// Save/load our settings (video scale, interface size, window placement, ...)
// as a [Mirage64][Settings] section of Dear ImGui's layout file.
void InstallSettingsHandler(UiControls* c, WindowPlacement* w);
// The menu bar (View, Video) and the dock space all panels live in; builds the
// default arrangement on first run and on View > Reset layout. Call each frame
// after NewFrame, before the panels.
void DrawMainMenuAndDockspace(UiControls& c);
