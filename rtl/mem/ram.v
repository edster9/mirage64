// ============================================================================
// Mirage 64 — ram.v: synchronous RAM (on an FPGA: block RAM)
// ============================================================================
// "Synchronous" = the read result appears one clock AFTER the address:
//
//   clock edge N   : RAM captures `addr`
//   after edge N   : `dout` = mem[addr]   (valid for the whole next clock)
//
// That's exactly how FPGA block RAM works, and exactly what Arlet's 6502 core
// expects ("valid data on the cycle after valid address").
//
// Clock enable (`en`): the RAM only captures a new address on clocks where the
// CPU actually advances. "Data one cycle after the address" must mean one CPU
// cycle, not one master clock. (Lesson 2 shows the bug when this was missing:
// the CPU got each byte one CPU cycle too early and jumped into the weeds.)
// ============================================================================

`default_nettype none

module ram #(
    parameter integer ADDR_BITS = 16,      // 16 -> 64 KB
    parameter         INIT_FILE = ""       // optional: preload from a hex file
) (
    input  wire                 clk,
    input  wire                 en,        // clock enable: the CPU's cpu_ce
    input  wire [ADDR_BITS-1:0] addr,
    input  wire                 we,        // write enable (already qualified by the CPU clock-enable)
    input  wire [7:0]           din,
    output reg  [7:0]           dout,
    // The second port: read only, for the blitter (blitter.v). Every block RAM has
    // two ports; the CPU uses one. The byte comes one clock after the address.
    input  wire                 b_en,
    input  wire [ADDR_BITS-1:0] b_addr,
    output reg  [7:0]           b_dout
);

    reg [7:0] mem [0:(1 << ADDR_BITS) - 1];

    initial begin
        if (INIT_FILE != "") $readmemh(INIT_FILE, mem);
    end

    always @(posedge clk) begin
        if (en) begin
            // On a write the output keeps its last value ("no change"): nothing reads
            // it in a write cycle, and it is the mode every block RAM supports (the
            // GW5A's can't read-before-write in this shape: Gowin's tools refuse it)
            if (we) mem[addr] <= din;
            else    dout <= mem[addr];
        end
    end
    always @(posedge clk) if (b_en) b_dout <= mem[b_addr];

endmodule

`default_nettype wire
