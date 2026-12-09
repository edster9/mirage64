// ============================================================================
// Mirage 64 — clock_gen.v: the CPU clock and the heartbeat LED
// ============================================================================
// Everything on the board shares ONE clock: 25.175 MHz, the VGA pixel clock.
// The CPU only advances on clocks where cpu_ce = 1 ("clock enable"); on the
// others it is frozen (its RDY input is low). So the 6502's speed is set by how
// often cpu_ce is 1:
//
//   speed 0: every 8th clock -> 3.15 MHz (power-on)
//   speed 1: every 4th       -> 6.29 MHz
//   speed 2: every 2nd       -> 12.6 MHz
//   speed 3: every clock     -> 25.2 MHz
//
// Powers of two keep CPU cycles locked to the video: 800 pixels per line
// = exactly 100 / 200 / 400 / 800 CPU cycles per scanline.
//
// On a classic computer this would be a crystal plus a divider chip (a few
// 74xx flip-flops); the C64 derived its CPU clock from the video clock the same way.
//
// The heartbeat LED is bit 23 of a free-running counter (~1.5 blinks/s): "the
// hardware is alive", even before the CPU does anything.
//
// Phase 9: c64_tick, the clock of a Commodore 64 (985,248 Hz PAL, or 1,022,727
// Hz NTSC), for the sound chip and the timer, so C64 music plays at exactly the
// right pitch and speed. 25.175 MHz isn't a whole multiple of it (25.552), so
// ticks come 25 or 26 clocks apart, chosen by adding up the fraction: on
// average exactly 985,248 ticks per second, each one at most a clock (40 ns)
// early or late, far too little to hear. (Dividing by 25 instead would make
// every note a third of a semitone sharp.)
// ============================================================================

`default_nettype none

module clock_gen #(
    parameter integer CLK_HZ = 25_175_000   // the master clock (system_top.v)
) (
    input  wire       clk,       // the master clock
    input  wire       reset,
    input  wire [1:0] speed,     // from sysctl's SPEED register ($D601)
    input  wire       ntsc,      // sysctl BANK bit 7: the C64 clock is NTSC
    input  wire       hold,      // 1 = the CPU must wait (the memory module, xmem.v) ...
    input  wire       vhold,     // ... or a video data port that isn't ready (video.v)
    input  wire       mhold,     // ... or the math unit is still working on a result (mathu.v)
    input  wire       bhold,     // ... or the blitter has a job waiting to start (blitter.v)
    output reg        cpu_ce,    // 1 = the CPU advances on this clock
    output reg        c64_tick,  // ~1 MHz: the sound chip's and timer's clock
    output wire       led        // heartbeat
);

    reg [23:0] counter;
    reg [2:0]  ce_count;

    always @(posedge clk) begin
        if (reset) begin
            counter  <= 24'd0;
            ce_count <= 3'd0;
        end else begin
            counter  <= counter + 24'd1;
            ce_count <= ce_count + 3'd1;
        end
    end

    assign led = counter[23];

    // The C64 clock (see above). Done cheaply: a small counter counts each period
    // of P or P+1 master clocks; the fraction is only added up once per tick, to
    // choose the next period's length. (PAL at 25.175 MHz: 25,175,000 / 985,248 =
    // 25.552: 25 clocks + 543,800/985,248 of one. At 25.0 MHz: 25 + 368,800/985,248.)
    localparam integer PAL_HZ = 985_248, NTSC_HZ = 1_022_727;
    localparam integer PAL_P  = CLK_HZ / PAL_HZ,  PAL_F  = CLK_HZ % PAL_HZ;
    localparam integer NTSC_P = CLK_HZ / NTSC_HZ, NTSC_F = CLK_HZ % NTSC_HZ;
    reg  [4:0]  c64_cnt;
    reg  [19:0] c64_frac;
    reg  [20:0] frac_next;
    always @(posedge clk) begin
        if (reset) begin
            c64_cnt  <= 5'd0;
            c64_frac <= 20'd0;
            c64_tick <= 1'b0;
        end else if (c64_cnt != 5'd0) begin
            c64_cnt  <= c64_cnt - 5'd1;
            c64_tick <= 1'b0;
        end else begin
            c64_tick  <= 1'b1;
            frac_next = {1'b0, c64_frac} + (ntsc ? NTSC_F[20:0] : PAL_F[20:0]);
            if (frac_next >= (ntsc ? NTSC_HZ[20:0] : PAL_HZ[20:0])) begin
                c64_frac <= frac_next[19:0] - (ntsc ? NTSC_HZ[19:0] : PAL_HZ[19:0]);
                c64_cnt  <= ntsc ? NTSC_P[4:0] : PAL_P[4:0];                  // the longer period
            end else begin
                c64_frac <= frac_next[19:0];
                c64_cnt  <= ntsc ? NTSC_P[4:0] - 5'd1 : PAL_P[4:0] - 5'd1;
            end
        end
    end

    // The CPU's clock enable: every 1st, 2nd, 4th or 8th clock (SPEED). While
    // `hold` is on (the memory module hasn't answered yet), none; a pulse that
    // fell into the wait isn't lost: it comes as soon as the wait ends.
    reg due;                         // ce_count's pulse came during a wait
    reg pulse;
    always @(*) begin
        case (speed)
            2'd0:    pulse = (ce_count[2:0] == 3'd0);
            2'd1:    pulse = (ce_count[1:0] == 2'd0);
            2'd2:    pulse = (ce_count[0]   == 1'b0);
            default: pulse = 1'b1;
        endcase
        cpu_ce = (pulse | due) & ~(hold | vhold | mhold | bhold);
    end
    always @(posedge clk) begin
        if (reset)     due <= 1'b0;
        else if (hold | vhold | mhold | bhold) due <= due | pulse;
        else           due <= 1'b0;
    end

endmodule

`default_nettype wire
