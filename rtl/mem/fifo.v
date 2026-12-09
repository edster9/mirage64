// ============================================================================
// Mirage 64 — fifo.v: a first-in, first-out byte queue
// ============================================================================
// A waiting line for bytes. The writer adds at the back, the reader takes from
// the front, and the two can work at different moments and speeds. Used by the
// UART: received bytes wait here until the 6502 gets around to reading them;
// bytes to send wait here while the transmitter shifts them out one bit at a time.
//
// How it works: a small RAM used as a ring, plus two counters.
//
//      mem:  [ . . . A B C D . . . ]
//                    ^       ^
//                  rptr     wptr        count = wptr - rptr = 4
//
// The pointers have ONE EXTRA BIT beyond what's needed to address the RAM.
// That bit tells "empty" (pointers equal) apart from "full" (same RAM slot,
// but the writer has gone around the ring one more time than the reader).
//
// "Show-ahead": `dout` always shows the byte at the front of the line (one
// clock after it got there); `rd` just moves on to the next one. That lets a
// reader look first and decide later whether to take the byte (see the
// dummy-read protection in system_top.v). The read is registered, so
// synthesis can still put `mem` into a block RAM.
//
// A small queue (32 bytes or less) is built from flip-flops instead: a block RAM
// holds 18 Kbit, far too much to spend on 128 bits (Day 8).
// ============================================================================

`default_nettype none

module fifo #(
    parameter integer ADDR_BITS = 8         // depth = 2^ADDR_BITS bytes (8 -> 256)
) (
    input  wire                 clk,
    input  wire                 reset,
    input  wire                 wr,         // add `din` at the back (ignored when full)
    input  wire [7:0]           din,
    input  wire                 rd,         // remove the front byte (ignored when empty)
    output reg  [7:0]           dout,       // the front byte (valid when !empty, 1 clock after it arrives)
    output wire                 empty,
    output wire                 full,
    output wire [ADDR_BITS:0]   count       // bytes waiting, 0 .. 2^ADDR_BITS
);

    reg [ADDR_BITS:0] wptr, rptr;

    // Bytes waiting = wptr - rptr (0 .. 2^ADDR_BITS); full when that is 2^ADDR_BITS,
    // i.e. the RAM-slot bits are equal but the extra top bit differs.
    assign count = wptr - rptr;
    assign empty = (wptr == rptr);
    assign full  = (wptr == {~rptr[ADDR_BITS], rptr[ADDR_BITS-1:0]});

    wire do_wr = wr & ~full;
    wire do_rd = rd & ~empty;

    // (The same memory twice: only its attribute differs. "registers" is understood
    // by Yosys and Gowin's tools alike.)
    generate if (ADDR_BITS <= 5) begin : g_small
        (* syn_ramstyle = "registers" *) reg [7:0] mem [0:(1 << ADDR_BITS) - 1];
        always @(posedge clk) begin
            if (do_wr) mem[wptr[ADDR_BITS-1:0]] <= din;
            if (!empty) dout <= mem[rptr[ADDR_BITS-1:0]];   // (empty: dout isn't valid anyway)
        end
    end else begin : g_block
        reg [7:0] mem [0:(1 << ADDR_BITS) - 1];
        always @(posedge clk) begin
            if (do_wr) mem[wptr[ADDR_BITS-1:0]] <= din;
            if (!empty) dout <= mem[rptr[ADDR_BITS-1:0]];   // (empty: dout isn't valid anyway; nothing to read)
        end
    end endgenerate

    always @(posedge clk) begin
        if (reset) begin
            wptr <= 0;
            rptr <= 0;
        end else begin
            if (do_wr) wptr <= wptr + 1'b1;
            if (do_rd) rptr <= rptr + 1'b1;
        end
    end

endmodule

`default_nettype wire
