// ============================================================================
// Mirage 64 — system_top.v  ("the motherboard")
// ============================================================================
// This is the top level of the *hardware*. Everything in rtl/ is synthesizable
// Verilog: it could be compiled onto an FPGA unchanged.
//
// The simulator (sim/) may only talk to this module through its PORTS, exactly
// like lab equipment clipped onto the pins of a real board. That is the
// "pin boundary" rule from ROADMAP.md.
//
// Phase 0: the board has a single heartbeat LED — the FPGA "hello world".
// It proves the whole chain works: clock in → logic → output pin → simulator.
// ============================================================================

`default_nettype none   // typo'd signal names become errors, not silent new wires

module system_top (
    input  wire clk,     // system clock — will be 25.175 MHz (the VGA pixel clock)
    input  wire reset,   // active-high: while 1, the board is held in reset
    output wire led      // heartbeat LED: 1 = on
);

    // A free-running 24-bit counter: it adds 1 on every rising clock edge.
    //
    // At 25.175 MHz, bit 23 changes every 2^23 = 8,388,608 clocks
    //   = 8,388,608 / 25,175,000 ≈ 0.33 s
    // so the LED is on 0.33 s, off 0.33 s → it blinks about 1.5 times a second.
    //
    // In simulation: if the LED blinks slower than that, the simulator is
    // running slower than real hardware. That's our first speed meter!
    reg [23:0] counter;

    always @(posedge clk) begin
        if (reset)
            counter <= 24'd0;
        else
            counter <= counter + 24'd1;
    end

    assign led = counter[23];

endmodule

`default_nettype wire
