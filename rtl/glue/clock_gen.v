// ============================================================================
// Mirage 64 — clock_gen.v: the CPU clock and the heartbeat LED
// ============================================================================
// Everything on the board shares ONE clock: 25.175 MHz, the VGA pixel clock.
// The CPU only advances on clocks where cpu_ce = 1 ("clock enable"); on the
// others it is frozen (its RDY input is low). So the 6502's speed is set by how
// often cpu_ce is 1:
//
//   speed 0: every 8th clock -> 3.15 MHz (power-on)
//   speed 1: every 4th       -> 6.29 MHz
//   speed 2: every 2nd       -> 12.6 MHz
//   speed 3: every clock     -> 25.2 MHz
//
// Powers of two keep CPU cycles locked to the video: 800 pixels per line
// = exactly 100 / 200 / 400 / 800 CPU cycles per scanline.
//
// On a classic computer this would be a crystal plus a divider chip (a few
// 74xx flip-flops); the C64 derived its CPU clock from the video clock the same way.
//
// The heartbeat LED is bit 23 of a free-running counter (~1.5 blinks/s): "the
// hardware is alive", even before the CPU does anything.
// ============================================================================

`default_nettype none

module clock_gen (
    input  wire       clk,       // 25.175 MHz master clock
    input  wire       reset,
    input  wire [1:0] speed,     // from sysctl's SPEED register ($D601)
    output reg        cpu_ce,    // 1 = the CPU advances on this clock
    output wire       led        // heartbeat
);

    reg [23:0] counter;
    reg [2:0]  ce_count;

    always @(posedge clk) begin
        if (reset) begin
            counter  <= 24'd0;
            ce_count <= 3'd0;
        end else begin
            counter  <= counter + 24'd1;
            ce_count <= ce_count + 3'd1;
        end
    end

    assign led = counter[23];

    always @(*) begin
        case (speed)
            2'd0:    cpu_ce = (ce_count[2:0] == 3'd0);
            2'd1:    cpu_ce = (ce_count[1:0] == 2'd0);
            2'd2:    cpu_ce = (ce_count[0]   == 1'b0);
            default: cpu_ce = 1'b1;
        endcase
    end

endmodule

`default_nettype wire
