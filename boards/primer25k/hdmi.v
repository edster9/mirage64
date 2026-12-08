// ============================================================================
// Mirage 64 — HDMI out, for Sipeed's PMOD_DVI module (boards/primer25k/hdmi.v)
// ============================================================================
// The Mirage 64 makes a VGA-style picture: 4 bits each of red, green, blue, two
// syncs, and DE ("display enable": 1 = a visible pixel). HDMI (strictly, its
// older picture-only subset, DVI) sends the same information digitally, on four
// pairs of wires:
//
//   channel 0: blue  (and, while DE is 0, the two syncs)
//   channel 1: green
//   channel 2: red
//   clock:     the pixel clock, 25.2 MHz
//
// Each pixel's 8-bit color becomes a 10-bit TMDS code ("transition-minimized
// differential signaling"): the code is chosen to (1) change the wire as few
// times as possible and (2) send as many 1s as 0s over time (the "DC balance"
// the cable's receiver needs). In the blanking, four special codes carry the
// syncs instead.
//
// 10 bits per pixel at 25.2 MHz = 252 million bits a second on each pair. A
// 126 MHz clock (5 x 25.2, from the same PLL: clock.v) moves them: every 5 of
// its ticks a shift register takes the pixel's 10 bits, and every tick an ODDR
// (the pin's "double data rate" output register) sends two of them, one on each
// edge, least significant first.
//
// Each wire pair is "emulated LVDS": two ordinary 3.3 V pins, one always the
// inverse of the other, as in Sipeed's own HDMI example for this board. Here
// each pin simply has its own ODDR, the negative one fed the inverted bits.
// (Gowin's 10:1 serializer, OSER10, would save the shift registers, but it takes
// up both pins of a pair, and the open-source tools can't yet set up these pins
// as an emulated-LVDS pair.)
// ============================================================================

`default_nettype none

// ---- One TMDS encoder (the DVI 1.0 specification's algorithm) ----------------
module tmds_encoder (
    input  wire       clk,
    input  wire [7:0] d,          // the color
    input  wire [1:0] c,          // the control bits (channel 0: {vsync, hsync})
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

// ---- The whole output: 3 encoders, 4 serializers, 4 wire pairs ----------------
module hdmi_out (
    input  wire       clk,        // the pixel clock, 25.2 MHz
    input  wire       clk_5x,     // 126 MHz, from the same PLL
    input  wire       reset,
    input  wire [3:0] r, g, b,    // the Mirage 64's colors
    input  wire       hsync_n, vsync_n, de,
    output wire [2:0] tmds_d_p, tmds_d_n,     // blue, green, red
    output wire       tmds_clk_p, tmds_clk_n
);
    // 4-bit colors to 8: repeat the bits (0 -> 0, 15 -> 255: full black to full white)
    wire [9:0] q_b, q_g, q_r;
    tmds_encoder enc_b (.clk(clk), .d({b, b}), .c({vsync_n, hsync_n}), .de(de), .q(q_b));
    tmds_encoder enc_g (.clk(clk), .d({g, g}), .c(2'b00),              .de(de), .q(q_g));
    tmds_encoder enc_r (.clk(clk), .d({r, r}), .c(2'b00),              .de(de), .q(q_r));

    // The clock pair: 5 bits high, 5 low, once per pixel = the pixel clock itself
    wire [9:0] words [0:3];
    assign words[0] = q_b;
    assign words[1] = q_g;
    assign words[2] = q_r;
    assign words[3] = 10'b0000011111;

    // Into the 126 MHz world. `phase` flips with every pixel; the fast side
    // sees the flip one tick later, when the new words have settled, and loads
    // them. (Both clocks come from one PLL, so they keep step.)
    reg phase = 1'b0;
    always @(posedge clk) phase <= ~phase;

    reg        phase_seen = 1'b0;
    reg [39:0] shift = 40'd0;               // 4 channels x 10 bits
    integer ch;
    always @(posedge clk_5x) begin
        phase_seen <= phase;
        if (phase_seen != phase) begin       // a new pixel: load its 4 words
            shift <= {words[3], words[2], words[1], words[0]};
        end else begin                       // two bits gone, per channel
            for (ch = 0; ch < 4; ch = ch + 1)
                shift[ch*10 +: 10] <= {2'b00, shift[ch*10+2 +: 8]};
        end
    end

    // Two bits per tick per channel, out on both pins of its pair
    wire [3:0] pin_p, pin_n;
    genvar k;
    generate
        for (k = 0; k < 4; k = k + 1) begin : g_out
            ODDR out_p (.D0( shift[k*10]), .D1( shift[k*10+1]), .TX(1'b0), .CLK(clk_5x), .Q0(pin_p[k]), .Q1());
            ODDR out_n (.D0(~shift[k*10]), .D1(~shift[k*10+1]), .TX(1'b0), .CLK(clk_5x), .Q0(pin_n[k]), .Q1());
        end
    endgenerate
    assign {tmds_clk_p, tmds_d_p} = pin_p;
    assign {tmds_clk_n, tmds_d_n} = pin_n;
endmodule

`default_nettype wire
