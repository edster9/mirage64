// ============================================================================
// Mirage 64 — "first light": the computer without a monitor (boards/primer25k/serial_top.v)
// ============================================================================
// The whole Mirage 64 (system_top.v, unchanged) on the bare Tang Primer 25K,
// before any modules arrive: the 6502, 64K of RAM, the BASIC and kernel ROMs,
// the timer, the serial port. You talk to it through the dock's USB-C port,
// which has a USB-serial bridge built in (115,200 baud, 8N1): BASIC answers
// there, exactly as in Phase 4.
//
// Left out (build profile): the sound chip, the sprites, layer 0, the gamepads;
// the video chip's picture isn't connected to anything, so the tools drop it.
// What stays of the video chip: its registers and 8 KB of video memory, because
// the kernel keeps the text screen there and the line editor reads your line
// back from it when you press Enter (even when you typed it over serial).
//
// Pins (serial.cst): 50 MHz on E2, button on H11 (reset), serial on B3 (in) /
// C3 (out), LED on L6 (the heartbeat). And Sipeed's PMOD modules, as in their
// own pmod_digitalTube-2bit example:
//   8 LEDs (G11 row)        <- the LED register $D600   (POKE 54784,n)
//   2-digit display (A11)   <- the same register, in hex (POKE 54784,66 shows 42)
//   4 switches (F5 row)     -> the switches register $D602 (PEEK(54786)), bits 2..0
// And the SDRAM module on the 2x20 header (pins from Sipeed's LiteX example):
// the banked RAM, through sdram.v.
// The modules' LEDs and segments light on a 0: inverted here.
// ============================================================================

`default_nettype none

module primer25k_serial (
    input  wire clk50,
    input  wire btn_reset,
    input  wire uart_rx,
    output wire uart_tx,
    output wire led,
    output wire [7:0] pmod_led,   // the 8-LED module (0 = lit)
    output wire [6:0] pmod_seg,   // the 2-digit display's segments (0 = lit)
    output wire       pmod_sel,   // ... which digit (1 = left)
    input  wire [3:0] pmod_sw,    // the switches

    // Sipeed's SDRAM module on the 2x20 header: the banked RAM (2 MB of its 32)
    output wire        sdram_clk,
    output wire        sdram_cs_n,
    output wire        sdram_ras_n,
    output wire        sdram_cas_n,
    output wire        sdram_we_n,
    output wire [1:0]  sdram_ba,
    output wire [12:0] sdram_a,
    output wire [1:0]  sdram_dqm,
    inout  wire [15:0] sdram_dq
);
    wire [7:0]  leds;
    wire        xm_req, xm_we, xm_ack;
    wire [23:0] xm_addr;
    wire [7:0]  xm_wdata, xm_rdata;
    wire clk, reset;
    primer25k_clock clocks (.clk50(clk50), .btn_reset(btn_reset), .clk(clk), .reset(reset));

    system_top #(
        .VRAM_BITS(13),            // 8 KB: the text screen (32 rows x 256 bytes)
        .HAS_SOUND(0), .HAS_SPRITES(0), .HAS_LAYER0(0), .HAS_PADS(0)
    ) mirage64 (
        .clk(clk), .reset(reset), .sw(pmod_sw[2:0]),
        .led(led), .leds(leds),
        .vga_hsync(), .vga_vsync(), .vga_r(), .vga_g(), .vga_b(),
        .uart_rx(uart_rx), .uart_tx(uart_tx), .uart_rts_n(),     // (the bridge has no flow control)
        .key_valid(1'b0), .key_code(8'd0), .key_down(1'b0),      // no keyboard: type over serial
        .sd_cs_n(), .sd_sck(), .sd_mosi(), .sd_miso(1'b1), .sd_cd_n(1'b1),   // no SD card
        .audio_sample(), .audio_valid(),
        .pad_att_n(), .pad_clk(), .pad_cmd(), .pad_dat(1'b1),
        .xm_req(xm_req), .xm_we(xm_we), .xm_addr(xm_addr), .xm_wdata(xm_wdata), .xm_ack(xm_ack), .xm_rdata(xm_rdata)
    );

    // The memory module's plug -> the SDRAM controller -> the SDRAM module
    sdram sdram (
        .clk(clk), .reset(reset),
        .xm_req(xm_req), .xm_we(xm_we), .xm_addr(xm_addr), .xm_wdata(xm_wdata), .xm_ack(xm_ack), .xm_rdata(xm_rdata),
        .sdram_clk(sdram_clk), .sdram_cs_n(sdram_cs_n), .sdram_ras_n(sdram_ras_n), .sdram_cas_n(sdram_cas_n),
        .sdram_we_n(sdram_we_n), .sdram_ba(sdram_ba), .sdram_a(sdram_a), .sdram_dqm(sdram_dqm), .sdram_dq(sdram_dq)
    );

    assign pmod_led = ~leds;
    hex_display display (.clk(clk), .value(leds), .seg(pmod_seg), .sel(pmod_sel));
endmodule

`default_nettype wire
