// ============================================================================
// Mirage 64 — an SDRAM controller for Sipeed's SDRAM module (boards/primer25k/sdram.v)
// ============================================================================
// The module on the Primer 25K's 2x20 header has a Winbond W9825G6KH: 32 MB,
// 16 data bits, 4 banks of 8,192 rows of 512 words. (No clock enable: it's
// always on.) It HAS byte masks, DQM (header pins 29 and 30): while one is high
// the chip ignores that byte on a write and switches its outputs OFF on a read.
// Left floating they read as high, and every read comes back $FF (the first
// test on the real board found exactly that), so we drive them low: all bytes on.
//
// This controller connects it to the Mirage 64's memory-module plug (xm_*,
// rtl/mem/xmem.v): one byte per access, so it stores ONE BYTE PER WORD (the low
// 8 bits). Simple first, at the computer's own 25.2 MHz:
//
//   - every access opens its row and closes it again (auto-precharge),
//   - CAS latency 2, bursts of 1,
//   - an AUTO REFRESH every 190 clocks (the chip needs one every 7.8 us),
//   - the SDRAM's clock is ours, inverted: our commands change on our rising
//     edge, the chip samples them on ITS rising edge half a clock (~20 ns) later.
//
// Timings (W9825G6KH-6, at 25.2 MHz = 39.7 ns a clock): tRCD 15 ns, tRP 15 ns
// (1 clock each), tRC 60 ns, tRAS 42 ns (2 clocks), tWR 2 clocks, tMRD 2 clocks.
//
//   read:  ACTIVE, READ+precharge, (CL 2: the word arrives), ack    ~5 clocks
//   write: ACTIVE, WRITE+precharge (with the data), wait tWR + tRP, ack  ~5 clocks
//
// Faster later (for the video memory, Phase 11.5): 126 MHz, rows kept open.
// ============================================================================

`default_nettype none

module sdram #(
    parameter integer INIT_CLOCKS    = 6000,   // > 200 us after power-up (5,040 clocks)
    parameter integer REFRESH_CLOCKS = 190,    // 7.8 us = 196 clocks; a little early
    // How many of the 16 data pins are wired up. One byte per word needs only
    // the low 8; the boards use 8 (DQ8-15 then float on writes: the upper byte
    // holds junk nobody reads). On the Primer 25K's header, DQ12/DQ13 are the
    // FPGA's I2C configuration pins (B2/C2): using them needs i2c_as_gpio, and
    // that together with HDMI's ODDRs kept the bitstream from booting from flash.
    parameter integer DQ_BITS        = 16
) (
    input  wire        clk,                    // 25.2 MHz
    input  wire        reset,

    // the Mirage 64's memory-module plug
    input  wire        xm_req,                 // held until xm_ack
    input  wire        xm_we,
    input  wire [23:0] xm_addr,
    input  wire [7:0]  xm_wdata,
    output reg         xm_ack,
    output reg  [7:0]  xm_rdata,

    // the SDRAM chip
    output wire        sdram_clk,
    output reg         sdram_cs_n,
    output reg         sdram_ras_n,
    output reg         sdram_cas_n,
    output reg         sdram_we_n,
    output reg  [1:0]  sdram_ba,
    output reg  [12:0] sdram_a,
    output wire [1:0]  sdram_dqm,
    inout  wire [DQ_BITS-1:0] sdram_dq
);
    assign sdram_clk = ~clk;
    assign sdram_dqm = 2'b00;                  // both bytes, always

    // Commands: {CS#, RAS#, CAS#, WE#}
    localparam [3:0] C_NOP = 4'b0111, C_ACTIVE = 4'b0011, C_READ = 4'b0101, C_WRITE = 4'b0100,
                     C_PRECHARGE = 4'b0010, C_REFRESH = 4'b0001, C_MODE = 4'b0000;
    // Mode register: burst length 1, sequential, CAS latency 2, single writes
    localparam [12:0] MODE = 13'b000_0_00_010_0_000;

    reg [15:0] dq_out;
    reg        dq_oe;
    assign sdram_dq = dq_oe ? dq_out[DQ_BITS-1:0] : {DQ_BITS{1'bz}};

    // The word address: one byte per word, so the byte address IS the word address
    //   row = xm_addr[23:11], bank = xm_addr[10:9], column = xm_addr[8:0]
    wire [12:0] row  = xm_addr[23:11];
    wire [1:0]  bank = xm_addr[10:9];
    wire [8:0]  col  = xm_addr[8:0];

    localparam [3:0] S_POWERUP = 4'd0, S_PRECHARGE = 4'd1, S_INIT_REFRESH = 4'd2, S_MODE = 4'd3,
                     S_IDLE = 4'd4, S_REFRESH = 4'd5, S_ROW = 4'd6, S_READ_WAIT = 4'd7,
                     S_WRITE_WAIT = 4'd8;
    reg [3:0]  state;
    reg [12:0] wait_n;              // clocks to wait in this state
    reg [3:0]  inits;               // AUTO REFRESHes left in the power-up sequence
    reg [7:0]  refresh_count;
    reg        refresh_due;

    // At power-up (and in reset) the command pins must say "nothing" (NOP, CS# high):
    // all zeros would be a MODE REGISTER command to a chip that isn't ready yet.
    initial {sdram_cs_n, sdram_ras_n, sdram_cas_n, sdram_we_n} = 4'b1111;

    task command(input [3:0] c);
        {sdram_cs_n, sdram_ras_n, sdram_cas_n, sdram_we_n} <= c;
    endtask

    always @(posedge clk) begin
        command(C_NOP);
        dq_oe  <= 1'b0;
        xm_ack <= 1'b0;

        // The refresh clock: one is due every REFRESH_CLOCKS
        if (refresh_count == REFRESH_CLOCKS[7:0] - 8'd1) begin
            refresh_count <= 8'd0;
            refresh_due   <= 1'b1;
        end else begin
            refresh_count <= refresh_count + 8'd1;
        end

        if (wait_n != 13'd0) begin
            wait_n <= wait_n - 13'd1;
        end else begin
            case (state)
                // ---- Power-up: wait, precharge all, 8 refreshes, the mode register ----
                S_POWERUP: begin
                    command(C_PRECHARGE);
                    sdram_a[10] <= 1'b1;                  // (all banks)
                    wait_n <= 13'd1;                      // tRP
                    state  <= S_PRECHARGE;
                end
                S_PRECHARGE: begin
                    inits <= 4'd8;
                    state <= S_INIT_REFRESH;
                end
                S_INIT_REFRESH: begin
                    if (inits == 4'd0) begin
                        command(C_MODE);
                        sdram_ba <= 2'd0;
                        sdram_a  <= MODE;
                        wait_n   <= 13'd2;                // tMRD
                        state    <= S_MODE;
                    end else begin
                        command(C_REFRESH);
                        inits  <= inits - 4'd1;
                        wait_n <= 13'd2;                  // tRC
                    end
                end
                S_MODE: state <= S_IDLE;

                // ---- Running ------------------------------------------------------------
                S_IDLE: begin
                    if (refresh_due) begin
                        command(C_REFRESH);
                        refresh_due <= 1'b0;
                        wait_n <= 13'd2;                  // tRC
                        state  <= S_REFRESH;
                    end else if (xm_req && !xm_ack) begin // (while our ack is out, xmem still
                        command(C_ACTIVE);                //  shows the request it just got: not a new one)
                        sdram_ba <= bank;
                        sdram_a  <= row;
                        state    <= S_ROW;                // tRCD: the next clock is enough
                    end
                end
                S_REFRESH: state <= S_IDLE;
                S_ROW: begin
                    sdram_a <= {2'b00, 1'b1, 1'b0, col}; // A10 = 1: precharge after it
                    if (xm_we) begin
                        command(C_WRITE);
                        dq_out <= {8'h00, xm_wdata};
                        dq_oe  <= 1'b1;
                        wait_n <= 13'd2;                  // tWR + tRP
                        state  <= S_WRITE_WAIT;
                    end else begin
                        command(C_READ);
                        wait_n <= 13'd2;                  // CAS latency 2 (+ the half clock: see top)
                        state  <= S_READ_WAIT;
                    end
                end
                S_READ_WAIT: begin
                    xm_rdata <= sdram_dq[7:0];            // the word, 3 clocks after READ
                    xm_ack   <= 1'b1;
                    state    <= S_IDLE;
                end
                S_WRITE_WAIT: begin
                    xm_ack <= 1'b1;
                    state  <= S_IDLE;
                end
                default: state <= S_POWERUP;
            endcase
        end

        if (reset) begin
            command(C_NOP);
            {sdram_cs_n} <= 1'b1;
            state         <= S_POWERUP;
            wait_n        <= INIT_CLOCKS[12:0];
            refresh_count <= 8'd0;
            refresh_due   <= 1'b0;
            inits         <= 4'd0;
            dq_oe         <= 1'b0;
            xm_ack        <= 1'b0;
        end
    end
endmodule

`default_nettype wire
