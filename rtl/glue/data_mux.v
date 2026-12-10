// ============================================================================
// Mirage 64 — data_mux.v: the read side of the data bus
// ============================================================================
// On a classic 6502 board, every chip is wired to ONE shared data bus. A chip
// only drives the bus while it is selected; the rest of the time its outputs
// are "tri-stated" (switched off, as if disconnected). That's how 8 wires can
// carry data from a dozen chips.
//
// Inside an FPGA there are no tri-state wires, so each chip has its own data
// output, and this selector picks the one the address decoder chose. Same
// behaviour, different wiring: the schematic still draws the classic shared bus.
//
// Memories answer ONE CPU CYCLE after they see the address, so the selector
// remembers who was addressed one CPU cycle ago (src_q) — otherwise, right
// after the address changes, we'd route the answer from the wrong chip.
// ============================================================================

`default_nettype none

module data_mux (
    input  wire       clk,
    input  wire       ce,           // the CPU advances on this clock
    input  wire [3:0] src,          // from the address decoder
    input  wire [7:0] ram,          // each chip's data output
    input  wire [7:0] rom,
    input  wire [7:0] sysctl,
    input  wire [7:0] uart,
    input  wire [7:0] basic,
    input  wire [7:0] video,
    input  wire [7:0] kbd,
    input  wire [7:0] spi,
    input  wire [7:0] sid,
    input  wire [7:0] timer,
    input  wire [7:0] pad,
    input  wire [7:0] banked,
    input  wire [7:0] math,
    input  wire [7:0] blit,
    input  wire [7:0] cia2,
    output reg  [7:0] dout          // to the CPU's data input
);

    reg [3:0] src_q;
    always @(posedge clk) if (ce) src_q <= src;

    always @(*) begin
        case (src_q)
            4'd0:    dout = ram;
            4'd1:    dout = rom;
            4'd2:    dout = sysctl;
            4'd3:    dout = uart;
            4'd4:    dout = basic;
            4'd5:    dout = video;
            4'd6:    dout = kbd;
            4'd8:    dout = spi;
            4'd9:    dout = sid;
            4'd10:   dout = timer;
            4'd11:   dout = pad;
            4'd12:   dout = banked;
            4'd13:   dout = math;
            4'd14:   dout = blit;
            4'd15:   dout = cia2;
            default: dout = 8'hFF;                   // nothing there: "open bus"
        endcase
    end

endmodule

`default_nettype wire
