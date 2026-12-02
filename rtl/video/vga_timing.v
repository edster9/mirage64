// ============================================================================
// Mirage 64 — vga_timing.v  ("the beam position counter")
// ============================================================================
// Generates the standard VESA 640x480 @ 60 Hz video timing from a 25.175 MHz
// pixel clock. Everything else in the video system just reads (x, y) and asks
// "what color belongs at this spot?".
//
// One LINE = 800 pixel clocks:
//
//   x:  0 ............ 639 | 640 .. 655 | 656 ...... 751 | 752 .. 799 |
//       visible pixels      front porch   HSYNC pulse      back porch
//       (640)               (16)          (96, LOW)        (48)
//
// One FRAME = 525 lines:
//
//   y:  0 ............ 479 | 480 .. 489 | 490 .. 491 | 492 ...... 524 |
//       visible lines       front porch   VSYNC (LOW)  back porch
//       (480)               (10)          (2)          (33)
//
// 25,175,000 / 800 = 31,469 lines per second  (the "31.5 kHz" of VGA)
// 31,469 / 525     = 59.94 frames per second
//
// The porches come from CRT days: time for the electron beam to fly back
// to the left edge (or top) while the screen is dark. Monitors still expect them.
// For 640x480@60, both sync pulses are "negative": normally HIGH, LOW during the pulse.
// ============================================================================

`default_nettype none

module vga_timing #(
    parameter integer H_VISIBLE = 640,
    parameter integer H_FRONT   = 16,
    parameter integer H_SYNC    = 96,
    parameter integer H_BACK    = 48,
    parameter integer V_VISIBLE = 480,
    parameter integer V_FRONT   = 10,
    parameter integer V_SYNC    = 2,
    parameter integer V_BACK    = 33
) (
    input  wire       clk,          // pixel clock, 25.175 MHz
    input  wire       reset,
    output reg  [9:0] x,            // beam column: 0 .. 799
    output reg  [9:0] y,            // beam line:   0 .. 524
    output wire       active,       // 1 = (x, y) is a visible pixel
    output wire       hsync_n,      // horizontal sync, active LOW
    output wire       vsync_n,      // vertical sync,   active LOW
    output wire       frame_start   // 1 for exactly one clock per frame (x=0, y=0)
);

    // Pre-computed boundaries. The math is done with 32-bit integers, then we
    // take the low 10 bits *explicitly* with [9:0] so they match x and y.
    // (Verilator -Wall rejects silent truncation — a good habit to keep.)
    localparam integer H_LAST_I  = H_VISIBLE + H_FRONT + H_SYNC + H_BACK - 1;   // 799
    localparam integer V_LAST_I  = V_VISIBLE + V_FRONT + V_SYNC + V_BACK - 1;   // 524
    localparam integer H_SS_I    = H_VISIBLE + H_FRONT;                         // 656
    localparam integer H_SE_I    = H_VISIBLE + H_FRONT + H_SYNC;                // 752
    localparam integer V_SS_I    = V_VISIBLE + V_FRONT;                         // 490
    localparam integer V_SE_I    = V_VISIBLE + V_FRONT + V_SYNC;                // 492

    localparam [9:0] H_LAST       = H_LAST_I[9:0];
    localparam [9:0] V_LAST       = V_LAST_I[9:0];
    localparam [9:0] H_VIS        = H_VISIBLE[9:0];
    localparam [9:0] V_VIS        = V_VISIBLE[9:0];
    localparam [9:0] H_SYNC_START = H_SS_I[9:0];
    localparam [9:0] H_SYNC_END   = H_SE_I[9:0];
    localparam [9:0] V_SYNC_START = V_SS_I[9:0];
    localparam [9:0] V_SYNC_END   = V_SE_I[9:0];

    // The counter: x counts across a line; when x wraps, y moves down one line.
    always @(posedge clk) begin
        if (reset) begin
            x <= 10'd0;
            y <= 10'd0;
        end else if (x == H_LAST) begin
            x <= 10'd0;
            y <= (y == V_LAST) ? 10'd0 : y + 10'd1;
        end else begin
            x <= x + 10'd1;
        end
    end

    // Everything else is just comparisons on (x, y).
    assign active      = (x < H_VIS) && (y < V_VIS);
    assign hsync_n     = ~((x >= H_SYNC_START) && (x < H_SYNC_END));
    assign vsync_n     = ~((y >= V_SYNC_START) && (y < V_SYNC_END));
    assign frame_start = (x == 10'd0) && (y == 10'd0);

endmodule

`default_nettype wire
