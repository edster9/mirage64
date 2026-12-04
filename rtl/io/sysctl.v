// ============================================================================
// Mirage 64 — sysctl.v: system control registers at $D600-$D6FF
// ============================================================================
// The 6502 has no special I/O instructions. Hardware registers simply live at
// memory addresses ("memory-mapped I/O"): `STA $D600` lights the LEDs exactly
// the way `STA $0200` stores into RAM. The address decoder decides who answers.
//
//   $D600  LEDS      R/W  8 LEDs on the board, 1 = on
//   $D601  SPEED     R/W  CPU speed: 0 = 3.15 MHz (normal power-on), 1 = 6.29 MHz,
//                         2 = 12.6 MHz, 3 = 25.2 MHz (bits 7..2 read as 0)
//   $D602  SWITCHES  R    the 3 board switches in bits 2..0
//   $D603  ID        R    $64 — "this is a Mirage 64"
//   $D604  BANK      R/W  bit 0 = BASIC ROM off (RAM at $A000-$BFFF)
//                         bit 1 = kernel ROM off (RAM at $E000-$FFFF: careful, the
//                                 kernel and the 6502's vectors are gone then!)
//                         bit 7 = NTSC: the C64 clock (sound, timer) runs at
//                                 1,022,727 Hz instead of 985,248 (PAL)
//                         (Phase 9; like the C64's $01 port. Reset: 0.)
//   $D605  RAMBANK   R/W  which 8 KB of the banked RAM (banked_ram.v) the window
//                         $A000-$BFFF shows: 0 = the ordinary RAM there, 1..255 =
//                         the banked RAM (Phase 11). Reads see it with the BASIC
//                         ROM off; writes always go to it. Reset: 0.
// (The rest of the page mirrors these registers: only addr[2:0] is decoded.)
// ============================================================================

`default_nettype none

module sysctl #(
    parameter [1:0] RESET_SPEED = 2'd0     // SPEED after reset
) (
    input  wire       clk,
    input  wire       reset,
    input  wire       en,         // clock enable: the CPU's cpu_ce
    input  wire [2:0] addr,       // register number (CPU address bits 2..0)
    input  wire       we,         // write strobe: CPU write, this page, clock-enabled
    input  wire [7:0] din,
    output reg  [7:0] dout,       // registered: valid one clock after addr, like RAM

    output reg  [7:0] leds,
    output reg  [1:0] speed,
    output reg  [7:0] bank,       // BANK: bit 0 BASIC off, bit 1 kernel off, bit 7 NTSC
    output reg  [7:0] ram_bank,   // RAMBANK (Phase 11): which 8 KB of the banked RAM $A000 shows
    input  wire [2:0] switches
);

    always @(posedge clk) begin
        if (reset) begin
            leds  <= 8'h00;
            speed <= RESET_SPEED;
            bank  <= 8'h00;
            ram_bank <= 8'h00;
        end else if (we) begin
            case (addr)
                3'd0: leds  <= din;
                3'd1: speed <= din[1:0];
                3'd4: bank  <= {din[7], 5'd0, din[1:0]};
                3'd5: ram_bank <= din;
                default: ;                    // switches and ID are read-only
            endcase
        end
    end

    always @(posedge clk) begin
        if (en) case (addr)
            3'd0: dout <= leds;
            3'd1: dout <= {6'd0, speed};
            3'd2: dout <= {5'd0, switches};
            3'd3: dout <= 8'h64;
            3'd4: dout <= bank;
            3'd5: dout <= ram_bank;
            default: dout <= 8'h00;
        endcase
    end

endmodule

`default_nettype wire
