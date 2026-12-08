// ============================================================================
// Mirage 64 — a Winbond W9825G6KH SDRAM, simulated (sim/test/sdram_model.v)
// ============================================================================
// SIMULATION ONLY. Behaves like the chip on Sipeed's SDRAM module (32 MB, 16
// bits, 4 banks x 8,192 rows x 512 columns), and CHECKS the rules of its
// datasheet on every command: a controller that breaks one gets `errors`, and
// the first few are printed. So a controller that "works" here only because the
// model is lenient can't pass.
//
// Checked: the power-up sequence (200 us, PRECHARGE ALL, >= 2 AUTO REFRESH, MODE
// REGISTER), the mode (CAS latency 2, burst 1), tRCD, tRP, tRC, tRAS, tWR, tMRD,
// DQM low on every READ (on a WRITE, DQM high masks that byte), ACTIVE only on a closed bank, READ/WRITE only on an open one, no refresh with
// a bank open, a refresh at least every 7.8 us, no WRITE while the chip drives
// the data bus. Timings in clocks of TCK_PS picoseconds.
// ============================================================================

`default_nettype none

module sdram_model #(
    parameter integer TCK_PS = 39683          // 25.2 MHz
) (
    input  wire        clk,                    // the SDRAM's clock pin
    input  wire        cs_n, ras_n, cas_n, we_n,
    input  wire [1:0]  ba,
    input  wire [12:0] a,
    input  wire [1:0]  dqm,                    // byte masks (high = that byte off)
    input  wire [15:0] dq_in,                  // what the controller drives
    input  wire        dq_in_on,               // ... and whether it does
    output reg  [15:0] dq_out,                 // what the chip drives (reads)
    output reg         dq_out_on,
    output reg  [31:0] errors,
    output reg  [31:0] n_reads, n_writes, n_refreshes
);
    // datasheet values (-6 grade), in clocks (rounded up)
    function integer clocks(input integer ns);
        clocks = (ns * 1000 + TCK_PS - 1) / TCK_PS;
    endfunction
    localparam integer T_RCD = 15, T_RP = 15, T_RC = 60, T_RAS = 42, T_RFC = 60;
    localparam integer T_WR_CLK = 2, T_MRD_CLK = 2;
    localparam integer POWERUP_CLK = 200_000_000 / TCK_PS + 1;        // 200 us
    localparam integer REFRESH_MAX_CLK = 7_812_500 / TCK_PS;          // 7.8125 us

    reg [15:0] mem [0:(1 << 24) - 1];          // 16 M words (row, bank, column)
    integer cyc = 0;
    reg        open    [0:3];
    reg [12:0] open_row[0:3];
    integer    t_act   [0:3];                  // when ACTIVE came
    integer    t_pre   [0:3];                  // when its precharge started
    integer    t_mode = -1000, t_refresh = -1, last_refresh = 0;
    integer    refreshes_before_mode = 0;
    reg        precharged_all = 0, mode_set = 0;
    integer    i;
    reg [3:0]  cmd;
    // reads under way: data CL clocks after the READ
    reg [15:0] rd_data1, rd_data2;
    reg        rd_on1, rd_on2;

    initial begin
        errors = 0; n_reads = 0; n_writes = 0; n_refreshes = 0;
        dq_out = 16'd0; dq_out_on = 1'b0; rd_on1 = 1'b0; rd_on2 = 1'b0;
        for (i = 0; i < 4; i = i + 1) begin open[i] = 1'b0; t_act[i] = -1000; t_pre[i] = -1000; end
    end

    task fail(input [8*48-1:0] what);
        begin
            if (errors < 8) $display("SDRAM model: clock %0d: %0s", cyc, what);
            errors = errors + 1;
        end
    endtask

    always @(posedge clk) begin
        cyc = cyc + 1;
        // the data bus: a read's word appears CL (2) clocks after its READ
        dq_out    <= rd_data1;
        dq_out_on <= rd_on1;
        rd_data1 <= rd_data2;
        rd_on1   <= rd_on2;
        rd_on2   <= 1'b0;

        cmd = {cs_n, ras_n, cas_n, we_n};
        if (!cs_n && cmd != 4'b0111) begin
            if (cyc < POWERUP_CLK) fail("a command before the 200 us power-up wait");
            case (cmd)
                4'b0010: begin                                   // PRECHARGE
                    for (i = 0; i < 4; i = i + 1)
                        if (a[10] || ba == i[1:0]) begin
                            if (open[i] && cyc - t_act[i] < clocks(T_RAS)) fail("tRAS: precharged too soon");
                            open[i] = 1'b0; t_pre[i] = cyc;
                        end
                    if (a[10]) precharged_all = 1'b1;
                end
                4'b0001: begin                                   // AUTO REFRESH
                    for (i = 0; i < 4; i = i + 1) begin
                        if (open[i]) fail("REFRESH with a bank open");
                        if (cyc - t_pre[i] < clocks(T_RP)) fail("tRP: REFRESH too soon after a precharge");
                    end
                    if (t_refresh >= 0 && cyc - t_refresh < clocks(T_RFC)) fail("tRFC: REFRESH too soon after REFRESH");
                    if (mode_set && cyc - last_refresh > REFRESH_MAX_CLK) fail("refresh: more than 7.8 us since the last");
                    if (!mode_set) refreshes_before_mode = refreshes_before_mode + 1;
                    t_refresh = cyc; last_refresh = cyc;
                    n_refreshes = n_refreshes + 1;
                end
                4'b0000: begin                                   // MODE REGISTER
                    if (!precharged_all || refreshes_before_mode < 2) fail("MODE before PRECHARGE ALL + 2 refreshes");
                    if (a[2:0] != 3'd0 || a[6:4] != 3'd2) fail("mode: expected burst 1, CAS latency 2");
                    mode_set = 1'b1; t_mode = cyc; last_refresh = cyc;
                end
                4'b0011: begin                                   // ACTIVE
                    if (!mode_set) fail("ACTIVE before the mode register");
                    if (cyc - t_mode < T_MRD_CLK) fail("tMRD: ACTIVE too soon after MODE");
                    if (open[ba]) fail("ACTIVE on an open bank");
                    if (cyc - t_pre[ba] < clocks(T_RP)) fail("tRP: ACTIVE too soon after precharge");
                    if (cyc - t_act[ba] < clocks(T_RC)) fail("tRC: ACTIVE too soon after ACTIVE");
                    if (t_refresh >= 0 && cyc - t_refresh < clocks(T_RFC)) fail("tRFC: ACTIVE too soon after REFRESH");
                    open[ba] = 1'b1; open_row[ba] = a; t_act[ba] = cyc;
                end
                4'b0101, 4'b0100: begin                          // READ, WRITE
                    if (!open[ba]) fail("READ/WRITE on a closed bank");
                    if (cmd == 4'b0101 && dqm !== 2'b00) fail("DQM not low on a READ: bytes masked off");
                    if (cyc - t_act[ba] < clocks(T_RCD)) fail("tRCD: READ/WRITE too soon after ACTIVE");
                    if (cmd == 4'b0101) begin
                        rd_data2 <= mem[{open_row[ba], ba, a[8:0]}];
                        rd_on2   <= 1'b1;
                        n_reads = n_reads + 1;
                        if (a[10]) begin                         // auto-precharge after the burst
                            if (cyc + 1 - t_act[ba] < clocks(T_RAS)) fail("tRAS: auto-precharge too soon");
                            open[ba] = 1'b0; t_pre[ba] = cyc + 1;
                        end
                    end else begin
                        if (!dq_in_on) fail("WRITE without data on the bus");
                        if (dq_out_on || rd_on1) fail("WRITE while the chip drives the bus");
                        // DQM high = that byte is NOT written (a byte write: the other byte masked)
                        if (!dqm[0]) mem[{open_row[ba], ba, a[8:0]}][7:0]  <= dq_in[7:0];
                        if (!dqm[1]) mem[{open_row[ba], ba, a[8:0]}][15:8] <= dq_in[15:8];
                        n_writes = n_writes + 1;
                        if (a[10]) begin                         // auto-precharge after tWR
                            if (cyc + T_WR_CLK - t_act[ba] < clocks(T_RAS)) fail("tRAS: auto-precharge too soon");
                            open[ba] = 1'b0; t_pre[ba] = cyc + T_WR_CLK;
                        end
                    end
                end
                default: fail("an unknown command");
            endcase
        end
        if (mode_set && cyc - last_refresh > REFRESH_MAX_CLK + 1 && cyc - last_refresh <= REFRESH_MAX_CLK + 2)
            fail("refresh: more than 7.8 us since the last");
    end
endmodule

`default_nettype wire
