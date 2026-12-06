// Mirage 64 — test bench: the SDRAM controller (boards/primer25k/sdram.v) on the
// simulated W9825G6KH (sdram_model.v). SIMULATION ONLY; driven by sdram_test.cpp.
`default_nettype none
module sdram_tb (
    input  wire        clk,
    input  wire        reset,
    input  wire        xm_req,
    input  wire        xm_we,
    input  wire [23:0] xm_addr,
    input  wire [7:0]  xm_wdata,
    output wire        xm_ack,
    output wire [7:0]  xm_rdata,
    output wire [31:0] errors, n_reads, n_writes, n_refreshes
);
    wire        sclk, cs_n, ras_n, cas_n, we_n;
    wire [1:0]  ba;
    wire [12:0] a;
    wire [15:0] dq;
    wire [15:0] m_out;
    wire        m_on;
    wire [1:0]  dqm;
    sdram ctrl (
        .clk(clk), .reset(reset),
        .xm_req(xm_req), .xm_we(xm_we), .xm_addr(xm_addr), .xm_wdata(xm_wdata), .xm_ack(xm_ack), .xm_rdata(xm_rdata),
        .sdram_clk(sclk), .sdram_cs_n(cs_n), .sdram_ras_n(ras_n), .sdram_cas_n(cas_n), .sdram_we_n(we_n),
        .sdram_ba(ba), .sdram_a(a), .sdram_dqm(dqm), .sdram_dq(dq)
    );
    sdram_model model (
        .clk(sclk), .cs_n(cs_n), .ras_n(ras_n), .cas_n(cas_n), .we_n(we_n), .ba(ba), .a(a), .dqm(dqm),
        .dq_in(ctrl.dq_out), .dq_in_on(ctrl.dq_oe), .dq_out(m_out), .dq_out_on(m_on),
        .errors(errors), .n_reads(n_reads), .n_writes(n_writes), .n_refreshes(n_refreshes)
    );
    assign dq = m_on ? m_out : 16'hzzzz;
endmodule
`default_nettype wire
