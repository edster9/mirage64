// ============================================================================
// Mirage 64 — first light on the Tang Primer 25K: a blinking LED (boards/primer25k/blink.v)
// ============================================================================
// The smallest test of the whole path: our open-source tools -> a bitstream ->
// openFPGALoader -> the board. The LED (L6) blinks once a second.
//
//   USE_PLL = 0: counted straight from the 50 MHz crystal (tests only the tools)
//   USE_PLL = 1: counted from the PLL's 25.2 MHz, the Mirage 64's clock (tests
//                our PLL settings too: wrong settings = wrong speed, or no blink)
// ============================================================================

`default_nettype none

module blink #(
    parameter USE_PLL = 0
) (
    input  wire clk50,      // E2
    output wire led         // L6
);
    wire clk;
    generate
        if (USE_PLL) begin : g_pll
            // 50 MHz / 5 x 126 = 1,260 MHz; / 50 = 25.2 MHz (as in top.v)
            PLLA #(
                .FCLKIN("50"), .IDIV_SEL(5), .FBDIV_SEL(1), .MDIV_SEL(126), .ODIV0_SEL(50), .CLKOUT0_EN("TRUE")
            ) pll (
                .CLKIN(clk50), .CLKFB(1'b0), .RESET(1'b0), .PLLPWD(1'b0), .RESET_I(1'b0), .RESET_O(1'b0),
                .PSSEL(3'd0), .PSDIR(1'b0), .PSPULSE(1'b0), .SSCPOL(1'b0), .SSCON(1'b0),
                .SSCMDSEL(7'd0), .SSCMDSEL_FRAC(3'd0), .MDCLK(1'b0), .MDOPC(2'd0), .MDAINC(1'b0),
                .MDWDI(8'd0), .MDRDO(), .LOCK(),
                .CLKOUT0(clk), .CLKOUT1(), .CLKOUT2(), .CLKOUT3(), .CLKOUT4(), .CLKOUT5(), .CLKOUT6(),
                .CLKFBOUT()
            );
        end else begin : g_direct
            assign clk = clk50;
        end
    endgenerate

    localparam integer HALF = USE_PLL ? 12_600_000 : 25_000_000;   // clocks per half second
    reg [24:0] count = 25'd0;
    reg        state = 1'b0;
    always @(posedge clk) begin
        if (count == HALF - 1) begin
            count <= 25'd0;
            state <= ~state;
        end else begin
            count <= count + 25'd1;
        end
    end
    assign led = state;

endmodule

`default_nettype wire
