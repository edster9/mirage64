// ============================================================================
// Mirage 64 — vram.v: the video chip's private memory (128 KB)
// ============================================================================
// On the real board this memory lives in the SDRAM module. SDRAM is slow to
// start an access (several clocks) and fast once going, needs refreshing, and
// runs on its own clock — an SDRAM controller hides all that behind a simple
// "request -> data valid later" interface.
//
// This module is a stand-in with exactly that interface, but an idealized
// memory behind it: a read requested on one clock edge is ready (rvalid = 1)
// right after the next. The video chip is written so it never assumes more than
// the interface promises (it waits for rvalid), so swapping in the real SDRAM
// controller in the hardware phase won't change the video chip.
//
//   req + we = 1 : write wdata at addr
//   req + we = 0 : read addr; rdata is valid while rvalid = 1 (one clock later)
//
// ADDR_BITS = 17 -> 128 KB (simulation). For `make synth` (block RAM only, no
// SDRAM controller yet) a smaller size stands in.
// ============================================================================

`default_nettype none

module vram #(
    parameter integer ADDR_BITS = 17
) (
    input  wire        clk,
    input  wire        req,
    input  wire        we,
    /* verilator lint_off UNUSEDSIGNAL */
    input  wire [16:0] addr,     // (the top bits are unused when ADDR_BITS < 17)
    /* verilator lint_on UNUSEDSIGNAL */
    input  wire [7:0]  wdata,
    output reg  [7:0]  rdata,
    output reg         rvalid
);

    reg [7:0] mem [0:(1 << ADDR_BITS) - 1];
    wire [ADDR_BITS-1:0] a = addr[ADDR_BITS-1:0];

    always @(posedge clk) begin
        rvalid <= req & ~we;
        if (req & we)  mem[a] <= wdata;
        if (req & ~we) rdata <= mem[a];
    end

endmodule

`default_nettype wire
