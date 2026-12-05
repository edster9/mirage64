// ============================================================================
// Mirage 64 — the 2-digit display PMOD shows a byte in hex (boards/primer25k/hex_display.v)
// ============================================================================
// Sipeed's PMOD_DTx2: two 7-segment digits that share ONE set of segment pins;
// `sel` chooses which digit is lit (1 = the left one). Switch fast enough
// (here ~1,500 times a second) and the eye sees both at once ("multiplexing").
// The segments light on a 0 (active low), and the module's pins carry them in
// a scrambled order: see SEG_* below (worked out from Sipeed's example).
// ============================================================================

`default_nettype none

module hex_display (
    input  wire       clk,       // 25.2 MHz
    input  wire [7:0] value,     // shown as two hex digits
    output reg  [6:0] seg,       // to the module's 7 segment pins (0 = lit)
    output reg        sel        // 1 = the left digit (high nibble)
);
    reg [13:0] count = 14'd0;    // 25.2 MHz / 16,384: ~1,540 switches a second
    always @(posedge clk) count <= count + 14'd1;

    // Segments a..g (bit 6 = a ... bit 0 = g, 1 = on) for 0-F
    function [6:0] glyph(input [3:0] n);
        case (n)
            4'h0: glyph = 7'b1111110;  4'h1: glyph = 7'b0110000;  4'h2: glyph = 7'b1101101;  4'h3: glyph = 7'b1111001;
            4'h4: glyph = 7'b0110011;  4'h5: glyph = 7'b1011011;  4'h6: glyph = 7'b1011111;  4'h7: glyph = 7'b1110000;
            4'h8: glyph = 7'b1111111;  4'h9: glyph = 7'b1111011;  4'hA: glyph = 7'b1110111;  4'hB: glyph = 7'b0011111;
            4'hC: glyph = 7'b1001110;  4'hD: glyph = 7'b0111101;  4'hE: glyph = 7'b1001111;  default: glyph = 7'b1000111;
        endcase
    endfunction

    // Which pin carries which segment (from Sipeed's digits table: pin bit 3 = a,
    // 2 = b, 1 = c, 6 = d, 5 = e, 4 = f, 0 = g), and 0 = lit
    function [6:0] to_pins(input [6:0] g);       // g: a..g = bits 6..0
        to_pins = ~{g[3], g[2], g[1], g[6], g[5], g[4], g[0]};
    endfunction

    always @(posedge clk) begin
        sel <= count[13];
        seg <= to_pins(glyph(count[13] ? value[7:4] : value[3:0]));
    end
endmodule

`default_nettype wire
