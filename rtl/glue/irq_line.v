// ============================================================================
// Mirage 64 — irq_line.v: the interrupt request line
// ============================================================================
// The 6502 has ONE interrupt input, IRQ. Several chips may want to interrupt
// it, so their requests share that one line: if ANY chip requests, the CPU
// sees a request.
//
// On the C64 this "chip" is just a wire and a resistor: the IRQ line is pulled
// up to 1 (no request), and each chip can only pull it DOWN (its output is
// "open collector": a switch to ground). Any chip closing its switch pulls the
// whole line low. A "wired OR", made of nothing but copper. (The 6502's IRQ
// pin is active low, so "low" means "request".)
//
// Inside an FPGA there are no open-collector outputs, so it is an OR gate: the
// same logic, active high.
//
// The line is LEVEL sensitive: it stays active until the program tells the
// chip that requested "done" (acknowledges it), and the chip lets go. That is
// why every interrupt handler must acknowledge its source: otherwise, the
// moment it returns, the CPU is interrupted again, forever.
//
// Which chip was it? The CPU can't tell: the handler asks each chip in turn
// (its status register says whether it is requesting).
//
// The NMI (Day 9), the 6502's second input, is taken on an EDGE instead (it
// can't be switched off: one request, one interrupt). Two may ask: timer 2
// ($DD00) and RESTORE (Page Up). RESTORE first pulls the line low for one
// clock, so it makes an edge even while timer 2 holds the line up.
// ============================================================================

`default_nettype none

module irq_line (
    input  wire timer,    // the timer ran out (and its interrupt is enabled)
    input  wire video,    // the video chip: a raster line, end of the picture
    output wire irq,      // to the CPU's IRQ input
    input  wire timer2,         // (Day 9) timer 2 ($DD00) requests
    input  wire restore_press,  // RESTORE (Page Up): this clock ...
    input  wire restore,        // ... and from the next: requesting until cleared
    output wire nmi             // to the CPU's NMI input
);

    assign irq = timer | video;
    assign nmi = restore | (timer2 & ~restore_press);

endmodule

`default_nettype wire
