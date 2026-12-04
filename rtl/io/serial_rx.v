// ============================================================================
// Mirage 64 — serial_rx.v: the UART's receiver (8N1)
// ============================================================================
// After Russell Merrick's UART_RX (nandland.com, rtl/uart/), clock for clock the
// same: wait for the start bit (the line goes low), check it again in its
// middle, then read 8 data bits (least significant first) each one bit time
// later (in the middle of each bit), then wait out the stop bit and say "a
// byte" for one clock.
//
// What's ours (the speed pass): the whole block only runs when something can
// change. Waiting for a start bit with the line high, every register already
// holds its idle value, so skipping the block changes nothing, and the
// simulation doesn't walk through it 25 million times a second for nothing.
// ============================================================================

`default_nettype none

module serial_rx #(
    parameter integer CLKS_PER_BIT = 219   // master clock / baud rate
) (
    input  wire       clk,
    input  wire       rx,                  // the line (synchronized), idle high
    output reg        valid,               // one clock: `data` is a new byte
    output reg  [7:0] data
);

    localparam [2:0] IDLE = 3'd0, START = 3'd1, BITS = 3'd2, STOP = 3'd3, CLEANUP = 3'd4;
    localparam integer HALF_I = (CLKS_PER_BIT - 1) / 2, LAST_I = CLKS_PER_BIT - 1;
    localparam [7:0] HALF = HALF_I[7:0], LAST = LAST_I[7:0];   // (one bit time must be < 256 clocks)

    reg [2:0] state;
    reg [7:0] count;                       // clocks into the current bit
    reg [2:0] bit_i;
    initial begin                          // (power-up values: the FPGA loads them too)
        state = IDLE;
        count = 8'd0;
        bit_i = 3'd0;
        valid = 1'b0;
        data  = 8'd0;
    end

    always @(posedge clk) if (state != IDLE || !rx) begin
        case (state)
            IDLE: begin                    // the line went low: a start bit?
                valid <= 1'b0;
                count <= 8'd0;
                bit_i <= 3'd0;
                state <= START;
            end
            START: begin                   // its middle: still low? then it's real
                if (count == HALF) begin
                    if (!rx) begin
                        count <= 8'd0;
                        state <= BITS;
                    end else begin
                        state <= IDLE;
                    end
                end else begin
                    count <= count + 8'd1;
                end
            end
            BITS: begin                    // one bit time later: the middle of each data bit
                if (count < LAST) begin
                    count <= count + 8'd1;
                end else begin
                    count       <= 8'd0;
                    data[bit_i] <= rx;
                    if (bit_i < 3'd7) begin
                        bit_i <= bit_i + 3'd1;
                    end else begin
                        bit_i <= 3'd0;
                        state <= STOP;
                    end
                end
            end
            STOP: begin                    // the stop bit: then the byte is complete
                if (count < LAST) begin
                    count <= count + 8'd1;
                end else begin
                    valid <= 1'b1;
                    count <= 8'd0;
                    state <= CLEANUP;
                end
            end
            default: begin                 // CLEANUP
                valid <= 1'b0;
                state <= IDLE;
            end
        endcase
    end

endmodule

`default_nettype wire
