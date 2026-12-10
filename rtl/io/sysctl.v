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
//                         bit 6 = the 6510 port (Day 9): a CPU write to $0001 sets
//                                 bits 1-0 as the C64's $01 switches its ROMs
//                         bit 7 = NTSC: the C64 clock (sound, timer) runs at
//                                 1,022,727 Hz instead of 985,248 (PAL)
//                         (Phase 9; like the C64's $01 port. Reset: 0.)
//   $D605  RAMBANK   R/W  which 8 KB of the banked RAM (xmem.v) the window
//                         $A000-$BFFF shows: 0 = the ordinary RAM there, 1..255 =
//                         the banked RAM (Phase 11). Reads see it with the BASIC
//                         ROM off; writes always go to it. Reset: 0.
//   $D606  BUILD     R    what built this machine: 0 = the simulator, 2 = the board
//                         (Gowin's tools; 1 = the board, open-source tools: until Day 8)
//   $D607  CLOCK     R    the master clock in units of 100 kHz: 252 = 25.2 MHz (the
//                         simulator's 25.175, rounded), 250 = 25.0 (the board)
//                         (both: Day 8, so a program, or a person, can tell builds apart)
// (The rest of the page mirrors these registers: only addr[2:0] is decoded.)
// ============================================================================

`default_nettype none

module sysctl #(
    parameter [1:0] RESET_SPEED = 2'd0,    // SPEED after reset
    parameter [7:0] BUILD = 8'd0,          // the BUILD register's value (system_top.v)
    parameter integer CLK_HZ = 25_175_000  // the master clock: the CLOCK register
) (
    input  wire       clk,
    input  wire       reset,
    input  wire       en,         // clock enable: the CPU's cpu_ce
    input  wire [2:0] addr,       // register number (CPU address bits 2..0)
    input  wire       we,         // write strobe: CPU write, this page, clock-enabled
    input  wire       port_we,    // (Day 9) a CPU write to $0001, clock-enabled: the 6510 port
    input  wire       restore,    // (Day 9) RESTORE pressed: both ROMs on, the port off (the NMI comes)
    input  wire [7:0] din,
    output reg  [7:0] dout,       // registered: valid one clock after addr, like RAM

    output reg  [7:0] leds,
    output reg  [1:0] speed,
    output reg  [7:0] bank,       // BANK: bit 0 BASIC off, bit 1 kernel off, bit 6 the 6510 port, bit 7 NTSC
    output reg  [7:0] ram_bank,   // RAMBANK (Phase 11): which 8 KB of the banked RAM $A000 shows
    input  wire [2:0] switches
);

    always @(posedge clk) begin
        if (reset) begin
            leds  <= 8'h00;
            speed <= RESET_SPEED;
            bank  <= 8'h00;
            ram_bank <= 8'h00;
        end else if (restore) begin
            // RESTORE: whatever the program did with the ROMs, the NMI must find our kernel's
            bank <= {bank[7], 7'd0};
        end else if (port_we && bank[6]) begin
            // The 6510 port (Day 9): a C64 program switches the ROMs by writing $01, bit 0
            // LORAM, bit 1 HIRAM: the kernel ROM is there while HIRAM = 1, BASIC while both
            // are 1. (The write goes on to the RAM at $0001 too; I/O always stays.)
            bank[1:0] <= {~din[1], ~(din[0] & din[1])};
        end else if (we) begin
            case (addr)
                3'd0: leds  <= din;
                3'd1: speed <= din[1:0];
                3'd4: bank  <= {din[7:6], 4'd0, din[1:0]};
                3'd5: ram_bank <= din;
                default: ;                    // switches, ID, BUILD and CLOCK are read-only
            endcase
        end
    end

    localparam integer CLOCK_100K = (CLK_HZ + 50_000) / 100_000;
    always @(posedge clk) begin
        if (en) case (addr)
            3'd0: dout <= leds;
            3'd1: dout <= {6'd0, speed};
            3'd2: dout <= {5'd0, switches};
            3'd3: dout <= 8'h64;
            3'd4: dout <= bank;
            3'd5: dout <= ram_bank;
            3'd6: dout <= BUILD;
            default: dout <= CLOCK_100K[7:0];
        endcase
    end

endmodule

`default_nettype wire
