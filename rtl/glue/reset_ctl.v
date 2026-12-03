// ============================================================================
// Mirage 64 — reset_ctl.v: the reset button, and reset over the serial cable
// ============================================================================
// Two things can reset the Mirage 64:
//
//   1. the board's reset input (the button; the simulator's Reset)
//   2. a BREAK on the serial line (Phase 8b, Mirage Link)
//
// A BREAK is the serial line held at 0 for much longer than a byte takes.
// A normal byte can never look like that: even $00 has a 1 (its stop bit)
// after 9 bit times, ~78 us at 115200 baud. Terminals have a "send break"
// command and every USB-serial adapter can do it, so the PC can reset the
// Mirage 64 through the cable it is already using. That works even when a
// program has hung, which is the whole point. (Sun workstations dropped into
// their firmware monitor on a BREAK; the old serial consoles used it the same way.)
//
// While the line has been at 0 for more than ~5 ms (2^17 clocks), the whole
// computer is held in reset. It starts when the PC lets the line go back
// to 1 (idle).
//
// This block must NOT be reset by the reset it makes (it would release
// itself at once), so it has no reset input of its own: its counter clears
// whenever the line is 1, which it is whenever nothing is being sent. (At
// power-on the FPGA's flip-flops start at 0: the count clears 2 clocks later.)
//
// On the real board the uart_rx pin needs a pull-up: an unplugged adapter
// then reads as an idle line, not as an endless break.
// ============================================================================

`default_nettype none

module reset_ctl #(
    parameter integer BREAK_BITS = 17   // the line low for 2^17 clocks (5.2 ms) = a BREAK
) (
    input  wire clk,
    input  wire button,       // the board's reset input (active high)
    input  wire rx,           // the serial line (uart_rx pin)
    output wire reset         // to every chip on the board (active high)
);

    // Two flip-flops against metastability, like the UART's own (see uart.v).
    reg [1:0] rx_sync;
    always @(posedge clk) rx_sync <= {rx_sync[0], rx};

    // Count how long the line has been 0. The top bit, once set, stays set
    // (the count stops) until the line goes back to 1.
    reg [BREAK_BITS:0] low;
    always @(posedge clk) begin
        if (rx_sync[1])             low <= 0;
        else if (!low[BREAK_BITS])  low <= low + 1'b1;
    end

    wire in_break = low[BREAK_BITS];

    assign reset = button | in_break;

endmodule

`default_nettype wire
