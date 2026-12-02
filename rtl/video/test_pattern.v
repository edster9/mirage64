// ============================================================================
// Mirage 64 — test_pattern.v
// ============================================================================
// A purely combinational "color picker": given the beam position (x, y), it
// answers "what color is this pixel?". No clock, no memory: just logic.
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
    input  wire [9:0] x,        // beam column (only 0..639 matter here)
    input  wire [9:0] y,        // beam line   (only 0..479 matter here)
    /* verilator lint_off UNUSEDSIGNAL */
    input  wire [7:0] frame,    // frame counter, for animation (only some bits used)
    /* verilator lint_on UNUSEDSIGNAL */
    input  wire [2:0] sel,      // which pattern
    output reg  [3:0] r,
    output reg  [3:0] g,
    output reg  [3:0] b
);

    // ---- Dividing without a divider --------------------------------------
    // We need x / 80 (8 bars across 640 px) and x / 40 (16 steps across 640).
    // Division by a number that isn't a power of two is expensive in hardware.
    // The classic trick: multiply by a scaled reciprocal, then shift right.
    //   x / 80  ==  (x * 205) >> 14     (205 / 16384 = 1/79.92; exact for x < 640)
    //   x / 40  ~=  (x *  25) >> 10     ( 25 /  1024 = 1/40.96; 16 steps, 0..15)
    // A shift right by N is free in hardware: it's just picking different wires.
    // (The low bits we drop ARE the shift, so "unused bits" is intentional here.)
    /* verilator lint_off UNUSEDSIGNAL */
    wire [17:0] bar_mul  = {8'd0, x} * 18'd205;
    wire [14:0] step_mul = {5'd0, x} * 15'd25;
    /* verilator lint_on UNUSEDSIGNAL */
    wire [2:0]  bar      = bar_mul[16:14];   // 0..7
    wire [3:0]  step     = step_mul[13:10];  // 0..15

    // ---- Color bars: a 3-bit trick ----------------------------------------
    // TV test bars go white, yellow, cyan, green, magenta, red, blue, black.
    // Write the bar number in binary (b2 b1 b0) and it turns out:
    //   red = NOT b1,  green = NOT b2,  blue = NOT b0
    // e.g. bar 1 = 001 -> R=1 G=1 B=0 = yellow.   bar 4 = 100 -> R=1 G=0 B=1 = magenta.
    wire bar_r = ~bar[1];
    wire bar_g = ~bar[2];
    wire bar_b = ~bar[0];

    // ---- Border + center cross -------------------------------------------
    wire on_border = (x < 10'd2) || (x > 10'd637) || (y < 10'd2) || (y > 10'd477);
    wire on_cross  = (x == 10'd319) || (x == 10'd320) || (y == 10'd239) || (y == 10'd240);

    // ---- Animation: shift the pattern by the frame number ------------------
    wire [3:0] anim_x = x[8:5] + frame[5:2];   // moves right ~1 block per 4 frames
    wire [3:0] anim_y = y[8:5] - frame[5:2];   // moves up

    always @(*) begin
        case (sel)
            3'd0: begin                           // color bars
                r = {4{bar_r}};  g = {4{bar_g}};  b = {4{bar_b}};
            end
            3'd1: begin                           // gradient: 4 bands of 120 lines
                r = (y < 10'd120 || y >= 10'd360) ? step : 4'd0;  // red, gray
                g = (y >= 10'd120 && y < 10'd240) || (y >= 10'd360) ? step : 4'd0;
                b = (y >= 10'd240) ? step : 4'd0;                 // blue, gray
            end
            3'd2: begin                           // checkerboard
                r = {4{x[5] ^ y[5]}};  g = r;  b = r;
            end
            3'd3: begin                           // border + cross on dark blue
                r = (on_border || on_cross) ? 4'hF : 4'h0;
                g = r;
                b = (on_border || on_cross) ? 4'hF : 4'h3;
            end
            3'd4: begin                           // animated
                r = anim_x;  g = anim_y;  b = anim_x ^ anim_y;
            end
            3'd5:    begin r = 4'hF; g = 4'h0; b = 4'h0; end
            3'd6:    begin r = 4'h0; g = 4'hF; b = 4'h0; end
            default: begin r = 4'h0; g = 4'h0; b = 4'hF; end
        endcase
    end

endmodule

`default_nettype wire
