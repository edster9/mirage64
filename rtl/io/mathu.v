// ============================================================================
// Mirage 64 — mathu.v: the math unit at $D300 (multiply and divide)
// ============================================================================
// The 6502 has no multiply or divide instruction: a 16 x 16 multiplication
// takes it a few hundred clock cycles of shifting and adding (in SPIN3D the 3D
// math was 38-65% of a busy picture). This little chip does it in 17 clocks,
// while the program goes on with its next instructions.
//
// Registers ($D300; all readable):
//   $D300/01  A        (low, high)  the multiplicand, or the dividend's low 16 bits
//   $D302/03  B        (low, high)  the multiplier, or the divisor.
//                      WRITING $D303 STARTS the operation chosen in MODE
//   $D304/05  AH       the dividend's high 16 bits (divide: {AH, A} / B)
//   $D306     MODE     bit 0: 0 multiply, 1 divide;  bit 1: signed (two's complement);
//                      bit 2: accumulate: each product is ADDED to RESULT (multiply).
//                      Writing MODE clears RESULT (to start a sum of products)
//   $D308-0B  RESULT   multiply: the 32-bit product (lowest byte first)
//                      divide:   $D308/09 the quotient, $D30A/0B the remainder
//   $D30C     STATUS   bit 0: busy; bit 7: the last divide failed (divided by zero, or
//                      the quotient doesn't fit 16 bits; the quotient is then $FFFF)
//
// Reading RESULT while the unit is still working simply makes the CPU wait
// (`hold`, as the video ports do): a program never has to check STATUS.
// A signed divide works like C's: the quotient rounds towards zero, the
// remainder has the dividend's sign.
//
// How: the way you'd do them on paper, one bit per clock, on the sizes of the
// numbers (the signs are taken off first and put back at the end):
//   multiply: 16 steps of "double the sum; if this bit of B is 1, add A"
//   divide:   16 steps of "bring down the next bit; if B fits, take it away: a 1"
// One clock to take the signs off, 16 steps: 17 clocks. Only adders and
// registers: a few hundred LUTs, no block RAM.
//
// FAST_MUL (Phase 16, second version): the multiply instead uses the FPGA's own
// hardware multipliers ("DSP blocks", 56 of them, unused until now): four 12 x 12
// ones make one 16 x 16, in a single clock. A multiply then takes 2 clocks: the
// result is there before the CPU's next instruction can ask for it. (In the
// simulator the same is a Verilog `*`; for the FPGA, mul12.v names the Gowin
// block MULT12X12 itself: the open-source tools don't pick it on their own.)
// Tried 2026-12-08: Yosys keeps the four blocks, but nextpnr can't place them on
// the GW5A ("unable to find legal placement"; its other placer crashes): FAST_MUL
// stays off until the tools can, or for another board.
// ============================================================================

`default_nettype none

module mathu #(
    parameter ENABLE   = 1,             // 0: left out (reads $FF, never holds the CPU)
    parameter FAST_MUL = 0              // 1: multiply on the hardware multipliers (2 clocks).
                                        //    OFF: the open-source tools can't place the GW5A's
                                        //    multiplier blocks yet (nextpnr, 2026-12-08)
) (
    input  wire       clk,
    input  wire       reset,
    input  wire       en,               // the CPU's clock enable (reads are registered on it)
    input  wire [3:0] addr,             // the register (address bits 3..0)
    input  wire       we,               // a write to $D3xx (one clock, already gated by en)
    input  wire       rd,               // the CPU is reading $D3xx this cycle
    input  wire [7:0] din,
    output reg  [7:0] dout,
    output wire       hold              // RESULT wanted before it's ready: the CPU waits
);
    reg  [15:0] a, b, ah;
    reg  [2:0]  mode;
    reg  [31:0] result;
    reg         fail;

    localparam S_IDLE = 2'd0, S_SIGNS = 2'd1, S_RUN = 2'd2, S_FAST = 2'd3;
    reg  [1:0]  state;
    reg  [3:0]  bitn;                   // the step: bit 15 .. 0 of B (multiply)
    reg  [31:0] acc;                    // multiply: the sum; divide: {remainder, dividend bits / quotient}
    reg  [15:0] ua, ub;                 // the sizes of A and B
    reg         neg_q, neg_r, bad;      // signs to put back; the divide can't work
    reg         cdiv, csig, cacc;       // the operation, as it was when it started

    wire        is_div  = (state == S_SIGNS) ? mode[0] : cdiv;
    wire        signd   = (state == S_SIGNS) ? mode[1] : csig;
    wire [31:0] dvd     = {ah, a};
    wire        dvd_neg = signd && dvd[31];
    wire        b_neg   = signd && b[15];
    wire [31:0] dvd_abs = dvd_neg ? 32'd0 - dvd : dvd;
    wire [15:0] b_abs   = b_neg ? 16'd0 - b : b;
    wire [15:0] a_abs   = (signd && a[15]) ? 16'd0 - a : a;

    // one step of each
    wire [31:0] mul_next = {acc[30:0], 1'b0} + (ub[bitn] ? {16'd0, ua} : 32'd0);
    wire [16:0] rem_sh   = {acc[31:16], acc[15]};            // remainder x 2 + the next dividend bit
    wire [16:0] rem_sub  = rem_sh - {1'b0, ub};
    wire        fits     = !rem_sub[16];
    wire [31:0] div_next = fits ? {rem_sub[15:0], acc[14:0], 1'b1} : {rem_sh[15:0], acc[14:0], 1'b0};

    // the answer, after the last step, signs put back
    wire [15:0] q_abs  = div_next[15:0];
    wire [15:0] r_abs  = div_next[31:16];
    wire        q_over = signd && (neg_q ? (q_abs > 16'h8000) : (q_abs > 16'h7FFF));
    // the fast multiply: ua x ub from four 12 x 12 multipliers (11-bit and 5-bit pieces,
    // so every input is a positive 12-bit number, whether the block thinks signed or not)
    /* verilator lint_off UNUSEDSIGNAL */
    wire [23:0] p00, p01, p10, p11;     // (only the low bits can be non-zero)
    /* verilator lint_on UNUSEDSIGNAL */
    // (Only built with FAST_MUL: a hardware block's outputs unused, the tools still
    // keep the block, and the open-source placer can't place these.)
    generate if (FAST_MUL != 0) begin : g_fast
        mul12 m00 (.a({1'b0, ua[10:0]}),   .b({1'b0, ub[10:0]}),   .p(p00));
        mul12 m01 (.a({1'b0, ua[10:0]}),   .b({7'd0, ub[15:11]}),  .p(p01));
        mul12 m10 (.a({7'd0, ua[15:11]}),  .b({1'b0, ub[10:0]}),   .p(p10));
        mul12 m11 (.a({7'd0, ua[15:11]}),  .b({7'd0, ub[15:11]}),  .p(p11));
    end else begin : g_slow
        assign p00 = 24'd0;  assign p01 = 24'd0;  assign p10 = 24'd0;  assign p11 = 24'd0;
    end endgenerate
    wire [31:0] fast_p = {10'd0, p00[21:0]} + ({16'd0, p01[15:0]} << 11) + ({16'd0, p10[15:0]} << 11)
                       + ({22'd0, p11[9:0]} << 22);
    wire [31:0] fast_answer = neg_q ? 32'd0 - fast_p : fast_p;

    wire [31:0] answer = !is_div ? (neg_q ? 32'd0 - mul_next : mul_next)
                       : (bad || q_over) ? {r_abs, 16'hFFFF}
                       : {neg_r ? 16'd0 - r_abs : r_abs, neg_q ? 16'd0 - q_abs : q_abs};

    always @(posedge clk) begin
        if (reset || ENABLE == 0) begin
            a <= 16'd0; b <= 16'd0; ah <= 16'd0; mode <= 3'd0;
            result <= 32'd0; fail <= 1'b0; state <= S_IDLE;
            bitn <= 4'd0; acc <= 32'd0; ua <= 16'd0; ub <= 16'd0;
            neg_q <= 1'b0; neg_r <= 1'b0; bad <= 1'b0; cdiv <= 1'b0; csig <= 1'b0; cacc <= 1'b0;
        end else begin
            if (we) begin
                case (addr)
                    4'h0: a[7:0]   <= din;
                    4'h1: a[15:8]  <= din;
                    4'h2: b[7:0]   <= din;
                    4'h3: b[15:8]  <= din;
                    4'h4: ah[7:0]  <= din;
                    4'h5: ah[15:8] <= din;
                    4'h6: begin mode <= din[2:0]; result <= 32'd0; end
                    default: ;
                endcase
            end
            case (state)
                S_IDLE:
                    if (we && addr == 4'h3) state <= S_SIGNS;        // go (B is complete next clock)
                S_SIGNS: begin                                      // take the signs off
                    bitn  <= 4'd15;
                    ub    <= b_abs;
                    cdiv  <= mode[0];
                    csig  <= mode[1];
                    cacc  <= mode[2];
                    ua    <= a_abs;
                    acc   <= is_div ? dvd_abs : 32'd0;
                    neg_q <= is_div ? (dvd_neg ^ b_neg) : (signd && (a[15] ^ b[15]));
                    neg_r <= dvd_neg;
                    // a 16-bit quotient needs the dividend's high half below the divisor
                    bad   <= is_div && (b_abs == 16'd0 || dvd_abs[31:16] >= b_abs);
                    state <= (FAST_MUL != 0 && !mode[0]) ? S_FAST : S_RUN;
                end
                S_FAST: begin                                       // the product, in one clock
                    result <= cacc ? result + fast_answer : fast_answer;
                    fail   <= 1'b0;
                    state  <= S_IDLE;
                end
                default: begin                                      // S_RUN: 16 steps
                    acc  <= is_div ? div_next : mul_next;
                    bitn <= bitn - 4'd1;
                    if (bitn == 4'd0) begin
                        result <= (cacc && !is_div) ? result + answer : answer;
                        fail   <= is_div && (bad || q_over);
                        state  <= S_IDLE;
                    end
                end
            endcase
        end
    end

    wire busy = (state != S_IDLE);

    // Reads (registered, like the other chips). The CPU takes the byte in its NEXT
    // cycle: a RESULT read while busy sets rdwait, which holds that next cycle
    // until the answer is in; then the byte is fetched again and the CPU goes on.
    // (Decided on a register, not straight from the address: the 6502's address
    // depends on its clock enable, so that would be a loop.)
    reg       rdwait;
    reg [1:0] raddr;
    always @(posedge clk) begin
        if (reset) rdwait <= 1'b0;
        else if (en && rd && addr[3:2] == 2'b10 && busy && ENABLE != 0) begin
            rdwait <= 1'b1;
            raddr  <= addr[1:0];
        end else if (rdwait && !busy) begin
            rdwait <= 1'b0;
            dout   <= result[{raddr, 3'b000} +: 8];
        end
        if (en) begin
            case (addr)
                4'h0: dout <= a[7:0];
                4'h1: dout <= a[15:8];
                4'h2: dout <= b[7:0];
                4'h3: dout <= b[15:8];
                4'h4: dout <= ah[7:0];
                4'h5: dout <= ah[15:8];
                4'h6: dout <= {5'd0, mode};
                4'h8: dout <= result[7:0];
                4'h9: dout <= result[15:8];
                4'hA: dout <= result[23:16];
                4'hB: dout <= result[31:24];
                4'hC: dout <= {fail, 6'd0, busy};
                default: dout <= 8'hFF;
            endcase
            if (ENABLE == 0) dout <= 8'hFF;
        end
    end
    assign hold = rdwait;
endmodule


`default_nettype wire
