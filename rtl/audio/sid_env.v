// ============================================================================
// Mirage 64 — sid_env.v: one voice's envelope (ADSR)
// ============================================================================
// A note isn't just switched on and off: its loudness follows an envelope.
//
//   level
//   255 |    /\
//       |   /  \_________  <- sustain level (SR high nibble x 17)
//       |  /             \
//     0 |_/               \______
//         A   D     S      R
//       gate=1 ......... gate=0
//
// Attack climbs from 0 to 255 when GATE goes to 1; Decay falls to the
// Sustain level and stays while GATE stays 1; Release falls to 0 after GATE
// goes to 0. A, D and R are 4-bit rates; each picks how many SID clocks pass
// between steps, from this table (the real chip's, measured long ago):
//
//   9 32 63 95 149 220 267 313 392 977 1954 3126 3907 11720 19532 31251
//
// (Attack 0 = 9 x 255 clocks = 2 ms to full volume; attack 15 = 8 s.)
// Decay and release aren't straight lines: below certain levels the steps
// come 2, 4, 8, 16 and 30 times further apart, an approximation of an
// exponential fade the chip makes with a second counter.
//
// The real chip's quirks are kept, because famous tunes depend on them:
//   - the rate counter is 15 bits and only checks for EQUALITY with the
//     period. Switch to a shorter rate while the counter is already past it,
//     and it must count all the way round (32768 clocks) first: the famous
//     "ADSR bug" (a note sometimes starting late).
//   - at level 0 the envelope sticks until the next attack.
//   - decay never goes UP to a sustain level set higher than the current level.
// ============================================================================

`default_nettype none

module sid_env (
    input  wire       clk,
    input  wire       reset,
    input  wire       tick,
    input  wire       gate,
    input  wire [7:0] ad,           // attack | decay
    input  wire [7:0] sr,           // sustain | release
    output reg  [7:0] level
);

    localparam [1:0] ATTACK = 2'd0, DECAY = 2'd1, RELEASE = 2'd2;
    reg [1:0]  state;
    reg [14:0] rate_cnt;
    reg [4:0]  exp_cnt, exp_period;
    reg        hold_zero, gate_q;

    function [14:0] period_of(input [3:0] rate);          // SID clocks per step
        case (rate)
            4'd0:  period_of = 15'd9;     4'd1:  period_of = 15'd32;    4'd2:  period_of = 15'd63;
            4'd3:  period_of = 15'd95;    4'd4:  period_of = 15'd149;   4'd5:  period_of = 15'd220;
            4'd6:  period_of = 15'd267;   4'd7:  period_of = 15'd313;   4'd8:  period_of = 15'd392;
            4'd9:  period_of = 15'd977;   4'd10: period_of = 15'd1954;  4'd11: period_of = 15'd3126;
            4'd12: period_of = 15'd3907;  4'd13: period_of = 15'd11720; 4'd14: period_of = 15'd19532;
            default: period_of = 15'd31251;
        endcase
    endfunction

    // (Everything inside "if (tick)", and written "next-state" style: the new
    // values are worked out first (n_...), then stored; the reset comes last.
    // See sid_voice.v for why.)
    reg [14:0] period, cnt_wrap, n_rate;
    reg [7:0]  sustain, n_level;
    reg [1:0]  n_state;
    reg [4:0]  n_exp_cnt, n_exp_period;
    reg        n_hold;

    always @(posedge clk) begin
        if (tick) begin
            period   = period_of(state == ATTACK ? ad[7:4] : state == DECAY ? ad[3:0] : sr[3:0]);
            sustain  = {sr[7:4], sr[7:4]};
            // The 15-bit rate counter; on the real chip it skips 0 as it wraps ($7FFF -> $0001).
            cnt_wrap = (rate_cnt == 15'h7FFF) ? 15'd1 : rate_cnt + 15'd1;

            n_state = state;
            n_level = level;
            n_rate = cnt_wrap;
            n_exp_cnt = exp_cnt;
            n_exp_period = exp_period;
            n_hold = hold_zero;

            if (gate & ~gate_q) begin               // GATE 0 -> 1: attack
                n_state = ATTACK;
                n_hold  = 1'b0;
            end else if (~gate & gate_q) begin      // GATE 1 -> 0: release
                n_state = RELEASE;
            end

            if (cnt_wrap == period) begin
                n_rate = 15'd0;                     // a step of the envelope is due ...
                if (state == ATTACK || exp_cnt + 5'd1 == exp_period) begin
                    n_exp_cnt = 5'd0;
                    if (!hold_zero) begin
                        case (state)
                            ATTACK: begin
                                n_level = level + 8'd1;
                                if (level == 8'hFE) begin
                                    n_state      = DECAY;
                                    n_exp_period = 5'd1;
                                end
                            end
                            DECAY:   if (level != sustain) n_level = level - 8'd1;
                            default: n_level = level - 8'd1;
                        endcase
                        // The fade's step spacing changes as the level passes these points:
                        if (state != ATTACK && (state == RELEASE || level != sustain)) begin
                            case (level - 8'd1)
                                8'h5D: n_exp_period = 5'd2;
                                8'h36: n_exp_period = 5'd4;
                                8'h1A: n_exp_period = 5'd8;
                                8'h0E: n_exp_period = 5'd16;
                                8'h06: n_exp_period = 5'd30;
                                8'h00: begin n_exp_period = 5'd1; n_hold = 1'b1; end
                                default: ;
                            endcase
                        end
                    end
                end else begin
                    n_exp_cnt = exp_cnt + 5'd1;
                end
            end

            gate_q     <= gate;
            state      <= n_state;
            level      <= n_level;
            rate_cnt   <= n_rate;
            exp_cnt    <= n_exp_cnt;
            exp_period <= n_exp_period;
            hold_zero  <= n_hold;
        end
        if (reset) begin
            state      <= RELEASE;
            level      <= 8'd0;
            rate_cnt   <= 15'd0;
            exp_cnt    <= 5'd0;
            exp_period <= 5'd1;
            hold_zero  <= 1'b1;
            gate_q     <= 1'b0;
        end
    end

endmodule

`default_nettype wire
