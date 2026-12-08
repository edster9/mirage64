// Mirage 64 — test bench: the 16-bit memory module (boards/primer25k/sdram16.v:
// video memory + banked RAM) on the simulated W9825G6KH (sdram_model.v), at
// 50.4 MHz. SIMULATION ONLY; driven by sdram16_test.cpp.
`default_nettype none
module sdram16_tb (
    input  wire        clk,
    input  wire        clk2,
    input  wire        reset,
    input  wire        vm_req,
    output wire        vm_ready,
    input  wire        vm_we,
    input  wire [16:0] vm_addr,
    input  wire [7:0]  vm_wdata,
    output wire [7:0]  vm_rdata,
    output wire        vm_rvalid,
    input  wire        xm_req,
    input  wire        xm_we,
    input  wire [23:0] xm_addr,
    input  wire [7:0]  xm_wdata,
    output wire        xm_ack,
    output wire [7:0]  xm_rdata,
    output wire [31:0] errors, n_reads, n_writes, n_refreshes
);
    wire        sclk, cs_n, ras_n, cas_n, we_n;
    wire [1:0]  ba, dqm;
    wire [12:0] a;
    wire [15:0] dq, m_out;
    wire        m_on;
    sdram16 ctrl (
        .clk(clk), .clk2(clk2), .reset(reset),
        .vm_req(vm_req), .vm_ready(vm_ready), .vm_we(vm_we), .vm_addr(vm_addr), .vm_wdata(vm_wdata),
        .vm_rdata(vm_rdata), .vm_rvalid(vm_rvalid),
        .xm_req(xm_req), .xm_we(xm_we), .xm_addr(xm_addr), .xm_wdata(xm_wdata), .xm_ack(xm_ack), .xm_rdata(xm_rdata),
        .sdram_clk(sclk), .sdram_cs_n(cs_n), .sdram_ras_n(ras_n), .sdram_cas_n(cas_n), .sdram_we_n(we_n),
        .sdram_ba(ba), .sdram_a(a), .sdram_dqm(dqm), .sdram_dq(dq)
    );
    sdram_model #(.TCK_PS(19841)) model (
        .clk(sclk), .cs_n(cs_n), .ras_n(ras_n), .cas_n(cas_n), .we_n(we_n), .ba(ba), .a(a), .dqm(dqm),
        .dq_in(ctrl.dq_out), .dq_in_on(ctrl.dq_oe), .dq_out(m_out), .dq_out_on(m_on),
        .errors(errors), .n_reads(n_reads), .n_writes(n_writes), .n_refreshes(n_refreshes)
    );
    assign dq = m_on ? m_out : 16'hzzzz;
endmodule
`default_nettype wire
