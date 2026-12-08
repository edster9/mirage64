// Mirage 64 — test bench: the board's computer as built for the Primer 25K
// (VRAM_EXTERNAL: the video memory on the memory module) + its memory module
// (boards/primer25k/sdram16.v) + the simulated W9825G6KH (sdram_model.v).
// SIMULATION ONLY; driven by board_sys_test.cpp: boots BASIC, types over serial.
`default_nettype none
module board_sys_tb (
    input  wire        clk,
    input  wire        clk2,
    input  wire        reset,
    input  wire        uart_rx,
    output wire        uart_tx,
    output wire [31:0] errors, n_reads, n_writes, n_refreshes
);
    wire        xm_req, xm_we, xm_ack;
    wire [23:0] xm_addr;
    wire [7:0]  xm_wdata, xm_rdata;
    wire        vm_req, vm_ready, vm_we, vm_rvalid;
    wire [16:0] vm_addr;
    wire [7:0]  vm_wdata, vm_rdata;

    system_top #(.VRAM_EXTERNAL(1), .VRAM_BITS(1), .HAS_SOUND(0)) mirage64 (
        .clk(clk), .reset(reset), .sw(3'b000), .led(), .leds(),
        .vga_hsync(), .vga_vsync(), .vga_de(), .vga_r(), .vga_g(), .vga_b(),
        .uart_rx(uart_rx), .uart_tx(uart_tx), .uart_rts_n(),
        .key_valid(1'b0), .key_code(8'd0), .key_down(1'b0),
        .sd_cs_n(), .sd_sck(), .sd_mosi(), .sd_miso(1'b1), .sd_cd_n(1'b1),
        .audio_sample(), .audio_valid(),
        .pad_att_n(), .pad_clk(), .pad_cmd(), .pad_dat(1'b1),
        .xm_req(xm_req), .xm_we(xm_we), .xm_addr(xm_addr), .xm_wdata(xm_wdata), .xm_ack(xm_ack), .xm_rdata(xm_rdata),
        .vm_req(vm_req), .vm_ready(vm_ready), .vm_we(vm_we), .vm_addr(vm_addr), .vm_wdata(vm_wdata),
        .vm_rdata(vm_rdata), .vm_rvalid(vm_rvalid)
    );

    wire        sclk, cs_n, ras_n, cas_n, we_n;
    wire [1:0]  ba, dqm;
    wire [12:0] a;
    wire [15:0] dq, m_out;
    wire        m_on;
    sdram16 mem (
        .clk(clk), .clk2(clk2), .reset(reset),
        .vm_req(vm_req), .vm_ready(vm_ready), .vm_we(vm_we), .vm_addr(vm_addr), .vm_wdata(vm_wdata),
        .vm_rdata(vm_rdata), .vm_rvalid(vm_rvalid),
        .xm_req(xm_req), .xm_we(xm_we), .xm_addr(xm_addr), .xm_wdata(xm_wdata), .xm_ack(xm_ack), .xm_rdata(xm_rdata),
        .sdram_clk(sclk), .sdram_cs_n(cs_n), .sdram_ras_n(ras_n), .sdram_cas_n(cas_n), .sdram_we_n(we_n),
        .sdram_ba(ba), .sdram_a(a), .sdram_dqm(dqm), .sdram_dq(dq)
    );
    sdram_model #(.TCK_PS(19841)) model (
        .clk(sclk), .cs_n(cs_n), .ras_n(ras_n), .cas_n(cas_n), .we_n(we_n), .ba(ba), .a(a), .dqm(dqm),
        .dq_in(mem.dq_out), .dq_in_on(mem.dq_oe), .dq_out(m_out), .dq_out_on(m_on),
        .errors(errors), .n_reads(n_reads), .n_writes(n_writes), .n_refreshes(n_refreshes)
    );
    assign dq = m_on ? m_out : 16'hzzzz;
endmodule
`default_nettype wire
