// ============================================================================
// Mirage 64 — the memory module: video memory + banked RAM in one SDRAM
// (boards/primer25k/sdram16.v)
// ============================================================================
// Sipeed's SDRAM module (Winbond W9825G6KH: 32 MB, 16 data bits, 4 banks of
// 8,192 rows of 512 words) holds both of the Mirage 64's outside memories:
//
//   the video memory  (vm_*: 128 KB; the video chip asks up to once per clock,
//                      the answers come back in order, any number of clocks later)
//   the banked RAM    (xm_*: 2 MB; one access at a time, the CPU waits for xm_ack)
//
// The computer runs at 25.2 MHz; this controller at 50.4 MHz (2x, from the same
// PLL), so it can serve two requests per computer clock. Between the two clocks:
// queues (async_fifo.v): requests in, answers out, IN ORDER.
//
// How SDRAM works (and why "open rows"): to read or write, a bank's ROW must be
// open (ACTIVE); then a READ or WRITE of any word in that row takes ONE clock,
// one after the other. Opening another row first closes the old one
// (PRECHARGE), which costs a few clocks. So a row stays open after an access:
// the next one is often in the same row (the video chip reads tile maps, tile
// rows and sprite rows in order). Every 7.8 us all rows close for a REFRESH.
//
//   word address (24 bits) = {row 13, bank 2, column 9}
//   banked RAM  : words 0 .. 1M-1     (2 bytes a word: xm_addr / 2)
//   video memory: words 8M .. 8M+64K  (vm_addr / 2)
// A byte write writes its half of the word only: DQM masks the other byte.
//
// Timings (W9825G6KH-6) at 50.4 MHz = 19.84 ns a clock: tRCD, tRP 1 clock;
// tRAS 3; tRC 4; tWR 2; tRFC 4; tMRD 2. CAS latency 2, bursts of 1.
// sdram_clk is our clock INVERTED: the chip reads each command half a clock
// after we change it (a safe margin both ways), and its data comes 2 clocks
// after that (CAS latency 2) plus a few ns: we take it on the 3rd clock after
// the READ. Found on the real board (2026-12-08): with the clock not inverted,
// capture 3 also worked but only because the chip's clock pin is late enough
// to catch commands as they change (a race); 4 and 5 read garbage either way.
// Both settings stay parameters, for other boards and modules.
// ============================================================================

`default_nettype none

module sdram16 #(
    parameter integer INIT_CLOCKS    = 12000,  // > 200 us at power-up (10,080 clocks)
    parameter integer REFRESH_CLOCKS = 380,    // 7.8 us = 393 clocks; a little early
    parameter integer CAPTURE        = 3,      // clocks from READ to taking the data
    parameter         INVERT_CLK     = 1       // 1: sdram_clk = ~clk2 (see above)
) (
    input  wire        clk,                    // the computer: 25.2 MHz
    input  wire        clk2,                   // this controller: 50.4 MHz
    input  wire        reset,                  // (on clk)

    // the video memory (on clk)
    input  wire        vm_req,
    output wire        vm_ready,
    input  wire        vm_we,
    input  wire [16:0] vm_addr,
    input  wire [7:0]  vm_wdata,
    output reg  [7:0]  vm_rdata,
    output reg         vm_rvalid,

    // the banked RAM (on clk; held until xm_ack)
    input  wire        xm_req,
    input  wire        xm_we,
    input  wire [23:0] xm_addr,
    input  wire [7:0]  xm_wdata,
    output reg         xm_ack,
    output reg  [7:0]  xm_rdata,

    // the SDRAM chip (on clk2)
    output wire        sdram_clk,
    output reg         sdram_cs_n,
    output reg         sdram_ras_n,
    output reg         sdram_cas_n,
    output reg         sdram_we_n,
    output reg  [1:0]  sdram_ba,
    output reg  [12:0] sdram_a,
    output reg  [1:0]  sdram_dqm,
    inout  wire [15:0] sdram_dq
);
    // ========================================================================
    // The computer's side (clk): requests into the queue, answers out of it
    // ========================================================================
    // request = {banked, we, byte, word[23:0], wdata[7:0]}
    localparam integer RQ_W = 35;
    wire [RQ_W-1:0] rq_wdata, rq_rdata;
    wire            rq_full, rq_empty;
    wire            rq_rd;
    wire [4:0]      rq_wcount;                 // (unused)
    // answer = {banked, byte[7:0]}
    wire [8:0]      rs_wdata, rs_rdata;
    wire            rs_full, rs_empty, rs_wr;
    wire [4:0]      rs_wcount;

    // reset, as each clock sees it
    reg rst2_a, rst2;
    always @(posedge clk2) {rst2, rst2_a} <= {rst2_a, reset};

    reg  xm_sent;                               // the banked RAM's request is in the queue
    wire xm_send  = xm_req & ~xm_sent & ~xm_ack & ~rq_full;
    assign vm_ready = ~rq_full & ~xm_send;      // (the banked RAM goes first: it is rare)
    wire vm_put   = vm_req & vm_ready;
    assign rq_wdata = xm_send ? {1'b1, xm_we, xm_addr[0], 1'b0, xm_addr[23:1], xm_wdata}
                              : {1'b0, vm_we, vm_addr[0], 1'b1, 7'd0, vm_addr[16:1], vm_wdata};

    always @(posedge clk) begin
        vm_rvalid <= 1'b0;
        xm_ack    <= 1'b0;
        if (xm_send) xm_sent <= 1'b1;
        if (!rs_empty) begin
            if (rs_rdata[8]) begin
                xm_ack   <= 1'b1;
                xm_rdata <= rs_rdata[7:0];
                xm_sent  <= 1'b0;
            end else begin
                vm_rvalid <= 1'b1;
                vm_rdata  <= rs_rdata[7:0];
            end
        end
        if (reset) begin
            xm_sent <= 1'b0;
            xm_ack <= 1'b0;
            vm_rvalid <= 1'b0;
        end
    end

    async_fifo #(.WIDTH(RQ_W), .ABITS(4)) rq (
        .wclk(clk), .wrst(reset), .wr(xm_send | vm_put), .wdata(rq_wdata), .full(rq_full), .wcount(rq_wcount),
        .rclk(clk2), .rrst(rst2), .rd(rq_rd), .rdata(rq_rdata), .empty(rq_empty)
    );
    async_fifo #(.WIDTH(9), .ABITS(4)) rs (
        .wclk(clk2), .wrst(rst2), .wr(rs_wr), .wdata(rs_wdata), .full(rs_full), .wcount(rs_wcount),
        .rclk(clk), .rrst(reset), .rd(!rs_empty), .rdata(rs_rdata), .empty(rs_empty)
    );

    // ========================================================================
    // The controller (clk2)
    // ========================================================================
    assign sdram_clk = INVERT_CLK ? ~clk2 : clk2;

    localparam [3:0] C_NOP = 4'b0111, C_ACTIVE = 4'b0011, C_READ = 4'b0101, C_WRITE = 4'b0100,
                     C_PRECHARGE = 4'b0010, C_REFRESH = 4'b0001, C_MODE = 4'b0000;
    localparam [12:0] MODE = 13'b000_0_00_010_0_000;    // burst 1, CAS latency 2
    localparam [2:0] T_RCD = 3'd1, T_RP = 3'd1, T_RAS = 3'd3, T_RC = 3'd4, T_WR = 3'd2, T_RFC = 3'd4;

    reg [15:0] dq_out;
    reg        dq_oe;
    assign sdram_dq = dq_oe ? dq_out : 16'hzzzz;

    initial {sdram_cs_n, sdram_ras_n, sdram_cas_n, sdram_we_n} = 4'b1111;

    // the request at the front of the queue
    wire        h_valid = ~rq_empty;
    wire        h_xm    = rq_rdata[34];
    wire        h_we    = rq_rdata[33];
    wire        h_byte  = rq_rdata[32];
    wire [23:0] h_word  = rq_rdata[31:8];
    wire [7:0]  h_wdata = rq_rdata[7:0];
    wire [12:0] h_row   = h_word[23:11];
    wire [1:0]  h_bank  = h_word[10:9];
    wire [8:0]  h_col   = h_word[8:0];

    // the banks: open?, which row, clocks since ACTIVE / PRECHARGE / the last WRITE
    reg        b_open [0:3];
    reg [12:0] b_row  [0:3];
    reg [2:0]  b_act  [0:3];
    reg [2:0]  b_pre  [0:3];
    reg [2:0]  b_wr   [0:3];
    reg [2:0]  since_rd;                        // clocks since the last READ: the chip drives the
                                                // data lines until just after the 4th; a WRITE
                                                // (we drive them) waits until then
    reg [2:0]  since_rf;                        // clocks since the last REFRESH

    // reads (and the banked RAM's write acknowledgements) on their way to the answer queue
    // (stage k: k+1 clocks after the command; the last stage is written into the
    //  answer queue on the CAPTURE-th clock, taking sdram_dq as it is on that edge)
    reg [CAPTURE-1:0] p_on, p_xm, p_byte, p_noread, p_reuse, p_bk0, p_bk1;

    // A read of the same 16-bit word as the last READ in its bank (and no write
    // to it since) needs no command of its own: its byte is in the word that READ
    // brings. (The video chip reads neighbouring bytes one after the other, but
    // takes turns between a map, tiles and sprites: usually in different banks,
    // so one remembered word per bank.)
    reg        lw_valid [0:3];                 // the bank's last READ word is still good ...
    reg [23:0] lw_word  [0:3];                 // ... this one
    reg [15:0] last_cap [0:3];                 // the bank's last word taken from the chip

    // the answer queue must have room for everything on its way
    wire rs_room = (rs_wcount <= 5'd16 - CAPTURE[4:0] - 5'd2);

    localparam [2:0] S_POWERUP = 3'd0, S_PRE = 3'd1, S_INITREF = 3'd2, S_MODE = 3'd3, S_RUN = 3'd4;
    reg [2:0]  state;
    reg [13:0] wait_n;
    // (the power-up values too: before the reset has reached this clock, the
    //  controller must already be waiting, not giving the chip commands)
    initial begin state = S_POWERUP; wait_n = INIT_CLOCKS[13:0]; end
    reg [3:0]  inits;
    reg [8:0]  rf_count;
    reg        rf_due;

    wire       any_open   = b_open[0] | b_open[1] | b_open[2] | b_open[3];
    wire       all_closable = (b_act[0] >= T_RAS) && (b_act[1] >= T_RAS) && (b_act[2] >= T_RAS) &&
                              (b_act[3] >= T_RAS) && (b_wr[0] >= T_WR) && (b_wr[1] >= T_WR) &&
                              (b_wr[2] >= T_WR) && (b_wr[3] >= T_WR);
    wire       all_rested = (b_pre[0] >= T_RP) && (b_pre[1] >= T_RP) && (b_pre[2] >= T_RP) && (b_pre[3] >= T_RP);
    wire       hit        = b_open[h_bank] && (b_row[h_bank] == h_row);

    // what to do on this clock (one command at most)
    wire do_rfpre  = (state == S_RUN) && rf_due && any_open && all_closable;
    wire do_rf     = (state == S_RUN) && rf_due && !any_open && all_rested && (since_rf >= T_RFC);
    wire go        = (state == S_RUN) && !rf_due && h_valid && (since_rf >= T_RFC);
    wire do_write  = go && hit && h_we && (b_act[h_bank] >= T_RCD) && (since_rd >= 3'd4) && rs_room;
    wire same_word = lw_valid[h_bank] && (lw_word[h_bank] == h_word);
    wire do_reuse  = (state == S_RUN) && h_valid && !h_we && same_word && rs_room && !do_rfpre && !do_rf;
    wire do_read   = go && hit && !h_we && !same_word && (b_act[h_bank] >= T_RCD) && rs_room;
    wire do_pre    = go && !hit && b_open[h_bank] && (b_act[h_bank] >= T_RAS) && (b_wr[h_bank] >= T_WR);
    wire do_act    = go && !b_open[h_bank] && (b_pre[h_bank] >= T_RP) && (b_act[h_bank] >= T_RC);
    assign rq_rd   = do_write | do_read | do_reuse;

    // the answer: the data CAPTURE clocks after its READ
    wire [15:0] dq_in = sdram_dq;
    assign rs_wr    = p_on[CAPTURE-1];
    wire [1:0]  cap_bank = {p_bk1[CAPTURE-1], p_bk0[CAPTURE-1]};
    wire [15:0] word_in  = p_reuse[CAPTURE-1] ? last_cap[cap_bank] : dq_in;
    assign rs_wdata = {p_xm[CAPTURE-1], p_noread[CAPTURE-1] ? 8'd0 : (p_byte[CAPTURE-1] ? word_in[15:8] : word_in[7:0])};

    integer i;
    function [2:0] sat(input [2:0] v);
        sat = (v == 3'd7) ? 3'd7 : v + 3'd1;
    endfunction

    always @(posedge clk2) begin
        {sdram_cs_n, sdram_ras_n, sdram_cas_n, sdram_we_n} <= C_NOP;
        dq_oe     <= 1'b0;
        sdram_dqm <= 2'b00;
        for (i = 0; i < 4; i = i + 1) begin
            b_act[i] <= sat(b_act[i]);
            b_pre[i] <= sat(b_pre[i]);
            b_wr[i]  <= sat(b_wr[i]);
        end
        since_rd <= sat(since_rd);
        since_rf <= sat(since_rf);
        p_on     <= {p_on[CAPTURE-2:0], 1'b0};
        p_xm     <= {p_xm[CAPTURE-2:0], 1'b0};
        p_byte   <= {p_byte[CAPTURE-2:0], 1'b0};
        p_noread <= {p_noread[CAPTURE-2:0], 1'b0};
        p_reuse  <= {p_reuse[CAPTURE-2:0], 1'b0};
        p_bk0    <= {p_bk0[CAPTURE-2:0], h_bank[0]};
        p_bk1    <= {p_bk1[CAPTURE-2:0], h_bank[1]};
        if (p_on[CAPTURE-1] && !p_noread[CAPTURE-1] && !p_reuse[CAPTURE-1]) last_cap[cap_bank] <= dq_in;

        // the refresh clock
        if (rf_count == REFRESH_CLOCKS[8:0] - 9'd1) begin
            rf_count <= 9'd0;
            rf_due   <= 1'b1;
        end else begin
            rf_count <= rf_count + 9'd1;
        end

        if (wait_n != 14'd0) begin
            wait_n <= wait_n - 14'd1;
        end else case (state)
            // ---- Power-up: wait, precharge all, 8 refreshes, the mode register ----
            S_POWERUP: begin
                {sdram_cs_n, sdram_ras_n, sdram_cas_n, sdram_we_n} <= C_PRECHARGE;
                sdram_a[10] <= 1'b1;
                wait_n <= 14'd2;
                inits  <= 4'd8;
                state  <= S_INITREF;
            end
            S_INITREF: begin
                if (inits == 4'd0) begin
                    {sdram_cs_n, sdram_ras_n, sdram_cas_n, sdram_we_n} <= C_MODE;
                    sdram_ba <= 2'd0;
                    sdram_a  <= MODE;
                    wait_n   <= 14'd3;
                    state    <= S_RUN;
                end else begin
                    {sdram_cs_n, sdram_ras_n, sdram_cas_n, sdram_we_n} <= C_REFRESH;
                    inits  <= inits - 4'd1;
                    wait_n <= 14'd5;
                end
                since_rf <= 3'd7;
                rf_due   <= 1'b0;
            end

            // ---- Running ------------------------------------------------------------
            default: begin
                if (do_rfpre) begin
                    {sdram_cs_n, sdram_ras_n, sdram_cas_n, sdram_we_n} <= C_PRECHARGE;
                    sdram_a[10] <= 1'b1;                          // all banks
                    for (i = 0; i < 4; i = i + 1) begin
                        if (b_open[i]) b_pre[i] <= 3'd0;
                        b_open[i] <= 1'b0;
                    end
                end else if (do_rf) begin
                    {sdram_cs_n, sdram_ras_n, sdram_cas_n, sdram_we_n} <= C_REFRESH;
                    rf_due   <= 1'b0;
                    since_rf <= 3'd0;
                end else if (do_write) begin
                    {sdram_cs_n, sdram_ras_n, sdram_cas_n, sdram_we_n} <= C_WRITE;
                    sdram_ba  <= h_bank;
                    sdram_a   <= {4'b0000, h_col};                // A10 = 0: the row stays open
                    dq_out    <= {h_wdata, h_wdata};
                    dq_oe     <= 1'b1;
                    sdram_dqm <= h_byte ? 2'b01 : 2'b10;          // mask the other byte
                    b_wr[h_bank] <= 3'd0;
                    if (same_word) lw_valid[h_bank] <= 1'b0;      // that word has changed
                    if (h_xm) begin                               // the banked RAM wants to hear "done"
                        p_on[0] <= 1'b1; p_xm[0] <= 1'b1; p_noread[0] <= 1'b1; p_reuse[0] <= 1'b0;
                    end
                end else if (do_read) begin
                    {sdram_cs_n, sdram_ras_n, sdram_cas_n, sdram_we_n} <= C_READ;
                    sdram_ba <= h_bank;
                    sdram_a  <= {4'b0000, h_col};
                    since_rd <= 3'd0;
                    p_on[0] <= 1'b1; p_xm[0] <= h_xm; p_byte[0] <= h_byte; p_noread[0] <= 1'b0; p_reuse[0] <= 1'b0;
                    lw_valid[h_bank] <= 1'b1;
                    lw_word[h_bank]  <= h_word;
                end else if (do_reuse) begin
                    // (no command: the byte comes from the word the last READ brings)
                    p_on[0] <= 1'b1; p_xm[0] <= h_xm; p_byte[0] <= h_byte; p_noread[0] <= 1'b0; p_reuse[0] <= 1'b1;
                end else if (do_pre) begin
                    {sdram_cs_n, sdram_ras_n, sdram_cas_n, sdram_we_n} <= C_PRECHARGE;
                    sdram_ba    <= h_bank;
                    sdram_a[10] <= 1'b0;                          // this bank only
                    b_open[h_bank] <= 1'b0;
                    b_pre[h_bank]  <= 3'd0;
                end else if (do_act) begin
                    {sdram_cs_n, sdram_ras_n, sdram_cas_n, sdram_we_n} <= C_ACTIVE;
                    sdram_ba <= h_bank;
                    sdram_a  <= h_row;
                    b_open[h_bank] <= 1'b1;
                    b_row[h_bank]  <= h_row;
                    b_act[h_bank]  <= 3'd0;
                end
            end
        endcase

        if (rst2) begin
            {sdram_cs_n, sdram_ras_n, sdram_cas_n, sdram_we_n} <= C_NOP;
            state    <= S_POWERUP;
            wait_n   <= INIT_CLOCKS[13:0];
            rf_count <= 9'd0;
            rf_due   <= 1'b0;
            dq_oe    <= 1'b0;
            since_rd <= 3'd7;
            since_rf <= 3'd7;
            p_on     <= 0;
            for (i = 0; i < 4; i = i + 1) begin
                lw_valid[i] <= 1'b0;
                b_open[i] <= 1'b0;
                b_act[i]  <= 3'd7;
                b_pre[i]  <= 3'd7;
                b_wr[i]   <= 3'd7;
            end
        end
    end
endmodule

`default_nettype wire
