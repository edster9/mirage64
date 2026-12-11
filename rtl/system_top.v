// ============================================================================
// Mirage 64 — system_top.v  ("the motherboard")
// ============================================================================
// This is the top level of the *hardware*. Everything in rtl/ is synthesizable
// Verilog: it could be compiled onto an FPGA unchanged.
//
// The simulator (sim/) may only talk to this module through its PORTS, exactly
// like lab equipment clipped onto the pins of a real board. That is the
// "pin boundary" rule from ROADMAP.md. (Read-only debug probes are declared in
// rtl/mirage64.vlt — simulation only.)
//
// Phase 0: heartbeat LED.
// Phase 1: VGA output — beam counter + test patterns, 12-bit color.
// Phase 2: 6502 CPU + 64 KB RAM + 8 KB ROM + system registers + 8 LEDs.
// Phase 3: serial port (UART) — the console for the monitor ROM.
// Phase 4: BASIC ROM at $A000.
// Phase 5: the video chip at $D000 (VERA-style, its own 128 KB video memory).
// Phase 6: the keyboard controller at $D200 (key events from a USB keyboard).
// Phase 8: the SPI controller at $D500 (the SD card).
// Phase 6b: glue logic in its own modules (clock_gen, addr_decoder, data_mux),
//           video memory as its own chip — so the Schematic tab can draw it all.
// Phase 8b: reset_ctl — a BREAK on the serial line resets the board (Mirage Link).
// Phase 9: the sound chip at $D400 (SID-compatible), a C64-style timer at
//          $DC00, the C64 clock (clock_gen), ROMs that switch off (sysctl BANK).
// Phase 11: banked RAM: 2 MB more, seen 8 KB at a time at $A000 (RAMBANK $D605).
// Phase 10: interrupts: the timer and the video chip (raster line, end of the
//           picture) request them on one line, irq_line. The video chip's layers
//           and sprites. The gamepad controller at $D700.
// Phase 16: the math unit at $D300 (16 x 16 multiply, 32 / 16 divide).
//
// Memory map (Phase 4):
//   $0000-$9FFF  RAM
//   $A000-$BFFF  BASIC ROM (reads). Writes land in the RAM underneath, C64-style.
//   $C000-$CFFF  RAM
//   $D000-$DFFF  I/O page   ($D000-$D0FF: video chip — ports into video memory, interrupts
//                            $D100-$D1FF: UART — data, status
//                            $D200-$D2FF: keyboard — key events, key state
//                            $D300-$D3FF: math unit — multiply, divide
//                            $D400-$D4FF: sound chip (SID-compatible)
//                            $D500-$D5FF: SPI — the SD card
//                            $D600-$D6FF: sysctl — LEDs, speed, switches, ID, BANK
//                            $D700-$D7FF: gamepads (two PS2 pads)
//                            $D800-$D8FF: blitter — fills and copies into video memory
//                            $DC00-$DCFF: timer (the C64 CIA's timer A))
//   $E000-$FFFF  kernel ROM (reads). Writes land in the RAM underneath.
// ============================================================================

`default_nettype none

module system_top #(
    parameter ROM_FILE = "build/sw/rom.hex",  // 8 KB kernel ROM image at $E000 (made by `make rom`)
    parameter BASIC_FILE = "build/sw/basic.hex", // 8 KB BASIC ROM image at $A000
    parameter FONT_FILE   = "build/video/font.hex",       // video chip: power-on font
    parameter PAL_FILE    = "build/video/palette.hex",    // ... and palette (0000RRRR GGGGBBBB)
    parameter integer VRAM_BITS = 17,                     // video memory: 17 = 128 KB (SDRAM on the board)
    parameter         VRAM_EXTERNAL = 0,                  // 1: the video memory is on the memory module (vm_*)
    parameter RAM_FILE = "",                  // optional RAM contents at power-on (test builds)
    parameter [1:0] RESET_SPEED = 2'd0,       // CPU speed after reset (0 = 3.15 MHz; tests use 3)
    // The master clock's frequency. Everything timed in seconds is computed from it:
    // the serial port's bit time, the C64 clock (sound, timer), the key repeat. The
    // simulator runs the VGA pixel clock, 25.175 MHz; the board 25.0 (its PLL can't
    // make 25.175 or 25.2 within spec from its 50 MHz crystal: boards/primer25k/clock.v).
    parameter integer CLK_HZ = 25_175_000,
    // What built this machine (sysctl's BUILD register, $D606): 0 = the simulator,
    // 2 = the board, Gowin's tools (1 = the board, open-source tools: until Day 8)
    parameter [7:0] BUILD = 8'd0,
    // Build profiles (simulation speed): chips that aren't essential can be left
    // out of a simulation build (`make run PROFILE=lean`, or NO="sound sprites").
    // 0 = the chip is still there (its registers, its pins) but does nothing, and
    // the simulator drops its logic. The FPGA always gets the whole machine.
    parameter HAS_SOUND   = 1,                // the sound chip: silent
    parameter HAS_SPRITES = 1,                // the video chip's sprites: none drawn
    parameter HAS_LAYER0  = 1,                // the video chip's layer 0: off (layer 1, the text, stays)
    parameter HAS_PADS    = 1,                // the gamepad controller: no pads answer
    parameter HAS_MATH    = 1,                // the math unit ($D300): multiply, divide
    parameter HAS_BLIT    = 1                 // the blitter ($D800): draws into video memory
) (
    input  wire       clk,        // master clock: CLK_HZ (25.175 MHz in the simulator, the VGA pixel clock)
    input  wire       reset,      // active-high: while 1, the board is held in reset
    input  wire [2:0] sw,         // 3 board switches (test pattern; readable by the CPU)

    output wire       led,        // heartbeat LED (hardware alive)
    output wire [7:0] leds,       // 8 LEDs controlled by the 6502 ($D600)

    // VGA connector: 4-bit DACs per color, syncs active LOW in this mode.
    output wire       vga_hsync,
    output wire       vga_vsync,
    output wire       vga_de,     // 1 = a visible pixel (for HDMI: VGA doesn't need it)
    output wire [3:0] vga_r,
    output wire [3:0] vga_g,
    output wire [3:0] vga_b,

    // Serial port (to a USB-serial adapter / the lab bench's virtual one)
    input  wire       uart_rx,    // data coming IN to the Mirage 64
    output wire       uart_tx,    // data going OUT of the Mirage 64
    output wire       uart_rts_n, // flow control: 0 = "send more", 1 = "pause" (to the adapter's CTS)

    // Keyboard: key events (USB HID key codes). The simulator drives these from
    // your PC's keyboard; on the board, a USB keyboard host core in the board
    // wrapper does. (Board-neutral: this computer doesn't care where keys come from.)
    input  wire       key_valid,  // one-clock pulse: an event
    input  wire [7:0] key_code,   // which key (USB HID usage ID)
    input  wire       key_down,   // 1 = pressed, 0 = released

    // SD card socket (SPI). On the board: the PMOD_TF-CARD module.
    output wire       sd_cs_n,
    output wire       sd_sck,
    output wire       sd_mosi,
    input  wire       sd_miso,
    input  wire       sd_cd_n,    // card detect: 0 = a card is in the socket

    // Sound: 16-bit samples, 48,000 per second. The board wrapper sends them on
    // (HDMI audio on the Primer 25K); the lab bench plays them on the PC.
    output wire [15:0] audio_sample,
    output wire        audio_valid, // one-clock pulse: a new sample

    // Two PlayStation (PS2) gamepads. On the board: the Sipeed Game Module on PMOD 3.
    output wire [1:0]  pad_att_n,   // "attention", one per pad (low = the chip is talking to it)
    output wire        pad_clk,
    output wire        pad_cmd,     // chip -> pad
    input  wire        pad_dat,     // pad -> chip (pulled up: 1 when nothing answers)

    // The memory module: the 2 MB of banked RAM lives outside the computer (xmem.v).
    // On the board: the SDRAM module (a controller in the board wrapper); in the lab
    // bench, the simulator answers. One access at a time; xm_ack ends it.
    output wire        xm_req,
    output wire        xm_we,
    output wire [23:0] xm_addr,
    output wire [7:0]  xm_wdata,
    input  wire        xm_ack,
    input  wire [7:0]  xm_rdata,

    // The video memory, when it is on the memory module too (VRAM_EXTERNAL = 1: the
    // board's SDRAM). Ask (when ready), answers come later, in order (vram.v). With
    // VRAM_EXTERNAL = 0 (the lab bench) the video memory is inside: these are unused.
    output wire        vm_req,
    input  wire        vm_ready,
    output wire        vm_we,
    output wire [16:0] vm_addr,
    output wire [7:0]  vm_wdata,
    input  wire [7:0]  vm_rdata,
    input  wire        vm_rvalid
);

    // A motherboard is just wiring: every block below is a chip (a module),
    // and the wires between them are the nets declared here. The in-app
    // Schematic tab is drawn from exactly this file.

    // ---- The buses ----------------------------------------------------------
    wire [15:0] cpu_addr;     // address bus
    wire [7:0]  cpu_dout;     // data bus, CPU -> chips (writes)
    wire [7:0]  cpu_din;      // data bus, chips -> CPU (reads), via the data selector
    wire        cpu_we;       // 1 = this cycle is a write
    wire        cpu_ce;       // 1 = the CPU advances on this clock (its "phi2")
    wire [1:0]  cpu_speed;    // sysctl's SPEED register -> the clock generator
    wire [7:0]  bank;         // sysctl's BANK register: ROMs off, NTSC
    wire [7:0]  ram_bank;     // sysctl's RAMBANK: which 8 KB of banked RAM $A000 shows
    wire        c64_tick;     // the C64 clock (~1 MHz): sound chip + timer
    wire        cpu_irq;      // the interrupt request line: any chip asking
    wire        xmem_hold;    // the memory module (banked RAM) hasn't answered: the CPU waits ...
    wire        video_hold;   // ... or a video data port isn't ready
    wire        math_hold;    // ... or the math unit is still working on a result
    wire        blit_hold;    // ... or a GO waits for the blitter's running job
    wire        timer_irq, video_irq;   // ... the chips that may ask
    wire        cia2_nmi;               // (Day 9) the second timer chip: the NMI pin
    wire        restore_press, restore; // (Day 9) RESTORE (Page Up): the NMI pin too
    wire        nmi_line;               // (irq_line: timer 2 and RESTORE)

    // ========================================================================
    // Reset controller: the reset button, or a BREAK on the serial line
    // ========================================================================
    wire sys_reset;           // every chip's reset

    reset_ctl reset_ctl (
        .clk    (clk),
        .button (reset),
        .rx     (uart_rx),
        .reset  (sys_reset)
    );

    // ========================================================================
    // Clock generator: CPU clock enable + heartbeat LED
    // ========================================================================
    clock_gen #(.CLK_HZ(CLK_HZ)) clock_gen (
        .clk    (clk),
        .reset  (sys_reset),
        .speed    (cpu_speed),
        .ntsc     (bank[7]),
        .hold     (xmem_hold),
        .vhold    (video_hold),
        .mhold    (math_hold),
        .bhold    (blit_hold),
        .cpu_ce   (cpu_ce),
        .c64_tick (c64_tick),
        .led      (led)
    );

    // ========================================================================
    // The 6502 (Arlet Ottens' core, unmodified, in rtl/cpu/)
    // ========================================================================
    cpu cpu (
        .clk   (clk),
        .reset (sys_reset),
        .AB    (cpu_addr),
        .DI    (cpu_din),
        .DO    (cpu_dout),
        .WE    (cpu_we),
        .IRQ   (cpu_irq),     // the interrupt request line (irq_line below)
        .NMI   (nmi_line),    // timer 2 ($DD00) and RESTORE, as on the C64
        .RDY   (cpu_ce)       // RDY = 0 freezes the CPU: our clock enable
    );

    // ========================================================================
    // The interrupt request line: every chip's request, merged into one
    // ========================================================================
    irq_line irq_line (
        .timer (timer_irq),
        .video (video_irq),
        .irq   (cpu_irq),
        .timer2        (cia2_nmi),
        .restore_press (restore_press),
        .restore       (restore),
        .nmi           (nmi_line)
    );

    // ========================================================================
    // Address decoder: chip selects, write strobes, read commits
    // ========================================================================
    wire       ram_we, video_we, uart_we, kbd_we, sysctl_we, spi_we, sid_we, timer_we, cia2_we, port_we, banked_sel;
    wire       math_we, math_rd, blit_we;
    wire [3:0] rd_src;                 // who answers a read
    wire       video_re, uart_re, timer_re, cia2_re, rmw_write;   // read commits (dummy-read protection) ...
    wire       video_rd;                      // this CPU cycle reads the video chip
    wire [5:0] re_addr;                // ... of this register

    addr_decoder decoder (
        .clk       (clk),
        .reset     (sys_reset),
        .ce        (cpu_ce),
        .addr      (cpu_addr),
        .we        (cpu_we),
        .ram_we    (ram_we),
        .video_we  (video_we),
        .uart_we   (uart_we),
        .kbd_we    (kbd_we),
        .sysctl_we (sysctl_we),
        .spi_we    (spi_we),
        .sid_we    (sid_we),
        .timer_we  (timer_we),
        .cia2_we   (cia2_we),
        .port_we   (port_we),
        .math_we   (math_we),
        .blit_we   (blit_we),
        .math_rd   (math_rd),
        .banked_sel(banked_sel),
        .ram_bank  (ram_bank),
        .basic_off (bank[0]),
        .kernal_off(bank[1]),
        .src       (rd_src),
        .video_re  (video_re),
        .rmw_write (rmw_write),
        .video_rd  (video_rd),
        .uart_re   (uart_re),
        .timer_re  (timer_re),
        .cia2_re   (cia2_re),
        .re_addr   (re_addr)
    );

    // ---- Each chip's data output, gathered by the data selector at the end
    wire [7:0] ram_dout, rom_dout, basic_dout, sysctl_dout, uart_dout, video_dout, kbd_dout, spi_dout,
               sid_dout, timer_dout, pad_dout, banked_dout, math_dout, blit_dout, cia2_dout;
    // The video memory bus (the video chip <-> its memory; the blitter reads the answers too)
    wire        vram_req, vram_ready, vram_we, vram_rvalid;
    wire [16:0] vram_addr;
    wire [7:0]  vram_wdata, vram_rdata;
    // The blitter's ways: main RAM's second port, and its requests to video memory
    wire        blit_ram_en;
    wire [15:0] blit_ram_addr;
    wire [7:0]  blit_ram_data;
    wire        blit_vreq, blit_vwe, blit_vgrant, blit_vrvalid;
    wire [16:0] blit_vaddr;
    wire [7:0]  blit_vdata;

    // ========================================================================
    // Memory
    // ========================================================================
    // RAM: 64 KB. Every write outside the I/O page lands here, including
    // writes to $A000-$BFFF and $E000-$FFFF (the RAM "under" the ROMs).
    ram #(.ADDR_BITS(16), .INIT_FILE(RAM_FILE)) ram (
        .clk  (clk),
        .en   (cpu_ce),
        .addr (cpu_addr),
        .we   (ram_we),
        .din  (cpu_dout),
        .dout (ram_dout),
        .b_en   (blit_ram_en),
        .b_addr (blit_ram_addr),
        .b_dout (blit_ram_data)
    );

    // Kernel ROM: 8 KB at $E000
    rom #(.ADDR_BITS(13), .INIT_FILE(ROM_FILE)) rom (
        .clk  (clk),
        .en   (cpu_ce),
        .addr (cpu_addr[12:0]),
        .dout (rom_dout)
    );

    // Banked RAM: 2 MB seen through the window $A000-$BFFF, 8 KB at a time (RAMBANK),
    // on the memory module (the xm_* pins)
    xmem xmem (
        .clk      (clk),
        .reset    (sys_reset),
        .ce       (cpu_ce),
        .sel      (banked_sel),
        .we       (cpu_we),
        .bank     (ram_bank),
        .addr     (cpu_addr[12:0]),
        .din      (cpu_dout),
        .dout     (banked_dout),
        .hold     (xmem_hold),
        .xm_req   (xm_req),
        .xm_we    (xm_we),
        .xm_addr  (xm_addr),
        .xm_wdata (xm_wdata),
        .xm_ack   (xm_ack),
        .xm_rdata (xm_rdata)
    );

    // BASIC ROM: 8 KB at $A000 (a second chip, like the C64's BASIC ROM)
    rom #(.ADDR_BITS(13), .INIT_FILE(BASIC_FILE)) basic_rom (
        .clk  (clk),
        .en   (cpu_ce),
        .addr (cpu_addr[12:0]),
        .dout (basic_dout)
    );

    // ========================================================================
    // I/O chips
    // ========================================================================
    // System registers at $D600: LEDs, CPU speed, switches, machine ID, build, clock
    sysctl #(.RESET_SPEED(RESET_SPEED), .BUILD(BUILD), .CLK_HZ(CLK_HZ)) sysctl (
        .clk      (clk),
        .reset    (sys_reset),
        .en       (cpu_ce),
        .addr     (cpu_addr[2:0]),
        .we       (sysctl_we),
        .port_we  (port_we),
        .restore  (restore_press),
        .din      (cpu_dout),
        .dout     (sysctl_dout),
        .leds     (leds),
        .speed    (cpu_speed),
        .bank     (bank),
        .ram_bank (ram_bank),
        .switches (sw)
    );

    // Serial port at $D100
    uart #(.CLKS_PER_BIT((CLK_HZ + 57_600) / 115_200)) uart (   // (115200 baud, rounded)
        .clk     (clk),
        .reset   (sys_reset),
        .en      (cpu_ce),
        .addr    (cpu_addr[0]),
        .re      (uart_re),
        .re_addr (re_addr[0]),
        .we      (uart_we),
        .din     (cpu_dout),
        .dout    (uart_dout),
        .rx      (uart_rx),
        .tx      (uart_tx),
        .rts_n   (uart_rts_n)
    );

    // Keyboard controller at $D200
    keyboard #(.CLK_HZ(CLK_HZ)) keyboard (
        .clk       (clk),
        .reset     (sys_reset),
        .en        (cpu_ce),
        .addr      (cpu_addr[5:0]),
        .we        (kbd_we),
        .din       (cpu_dout),
        .dout      (kbd_dout),
        .key_valid (key_valid),
        .key_code  (key_code),
        .key_down  (key_down),
        .restore_press (restore_press),
        .restore   (restore)
    );

    // SPI controller at $D500: the SD card
    spi spi (
        .clk     (clk),
        .reset   (sys_reset),
        .en      (cpu_ce),
        .addr    (cpu_addr[0]),
        .we      (spi_we),
        .din     (cpu_dout),
        .dout    (spi_dout),
        .sd_cs_n (sd_cs_n),
        .sd_sck  (sd_sck),
        .sd_mosi (sd_mosi),
        .sd_miso (sd_miso),
        .sd_cd_n (sd_cd_n)
    );

    // Sound chip at $D400 (SID-compatible): samples out on the audio pins
    sid #(.ENABLE(HAS_SOUND)) sid (
        .clk          (clk),
        .reset        (sys_reset),
        .en           (cpu_ce),
        .addr         (cpu_addr[4:0]),
        .we           (sid_we),
        .din          (cpu_dout),
        .dout         (sid_dout),
        .tick         (c64_tick),
        .ntsc         (bank[7]),
        .sample       (audio_sample),
        .sample_valid (audio_valid)
    );

    // Timer at $DC00 (the C64 CIA's timer A): the beat for music players
    timer timer (
        .clk     (clk),
        .reset   (sys_reset),
        .en      (cpu_ce),
        .addr    (cpu_addr[3:0]),
        .we      (timer_we),
        .re      (timer_re),
        .re_addr (re_addr[3:0]),
        .din     (cpu_dout),
        .dout    (timer_dout),
        .tick    (c64_tick),
        .irq     (timer_irq)
    );

    // The second timer chip at $DD00 (Day 9), on the CPU's NMI pin as the C64's CIA 2:
    // C64 programs play sampled sound (speech) with it, thousands of NMIs a second
    timer cia2 (
        .clk     (clk),
        .reset   (sys_reset),
        .en      (cpu_ce),
        .addr    (cpu_addr[3:0]),
        .we      (cia2_we),
        .re      (cia2_re),
        .re_addr (re_addr[3:0]),
        .din     (cpu_dout),
        .dout    (cia2_dout),
        .tick    (c64_tick),
        .irq     (cia2_nmi)
    );

    // Math unit at $D300: 16 x 16 multiply, 32 / 16 divide, in 17 clocks
    mathu #(.ENABLE(HAS_MATH)) mathu (
        .clk     (clk),
        .reset   (sys_reset),
        .en      (cpu_ce),
        .addr    (cpu_addr[3:0]),
        .we      (math_we),
        .rd      (math_rd),
        .din     (cpu_dout),
        .dout    (math_dout),
        .hold    (math_hold)
    );

    // The blitter at $D800: fills and copies rectangles into video memory, from
    // main RAM (its second port), stretching or shrinking on the way (Phase 17)
    blitter #(.ENABLE(HAS_BLIT)) blitter (
        .clk      (clk),
        .reset    (sys_reset),
        .en       (cpu_ce),
        .addr     (cpu_addr[4:0]),
        .we       (blit_we),
        .din      (cpu_dout),
        .dout     (blit_dout),
        .hold     (blit_hold),
        .ram_en   (blit_ram_en),
        .ram_addr (blit_ram_addr),
        .ram_data (blit_ram_data),
        .vreq     (blit_vreq),
        .vwe      (blit_vwe),
        .vaddr    (blit_vaddr),
        .vdata    (blit_vdata),
        .vgrant   (blit_vgrant),
        .vrvalid  (blit_vrvalid),
        .vrdata   (vram_rdata)
    );

    // Gamepads at $D700: two PS2 pads, asked for their buttons ~90 times a second
    gamepad #(.ENABLE(HAS_PADS)) gamepad (
        .clk     (clk),
        .reset   (sys_reset),
        .en      (cpu_ce),
        .tick    (c64_tick),
        .addr    (cpu_addr[3:0]),
        .dout    (pad_dout),
        .att_n   (pad_att_n),
        .pad_clk (pad_clk),
        .cmd     (pad_cmd),
        .dat     (pad_dat)
    );

    // ========================================================================
    // Video: the video chip at $D000 and its own memory
    // ========================================================================
    // (the video memory bus, vram_*: declared with the blitter's wires, above)
    video #(
        .HAS_SPRITES (HAS_SPRITES),
        .HAS_LAYER0  (HAS_LAYER0),
        .FONT_FILE   (FONT_FILE),
        .PAL_FILE    (PAL_FILE)
    ) video (
        .clk         (clk),
        .reset       (sys_reset),
        .en          (cpu_ce),
        .addr        (cpu_addr[5:0]),
        .re          (video_re),
        .re_addr     (re_addr),
        .we          (video_we),
        .rmw         (rmw_write),
        .rd          (video_rd),
        .din         (cpu_dout),
        .dout        (video_dout),
        .hold        (video_hold),
        .sw          (sw),
        .irq         (video_irq),
        .vram_req    (vram_req),
        .vram_ready  (vram_ready),
        .vram_we     (vram_we),
        .vram_addr   (vram_addr),
        .vram_wdata  (vram_wdata),
        .vram_rdata  (vram_rdata),
        .vram_rvalid (vram_rvalid),
        .blt_vreq    (blit_vreq),
        .blt_vwe     (blit_vwe),
        .blt_vaddr   (blit_vaddr),
        .blt_vdata   (blit_vdata),
        .blt_vgrant  (blit_vgrant),
        .blt_vrvalid (blit_vrvalid),
        .hsync_n     (vga_hsync),
        .vsync_n     (vga_vsync),
        .de          (vga_de),
        .r           (vga_r),
        .g           (vga_g),
        .b           (vga_b)
    );

    // Video memory: 128 KB. In the lab bench, here (vram.v); on the board, on the
    // memory module with the banked RAM (the vm_* pins). (With VRAM_EXTERNAL the
    // inside one's outputs go nowhere, so synthesis leaves it out.)
    wire       int_ready, int_rvalid;
    wire [7:0] int_rdata;
    vram #(.ADDR_BITS(VRAM_BITS)) vram (
        .clk    (clk),
        .req    (vram_req & ~VRAM_EXTERNAL[0]),
        .ready  (int_ready),
        .we     (vram_we),
        .addr   (vram_addr),
        .wdata  (vram_wdata),
        .rdata  (int_rdata),
        .rvalid (int_rvalid)
    );
    assign vm_req      = vram_req & VRAM_EXTERNAL[0];
    assign vm_we       = vram_we;
    assign vm_addr     = vram_addr;
    assign vm_wdata    = vram_wdata;
    assign vram_ready  = VRAM_EXTERNAL ? vm_ready  : int_ready;
    assign vram_rdata  = VRAM_EXTERNAL ? vm_rdata  : int_rdata;
    assign vram_rvalid = VRAM_EXTERNAL ? vm_rvalid : int_rvalid;

    // ========================================================================
    // Data selector: which chip's output reaches the CPU's data input
    // ========================================================================
    data_mux data_mux (
        .clk    (clk),
        .ce     (cpu_ce),
        .src    (rd_src),
        .ram    (ram_dout),
        .rom    (rom_dout),
        .sysctl (sysctl_dout),
        .uart   (uart_dout),
        .basic  (basic_dout),
        .video  (video_dout),
        .kbd    (kbd_dout),
        .spi    (spi_dout),
        .sid    (sid_dout),
        .timer  (timer_dout),
        .pad    (pad_dout),
        .banked (banked_dout),
        .math   (math_dout),
        .blit   (blit_dout),
        .cia2   (cia2_dout),
        .dout   (cpu_din)
    );

endmodule

`default_nettype wire
