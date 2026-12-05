// ============================================================================
// Mirage 64 — xmem.v: the banked RAM, on a memory module (Phase 11.5)
// ============================================================================
// The 2 MB of banked RAM (the window $A000-$BFFF, RAMBANK $D605: Phase 11)
// lives OUTSIDE the computer, on a memory module: on the Primer 25K, the SDRAM
// module on the 2x20 header; in the lab bench, a memory the simulator keeps.
// This chip is the computer's side of the plug: the xm_* pins.
//
//   xm_req   1 = do this access (held until xm_ack)
//   xm_we    1 = write xm_wdata, 0 = read
//   xm_addr  which byte: {RAMBANK, the address in the window} (24 bits: room for 16 MB)
//   xm_ack   one clock: done (a read's byte is on xm_rdata now)
//
// A module is slower than the RAM inside the FPGA, and not always equally slow
// (SDRAM has to refresh itself every few microseconds). So the CPU waits for it,
// the way a C64's 6502 waits while the video chip uses the bus:
//
//   1. The CPU cycle that touches the window ends normally: this chip latches
//      the address (and the byte, for a write) on that clock edge, just as the
//      RAM inside the FPGA would, and asks the module (xm_req).
//   2. The CPU's NEXT cycle, the one in which it uses the byte it read, can't
//      end until the module answers: `hold` keeps the clock enable off (clock_gen).
//
// Why not hold the CPU in the cycle that touches the window? The 6502 core's
// address bus depends on its ready input (Arlet's core), so stopping it based on
// its own address would make a loop. Here `hold` depends only on our register.
// At the slow CPU speeds the module answers long before the next cycle anyway.
// ============================================================================

`default_nettype none

module xmem (
    input  wire        clk,
    input  wire        reset,
    input  wire        ce,          // the CPU's clock enable: a CPU cycle ends on this clock
    input  wire        sel,         // ... and it touches the banked RAM (addr_decoder)
    input  wire        we,          // ... to write
    input  wire [7:0]  bank,        // RAMBANK
    input  wire [12:0] addr,        // the address in the window
    input  wire [7:0]  din,         // the byte the CPU writes
    output reg  [7:0]  dout,        // the byte read (to the data selector)
    output wire        hold,        // 1 = the CPU must wait (to clock_gen)

    output wire        xm_req,      // the memory module's plug
    output reg         xm_we,
    output reg  [23:0] xm_addr,
    output reg  [7:0]  xm_wdata,
    input  wire        xm_ack,
    input  wire [7:0]  xm_rdata
);
    reg busy;                       // an access is on its way
    always @(posedge clk) begin
        if (ce && sel) begin        // 1. latch the access as the CPU cycle ends
            busy     <= 1'b1;
            xm_we    <= we;
            xm_addr  <= {3'd0, bank, addr};
            xm_wdata <= din;
        end else if (xm_ack) begin
            busy <= 1'b0;
        end
        if (xm_ack && !xm_we) dout <= xm_rdata;
        if (reset) busy <= 1'b0;
    end
    assign xm_req = busy;
    assign hold   = busy;           // 2. the next CPU cycle waits for the answer
endmodule

`default_nettype wire
