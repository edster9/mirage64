// ============================================================================
// Mirage 64 — vram.v: the video chip's private memory (128 KB)
// ============================================================================
// On the real board this memory lives in the SDRAM module, behind an SDRAM
// controller (boards/primer25k/). SDRAM is slow to start an access, then fast;
// it refreshes itself now and then, and it is shared with the banked RAM. So
// the video memory bus is "ask now, answer later":
//
//   req + ready  : a request is accepted on this clock (ready = "I can take one")
//                  we = 1: write wdata at addr (no answer)
//                  we = 0: read addr; the byte comes back LATER on rdata, with
//                          rvalid = 1 for one clock
//   Reads are answered IN THE ORDER THEY WERE ACCEPTED, any number of clocks
//   later. The video chip keeps a list of who asked (video.v), so it never
//   needs to know how long the memory takes.
//
// This module is the simulation's memory with exactly that interface. Normally
// it is ideal: always ready, every read answered on the very next clock (the
// lab bench stays fast, the picture pixel-exact). In STRESS mode (a test sets
// `stress`) it behaves like a busy, slow memory: it says "not now" at random,
// and answers each read after a random 1 to 16 clocks, still in order. The
// video tests run in both modes: the picture must not change.
//
// ADDR_BITS = 17 -> 128 KB. For the FPGA builds without SDRAM video memory, a
// smaller size stands in.
// ============================================================================

`default_nettype none

module vram #(
    parameter integer ADDR_BITS = 17
) (
    input  wire        clk,
    input  wire        req,
    output wire        ready,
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

`ifndef VERILATOR
    // ---- On an FPGA: the ideal memory only ----------------------------------------
    assign ready = 1'b1;
    always @(posedge clk) begin
        rvalid <= req & ~we;
        if (req & we)  mem[a] <= wdata;
        if (req & ~we) rdata <= mem[a];
    end
`else
    // ---- In the simulation: ideal, or stressed --------------------------------------
    reg stress /*verilator public_flat_rw*/;          // set by a test (Machine::SetVramStress)
    initial stress = 1'b0;

    // A 16-bit LFSR for the random decisions (repeatable: the same run, the same "luck")
    reg [15:0] lfsr;
    initial lfsr = 16'hACE1;
    always @(posedge clk) lfsr <= {lfsr[14:0], lfsr[15] ^ lfsr[13] ^ lfsr[12] ^ lfsr[10]};

    // Reads on their way: the byte (read when the request was accepted) and the
    // clock it may come back on; answered in order, at most one per clock.
    reg [7:0]  q_data [0:15];
    reg [31:0] q_when [0:15];
    reg [3:0]  q_wp, q_rp;
    reg [4:0]  q_cnt;
    reg [31:0] now;
    reg [31:0] last_when;
    initial begin q_wp = 4'd0; q_rp = 4'd0; q_cnt = 5'd0; now = 32'd0; last_when = 32'd0; end

    // Switched back to ideal with reads still on their way (a test turning STRESS off):
    // those are answered first, at once, in order; new reads queue behind them. (Day 8:
    // they used to be dropped, and every later answer went to the wrong reader.)
    wire draining = !stress && (q_cnt != 5'd0);
    wire queued   = stress || draining;
    assign ready = !queued || (q_cnt < 5'd15 && (draining || lfsr[2:0] != 3'd0));   // "not now" 1 time in 8

    wire        take_rd = req & ready & ~we;
    wire        head_due = (q_cnt != 5'd0) && (draining || now >= q_when[q_rp]);
    // 1 to 16 clocks from now, but never before the read in front of it
    wire [31:0] when_raw = now + 32'd1 + {28'd0, lfsr[7:4]};
    wire [31:0] when_v   = (when_raw <= last_when) ? last_when + 32'd1 : when_raw;

    always @(posedge clk) begin
        now <= now + 32'd1;
        if (req & ready & we) mem[a] <= wdata;
        if (!queued) begin
            rvalid <= take_rd;
            if (take_rd) rdata <= mem[a];
        end else begin
            rvalid <= head_due;
            if (head_due) begin
                rdata <= q_data[q_rp];
                q_rp  <= q_rp + 4'd1;
            end
            if (take_rd) begin
                q_data[q_wp] <= mem[a];
                q_when[q_wp] <= draining ? now : when_v;
                last_when    <= draining ? now : when_v;
                q_wp <= q_wp + 4'd1;
            end
            q_cnt <= q_cnt + {4'd0, take_rd} - {4'd0, head_due};
        end
    end
`endif
endmodule

`default_nettype wire
