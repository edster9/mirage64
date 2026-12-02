// ============================================================================
// Mirage 64 — rom.v: synchronous ROM, loaded from a hex file
// ============================================================================
// Same timing as ram.v (data one clock after the address), but read-only.
// Its contents come from INIT_FILE at power-up via $readmemh:
//   - in simulation: Verilator reads the file when the model is created
//   - on an FPGA:    the synthesizer bakes the bytes into the block RAM's
//                    initial contents inside the bitstream
// The hex file is produced from our 6502 assembly by `make rom`.
// ============================================================================

`default_nettype none

module rom #(
    parameter integer ADDR_BITS = 13,                // 13 -> 8 KB
    parameter         INIT_FILE = "build/sw/rom.hex"
) (
    input  wire                 clk,
    input  wire                 en,        // clock enable: capture addr only when the CPU advances
    input  wire [ADDR_BITS-1:0] addr,
    output reg  [7:0]           dout
);

    reg [7:0] mem [0:(1 << ADDR_BITS) - 1];

    initial begin
        $readmemh(INIT_FILE, mem);
    end

    always @(posedge clk) begin
        if (en) dout <= mem[addr];
    end

endmodule

`default_nettype wire
