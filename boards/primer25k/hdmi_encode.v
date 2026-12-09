// ============================================================================
// Mirage 64 — HDMI with sound: the 10-bit words for each pixel (boards/primer25k/hdmi_encode.v)
// ============================================================================
// DVI sends a picture: in each pixel's time, one 10-bit TMDS word on each of
// three channels (blue, green, red), and in the blanking four "control" words
// that carry the syncs. HDMI adds DATA ISLANDS: short bursts in the blanking
// that carry packets of data: here the sound, its clock, and two descriptions
// ("InfoFrames") of the picture and the sound. Each pixel time in an island sends
// 4 bits per channel, each as a 10-bit TERC4 word (16 words chosen to be easy to
// recognize and DC-balanced).
//
// Every line (in the horizontal blanking, starting where hsync begins):
//
//   8 pixels   preamble: control words whose CTL bits say "an island follows"
//   2          leading guard band (fixed words the receiver locks on to)
//   2 x 32     two packets
//   2          trailing guard band
//
// and before each line of picture: an 8-pixel preamble ("video follows") and a
// 2-pixel video guard band. To know that a line of picture is coming, the
// picture is delayed by 12 pixels here, and DE (display enable) seen early.
//
// A packet = a header (3 bytes + 1 byte of error correction, BCH) sent one bit a
// pixel on channel 0, and four subpackets (7 bytes + 1 of error correction each)
// sent two bits a pixel on channels 1 and 2. Which packets:
//   slot 1: audio samples (4 at a time, when 4 are waiting) or a null packet
//   slot 2: the AVI InfoFrame (the first line of the frame), the Audio
//           InfoFrame (the second), Audio Clock Regeneration (every 4th line:
//           N and CTS, from which the receiver rebuilds the 48 kHz clock),
//           otherwise a null packet
//
// The sound chip makes 16-bit mono samples, 48,000 a second of its C64 clock,
// which clock_gen makes from the system clock knowing its frequency (CLK_HZ). So
// with N = 6144 the "cycle time stamp" CTS = 6144 x clock / (128 x 48000) =
// clock / 1000: 25000 at 25.0 MHz (the board's top sets it). It must match the
// clock the samples are really made from: when the board ran 25.2 MHz with the
// C64 clock computed for 25.175, the true rate was 48,048 Hz and CTS 25175.
//
// Packet layouts, the TERC4 table, guard bands, preambles: HDMI 1.4, checked
// against hdl-util/hdmi (MIT OR Apache-2.0), an HDMI core proven on real TVs.
// ============================================================================

`default_nettype none

module hdmi_encode #(
    parameter [19:0] N_ACR   = 20'd6144,
    parameter [19:0] CTS_ACR = 20'd25175        // system clock / 1000 (see above)
) (
    input  wire        clk,             // the pixel clock
    input  wire        reset,
    input  wire [3:0]  r, g, b,
    input  wire        hsync_n, vsync_n, de,
    input  wire [15:0] audio_sample,    // signed, mono
    input  wire        audio_valid,     // one-clock pulse: a new sample
    output wire [9:0]  q0, q1, q2       // blue/channel 0, green/1, red/2: this pixel's words
);
    // ---- 1. The picture, 12 pixels late; DE seen 12 pixels ahead ------------------
    localparam D = 12;
    reg [13:0] vpipe [0:D-1];           // {hs, vs, r, g, b}, oldest at D-1
    reg [D-1:0] de_d;                   // de_d[i]: DE i+1 pixels ago; de_d[D-1]: the pixel being sent
    integer k;
    always @(posedge clk) begin
        vpipe[0] <= {hsync_n, vsync_n, r, g, b};
        for (k = 1; k < D; k = k + 1) vpipe[k] <= vpipe[k-1];
        de_d <= {de_d[D-2:0], de};
    end
    wire       o_de = de_d[D-1];
    wire       o_hs = vpipe[D-1][13];
    wire       o_vs = vpipe[D-1][12];
    wire [3:0] o_r  = vpipe[D-1][11:8];
    wire [3:0] o_g  = vpipe[D-1][7:4];
    wire [3:0] o_b  = vpipe[D-1][3:0];
    // the picture starts within 2 pixels: video guard band; within 3..10: preamble
    wire v_guard = !o_de && de_d[D-3];
    wire v_pre   = !o_de && de_d[1] && !de_d[D-3];

    // ---- 2. Where we are in the line (from hsync's start), and in the frame --------
    reg        hs_prev = 1'b1, vs_prev = 1'b1;
    reg  [9:0] hc = 10'd1023;           // pixels since hsync began
    reg  [9:0] vline = 10'd0;           // lines since vsync began (counted at the island's end)
    always @(posedge clk) begin
        hs_prev <= o_hs;
        vs_prev <= o_vs;
        if (hs_prev && !o_hs) hc <= 10'd0;
        else if (hc != 10'd1023) hc <= hc + 10'd1;
        if (vs_prev && !o_vs) vline <= 10'd0;
        else if (hc == 10'd100) vline <= vline + 10'd1;
    end
    localparam NPKT = 2;
    localparam I_GUARD1 = 8, I_DATA = 10, I_GUARD2 = 10 + 32 * NPKT, I_END = 12 + 32 * NPKT;
    wire       d_pre   = (hc < I_GUARD1);
    wire       d_guard = (hc >= I_GUARD1 && hc < I_DATA) || (hc >= I_GUARD2 && hc < I_END);
    wire       d_data  = (hc >= I_DATA && hc < I_GUARD2);
    wire [9:0] pix_v   = hc - I_DATA;
    wire [4:0] pix     = pix_v[4:0];    // pixel within the packet

    // ---- 3. The sound: a little queue of samples -----------------------------------
    reg [15:0] aq [0:7];
    reg  [2:0] aq_w = 3'd0, aq_r = 3'd0;
    reg  [3:0] aq_n = 4'd0;
    reg  [7:0] frame = 8'd0;            // the IEC 60958 frame (0..191) of the next sample
    wire       take4 = (hc == I_DATA - 1) && (aq_n >= 4'd4);   // slot 1 will carry 4 samples

    // ---- 4. The packets -------------------------------------------------------------
    // Packet types: 0 null, 1 ACR, 2 audio samples, 3 AVI InfoFrame, 4 Audio InfoFrame
    reg  [2:0]  ptype;
    reg  [23:0] hdr;
    reg  [55:0] sub0, sub1, sub2, sub3;

    // IEC 60958 channel status, consumer PCM: channel number (left 1, right 2: bits
    // 20/21), 48 kHz (bits 27..24 = 0010), 16-bit words (bits 35..32 = 0010)
    function cs_bit(input [7:0] f, input right);
        cs_bit = (f == 8'd20 && !right) || (f == 8'd21 && right) || f == 8'd25 || f == 8'd33;
    endfunction
    // One audio subpacket: {P_R, C_R, U_R, V_R, P_L, C_L, U_L, V_L, right[23:0], left[23:0]}
    function [55:0] audio_sub(input [15:0] s, input [7:0] f);
        reg cl, cr, pl, pr;
        begin
            cl = cs_bit(f, 1'b0);
            cr = cs_bit(f, 1'b1);
            pl = ^{s, cl};              // even parity over the sample, V, U, C (V = U = 0)
            pr = ^{s, cr};
            audio_sub = {pr, cr, 1'b0, 1'b0, pl, cl, 1'b0, 1'b0, s, 8'h00, s, 8'h00};
        end
    endfunction
    // InfoFrame checksum: all header and data bytes add up to 0
    function [7:0] csum(input [23:0] h, input [55:0] pb);  // pb: PB1..PB7 (PB0 is the checksum)
        csum = 8'd0 - (h[7:0] + h[15:8] + h[23:16] + pb[7:0] + pb[15:8] + pb[23:16] + pb[31:24]
                       + pb[39:32] + pb[47:40] + pb[55:48]);
    endfunction
    localparam [23:0] AVI_H = 24'h0D_02_82;                 // type 0x82, version 2, 13 bytes
    // PB1 RGB; PB2 $18: the picture is 4:3 (M = 01), the active area all of it (R = 1000);
    // PB3 IT content; PB4 VIC 1 (640x480). (Wide monitors that respect the shape show
    // black bars at the sides instead of stretching it; many small ones ignore it.)
    localparam [55:0] AVI_B = 56'h00_00_00_01_80_18_00;
    localparam [23:0] AIF_H = 24'h0A_01_84;                 // type 0x84, version 1, 10 bytes
    localparam [55:0] AIF_B = 56'h00_00_00_00_00_00_01;    // PB1 = 2 channels; the rest "as in the stream"
    wire [55:0] acr_sub = {N_ACR[7:0], N_ACR[15:8], 4'd0, N_ACR[19:16],
                           CTS_ACR[7:0], CTS_ACR[15:8], 4'd0, CTS_ACR[19:16], 8'd0};

    wire [7:0] f1 = (frame >= 8'd191) ? frame - 8'd191 : frame + 8'd1;
    wire [7:0] f2 = (frame >= 8'd190) ? frame - 8'd190 : frame + 8'd2;
    wire [7:0] f3 = (frame >= 8'd189) ? frame - 8'd189 : frame + 8'd3;

    always @(posedge clk) begin
        if (reset) begin
            aq_w <= 3'd0; aq_r <= 3'd0; aq_n <= 4'd0; frame <= 8'd0;
        end else begin
            if (audio_valid && aq_n < 4'd8) aq[aq_w] <= audio_sample;
            // the queue: in at audio_valid, out 4 at a time
            aq_w <= aq_w + ((audio_valid && aq_n < 4'd8) ? 3'd1 : 3'd0);
            aq_r <= aq_r + (take4 ? 3'd4 : 3'd0);
            aq_n <= aq_n + ((audio_valid && aq_n < 4'd8) ? 4'd1 : 4'd0) - (take4 ? 4'd4 : 4'd0);
            if (take4) frame <= (frame >= 8'd188) ? frame - 8'd188 : frame + 8'd4;
        end
        // the next packet, one pixel before it begins
        if (hc == I_DATA - 1) begin                     // slot 1: sound
            if (take4) begin
                ptype <= 3'd2;
                hdr   <= {(frame == 8'd0) ? 4'b0001 : 4'b0000, 4'b0000,   // HB2: B (a block begins)
                          8'b0000_1111,                                   // HB1: 4 samples, layout 0
                          8'h02};
                sub0 <= audio_sub(aq[aq_r],        frame);
                sub1 <= audio_sub(aq[aq_r + 3'd1], f1);
                sub2 <= audio_sub(aq[aq_r + 3'd2], f2);
                sub3 <= audio_sub(aq[aq_r + 3'd3], f3);
            end else begin
                ptype <= 3'd0; hdr <= 24'd0;
                sub0 <= 56'd0; sub1 <= 56'd0; sub2 <= 56'd0; sub3 <= 56'd0;
            end
        end else if (hc == I_DATA + 31) begin           // slot 2: the rest
            sub2 <= 56'd0; sub3 <= 56'd0;
            if (vline == 10'd0) begin
                ptype <= 3'd3; hdr <= AVI_H;
                sub0 <= {AVI_B[47:0], csum(AVI_H, AVI_B)};
                sub1 <= {48'd0, AVI_B[55:48]};
            end else if (vline == 10'd1) begin
                ptype <= 3'd4; hdr <= AIF_H;
                sub0 <= {AIF_B[47:0], csum(AIF_H, AIF_B)};
                sub1 <= {48'd0, AIF_B[55:48]};
            end else if (vline[1:0] == 2'd2) begin
                ptype <= 3'd1; hdr <= 24'h00_00_01;
                sub0 <= acr_sub; sub1 <= acr_sub; sub2 <= acr_sub; sub3 <= acr_sub;
            end else begin
                ptype <= 3'd0; hdr <= 24'd0;
                sub0 <= 56'd0; sub1 <= 56'd0;
            end
        end
    end

    // BCH error correction (HDMI: G(x) = 1 + x^6 + x^7 + x^8), bits in sending order
    function [7:0] bch24(input [23:0] d);
        integer i;
        reg [7:0] e;
        begin
            e = 8'd0;
            for (i = 0; i < 24; i = i + 1) e = (e >> 1) ^ ((e[0] ^ d[i]) ? 8'h83 : 8'h00);
            bch24 = e;
        end
    endfunction
    function [7:0] bch56(input [55:0] d);
        integer i;
        reg [7:0] e;
        begin
            e = 8'd0;
            for (i = 0; i < 56; i = i + 1) e = (e >> 1) ^ ((e[0] ^ d[i]) ? 8'h83 : 8'h00);
            bch56 = e;
        end
    endfunction
    wire [31:0] hw  = {bch24(hdr), hdr};
    wire [63:0] sw0 = {bch56(sub0), sub0};
    wire [63:0] sw1 = {bch56(sub1), sub1};
    wire [63:0] sw2 = {bch56(sub2), sub2};
    wire [63:0] sw3 = {bch56(sub3), sub3};
    wire [5:0]  e2  = {pix, 1'b0};
    wire [5:0]  o2  = {pix, 1'b1};
    wire [3:0]  isl0 = {1'b1, hw[pix], o_vs, o_hs};
    wire [3:0]  isl1 = {sw3[e2], sw2[e2], sw1[e2], sw0[e2]};
    wire [3:0]  isl2 = {sw3[o2], sw2[o2], sw1[o2], sw0[o2]};

    // ---- 5. The words ----------------------------------------------------------------
    function [9:0] terc4(input [3:0] v);
        case (v)
            4'h0: terc4 = 10'b1010011100;  4'h1: terc4 = 10'b1001100011;
            4'h2: terc4 = 10'b1011100100;  4'h3: terc4 = 10'b1011100010;
            4'h4: terc4 = 10'b0101110001;  4'h5: terc4 = 10'b0100011110;
            4'h6: terc4 = 10'b0110001110;  4'h7: terc4 = 10'b0100111100;
            4'h8: terc4 = 10'b1011001100;  4'h9: terc4 = 10'b0100111001;
            4'hA: terc4 = 10'b0110011100;  4'hB: terc4 = 10'b1011000110;
            4'hC: terc4 = 10'b1010001110;  4'hD: terc4 = 10'b1001110001;
            4'hE: terc4 = 10'b0101100011;  default: terc4 = 10'b1011000011;
        endcase
    endfunction

    // Video and control words come from the TMDS encoders (one clock late);
    // the rest are made here and registered to match.
    localparam M_ENC = 2'd0, M_VGUARD = 2'd1, M_DGUARD = 2'd2, M_DATA = 2'd3;
    wire island = !o_de && (d_pre || d_guard || d_data);
    wire [1:0] ctl1 = {1'b0, (v_pre && !island) || (island && d_pre)};
    wire [1:0] ctl2 = {1'b0, island && d_pre};
    reg  [1:0] mode;
    reg  [9:0] w0, w1, w2;
    always @(posedge clk) begin
        if (o_de || (!island && !v_guard)) mode <= M_ENC;           // picture, or control (preambles too)
        else if (island && d_pre) mode <= M_ENC;
        else if (island && d_guard) mode <= M_DGUARD;
        else if (island) mode <= M_DATA;
        else mode <= M_VGUARD;
        w0 <= (island && d_guard) ? terc4({2'b11, o_vs, o_hs}) : island ? terc4(isl0) : 10'b1011001100;
        w1 <= (island && d_guard) ? 10'b0100110011 : island ? terc4(isl1) : 10'b0100110011;
        w2 <= (island && d_guard) ? 10'b0100110011 : island ? terc4(isl2) : 10'b1011001100;
    end

    wire [9:0] e0, e1, e2w;
    tmds_encoder enc_b (.clk(clk), .d({o_b, o_b}), .c({o_vs, o_hs}), .de(o_de), .q(e0));
    tmds_encoder enc_g (.clk(clk), .d({o_g, o_g}), .c(ctl1),         .de(o_de), .q(e1));
    tmds_encoder enc_r (.clk(clk), .d({o_r, o_r}), .c(ctl2),         .de(o_de), .q(e2w));
    assign q0 = (mode == M_ENC) ? e0  : w0;
    assign q1 = (mode == M_ENC) ? e1  : w1;
    assign q2 = (mode == M_ENC) ? e2w : w2;
endmodule

// ---- One TMDS encoder (the DVI 1.0 specification's algorithm) ----------------
module tmds_encoder (
    input  wire       clk,
    input  wire [7:0] d,          // the color
    input  wire [1:0] c,          // the control bits (channel 0: {vsync, hsync}; 1, 2: CTL)
    input  wire       de,         // 1 = send the color, 0 = send the control bits
    output reg  [9:0] q
);
    // 1. Transition-minimize: each bit is the previous one XOR (or XNOR) this one.
    //    XNOR when the byte has many 1s: that's what keeps the changes few.
    function [3:0] ones8(input [7:0] v);
        ones8 = {3'd0, v[0]} + v[1] + v[2] + v[3] + v[4] + v[5] + v[6] + v[7];
    endfunction
    wire [3:0] n1d = ones8(d);
    wire       use_xnor = (n1d > 4'd4) || (n1d == 4'd4 && !d[0]);
    wire [8:0] qm;
    assign qm[0] = d[0];
    genvar i;
    generate
        for (i = 1; i < 8; i = i + 1) begin : g_qm
            assign qm[i] = use_xnor ? ~(qm[i-1] ^ d[i]) : (qm[i-1] ^ d[i]);
        end
    endgenerate
    assign qm[8] = ~use_xnor;           // (tells the receiver which one was used)

    // 2. DC balance: keep a running count of (1s - 0s) sent; invert the 8 bits
    //    when that brings the count back towards 0 (bit 9 says "inverted").
    wire [3:0]        n1q  = ones8(qm[7:0]);
    wire signed [4:0] diff = $signed({1'b0, n1q}) - $signed(5'd4);   // (1s - 0s) / 2
    reg  signed [4:0] cnt;                                           // running (1s - 0s) / 2

    always @(posedge clk) begin
        if (!de) begin
            cnt <= 5'sd0;
            case (c)
                2'b00:   q <= 10'b1101010100;
                2'b01:   q <= 10'b0010101011;
                2'b10:   q <= 10'b0101010100;
                default: q <= 10'b1010101011;
            endcase
        end else if (cnt == 5'sd0 || diff == 5'sd0) begin
            q   <= {~qm[8], qm[8], qm[8] ? qm[7:0] : ~qm[7:0]};
            cnt <= qm[8] ? cnt + diff : cnt - diff;
        end else if ((cnt > 5'sd0 && diff > 5'sd0) || (cnt < 5'sd0 && diff < 5'sd0)) begin
            q   <= {1'b1, qm[8], ~qm[7:0]};
            cnt <= cnt - diff + (qm[8] ? 5'sd1 : 5'sd0);
        end else begin
            q   <= {1'b0, qm[8], qm[7:0]};
            cnt <= cnt + diff - (qm[8] ? 5'sd0 : 5'sd1);
        end
    end
endmodule

`default_nettype wire
