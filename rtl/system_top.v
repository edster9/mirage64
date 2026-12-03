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
//
// Memory map (Phase 4):
//   $0000-$9FFF  RAM
//   $A000-$BFFF  BASIC ROM (reads). Writes land in the RAM underneath, C64-style.
//   $C000-$CFFF  RAM
//   $D000-$DFFF  I/O page   ($D100-$D1FF: UART — data, status
//                            $D600-$D6FF: sysctl — LEDs, speed, switches, ID)
//   $E000-$FFFF  kernel ROM (reads). Writes land in the RAM underneath.
// ============================================================================

`default_nettype none

module system_top #(
    parameter ROM_FILE = "build/sw/rom.hex",  // 8 KB kernel ROM image at $E000 (made by `make rom`)
    parameter BASIC_FILE = "build/sw/basic.hex", // 8 KB BASIC ROM image at $A000
    parameter RAM_FILE = "",                  // optional RAM contents at power-on (test builds)
    parameter [1:0] RESET_SPEED = 2'd0        // CPU speed after reset (0 = 3.15 MHz; tests use 3)
) (
    input  wire       clk,        // master clock: 25.175 MHz (the VGA pixel clock)
    input  wire       reset,      // active-high: while 1, the board is held in reset
    input  wire [2:0] sw,         // 3 board switches (test pattern; readable by the CPU)

    output wire       led,        // heartbeat LED (hardware alive)
    output wire [7:0] leds,       // 8 LEDs controlled by the 6502 ($D600)

    // VGA connector: 4-bit DACs per color, syncs active LOW in this mode.
    output reg        vga_hsync,
    output reg        vga_vsync,
    output reg  [3:0] vga_r,
    output reg  [3:0] vga_g,
    output reg  [3:0] vga_b,

    // Serial port (to a USB-serial adapter / the lab bench's virtual one)
    input  wire       uart_rx,    // data coming IN to the Mirage 64
    output wire       uart_tx,    // data going OUT of the Mirage 64
    output wire       uart_rts_n  // flow control: 0 = "send more", 1 = "pause" (to the adapter's CTS)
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
    wire sel_uart   = (cpu_addr[15:8]  == 8'hD1);      // $D100-$D1FF
    wire sel_sysctl = (cpu_addr[15:8]  == 8'hD6);      // $D600-$D6FF

    // A write happens at the END of a CPU cycle: only on an enabled clock.
    wire bus_write  = cpu_we & cpu_ce;
    // Same for reads — needed only by chips where READING CHANGES SOMETHING
    // (the UART's data register removes the byte you read).
    wire bus_read   = ~cpu_we & cpu_ce;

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
        .re    (bus_read & sel_uart),
        .we    (bus_write & sel_uart),
        .din   (cpu_dout),
        .dout  (uart_dout),
        .rx    (uart_rx),
        .tx    (uart_tx),
        .rts_n (uart_rts_n)
    );

    // ---- Read data selector -------------------------------------------------
    // Memories answer ONE CPU CYCLE after they see the address. So the selector
    // must also remember who was addressed one CPU cycle ago — otherwise, right
    // after the address changes, we'd route the answer from the wrong chip.
    // Like the memories, it only updates when the CPU advances (cpu_ce).
    localparam [2:0] SRC_RAM = 3'd0, SRC_ROM = 3'd1, SRC_SYS = 3'd2, SRC_UART = 3'd3, SRC_BASIC = 3'd4,
                     SRC_NONE = 3'd7;
    reg [2:0] rd_src;

    always @(posedge clk) begin
        if (!cpu_ce)         rd_src <= rd_src;
        else if (sel_rom)    rd_src <= SRC_ROM;
        else if (sel_basic)  rd_src <= SRC_BASIC;
        else if (sel_sysctl) rd_src <= SRC_SYS;
        else if (sel_uart)   rd_src <= SRC_UART;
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
            default:  cpu_din = 8'hFF;               // nothing there: "open bus"
        endcase
    end

    // ========================================================================
    // Video (Phase 1): beam counter -> test pattern -> registered outputs
    // ========================================================================
    wire [9:0] beam_x, beam_y;
    wire       beam_active, hsync_n, vsync_n, frame_start;

    vga_timing timing (
        .clk         (clk),
        .reset       (reset),
        .x           (beam_x),
        .y           (beam_y),
        .active      (beam_active),
        .hsync_n     (hsync_n),
        .vsync_n     (vsync_n),
        .frame_start (frame_start)
    );

    reg [7:0] frame;

    always @(posedge clk) begin
        if (reset)            frame <= 8'd0;
        else if (frame_start) frame <= frame + 8'd1;
    end

    wire [3:0] pat_r, pat_g, pat_b;

    test_pattern pattern (
        .x     (beam_x),
        .y     (beam_y),
        .frame (frame),
        .sel   (sw),
        .r     (pat_r),
        .g     (pat_g),
        .b     (pat_b)
    );

    always @(posedge clk) begin
        vga_hsync <= hsync_n;
        vga_vsync <= vsync_n;
        vga_r     <= beam_active ? pat_r : 4'd0;
        vga_g     <= beam_active ? pat_g : 4'd0;
        vga_b     <= beam_active ? pat_b : 4'd0;
    end

endmodule

`default_nettype wire
