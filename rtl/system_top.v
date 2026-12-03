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
//
// Memory map (Phase 4):
//   $0000-$9FFF  RAM
//   $A000-$BFFF  BASIC ROM (reads). Writes land in the RAM underneath, C64-style.
//   $C000-$CFFF  RAM
//   $D000-$DFFF  I/O page   ($D000-$D0FF: video chip — ports into video memory
//                            $D100-$D1FF: UART — data, status
//                            $D200-$D2FF: keyboard — key events, key state
//                            $D600-$D6FF: sysctl — LEDs, speed, switches, ID)
//   $E000-$FFFF  kernel ROM (reads). Writes land in the RAM underneath.
// ============================================================================

`default_nettype none

module system_top #(
    parameter ROM_FILE = "build/sw/rom.hex",  // 8 KB kernel ROM image at $E000 (made by `make rom`)
    parameter BASIC_FILE = "build/sw/basic.hex", // 8 KB BASIC ROM image at $A000
    parameter FONT_FILE   = "build/video/font.hex",       // video chip: power-on font
    parameter PAL_LO_FILE = "build/video/palette_lo.hex", // ... and palette
    parameter PAL_HI_FILE = "build/video/palette_hi.hex",
    parameter integer VRAM_BITS = 17,                     // video memory: 17 = 128 KB (SDRAM on the board)
    parameter RAM_FILE = "",                  // optional RAM contents at power-on (test builds)
    parameter [1:0] RESET_SPEED = 2'd0        // CPU speed after reset (0 = 3.15 MHz; tests use 3)
) (
    input  wire       clk,        // master clock: 25.175 MHz (the VGA pixel clock)
    input  wire       reset,      // active-high: while 1, the board is held in reset
    input  wire [2:0] sw,         // 3 board switches (test pattern; readable by the CPU)

    output wire       led,        // heartbeat LED (hardware alive)
    output wire [7:0] leds,       // 8 LEDs controlled by the 6502 ($D600)

    // VGA connector: 4-bit DACs per color, syncs active LOW in this mode.
    output wire       vga_hsync,
    output wire       vga_vsync,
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
    input  wire       key_down    // 1 = pressed, 0 = released
);

    // ========================================================================
    // Heartbeat LED: bit 23 of a free-running counter, ~1.5 blinks/s
    // ========================================================================
    reg [23:0] counter;

    always @(posedge clk) begin
        if (reset) counter <= 24'd0;
        else       counter <= counter + 24'd1;
    end

    assign led = counter[23];

    // ========================================================================
    // CPU clock enable: the 6502 runs on every 8th, 4th, 2nd or every clock
    // ========================================================================
    // Everything shares ONE clock (25.175 MHz). The CPU only advances on clocks
    // where cpu_ce = 1; on the others it is frozen (its RDY input is low).
    //
    //   speed 0: ce when count[2:0] == 0  -> every 8th clock -> 3.15 MHz (power-on)
    //   speed 1: ce when count[1:0] == 0  -> every 4th       -> 6.29 MHz
    //   speed 2: ce when count[0]   == 0  -> every 2nd       -> 12.6 MHz
    //   speed 3: ce always                -> every clock     -> 25.2 MHz
    //
    // Powers of two keep CPU cycles locked to the video: 800 pixels per line
    // = exactly 100 / 200 / 400 / 800 CPU cycles per scanline.
    wire [1:0] cpu_speed;
    reg  [2:0] ce_count;

    always @(posedge clk) begin
        if (reset) ce_count <= 3'd0;
        else       ce_count <= ce_count + 3'd1;
    end

    reg cpu_ce;
    always @(*) begin
        case (cpu_speed)
            2'd0:    cpu_ce = (ce_count[2:0] == 3'd0);
            2'd1:    cpu_ce = (ce_count[1:0] == 2'd0);
            2'd2:    cpu_ce = (ce_count[0]   == 1'b0);
            default: cpu_ce = 1'b1;
        endcase
    end

    // ========================================================================
    // The 6502 (Arlet Ottens' core, unmodified, in rtl/cpu/)
    // ========================================================================
    wire [15:0] cpu_addr;     // address bus
    wire [7:0]  cpu_dout;     // data the CPU is writing
    reg  [7:0]  cpu_din;      // data the CPU is reading
    wire        cpu_we;       // 1 = this cycle is a write

    cpu cpu (
        .clk   (clk),
        .reset (reset),
        .AB    (cpu_addr),
        .DI    (cpu_din),
        .DO    (cpu_dout),
        .WE    (cpu_we),
        .IRQ   (1'b0),        // no interrupt sources yet
        .NMI   (1'b0),
        .RDY   (cpu_ce)       // RDY = 0 freezes the CPU: our clock enable
    );

    // ========================================================================
    // Address decoder: who answers this address?
    // ========================================================================
    wire sel_rom    = (cpu_addr[15:13] == 3'b111);     // $E000-$FFFF
    wire sel_basic  = (cpu_addr[15:13] == 3'b101);     // $A000-$BFFF
    wire sel_io     = (cpu_addr[15:12] == 4'hD);       // $D000-$DFFF
    wire sel_video  = (cpu_addr[15:8]  == 8'hD0);      // $D000-$D0FF
    wire sel_uart   = (cpu_addr[15:8]  == 8'hD1);      // $D100-$D1FF
    wire sel_kbd    = (cpu_addr[15:8]  == 8'hD2);      // $D200-$D2FF
    wire sel_sysctl = (cpu_addr[15:8]  == 8'hD6);      // $D600-$D6FF

    // A write happens at the END of a CPU cycle: only on an enabled clock.
    wire bus_write  = cpu_we & cpu_ce;

    // ---- Reads with side effects, and the 6502's "dummy reads" -------------
    // Some registers change when READ: the UART's DATA removes the byte, the
    // video chip's DATA steps its address on. The NMOS 6502 has a famous quirk:
    // indexed stores like STA ($11),Y (BASIC's POKE) first READ the target
    // address, then write it. That throw-away read would remove a byte / step
    // the address. (The later WDC 65C02 CPU fixed this in the CPU.)
    //
    // Our fix on the motherboard: a read's side effect is COMMITTED one CPU
    // cycle later, and cancelled if that next cycle writes the same address —
    // the dummy-read-then-write pattern. The data itself is returned at once,
    // as always; only the side effect waits. Chips get `re` = "commit the
    // read of register re_addr now".
    reg        rd_pending;            // last CPU cycle read a side-effect register
    reg [15:0] rd_pending_addr;
    wire       side_effect_read = ~cpu_we & (sel_uart | sel_video);

    always @(posedge clk) begin
        if (reset)       rd_pending <= 1'b0;
        else if (cpu_ce) begin
            rd_pending      <= side_effect_read;
            rd_pending_addr <= cpu_addr;
        end
    end

    wire read_commit = cpu_ce & rd_pending & ~(cpu_we & (cpu_addr == rd_pending_addr));
    wire commit_uart  = read_commit & (rd_pending_addr[15:8] == 8'hD1);
    wire commit_video = read_commit & (rd_pending_addr[15:8] == 8'hD0);

    // ---- RAM: 64 KB. Every write outside the I/O page lands here, including
    //      writes to $E000-$FFFF (the RAM "under" the ROM).
    wire [7:0] ram_dout;

    ram #(.ADDR_BITS(16), .INIT_FILE(RAM_FILE)) ram (
        .clk  (clk),
        .en   (cpu_ce),
        .addr (cpu_addr),
        .we   (bus_write & ~sel_io),
        .din  (cpu_dout),
        .dout (ram_dout)
    );

    // ---- Kernel ROM: 8 KB at $E000
    wire [7:0] rom_dout;

    rom #(.ADDR_BITS(13), .INIT_FILE(ROM_FILE)) rom (
        .clk  (clk),
        .en   (cpu_ce),
        .addr (cpu_addr[12:0]),
        .dout (rom_dout)
    );

    // ---- BASIC ROM: 8 KB at $A000 (a second chip, like the C64's BASIC ROM)
    wire [7:0] basic_dout;

    rom #(.ADDR_BITS(13), .INIT_FILE(BASIC_FILE)) basic_rom (
        .clk  (clk),
        .en   (cpu_ce),
        .addr (cpu_addr[12:0]),
        .dout (basic_dout)
    );

    // ---- System registers at $D600
    wire [7:0] sysctl_dout;

    sysctl #(.RESET_SPEED(RESET_SPEED)) sysctl (
        .clk      (clk),
        .reset    (reset),
        .en       (cpu_ce),
        .addr     (cpu_addr[1:0]),
        .we       (bus_write & sel_sysctl),
        .din      (cpu_dout),
        .dout     (sysctl_dout),
        .leds     (leds),
        .speed    (cpu_speed),
        .switches (sw)
    );

    // ---- Serial port at $D100
    wire [7:0] uart_dout;

    uart uart (
        .clk   (clk),
        .reset (reset),
        .en    (cpu_ce),
        .addr  (cpu_addr[0]),
        .re    (commit_uart),
        .re_addr (rd_pending_addr[0]),
        .we    (bus_write & sel_uart),
        .din   (cpu_dout),
        .dout  (uart_dout),
        .rx    (uart_rx),
        .tx    (uart_tx),
        .rts_n (uart_rts_n)
    );

    // The video chip's read data (the chip itself is at the end of this file).
    wire [7:0] video_dout;

    // ---- Keyboard controller at $D200
    wire [7:0] kbd_dout;

    keyboard keyboard (
        .clk       (clk),
        .reset     (reset),
        .en        (cpu_ce),
        .addr      (cpu_addr[5:0]),
        .we        (bus_write & sel_kbd),
        .din       (cpu_dout),
        .dout      (kbd_dout),
        .key_valid (key_valid),
        .key_code  (key_code),
        .key_down  (key_down)
    );

    // ---- Read data selector -------------------------------------------------
    // Memories answer ONE CPU CYCLE after they see the address. So the selector
    // must also remember who was addressed one CPU cycle ago — otherwise, right
    // after the address changes, we'd route the answer from the wrong chip.
    // Like the memories, it only updates when the CPU advances (cpu_ce).
    localparam [2:0] SRC_RAM = 3'd0, SRC_ROM = 3'd1, SRC_SYS = 3'd2, SRC_UART = 3'd3, SRC_BASIC = 3'd4,
                     SRC_VIDEO = 3'd5, SRC_KBD = 3'd6, SRC_NONE = 3'd7;
    reg [2:0] rd_src;

    always @(posedge clk) begin
        if (!cpu_ce)         rd_src <= rd_src;
        else if (sel_rom)    rd_src <= SRC_ROM;
        else if (sel_basic)  rd_src <= SRC_BASIC;
        else if (sel_sysctl) rd_src <= SRC_SYS;
        else if (sel_uart)   rd_src <= SRC_UART;
        else if (sel_video)  rd_src <= SRC_VIDEO;
        else if (sel_kbd)    rd_src <= SRC_KBD;
        else if (sel_io)     rd_src <= SRC_NONE;     // unused I/O addresses
        else                 rd_src <= SRC_RAM;
    end

    always @(*) begin
        case (rd_src)
            SRC_RAM:  cpu_din = ram_dout;
            SRC_ROM:  cpu_din = rom_dout;
            SRC_SYS:  cpu_din = sysctl_dout;
            SRC_UART: cpu_din = uart_dout;
            SRC_BASIC: cpu_din = basic_dout;
            SRC_VIDEO: cpu_din = video_dout;
            SRC_KBD:   cpu_din = kbd_dout;
            default:  cpu_din = 8'hFF;               // nothing there: "open bus"
        endcase
    end

    // ========================================================================
    // Video: the video chip (Phase 5) — registers at $D000, its own memory,
    // the beam timing, and the monitor connector. (The Phase 1 test pattern is
    // inside it now: MODE bit 7 shows it, picked by the switches.)
    // ========================================================================
    video #(
        .VRAM_BITS   (VRAM_BITS),
        .FONT_FILE   (FONT_FILE),
        .PAL_LO_FILE (PAL_LO_FILE),
        .PAL_HI_FILE (PAL_HI_FILE)
    ) video (
        .clk     (clk),
        .reset   (reset),
        .en      (cpu_ce),
        .addr    (cpu_addr[4:0]),
        .re      (commit_video),
        .re_addr (rd_pending_addr[4:0]),
        .we      (bus_write & sel_video),
        .din     (cpu_dout),
        .dout    (video_dout),
        .sw      (sw),
        .hsync_n (vga_hsync),
        .vsync_n (vga_vsync),
        .r       (vga_r),
        .g       (vga_g),
        .b       (vga_b)
    );

endmodule

`default_nettype wire
