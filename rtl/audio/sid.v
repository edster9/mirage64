// ============================================================================
// Mirage 64 — sid.v: the sound chip at $D400 (SID-compatible)
// ============================================================================
// A sound chip with the same registers as the Commodore 64's SID (MOS 6581 /
// 8580), at the same address, so the C64's music players work unchanged.
//
//   3 voices, each:  oscillator + 4 waveforms (sid_voice.v) -> envelope (sid_env.v)
//   then:            a filter (low/band/high-pass + resonance), volume
//   then:            the C64's own output stage (a 16 kHz low-pass, a 16 Hz high-pass)
//   out:             16-bit samples, 48,000 per second, on the audio pins
//
// Registers ($D400 + ...; voice 2 = +7, voice 3 = +14):
//   $00/$01  FREQ lo/hi           $05  ATTACK | DECAY
//   $02/$03  PULSE WIDTH (12 bits) $06  SUSTAIN | RELEASE
//   $04      CONTROL: noise pulse saw tri | test ring sync GATE
//   $15/$16  FILTER CUTOFF (11 bits: $15 bits 2..0, $16 = bits 10..3)
//   $17      RESONANCE | filter ext v3 v2 v1   (which voices go through the filter)
//   $18      3OFF HP BP LP | VOLUME
//   $19/$1A  paddles (read: $FF, none connected)
//   $1B      OSC3: voice 3's waveform, top 8 bits (read: random numbers from noise!)
//   $1C      ENV3: voice 3's envelope (read)
//   $1D      Mirage 64 only: bit 0 = 8580 model (0 = 6581, the default)
//
// The SID clock is ~1 MHz (tick, from clock_gen: 985,248 Hz like a PAL C64).
// Everything here moves only on its ticks; after each tick, ONE shared
// multiplier does the arithmetic over 18 clocks (below: why).
//
// The real chip is half digital, half ANALOG: its filter is made of op-amps
// and capacitors, and every 6581 sounds a bit different. Here the filter is
// the classic digital "state variable" filter (two integrators); the 6581's
// cutoff curve is an approximation of a typical chip, the 8580's is a line.
// ============================================================================

`default_nettype none

module sid #(
    parameter ENABLE = 1                // 0: a silent chip (build profiles, system_top.v)
) (
    input  wire        clk,
    input  wire        reset,
    input  wire        en,          // CPU clock enable (register read path)
    input  wire [4:0]  addr,
    input  wire        we,
    input  wire [7:0]  din,
    output reg  [7:0]  dout,

    input  wire        tick,        // the SID clock (~1 MHz)
    input  wire        ntsc,        // the SID clock is 1,022,727 Hz instead of 985,248 (output rate)
    output reg  signed [15:0] sample,     // the sound: 48,000 samples per second (signed)
    output reg         sample_valid       // one-clock pulse: a new sample
);

    // Switched off (ENABLE = 0), the chip never sees a tick: nothing moves, no
    // samples come out. Verilator then drops all the logic that only acts on ticks.
    wire tk = ENABLE ? tick : 1'b0;

    // ========================================================================
    // Registers
    // ========================================================================
    reg [7:0] r [0:24];             // $00-$18, as written
    reg       model_8580;
    integer i;

    always @(posedge clk) begin
        if (reset) begin
            for (i = 0; i < 25; i = i + 1) r[i] <= 8'd0;
            model_8580 <= 1'b0;
        end else if (we) begin
            if (addr <= 5'd24) r[addr] <= din;
            else if (addr == 5'd29) model_8580 <= din[0];
        end
    end

    // ========================================================================
    // Three voices (each: oscillator, envelope)
    // ========================================================================
    wire [2:0]  msb, rise;
    wire [11:0] wave [0:2];
    wire [7:0]  env  [0:2];

    genvar v;
    generate
        for (v = 0; v < 3; v = v + 1) begin : voice
            localparam integer B = v * 7;               // this voice's registers
            localparam integer S = (v + 2) % 3;         // its sync/ring source: the previous voice
            sid_voice osc (
                .clk      (clk),
                .reset    (reset),
                .tick     (tk),
                .freq     ({r[B + 1], r[B]}),
                .pw       ({r[B + 3][3:0], r[B + 2]}),
                .ctrl     (r[B + 4]),
                .src_msb  (msb[S]),
                .src_rise (rise[S]),
                .msb      (msb[v]),
                .rise     (rise[v]),
                .wave     (wave[v])
            );
            sid_env envelope (
                .clk   (clk),
                .reset (reset),
                .tick  (tk),
                .gate  (r[B + 4][0]),
                .ad    (r[B + 5]),
                .sr    (r[B + 6]),
                .level (env[v])
            );
        end
    endgenerate

    // ========================================================================
    // The arithmetic after each tick: ONE multiplier, shared
    // ========================================================================
    // Each SID tick needs about a dozen multiplications (each voice's volume, the
    // cutoff curve, the filter, the volume knob, the C64's output stage, the
    // averaging down to 48 kHz). Written as a dozen `*`, an FPGA gets a dozen
    // multipliers built of plain logic: on the Gowin GW5A that was 11,000 LUTs,
    // half the chip (`make pnr`, Phase 11.5; Yosys can't use this chip's DSP
    // blocks yet). But the SID is slow: ticks come ~25 clocks apart. So ONE
    // multiplier (37 x 17 bits, signed x unsigned: mul_sa below) does them all, one per clock, in the
    // order the calculation needs them: `st` counts the clocks after a tick
    // (1 ... ST_LAST, then 0 = idle). The product of clock n is in `p` on clock
    // n+1. Every product keeps exactly the bits it always had: the sound is
    // bit-for-bit the same as with a dozen multipliers.
    //
    //   st  multiplies (-> p)                 uses p (the previous clock's product)
    //    1  cutoff curve: (hi - lo) x fc frac
    //    2  voice 1: (waveform - $800) x env   w0 (the cutoff)
    //    3  voice 2                             voice 1's output
    //    4  voice 3                             voice 2's output
    //    5                                      voice 3's output
    //    6  bp x 1/Q                            (filter input, bypass mix; old bp, lp kept)
    //    7                                      hp = bp/Q - lp - in
    //    8  hp x w0
    //    9                                      bp -= w0 hp
    //   10  bp x w0
    //   11                                      lp -= w0 bp
    //   12  (filter outputs + bypass) x volume
    //   13                                      mixed
    //   14  (lp' - dc') x 107                   (C64 output stage: the 16 Hz high-pass ...
    //   15  (mixed - lp') x 106993              dc' += ...  (... and the 16 kHz low-pass)
    //   16                                      lp' += ...
    //   17  sum x 1/n (a sample is due)         (the 48 kHz box filter)
    //   18                                      the sample
    localparam [4:0] ST_LAST = 5'd18;
    reg [4:0] st;
    always @(posedge clk) begin
        if (tk) st <= 5'd1;
        else if (st != 5'd0) st <= (st == ST_LAST) ? 5'd0 : st + 5'd1;
        if (reset) st <= 5'd0;
    end

    // Filter settings: cutoff -> w0 = 2 pi f / f_sid (x 2^20), resonance -> 1/Q (x 2^10)
    // 6581: an S-shaped curve (220 Hz ... 16 kHz), 17 points, one per 128 steps of fc.
    function [16:0] w0_6581(input [4:0] k);
        case (k)
            5'd0:  w0_6581 = 17'd1471;   5'd1:  w0_6581 = 17'd1538;   5'd2:  w0_6581 = 17'd1739;
            5'd3:  w0_6581 = 17'd2073;   5'd4:  w0_6581 = 17'd2809;   5'd5:  w0_6581 = 17'd5216;
            5'd6:  w0_6581 = 17'd10699;  5'd7:  w0_6581 = 17'd21399;  5'd8:  w0_6581 = 17'd32098;
            5'd9:  w0_6581 = 17'd36779;  5'd10: w0_6581 = 17'd41460;  5'd11: w0_6581 = 17'd47478;
            5'd12: w0_6581 = 17'd54834;  5'd13: w0_6581 = 17'd64864;  5'd14: w0_6581 = 17'd76901;
            5'd15: w0_6581 = 17'd90944;  default: w0_6581 = 17'd106993;
        endcase
    endfunction

    function [10:0] div_q_of(input [3:0] res);          // 1024 / (0.707 + res / 15)
        case (res)
            4'd0:  div_q_of = 11'd1448;  4'd1:  div_q_of = 11'd1324;  4'd2:  div_q_of = 11'd1219;  4'd3:  div_q_of = 11'd1129;
            4'd4:  div_q_of = 11'd1052;  4'd5:  div_q_of = 11'd984;   4'd6:  div_q_of = 11'd925;   4'd7:  div_q_of = 11'd872;
            4'd8:  div_q_of = 11'd826;   4'd9:  div_q_of = 11'd783;   4'd10: div_q_of = 11'd745;   4'd11: div_q_of = 11'd711;
            4'd12: div_q_of = 11'd679;   4'd13: div_q_of = 11'd651;   4'd14: div_q_of = 11'd624;   default: div_q_of = 11'd600;
        endcase
    endfunction

    function [11:0] recip_of(input [4:0] n);   // 65536 / n
        case (n)
            5'd19:   recip_of = 12'd3449;
            5'd21:   recip_of = 12'd3121;
            5'd22:   recip_of = 12'd2979;
            default: recip_of = 12'd3277;      // 20
        endcase
    endfunction

    function signed [22:0] x23(input signed [20:0] a);
        x23 = {{2{a[20]}}, a};
    endfunction

    function signed [36:0] x37_28(input signed [27:0] a);   // sign-extend to the multiplier's width
        x37_28 = {{9{a[27]}}, a};
    endfunction

    function signed [27:0] sat28(input signed [29:0] x);        // clip instead of wrapping
        sat28 = (x > 30'sd134217727) ? 28'sd134217727 : (x < -30'sd134217728) ? -28'sd134217728 : x[27:0];
    endfunction

    wire [10:0] fc  = {r[22], r[21][2:0]};

    reg signed [20:0] vout [0:2];
    reg signed [22:0] vi, vnf;         // filter input, the voices that bypass it
    reg        [16:0] w0, w0_lo;
    reg        [10:0] div_q;
    reg signed [27:0] vhp, vbp, vlp;   // the filter's state: high, band, low-pass
    reg signed [27:0] o_vlp;           // lp as it was (hp needs the old one)
    reg signed [31:0] mixed;
    reg signed [31:0] ext_lp, ext_dc;  // the C64's output stage
    reg  [20:0] rate_acc;              // counts 48,000 per SID tick, wraps at the SID clock rate
    reg  signed [36:0] sum;
    reg  [4:0]  count;
    reg         due;                   // a sample is being averaged (st 17 -> 18)

    // (temporaries; products keep only their useful bits)
    /* verilator lint_off UNUSEDSIGNAL */
    reg signed [54:0] p;               // the multiplier's output: last clock's product
    reg signed [36:0] ma;              // the multiplier's inputs this clock
    reg signed [17:0] mb;
    reg        [16:0] t_hi;
    reg signed [29:0] t_new;
    reg signed [31:0] t_vf, t_premix, t_filt;
    reg signed [32:0] t_diff;
    reg        [21:0] t_rate;
    reg        [20:0] t_mod;
    reg signed [36:0] t_total;
    /* verilator lint_on UNUSEDSIGNAL */

    // Each voice: (waveform made signed: -2048..+2047) x level 0..255, about +-522,000
    function signed [36:0] wave_s(input [11:0] w);
        wave_s = {25'd0, w} - 37'd2048;
    endfunction

    // ---- The multiplier itself, written out --------------------------------------------
    // Yosys builds a `*` as a large web of logic on this chip (it can't use the GW5A's
    // DSP blocks yet): 4,800 LUTs and 3,400 MUX2s for this one. Written out as the
    // school method instead: the first factor (signed, 37 bits) times the second
    // (17 bits, never negative here) = 17 shifted copies of the first, added up.
    // Every addition is a fast carry chain. But 17 additions in a row are too slow
    // for one 25.2 MHz clock (18.5 MHz measured), so: three chains side by side
    // (6 + 6 + 5 copies), then their sums (34.8 MHz). ~1,500 LUTs + carry chains.
    // (Written as a balanced tree instead, Yosys recognizes "a multiplication"
    // again and builds its big version.)
    function signed [54:0] mul_sa(input signed [36:0] a, input [16:0] b);
        integer k;
        reg signed [54:0] c0, c1, c2;
        begin
            c0 = 55'sd0;
            c1 = 55'sd0;
            c2 = 55'sd0;
            for (k = 0; k < 6; k = k + 1)
                if (b[k]) c0 = c0 + ({{18{a[36]}}, a} <<< k);
            for (k = 6; k < 12; k = k + 1)
                if (b[k]) c1 = c1 + ({{18{a[36]}}, a} <<< k);
            for (k = 12; k < 17; k = k + 1)
                if (b[k]) c2 = c2 + ({{18{a[36]}}, a} <<< k);
            mul_sa = c0 + c1 + c2;
        end
    endfunction

    always @(posedge clk) begin
        sample_valid <= 1'b0;
        if (st != 5'd0) begin
            ma = 37'sd0;
            mb = 18'sd0;
            case (st)
                5'd1: begin                // the cutoff: interpolate the 6581's curve; the resonance
                    w0_lo <= w0_6581({1'b0, fc[10:7]});
                    t_hi   = w0_6581({1'b0, fc[10:7]} + 5'd1);
                    ma     = {20'd0, t_hi - w0_6581({1'b0, fc[10:7]})};     // (the curve only rises)
                    mb     = {11'd0, fc[6:0]};
                    div_q <= div_q_of(r[23][7:4]);
                end
                5'd2: begin
                    w0 <= model_8580 ? 17'd200 + {6'd0, fc} * 17'd41      // 8580: a line, ~0 ... 12.5 kHz
                                     : w0_lo + p[23:7];
                    ma = wave_s(wave[0]);  mb = {10'd0, env[0]};
                end
                5'd3: begin
                    vout[0] <= p[20:0];
                    ma = wave_s(wave[1]);  mb = {10'd0, env[1]};
                end
                5'd4: begin
                    vout[1] <= p[20:0];
                    ma = wave_s(wave[2]);  mb = {10'd0, env[2]};
                end
                5'd5: vout[2] <= p[20:0];
                5'd6: begin                // who goes through the filter; hp's first product
                    vi  <= (r[23][0] ? x23(vout[0]) : 23'sd0) + (r[23][1] ? x23(vout[1]) : 23'sd0) +
                           (r[23][2] ? x23(vout[2]) : 23'sd0);
                    vnf <= (r[23][0] ? 23'sd0 : x23(vout[0])) + (r[23][1] ? 23'sd0 : x23(vout[1])) +
                           ((r[23][2] | r[24][7]) ? 23'sd0 : x23(vout[2]));     // 3OFF: voice 3 silent unless filtered
                    o_vlp <= vlp;
                    ma = x37_28(vbp);  mb = {7'd0, div_q};
                end
                // The state variable filter (two integrators):
                //   hp = bp / Q - lp - in;   bp -= w0 * hp;   lp -= w0 * bp
                // (Like the real chip's op-amp integrators, the outputs come out inverted.)
                5'd7: begin
                    t_new = p[39:10] - {{2{o_vlp[27]}}, o_vlp} - {{7{vi[22]}}, vi};
                    vhp  <= sat28(t_new);
                end
                5'd8: begin ma = x37_28(vhp);  mb = {1'b0, w0}; end
                5'd9: begin
                    t_new = {{2{vbp[27]}}, vbp} - {{4{p[45]}}, p[45:20]};
                    vbp  <= sat28(t_new);
                end
                5'd10: begin ma = x37_28(vbp);  mb = {1'b0, w0}; end
                5'd11: begin
                    t_new = {{2{vlp[27]}}, vlp} - {{4{p[45]}}, p[45:20]};
                    vlp  <= sat28(t_new);
                end
                // Mix + volume. The 6581 has a large DC offset in its mixer, so writing the
                // VOLUME register makes a click: tunes play 4-bit samples (drums, speech) that
                // way. The 8580 hardly has one: on it those samples are nearly silent, as on
                // real hardware.
                5'd12: begin
                    t_vf     = (r[24][4] ? {{4{vlp[27]}}, vlp} : 32'sd0) + (r[24][5] ? {{4{vbp[27]}}, vbp} : 32'sd0) +
                               (r[24][6] ? {{4{vhp[27]}}, vhp} : 32'sd0);
                    t_premix = {{9{vnf[22]}}, vnf} + t_vf + (model_8580 ? 32'sd16000 : 32'sd522240);
                    ma = {{5{t_premix[31]}}, t_premix};  mb = {14'd0, r[24][3:0]};
                end
                5'd13: mixed <= p[31:0];
                // The C64's output stage: 16 kHz low-pass, 16 Hz high-pass (blocks DC)
                5'd14: begin
                    t_diff = {ext_lp[31], ext_lp} - {ext_dc[31], ext_dc};
                    ma = {{4{t_diff[32]}}, t_diff};  mb = 18'sd107;
                end
                5'd15: begin
                    ext_dc <= ext_dc + p[51:20];
                    t_diff  = {mixed[31], mixed} - {ext_lp[31], ext_lp};
                    ma = {{4{t_diff[32]}}, t_diff};  mb = 18'sd106993;
                end
                5'd16: ext_lp <= ext_lp + p[51:20];
                // Down to 48,000 samples per second: average the ~20.5 SID-clock values that
                // fall into each sample period (a "box filter")
                5'd17: begin
                    t_mod   = ntsc ? 21'd1022727 : 21'd985248;
                    t_rate  = {1'b0, rate_acc} + 22'd48000;             // +48,000 per tick; wraps at the SID clock rate
                    t_filt  = ext_lp - ext_dc;                          // the output stage's result
                    t_total = sum + {{5{t_filt[31]}}, t_filt};
                    due    <= t_rate >= {1'b0, t_mod};
                    if (t_rate >= {1'b0, t_mod}) begin
                        // A sample: the average (x 65536 / n) ...
                        ma        = t_total;  mb = {6'd0, recip_of(count + 5'd1)};
                        rate_acc <= t_rate[20:0] - t_mod;
                        sum      <= 37'sd0;
                        count    <= 5'd0;
                    end else begin
                        rate_acc <= t_rate[20:0];
                        sum      <= t_total;
                        count    <= count + 5'd1;
                    end
                end
                5'd18: if (due) begin      // ... / 65536, then / 1024 for 16 bits
                    // ($signed: a part-select like p[49:26] is unsigned in Verilog, even of a signed reg)
                    sample       <= ($signed(p[49:26]) > 24'sd32767)  ? 16'sd32767 :
                                    ($signed(p[49:26]) < -24'sd32768) ? -16'sd32768 : p[41:26];
                    sample_valid <= 1'b1;
                end
                default: ;
            endcase
            p <= mul_sa(ma, mb[16:0]);
        end

        if (reset) begin
            vhp      <= 28'sd0;
            vbp      <= 28'sd0;
            vlp      <= 28'sd0;
            ext_lp   <= 32'sd0;
            ext_dc   <= 32'sd0;
            rate_acc <= 21'd0;
            sum      <= 37'sd0;
            count    <= 5'd0;
            sample   <= 16'sd0;
            due      <= 1'b0;
        end
    end

    // ========================================================================
    // Reads (registered, like the other chips; no side effects)
    // ========================================================================
    always @(posedge clk) begin
        if (en) begin
            case (addr)
                5'd25, 5'd26: dout <= 8'hFF;                 // paddles: none
                5'd27:        dout <= wave[2][11:4];         // OSC3
                5'd28:        dout <= env[2];                // ENV3
                5'd29:        dout <= {7'd0, model_8580};
                default:      dout <= 8'h00;                 // the rest are write-only
            endcase
        end
    end

endmodule

`default_nettype wire
