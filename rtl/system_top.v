// ============================================================================
// Mirage 64 — system_top.v  ("the motherboard")
// ============================================================================
// This is the top level of the *hardware*. Everything in rtl/ is synthesizable
// Verilog: it could be compiled onto an FPGA unchanged.
//
// The simulator (sim/) may only talk to this module through its PORTS, exactly
// like lab equipment clipped onto the pins of a real board. That is the
// "pin boundary" rule from ROADMAP.md.
//
// Phase 0: heartbeat LED.
// Phase 1: VGA output — beam counter + test pattern generator, 3 pattern
//          switches, 12-bit color (4 bits each for red, green, blue).
// ============================================================================

`default_nettype none

module system_top (
    input  wire       clk,        // system clock: 25.175 MHz (the VGA pixel clock)
    input  wire       reset,      // active-high: while 1, the board is held in reset
    input  wire [2:0] sw,         // 3 board switches: pick the test pattern

    output wire       led,        // heartbeat LED: 1 = on

    // VGA connector. Each 4-bit color goes through a resistor DAC on a real
    // board (0 = 0 V, 15 = 0.7 V). Syncs are digital, active LOW in this mode.
    output reg        vga_hsync,
    output reg        vga_vsync,
    output reg  [3:0] vga_r,
    output reg  [3:0] vga_g,
    output reg  [3:0] vga_b
);

    // ------------------------------------------------------------------------
    // Heartbeat LED (Phase 0): bit 23 of a free-running counter, ~1.5 blinks/s
    // ------------------------------------------------------------------------
    reg [23:0] counter;

    always @(posedge clk) begin
        if (reset)
            counter <= 24'd0;
        else
            counter <= counter + 24'd1;
    end

    assign led = counter[23];

    // ------------------------------------------------------------------------
    // Video, stage 1: where is the beam?
    // ------------------------------------------------------------------------
    wire [9:0] beam_x, beam_y;
    wire       beam_active, hsync_n, vsync_n, frame_start;

    vga_timing timing (
        .clk         (clk),
        .reset       (reset),
        .x           (beam_x),
        .y           (beam_y),
        .active      (beam_active),
        .hsync_n     (hsync_n),
        .vsync_n     (vsync_n),
        .frame_start (frame_start)
    );

    // Frame counter: +1 per frame, drives the animated pattern.
    reg [7:0] frame;

    always @(posedge clk) begin
        if (reset)
            frame <= 8'd0;
        else if (frame_start)
            frame <= frame + 8'd1;
    end

    // ------------------------------------------------------------------------
    // Video, stage 2: what color belongs at (beam_x, beam_y)?
    // ------------------------------------------------------------------------
    wire [3:0] pat_r, pat_g, pat_b;

    test_pattern pattern (
        .x     (beam_x),
        .y     (beam_y),
        .frame (frame),
        .sel   (sw),
        .r     (pat_r),
        .g     (pat_g),
        .b     (pat_b)
    );

    // ------------------------------------------------------------------------
    // Video, stage 3: output register: everything leaves on the same clock edge
    // ------------------------------------------------------------------------
    // Both the syncs and the colors pass through exactly ONE flip-flop, so they
    // stay perfectly aligned (both are 1 clock "late", which doesn't matter).
    // Registered outputs are also clean: no glitches while logic settles.
    //
    // Outside the visible area the color MUST be black: real monitors measure
    // the black level during blanking.
    always @(posedge clk) begin
        vga_hsync <= hsync_n;
        vga_vsync <= vsync_n;
        vga_r     <= beam_active ? pat_r : 4'd0;
        vga_g     <= beam_active ? pat_g : 4'd0;
        vga_b     <= beam_active ? pat_b : 4'd0;
    end

endmodule

`default_nettype wire
