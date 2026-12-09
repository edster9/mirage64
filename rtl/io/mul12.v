// ============================================================================
// Mirage 64 — mul12.v: a 12 x 12 multiplier (for the math unit, mathu.v)
// ============================================================================
// On the FPGA, one of its hardware multiplier blocks (Gowin GW5A MULT12X12, with
// all its registers bypassed: a plain multiplier), named here. In the simulator
// (Verilator) and for the schematic (Yosys reads the design, no FPGA cells) it
// is simply `*`.
// ============================================================================

`default_nettype none

module mul12 (
    input  wire [11:0] a, b,
    output wire [23:0] p
);
`ifdef VERILATOR
    assign p = a * b;
`elsif YOSYS
    assign p = a * b;
`else       // Gowin's synthesis: the board
    MULT12X12 dsp (.DOUT(p), .A(a), .B(b), .CLK(2'b00), .CE(2'b11), .RESET(2'b00));
`endif
endmodule

`default_nettype wire
