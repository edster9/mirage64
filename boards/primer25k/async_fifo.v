// ============================================================================
// Mirage 64 — a queue between two clocks (boards/primer25k/async_fifo.v)
// ============================================================================
// The computer runs at 25.2 MHz, the SDRAM controller at 50.4 MHz. Requests go
// one way and answers the other through queues like this one: the writer puts
// entries in on its clock, the reader takes them out on its own.
//
// The two sides never look at each other's counters directly: a counter that
// changes on one clock, read on another, could be caught halfway through a
// change. So each position is passed across in GRAY CODE (from one value to the
// next, only one bit changes: a half-seen change is either the old or the new
// value, never garbage), through two flip-flops (to let a bit that was caught
// changing settle). The textbook design (Clifford Cummings, 2002).
//
//   writer: wr (put wdata in), full (no room: don't)
//   reader: rdata is the oldest entry while empty = 0; rd takes it out
// The entries are flip-flops (the board builds use no LUT RAM).
// ============================================================================

`default_nettype none

module async_fifo #(
    parameter integer WIDTH = 8,
    parameter integer ABITS = 4                // 2^ABITS entries
) (
    input  wire             wclk,
    input  wire             wrst,
    input  wire             wr,
    input  wire [WIDTH-1:0] wdata,
    output wire             full,
    output reg  [ABITS:0]   wcount,            // entries as the writer sees them (at least)

    input  wire             rclk,
    input  wire             rrst,
    input  wire             rd,
    output wire [WIDTH-1:0] rdata,
    output wire             empty
);
    reg [WIDTH-1:0] mem [0:(1 << ABITS) - 1];

    // binary counters (one bit more than the address: full vs empty) and their Gray codes
    reg  [ABITS:0] wbin, wgray, rbin, rgray;
    reg  [ABITS:0] rgray_w1, rgray_w2;          // the reader's position, on the writer's clock
    reg  [ABITS:0] wgray_r1, wgray_r2;          // the writer's position, on the reader's clock

    function [ABITS:0] gray2bin(input [ABITS:0] g);
        integer i;
        begin
            gray2bin[ABITS] = g[ABITS];
            for (i = ABITS - 1; i >= 0; i = i - 1) gray2bin[i] = gray2bin[i + 1] ^ g[i];
        end
    endfunction

    // ---- The writer -----------------------------------------------------------
    wire [ABITS:0] wbin_n  = wbin + {{ABITS{1'b0}}, (wr & ~full)};
    wire [ABITS:0] wgray_n = (wbin_n >> 1) ^ wbin_n;
    assign full = (wgray == {~rgray_w2[ABITS:ABITS-1], rgray_w2[ABITS-2:0]});
    always @(posedge wclk) begin
        if (wr && !full) mem[wbin[ABITS-1:0]] <= wdata;
        wbin  <= wbin_n;
        wgray <= wgray_n;
        {rgray_w2, rgray_w1} <= {rgray_w1, rgray};
        wcount <= wbin_n - gray2bin(rgray_w2);
        if (wrst) begin
            wbin <= 0; wgray <= 0; rgray_w1 <= 0; rgray_w2 <= 0; wcount <= 0;
        end
    end

    // ---- The reader -----------------------------------------------------------
    wire [ABITS:0] rbin_n  = rbin + {{ABITS{1'b0}}, (rd & ~empty)};
    wire [ABITS:0] rgray_n = (rbin_n >> 1) ^ rbin_n;
    assign empty = (rgray == wgray_r2);
    assign rdata = mem[rbin[ABITS-1:0]];
    always @(posedge rclk) begin
        rbin  <= rbin_n;
        rgray <= rgray_n;
        {wgray_r2, wgray_r1} <= {wgray_r1, wgray};
        if (rrst) begin
            rbin <= 0; rgray <= 0; wgray_r1 <= 0; wgray_r2 <= 0;
        end
    end
endmodule

`default_nettype wire
