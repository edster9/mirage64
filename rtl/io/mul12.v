// ============================================================================
// Mirage 64 — mul12.v: a 12 x 12 multiplier (for the math unit, mathu.v)
// ============================================================================
// On the FPGA, one of its hardware multiplier blocks (Gowin GW5A MULT12X12, with
// all its registers bypassed: a plain multiplier). The open-source tools don't
// put a Verilog `*` there by themselves for this chip family, so it is named
// here; in the simulator it is simply `*`.
// ============================================================================

`default_nettype none

module mul12 (
    input  wire [11:0] a, b,
    output wire [23:0] p
);
`ifdef SYNTHESIS
    MULT12X12 dsp (.DOUT(p), .A(a), .B(b), .CLK(2'b00), .CE(2'b11), .RESET(2'b00));
`else
    assign p = a * b;
`endif
endmodule

`default_nettype wire
