// ============================================================================
// Mirage 64 — banked_ram.v: extra RAM, seen 8 KB at a time (Phase 11)
// ============================================================================
// A 6502 can address 64 KB, no more: 16 address wires. To use more memory,
// computers since the 1980s have shown it through a WINDOW: a range of
// addresses that shows one "bank" of the big memory, and a register that says
// which. (The C128, the Atari 130XE, the Commander X16 all did this.)
//
// Ours: the window is $A000-$BFFF, under the BASIC ROM, and the register is
// RAMBANK ($D605). Bank 0 is the ordinary RAM there (as before: what SIDPLAY
// and others use with the ROM switched off); banks 1..255 are this chip,
// 8 KB each: 2 MB. Reads see the bank when the BASIC ROM is off (BANK bit 0);
// writes always go to it, like writes under a ROM on the C64.
//
// Zork needs it: its story file (~90 KB) is bigger than the whole 64 KB.
//
// On the real board this memory is in the SDRAM module (with the video
// memory); here, a plain memory with RAM's timing. `make synth` uses a small
// stand-in (the FPGA's block RAM is full: see ROADMAP).
// ============================================================================

`default_nettype none

module banked_ram #(
    parameter integer ADDR_BITS = 21       // 21 -> 2 MB: banks 0..255 of 8 KB (bank 0 unused: main RAM)
) (
    input  wire        clk,
    input  wire        en,                 // clock enable: the CPU's cpu_ce
    input  wire [7:0]  bank,               // RAMBANK
    input  wire [12:0] addr,               // the offset inside the window ($A000-$BFFF)
    input  wire        we,                 // write (already qualified: window, bank != 0, CPU write)
    input  wire [7:0]  din,
    output reg  [7:0]  dout
);

    /* verilator lint_off UNUSEDSIGNAL */
    wire [20:0] full = {bank, addr};       // (the top bits are unused in a smaller stand-in)
    /* verilator lint_on UNUSEDSIGNAL */
    wire [ADDR_BITS-1:0] a = full[ADDR_BITS-1:0];

    reg [7:0] mem [0:(1 << ADDR_BITS) - 1];

    always @(posedge clk) begin
        if (en) begin
            if (we) mem[a] <= din;
            dout <= mem[a];
        end
    end

endmodule

`default_nettype wire
