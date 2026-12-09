// ============================================================================
// Mirage 64 — the Primer 25K's clock and reset (boards/primer25k/clock.v)
// ============================================================================
// The board has a 50 MHz crystal. A PLL multiplies it up to a high "VCO"
// frequency, then divides that down for each output:
//   f_VCO = 50 MHz / IDIV x MDIV = 50 / 1 x 25 = 1,250 MHz
//   CLKOUT0 = VCO / 50  = 25.0 MHz   the Mirage 64 (and the pixel clock)
//   CLKOUT1 = VCO / 10  = 125 MHz    = 5 x 25.0, the HDMI serializer (hdmi.v): from
//                                      the same PLL, so the two clocks stay in step
//   CLKOUT2 = VCO / 104 = 12.02 MHz  the USB keyboard (usb_keyboard.v; low speed
//                                      USB allows 1.5%, this is 0.16% off)
//   CLKOUT3 = VCO / 25  = 50.0 MHz   = 2 x 25.0, the SDRAM controller (sdram16.v)
// Why 25.0 and not the VGA pixel clock (25.175 MHz, or the 25.2 monitors also
// accept)? The PLL's phase detector compares 50 MHz / IDIV with the feedback, and
// the GW5A needs that at 19 MHz or more: IDIV 1 or 2. Then the VCO is a multiple
// of 50 or 25 MHz, and no such VCO (within its range) divides down to 25.2 with
// 5x, 2x and 12 MHz beside it. The first version used IDIV 5 (10 MHz, out of
// spec: Gowin's tools caught it, Day 7). It worked, but "worked" isn't "within
// spec". 25.0 MHz makes the picture 59.5 Hz instead of 60: monitors take it.
// PLL_25_2 = 1 brings back the old 25.2 MHz (IDIV 5) if a monitor or the HDMI
// audio extractor ever refuses 59.5 Hz; the top's CLK_HZ must then say 25_200_000.
// Reset: held while the PLL isn't locked, then for 65,536 clocks (~2.6 ms), or
// while the button is pressed.
// ============================================================================

`default_nettype none

module primer25k_clock #(
    parameter PLL_25_2 = 0          // 1 = the old 25.2 MHz (PLL out of spec, see above)
) (
    input  wire clk50,      // the crystal (pin E2)
    input  wire btn_reset,  // 1 = pressed
    output wire clk,        // 25.0 MHz
    output wire clk_5x,     // 125 MHz (HDMI)
    output wire clk_usb,    // 12 MHz (USB)
    output wire clk_2x,     // 50.0 MHz (SDRAM)
    output wire reset       // 1 = hold the computer in reset
);
    wire pll_lock;
    PLLA #(
        .FCLKIN("50"),
        .IDIV_SEL (PLL_25_2 ? 5   : 1),
        .FBDIV_SEL(1),
        .MDIV_SEL (PLL_25_2 ? 126 : 25),
        .ODIV0_SEL(50),
        .ODIV1_SEL(10),
        .ODIV2_SEL(PLL_25_2 ? 105 : 104),
        .ODIV3_SEL(25),
        .CLKOUT0_EN("TRUE"),
        .CLKOUT1_EN("TRUE"),
        .CLKOUT2_EN("TRUE"),
        .CLKOUT3_EN("TRUE")
    ) pll (
        .CLKIN(clk50), .CLKFB(1'b0), .RESET(1'b0), .PLLPWD(1'b0), .RESET_I(1'b0), .RESET_O(1'b0),
        .PSSEL(3'd0), .PSDIR(1'b0), .PSPULSE(1'b0), .SSCPOL(1'b0), .SSCON(1'b0),
        .SSCMDSEL(7'd0), .SSCMDSEL_FRAC(3'd0), .MDCLK(1'b0), .MDOPC(2'd0), .MDAINC(1'b0),
        .MDWDI(8'd0), .MDRDO(), .LOCK(pll_lock),
        .CLKOUT0(clk), .CLKOUT1(clk_5x), .CLKOUT2(clk_usb), .CLKOUT3(clk_2x), .CLKOUT4(), .CLKOUT5(), .CLKOUT6(),
        .CLKFBOUT()
    );

    reg [16:0] por = 17'd0;                // (bit 16 = done)
    always @(posedge clk) begin
        if (!pll_lock || btn_reset) por <= 17'd0;
        else if (!por[16]) por <= por + 17'd1;
    end
    assign reset = !por[16];
endmodule

`default_nettype wire
