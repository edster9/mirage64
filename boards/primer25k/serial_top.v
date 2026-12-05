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
// Pins (dock.cst + serial.cst): 50 MHz on E2, button on H11 (reset), serial on
// B3 (in) / C3 (out), LED on L6 (the heartbeat: the hardware is alive).
// ============================================================================

`default_nettype none

module primer25k_serial (
    input  wire clk50,
    input  wire btn_reset,
    input  wire uart_rx,
    output wire uart_tx,
    output wire led
);
    wire clk, reset;
    primer25k_clock clocks (.clk50(clk50), .btn_reset(btn_reset), .clk(clk), .reset(reset));

    system_top #(
        .VRAM_BITS(13),            // 8 KB: the text screen (32 rows x 256 bytes)
        .BANKED_BITS(10),          // (no SDRAM yet: a token 1 KB)
        .HAS_SOUND(0), .HAS_SPRITES(0), .HAS_LAYER0(0), .HAS_PADS(0)
    ) mirage64 (
        .clk(clk), .reset(reset), .sw(3'd0),
        .led(led), .leds(),
        .vga_hsync(), .vga_vsync(), .vga_r(), .vga_g(), .vga_b(),
        .uart_rx(uart_rx), .uart_tx(uart_tx), .uart_rts_n(),     // (the bridge has no flow control)
        .key_valid(1'b0), .key_code(8'd0), .key_down(1'b0),      // no keyboard: type over serial
        .sd_cs_n(), .sd_sck(), .sd_mosi(), .sd_miso(1'b1), .sd_cd_n(1'b1),   // no SD card
        .audio_sample(), .audio_valid(),
        .pad_att_n(), .pad_clk(), .pad_cmd(), .pad_dat(1'b1)
    );
endmodule

`default_nettype wire
