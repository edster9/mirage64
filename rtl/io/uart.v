// ============================================================================
// Mirage 64 — uart.v: the serial port at $D100-$D1FF
// ============================================================================
// A UART ("universal asynchronous receiver/transmitter") turns bytes into a
// stream of bits on ONE wire, and back. It's how the Mirage 64 talks to a
// terminal on your PC: on the real board through a USB-serial adapter, in
// simulation through a virtual one in the lab bench (sim/common/serial_port.h).
//
// One byte on the wire (115200 baud = 8.68 us per bit, 8N1 format):
//
//   idle ‾‾‾‾‾‾‾‾╮     ╭─────╮     ╭─────────── ... ─────╮     ╭‾‾‾‾‾‾‾‾ idle
//                │start│ b0  │ b1  │  b2 ...             │ b7  │stop
//                ╰─────╯     ╰─────╯                     ╰─────╯
//                  0    LSB first                              1
//
// There's no clock wire: both ends agree on the speed in advance and the
// receiver re-synchronizes on every start bit ("asynchronous"). The two clocks
// only need to match within ~2%: ours gives 25,175,000 / 219 = 114,954 baud,
// 0.2% slow — fine.
//
// The bit-level work is done by serial_tx / serial_rx (after Russell Merrick's UART_TX / UART_RX, rtl/uart/,
// unmodified). This wrapper adds what a computer needs around them:
//
//   - CPU registers, so the 6502 can read and write bytes
//   - FIFOs, so bytes can arrive while the CPU is busy (256 bytes), and the
//     CPU can queue text faster than the wire sends it (16 bytes)
//   - an input synchronizer (see below)
//   - a clean idle-high TX line, even in reset
//   - hardware flow control (RTS), added in Phase 4: see "rts_n" below
//
// Registers (only address bit 0 is decoded; the rest of the page mirrors them):
//
//   $D100  DATA    read:  the oldest received byte (and REMOVES it from the FIFO)
//                  write: queue a byte for sending
//   $D101  STATUS  read:  bit 7  RX_READY  a received byte is waiting
//                         bit 6  TX_READY  there's room to queue a byte
//                         bit 5  TX_IDLE   everything has been sent; line idle
//                         bit 4  OVERRUN   bytes were lost (FIFO was full)
//                         bit 3  INTR      a Ctrl-C ($03) has arrived
//                         bits 2..0 read as 0
//                  write: "write 1 to clear": a 1 in bit 4 clears OVERRUN,
//                         a 1 in bit 3 clears INTR (0 bits change nothing)
//
// INTR (added in Phase 4): BASIC checks for Ctrl-C before every statement.
// Reading the FIFO for that would eat the keys a program wants to GET, so the
// hardware watches the incoming bytes for $03 and raises a flag the CPU can
// check without taking anything. (The $03 is still put in the FIFO, and the
// flag is set even if the FIFO is full: Ctrl-C always gets through.) Unix
// terminal drivers give Ctrl-C the same special treatment.
//
// Why bits 7 and 6? The 6502's BIT instruction copies bit 7 of a memory byte
// into the N flag and bit 6 into the V flag, without touching A. So the
// classic driver loops are:
//
//   wait_rx:  BIT STATUS / BPL wait_rx      ; N=0 -> nothing yet
//   wait_tx:  BIT STATUS / BVC wait_tx      ; V=0 -> FIFO full
//
// Note the uart runs on the MASTER clock, not the CPU clock enable: the bit
// timing must stay exact whatever the CPU speed (SPEED register) is.
// ============================================================================

`default_nettype none

module uart #(
    parameter integer CLKS_PER_BIT = 219,   // 25.175 MHz / 115200 baud = 218.5
    parameter integer FIFO_BITS    = 8,     // 256-byte receive FIFO (catches a pasted program) ...
    parameter integer TX_FIFO_BITS = 4      // ... 16-byte transmit FIFO: the wire is the limit anyway
                                            //     (flip-flops, not an 18 Kbit block RAM: Day 8)
) (
    input  wire       clk,
    input  wire       reset,
    input  wire       en,        // CPU clock enable (for the register read path)
    input  wire       addr,      // 0 = DATA, 1 = STATUS
    input  wire       re,        // commit a CPU read of this chip (one CPU cycle after it; see system_top)
    input  wire       re_addr,   // ... of this register (0 = DATA)
    input  wire       we,        // the CPU writes this chip in this (enabled) cycle
    input  wire [7:0] din,
    output wire [7:0] dout,      // valid one CPU cycle after the address, like RAM

    input  wire       rx,        // pin: serial data IN  (from the PC)
    output wire       tx,        // pin: serial data OUT (to the PC)
    output reg        rts_n      // pin: 0 = "send me more", 1 = "stop!" (to the PC's CTS input)
);

    // ========================================================================
    // Receive: pin -> synchronizer -> serial_rx -> RX FIFO -> CPU
    // ========================================================================
    // The rx pin changes whenever the PC decides — not in step with our clock.
    // A flip-flop sampling a signal that changes right at the clock edge can
    // go "metastable" (neither 0 nor 1 for a moment). Two flip-flops in a row
    // give that moment time to settle before anything else looks at it.
    // Every input from the outside world gets this treatment on real hardware.
    // (In simulation nothing goes metastable, but we build it like the real thing.)
    // Reset to 1 = an idle line, so coming out of reset doesn't look like a start bit.
    reg [1:0] rx_sync;

    always @(posedge clk) begin
        if (reset) rx_sync <= 2'b11;
        else       rx_sync <= {rx_sync[0], rx};
    end

    wire       rx_valid;          // one-clock pulse: a byte has arrived
    wire [7:0] rx_byte;

    serial_rx #(.CLKS_PER_BIT(CLKS_PER_BIT)) receiver (
        .clk   (clk),
        .rx    (rx_sync[1]),
        .valid (rx_valid),
        .data  (rx_byte)
    );

    wire       rx_empty, rx_full;
    wire [7:0] rx_dout;
    wire [FIFO_BITS:0] rx_count;
    wire       read_data = re & (re_addr == 1'b0);  // a committed read of DATA takes the byte out

    fifo #(.ADDR_BITS(FIFO_BITS)) rx_fifo (
        .clk   (clk),
        .reset (reset),
        .wr    (rx_valid),
        .din   (rx_byte),
        .rd    (read_data),
        .dout  (rx_dout),
        .empty (rx_empty),
        .full  (rx_full),
        .count (rx_count)
    );

    // ---- Hardware flow control (RTS/CTS) -------------------------------------
    // A fast sender (a pasted BASIC program) can outrun a busy CPU: BASIC needs
    // longer to store a line than the next line takes to arrive, and once the
    // FIFO is full, bytes are lost. So one more wire tells the PC to pause:
    // RTS ("request to send", active low, RS-232 tradition) goes high = STOP
    // when the FIFO is 3/4 full. The remaining 1/4 (64 bytes) catches whatever
    // the PC already had on its way. The PC's adapter checks this wire (its
    // CTS, "clear to send" input) before starting each byte.
    localparam [FIFO_BITS:0] RTS_STOP_LEVEL = (1 << FIFO_BITS) * 3 / 4;

    always @(posedge clk) begin
        if (reset) rts_n <= 1'b1;
        else       rts_n <= (rx_count >= RTS_STOP_LEVEL);
    end

    // OVERRUN: a byte arrived but the FIFO had no room, so it was dropped.
    // INTR: a Ctrl-C arrived. Both are "sticky": they stay set until the CPU
    // clears them by writing a 1 to their bit in STATUS, so the CPU can't miss
    // them. (If a new event and the clear happen on the same clock, the event
    // wins.) "Write 1 to clear" lets software clear one flag without touching
    // the other — the usual convention for status flags in hardware.
    wire clear_flags = we & (addr == 1'b1);
    reg  overrun, intr;

    always @(posedge clk) begin
        if (reset)                         overrun <= 1'b0;
        else if (rx_valid & rx_full)       overrun <= 1'b1;
        else if (clear_flags & din[4])     overrun <= 1'b0;
    end

    always @(posedge clk) begin
        if (reset)                         intr <= 1'b0;
        else if (rx_valid & (rx_byte == 8'h03)) intr <= 1'b1;
        else if (clear_flags & din[3])     intr <= 1'b0;
    end

    // ========================================================================
    // Transmit: CPU -> TX FIFO -> serial_tx -> pin
    // ========================================================================
    wire       tx_empty, tx_full;
    wire [7:0] tx_dout;
    wire       tx_done;           // one-clock pulse: stop bit finished
    wire       tx_serial;
    /* verilator lint_off UNUSEDSIGNAL */
    wire [TX_FIFO_BITS:0] tx_count;  // not needed on the transmit side
    /* verilator lint_on UNUSEDSIGNAL */

    // A tiny state machine feeds the transmitter from the FIFO:
    //   IDLE  -> FIFO has a byte? ask the FIFO for it (its output is registered)
    //   FETCH -> the byte is on tx_dout now: hand it to serial_tx (one-clock "go")
    //   BUSY  -> wait for serial_tx's "done" pulse, then back to IDLE
    localparam [1:0] TX_IDLE = 2'd0, TX_FETCH = 2'd1, TX_BUSY = 2'd2;
    reg [1:0] tx_state;

    always @(posedge clk) begin
        if (reset) tx_state <= TX_IDLE;
        else case (tx_state)
            TX_IDLE:  if (!tx_empty) tx_state <= TX_FETCH;
            TX_FETCH: tx_state <= TX_BUSY;
            TX_BUSY:  if (tx_done) tx_state <= TX_IDLE;
            default:  tx_state <= TX_IDLE;
        endcase
    end

    fifo #(.ADDR_BITS(TX_FIFO_BITS)) tx_fifo (
        .clk   (clk),
        .reset (reset),
        .wr    (we & (addr == 1'b0)),
        .din   (din),
        .rd    ((tx_state == TX_IDLE) & ~tx_empty),
        .dout  (tx_dout),
        .empty (tx_empty),
        .full  (tx_full),
        .count (tx_count)
    );

    serial_tx #(.CLKS_PER_BIT(CLKS_PER_BIT)) transmitter (
        .clk     (clk),
        .reset   (reset),
        .send    (tx_state == TX_FETCH),
        .byte_in (tx_dout),
        .line    (tx_serial),
        .done    (tx_done)
    );

    // The pin: idle high whenever we're not mid-byte (serial_tx doesn't drive its
    // output during reset, and its power-up value isn't defined). Registered, so
    // the pin is driven straight from a flip-flop — no glitches.
    reg tx_q;

    always @(posedge clk) tx_q <= (reset || tx_state != TX_BUSY) ? 1'b1 : tx_serial;

    assign tx = tx_q;

    // ========================================================================
    // CPU read path (registered, gated by the CPU clock enable like all memory)
    // ========================================================================
    wire       tx_idle = tx_empty & (tx_state == TX_IDLE);
    wire [7:0] status  = {~rx_empty, ~tx_full, tx_idle, overrun, intr, 3'b000};

    reg       sel_data_q;      // was the last CPU read aimed at DATA?
    reg [7:0] status_q;

    always @(posedge clk) begin
        if (en) begin
            sel_data_q <= (addr == 1'b0);
            status_q   <= status;
        end
    end

    // DATA: the byte at the front of the FIFO (show-ahead). The CPU reads it
    // first; the byte is removed a CPU cycle later, when the read is committed.
    // Reading DATA with nothing waiting returns a leftover byte: check RX_READY.
    assign dout = sel_data_q ? rx_dout : status_q;

endmodule

`default_nettype wire
