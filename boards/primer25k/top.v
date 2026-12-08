// ============================================================================
// Mirage 64 — the board wrapper for the Sipeed Tang Primer 25K (boards/primer25k/top.v)
// ============================================================================
// system_top.v is the whole computer, and it never changes for a board. This
// file is the "socket" it plugs into on one particular board:
//
//   - the CLOCK: the board has a 50 MHz crystal; a PLL makes the computer's
//     25.2 MHz master clock from it (the VGA pixel clock; 25.175 is the
//     official value, monitors accept 25.2). The PLL's oscillator runs at
//     1,260 MHz, so later it can also give exactly 5 x 25.2 = 126 MHz for the
//     HDMI serializer (Phase 12).
//   - RESET: held while the PLL isn't locked yet, and for ~2.6 ms after
//     (65,536 clocks), or while the reset button is pressed.
//   - the PINS: system_top's pins go to the board's connectors (see the .cst).
//
// NOT DONE YET (Phase 11.5 / 12): this first version is for `make pnr` — does
// the computer fit the chip, and does it meet 25.2 MHz? Some of its pins have
// stand-ins until their real parts are written:
//   - video: the syncs, and the 12 color bits folded into one pin (the HDMI
//     encoder replaces them: PMOD_DVI);
//   - keyboard: key events come in on stand-in pins, the code bit by bit (the
//     USB host core will make them from the USB keyboard);
//   - sound: the samples are folded into one stand-in pin (HDMI audio later).
// The stand-ins keep the chips behind them from being optimized away, so the
// size and timing reports are honest.
// ============================================================================

`default_nettype none

module primer25k_top (
    input  wire       clk50,       // 50 MHz crystal (pin E2)
    input  wire       btn_reset,   // reset button, 1 = pressed

    input  wire [2:0] sw,
    output wire       led,
    output wire [7:0] leds,

    output wire       vga_hsync,   // stand-ins for the HDMI encoder: the syncs ...
    output wire       vga_vsync,
    output wire       vga_fold,    // ... and every color bit folded into one pin

    input  wire       uart_rx,
    output wire       uart_tx,
    output wire       uart_rts_n,

    input  wire       key_valid,   // stand-ins for the USB keyboard host core:
    input  wire       key_serial,  // the key code comes in bit by bit (a shift register)

    output wire       sd_cs_n,
    output wire       sd_sck,
    output wire       sd_mosi,
    input  wire       sd_miso,
    input  wire       sd_cd_n,

    output wire       audio_out,   // stand-in for HDMI audio

    output wire [1:0] pad_att_n,
    output wire       pad_clk,
    output wire       pad_cmd,
    input  wire       pad_dat,

    // Sipeed's SDRAM module on the 2x20 header: the banked RAM
    output wire        sdram_clk,
    output wire        sdram_cs_n,
    output wire        sdram_ras_n,
    output wire        sdram_cas_n,
    output wire        sdram_we_n,
    output wire [1:0]  sdram_ba,
    output wire [12:0] sdram_a,
    inout  wire [7:0]  sdram_dq
);

    // ---- Clock and reset (clock.v): 50 MHz -> PLL -> 25.2 MHz ----------------------
    wire clk, reset;
    primer25k_clock clocks (.clk50(clk50), .btn_reset(btn_reset), .clk(clk), .reset(reset));

    // ---- The computer ---------------------------------------------------------------
    wire [15:0] audio_sample;
    wire        audio_valid;

    wire [3:0]  vga_r, vga_g, vga_b;
    wire        xm_req, xm_we, xm_ack;
    wire [23:0] xm_addr;
    wire [7:0]  xm_wdata, xm_rdata;
    reg  [8:0]  key_shift = 9'd0;          // {key_down, key_code}, shifted in from key_serial
    always @(posedge clk) key_shift <= {key_shift[7:0], key_serial};

    system_top mirage64 (
        .clk(clk), .reset(reset), .sw(sw),
        .led(led), .leds(leds),
        .vga_hsync(vga_hsync), .vga_vsync(vga_vsync), .vga_r(vga_r), .vga_g(vga_g), .vga_b(vga_b),
        .uart_rx(uart_rx), .uart_tx(uart_tx), .uart_rts_n(uart_rts_n),
        .key_valid(key_valid), .key_code(key_shift[7:0]), .key_down(key_shift[8]),
        .sd_cs_n(sd_cs_n), .sd_sck(sd_sck), .sd_mosi(sd_mosi), .sd_miso(sd_miso), .sd_cd_n(sd_cd_n),
        .audio_sample(audio_sample), .audio_valid(audio_valid),
        .pad_att_n(pad_att_n), .pad_clk(pad_clk), .pad_cmd(pad_cmd), .pad_dat(pad_dat),
        .xm_req(xm_req), .xm_we(xm_we), .xm_addr(xm_addr), .xm_wdata(xm_wdata), .xm_ack(xm_ack), .xm_rdata(xm_rdata)
    );

    // Stand-in for the HDMI encoder: every color bit reaches a pin
    reg color_fold = 1'b0;
    always @(posedge clk) color_fold <= ^{vga_r, vga_g, vga_b};
    assign vga_fold = color_fold;

    // The banked RAM: the SDRAM controller and Sipeed's SDRAM module
    sdram #(.DQ_BITS(8)) sdram (
        .clk(clk), .reset(reset),
        .xm_req(xm_req), .xm_we(xm_we), .xm_addr(xm_addr), .xm_wdata(xm_wdata), .xm_ack(xm_ack), .xm_rdata(xm_rdata),
        .sdram_clk(sdram_clk), .sdram_cs_n(sdram_cs_n), .sdram_ras_n(sdram_ras_n), .sdram_cas_n(sdram_cas_n),
        .sdram_we_n(sdram_we_n), .sdram_ba(sdram_ba), .sdram_a(sdram_a), .sdram_dqm(), .sdram_dq(sdram_dq)
        // TODO: sdram_dqm needs balls L8/L7 (header pins 29/30), now the pads' stand-ins
    );

    // Stand-in for HDMI audio: every bit of every sample reaches a pin
    reg audio_fold = 1'b0;
    always @(posedge clk) if (audio_valid) audio_fold <= ^audio_sample;
    assign audio_out = audio_fold;

endmodule

`default_nettype wire
