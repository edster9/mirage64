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
//   - video: plain VGA-style pins (the HDMI encoder replaces them: PMOD_DVI);
//   - keyboard: key events come in on stand-in pins (the USB host core will
//     make them from the USB keyboard);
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

    output wire       vga_hsync,
    output wire       vga_vsync,
    output wire [3:0] vga_r,
    output wire [3:0] vga_g,
    output wire [3:0] vga_b,

    input  wire       uart_rx,
    output wire       uart_tx,
    output wire       uart_rts_n,

    input  wire       key_valid,   // stand-ins for the USB keyboard host core
    input  wire [7:0] key_code,
    input  wire       key_down,

    output wire       sd_cs_n,
    output wire       sd_sck,
    output wire       sd_mosi,
    input  wire       sd_miso,
    input  wire       sd_cd_n,

    output wire       audio_out,   // stand-in for HDMI audio

    output wire [1:0] pad_att_n,
    output wire       pad_clk,
    output wire       pad_cmd,
    input  wire       pad_dat
);

    // ---- The clock: 50 MHz -> PLL -> 25.2 MHz ---------------------------------
    // f_VCO = 50 MHz / IDIV x MDIV = 50 / 5 x 126 = 1,260 MHz;  CLKOUT0 = VCO / 50 = 25.2 MHz
    wire clk;
    wire pll_lock;
    PLLA #(
        .FCLKIN("50"),
        .IDIV_SEL(5),
        .FBDIV_SEL(1),
        .MDIV_SEL(126),
        .ODIV0_SEL(50),
        .CLKOUT0_EN("TRUE")
    ) pll (
        .CLKIN(clk50), .CLKFB(1'b0), .RESET(1'b0), .PLLPWD(1'b0), .RESET_I(1'b0), .RESET_O(1'b0),
        .PSSEL(3'd0), .PSDIR(1'b0), .PSPULSE(1'b0), .SSCPOL(1'b0), .SSCON(1'b0),
        .SSCMDSEL(7'd0), .SSCMDSEL_FRAC(3'd0), .MDCLK(1'b0), .MDOPC(2'd0), .MDAINC(1'b0),
        .MDWDI(8'd0), .MDRDO(), .LOCK(pll_lock),
        .CLKOUT0(clk), .CLKOUT1(), .CLKOUT2(), .CLKOUT3(), .CLKOUT4(), .CLKOUT5(), .CLKOUT6(),
        .CLKFBOUT()
    );

    // ---- Reset: until the PLL is locked, then 65,536 more clocks ------------------
    reg [16:0] por = 17'd0;                // (bit 16 = done)
    always @(posedge clk) begin
        if (!pll_lock || btn_reset) por <= 17'd0;
        else if (!por[16]) por <= por + 17'd1;
    end
    wire reset = !por[16];

    // ---- The computer ---------------------------------------------------------------
    wire [15:0] audio_sample;
    wire        audio_valid;

    system_top mirage64 (
        .clk(clk), .reset(reset), .sw(sw),
        .led(led), .leds(leds),
        .vga_hsync(vga_hsync), .vga_vsync(vga_vsync), .vga_r(vga_r), .vga_g(vga_g), .vga_b(vga_b),
        .uart_rx(uart_rx), .uart_tx(uart_tx), .uart_rts_n(uart_rts_n),
        .key_valid(key_valid), .key_code(key_code), .key_down(key_down),
        .sd_cs_n(sd_cs_n), .sd_sck(sd_sck), .sd_mosi(sd_mosi), .sd_miso(sd_miso), .sd_cd_n(sd_cd_n),
        .audio_sample(audio_sample), .audio_valid(audio_valid),
        .pad_att_n(pad_att_n), .pad_clk(pad_clk), .pad_cmd(pad_cmd), .pad_dat(pad_dat)
    );

    // Stand-in for HDMI audio: every bit of every sample reaches a pin
    reg audio_fold = 1'b0;
    always @(posedge clk) if (audio_valid) audio_fold <= ^audio_sample;
    assign audio_out = audio_fold;

endmodule

`default_nettype wire
