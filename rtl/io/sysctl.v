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
// (The rest of the page mirrors these four registers: only addr[1:0] is decoded.)
// ============================================================================

`default_nettype none

module sysctl #(
    parameter [1:0] RESET_SPEED = 2'd0     // SPEED after reset
) (
    input  wire       clk,
    input  wire       reset,
    input  wire       en,         // clock enable: the CPU's cpu_ce
    input  wire [1:0] addr,       // register number (CPU address bits 1..0)
    input  wire       we,         // write strobe: CPU write, this page, clock-enabled
    input  wire [7:0] din,
    output reg  [7:0] dout,       // registered: valid one clock after addr, like RAM

    output reg  [7:0] leds,
    output reg  [1:0] speed,
    input  wire [2:0] switches
);

    always @(posedge clk) begin
        if (reset) begin
            leds  <= 8'h00;
            speed <= RESET_SPEED;
        end else if (we) begin
            case (addr)
                2'd0: leds  <= din;
                2'd1: speed <= din[1:0];
                default: ;                    // switches and ID are read-only
            endcase
        end
    end

    always @(posedge clk) begin
        if (en) case (addr)
            2'd0: dout <= leds;
            2'd1: dout <= {6'd0, speed};
            2'd2: dout <= {5'd0, switches};
            2'd3: dout <= 8'h64;
        endcase
    end

endmodule

`default_nettype wire
