// ============================================================================
// Mirage 64 — HDMI out, for Sipeed's PMOD_DVI module (boards/primer25k/hdmi.v)
// ============================================================================
// The Mirage 64 makes a VGA-style picture: 4 bits each of red, green, blue, two
// syncs, and DE ("display enable": 1 = a visible pixel). HDMI sends the same
// information digitally, on four pairs of wires (and, since Phase 13, the
// sound too, in "data islands" in the blanking: hdmi_encode.v):
//
//   channel 0: blue  (and, while DE is 0, the two syncs)
//   channel 1: green
//   channel 2: red
//   clock:     the pixel clock, 25.0 MHz
//
// Each pixel's 8-bit color becomes a 10-bit TMDS code ("transition-minimized
// differential signaling"): the code is chosen to (1) change the wire as few
// times as possible and (2) send as many 1s as 0s over time (the "DC balance"
// the cable's receiver needs). In the blanking, four special codes carry the
// syncs instead.
//
// 10 bits per pixel at 25.0 MHz = 250 million bits a second on each pair. A
// 125 MHz clock (5 x 25.0, from the same PLL: clock.v) moves them: every 5 of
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

// ---- The whole output: 3 encoders, 4 serializers, 4 wire pairs ----------------
module hdmi_out #(
    parameter [19:0] CTS_ACR = 20'd25000        // the pixel clock / 1000 (hdmi_encode.v)
) (
    input  wire       clk,        // the pixel clock, 25.0 MHz
    input  wire       clk_5x,     // 125 MHz, from the same PLL
    input  wire       reset,
    input  wire [3:0] r, g, b,    // the Mirage 64's colors
    input  wire       hsync_n, vsync_n, de,
    input  wire [15:0] audio_sample,          // the sound chip's samples (16-bit signed, mono)
    input  wire        audio_valid,
    output wire [2:0] tmds_d_p, tmds_d_n,     // blue, green, red
    output wire       tmds_clk_p, tmds_clk_n
);
    // The 10-bit words: the picture, the syncs, and the data islands with the
    // sound (hdmi_encode.v). 4-bit colors become 8 there by repeating the bits.
    wire [9:0] q_b, q_g, q_r;
    hdmi_encode #(.CTS_ACR(CTS_ACR)) enc (
        .clk(clk), .reset(reset), .r(r), .g(g), .b(b), .hsync_n(hsync_n), .vsync_n(vsync_n), .de(de),
        .audio_sample(audio_sample), .audio_valid(audio_valid), .q0(q_b), .q1(q_g), .q2(q_r)
    );

    // The clock pair: 5 bits high, 5 low, once per pixel = the pixel clock itself
    wire [9:0] words [0:3];
    assign words[0] = q_b;
    assign words[1] = q_g;
    assign words[2] = q_r;
    assign words[3] = 10'b0000011111;

    // Into the 125 MHz world. `phase` flips with every pixel; the fast side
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
