// ============================================================================
// Mirage 64 — the Primer 25K's clock and reset (boards/primer25k/clock.v)
// ============================================================================
// The board has a 50 MHz crystal; the Mirage 64 runs on 25.2 MHz (the VGA pixel
// clock; 25.175 is the official value, monitors accept 25.2). A PLL makes it:
//   f_VCO = 50 MHz / IDIV x MDIV = 50 / 5 x 126 = 1,260 MHz;  CLKOUT0 = VCO / 50 = 25.2 MHz
// (1,260 MHz so that 5 x 25.2 = 126 MHz, for the HDMI serializer, can come from
// the same PLL later: VCO / 10.)
// Reset: held while the PLL isn't locked, then for 65,536 clocks (~2.6 ms), or
// while the button is pressed.
// ============================================================================

`default_nettype none

module primer25k_clock (
    input  wire clk50,      // the crystal (pin E2)
    input  wire btn_reset,  // 1 = pressed
    output wire clk,        // 25.2 MHz
    output wire reset       // 1 = hold the computer in reset
);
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

    reg [16:0] por = 17'd0;                // (bit 16 = done)
    always @(posedge clk) begin
        if (!pll_lock || btn_reset) por <= 17'd0;
        else if (!por[16]) por <= por + 17'd1;
    end
    assign reset = !por[16];
endmodule

`default_nettype wire
