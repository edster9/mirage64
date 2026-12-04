// ============================================================================
// Mirage 64 — test_pattern.v
// ============================================================================
// A "color picker": given the beam position (x, y), it answers "what color is
// this pixel?" (one clock later). No memory: just logic and one register stage.
//
// Patterns (chosen by the 3 board switches):
//   0  Color bars       white, yellow, cyan, green, magenta, red, blue, black
//   1  Gradient         16 brightness steps of red / green / blue / gray
//   2  Checkerboard     32x32 pixel squares
//   3  Border + cross   2-px white frame and center cross: checks the monitor's
//                       picture is exactly aligned (no pixel cut off at an edge)
//   4  Animated         moving color pattern: proves frames keep coming
//   5/6/7 Solid red / green / blue
//
// Colors are 4 bits per channel (0 = off, 15 = full): 4096 possible colors.
// ============================================================================

`default_nettype none

module test_pattern (
    input  wire       clk,
    input  wire       en,       // only while the test pattern is shown (MODE bit 7)
    input  wire [9:0] x,        // beam column (only 0..639 matter here)
    input  wire [9:0] y,        // beam line   (only 0..479 matter here)
    /* verilator lint_off UNUSEDSIGNAL */
    input  wire [7:0] frame,    // frame counter, for animation (only some bits used)
    /* verilator lint_on UNUSEDSIGNAL */
    input  wire [2:0] sel,      // which pattern
    output reg  [3:0] r,        // (registered: the color of (x, y), one clock later)
    output reg  [3:0] g,
    output reg  [3:0] b
);

    // (Speed pass: the logic below used to be plain wires and an always @(*), so the
    // simulation worked out a test pattern on every clock, shown or not. Now it's
    // worked out only while it is shown: the same hardware with a clock enable, and
    // one register stage that video.v already had.)
    /* verilator lint_off UNUSEDSIGNAL */
    reg [17:0] bar_mul;          // (the low bits we drop ARE the shift: unused on purpose)
    reg [14:0] step_mul;
    /* verilator lint_on UNUSEDSIGNAL */
    reg [2:0]  bar;
    reg [3:0]  step;
    reg        bar_r, bar_g, bar_b, on_border, on_cross;
    reg [3:0]  anim_x, anim_y;

    always @(posedge clk) if (en) begin
        // ---- Dividing without a divider --------------------------------------
        // We need x / 80 (8 bars across 640 px) and x / 40 (16 steps across 640).
        // Division by a number that isn't a power of two is expensive in hardware.
        // The classic trick: multiply by a scaled reciprocal, then shift right.
        //   x / 80  ==  (x * 205) >> 14     (205 / 16384 = 1/79.92; exact for x < 640)
        //   x / 40  ~=  (x *  25) >> 10     ( 25 /  1024 = 1/40.96; 16 steps, 0..15)
        // A shift right by N is free in hardware: it's just picking different wires.
        bar_mul  = {8'd0, x} * 18'd205;
        step_mul = {5'd0, x} * 15'd25;
        bar      = bar_mul[16:14];   // 0..7
        step     = step_mul[13:10];  // 0..15

        // ---- Color bars: a 3-bit trick ----------------------------------------
        // TV test bars go white, yellow, cyan, green, magenta, red, blue, black.
        // Write the bar number in binary (b2 b1 b0) and it turns out:
        //   red = NOT b1,  green = NOT b2,  blue = NOT b0
        bar_r = ~bar[1];
        bar_g = ~bar[2];
        bar_b = ~bar[0];

        // ---- Border + center cross -------------------------------------------
        on_border = (x < 10'd2) || (x > 10'd637) || (y < 10'd2) || (y > 10'd477);
        on_cross  = (x == 10'd319) || (x == 10'd320) || (y == 10'd239) || (y == 10'd240);

        // ---- Animation: shift the pattern by the frame number ------------------
        anim_x = x[8:5] + frame[5:2];   // moves right ~1 block per 4 frames
        anim_y = y[8:5] - frame[5:2];   // moves up

        case (sel)
            3'd0: begin                           // color bars
                r <= {4{bar_r}};  g <= {4{bar_g}};  b <= {4{bar_b}};
            end
            3'd1: begin                           // gradient: 4 bands of 120 lines
                r <= (y < 10'd120 || y >= 10'd360) ? step : 4'd0;  // red, gray
                g <= (y >= 10'd120 && y < 10'd240) || (y >= 10'd360) ? step : 4'd0;
                b <= (y >= 10'd240) ? step : 4'd0;                 // blue, gray
            end
            3'd2: begin                           // checkerboard
                r <= {4{x[5] ^ y[5]}};  g <= {4{x[5] ^ y[5]}};  b <= {4{x[5] ^ y[5]}};
            end
            3'd3: begin                           // border + cross on dark blue
                r <= (on_border || on_cross) ? 4'hF : 4'h0;
                g <= (on_border || on_cross) ? 4'hF : 4'h0;
                b <= (on_border || on_cross) ? 4'hF : 4'h3;
            end
            3'd4: begin                           // animated
                r <= anim_x;  g <= anim_y;  b <= anim_x ^ anim_y;
            end
            3'd5:    begin r <= 4'hF; g <= 4'h0; b <= 4'h0; end
            3'd6:    begin r <= 4'h0; g <= 4'hF; b <= 4'h0; end
            default: begin r <= 4'h0; g <= 4'h0; b <= 4'hF; end
        endcase
    end

endmodule

`default_nettype wire
