// ============================================================================
// Mirage 64 — serial_tx.v: the UART's transmitter (8N1)
// ============================================================================
// After Russell Merrick's UART_TX (nandland.com, rtl/uart/), clock for clock the
// same: on `send`, a start bit (0), the 8 data bits (least significant first),
// a stop bit (1), each CLKS_PER_BIT clocks long; then `done` for one clock.
//
// What's ours (the speed pass): the block only runs when something can change.
// Idle with nothing to send, every register already holds its idle value
// (line high, counters 0, no `done`), so skipping the block changes nothing.
// ============================================================================

`default_nettype none

module serial_tx #(
    parameter integer CLKS_PER_BIT = 219
) (
    input  wire       clk,
    input  wire       reset,
    input  wire       send,               // one clock: send `byte_in`
    input  wire [7:0] byte_in,
    output reg        line,               // the serial line, idle high
    output reg        done                // one clock: the stop bit has finished
);

    localparam [1:0] IDLE = 2'd0, START = 2'd1, BITS = 2'd2, STOP = 2'd3;
    localparam integer CW = $clog2(CLKS_PER_BIT) + 1;
    localparam integer LAST_I = CLKS_PER_BIT - 1;
    localparam [CW-1:0] LAST = LAST_I[CW-1:0];
    localparam [CW-1:0] ZERO = {CW{1'b0}};

    reg [1:0]    state;
    reg [CW-1:0] count;
    reg [2:0]    bit_i;
    reg [7:0]    data;
    initial begin
        line = 1'b1;
        done = 1'b0;
        count = ZERO;
        bit_i = 3'd0;
    end

    wire busy = (state != IDLE) | send | done | !line;

    always @(posedge clk) begin
        if (reset) begin
            state <= IDLE;
        end else if (busy) begin
            done <= 1'b0;
            case (state)
                IDLE: begin
                    line  <= 1'b1;
                    count <= ZERO;
                    bit_i <= 3'd0;
                    if (send) begin
                        data  <= byte_in;
                        state <= START;
                    end
                end
                START: begin
                    line <= 1'b0;
                    if (count < LAST) begin
                        count <= count + {{(CW-1){1'b0}}, 1'b1};
                    end else begin
                        count <= ZERO;
                        state <= BITS;
                    end
                end
                BITS: begin
                    line <= data[bit_i];
                    if (count < LAST) begin
                        count <= count + {{(CW-1){1'b0}}, 1'b1};
                    end else begin
                        count <= ZERO;
                        if (bit_i < 3'd7) begin
                            bit_i <= bit_i + 3'd1;
                        end else begin
                            bit_i <= 3'd0;
                            state <= STOP;
                        end
                    end
                end
                default: begin             // STOP
                    line <= 1'b1;
                    if (count < LAST) begin
                        count <= count + {{(CW-1){1'b0}}, 1'b1};
                    end else begin
                        done  <= 1'b1;
                        count <= ZERO;
                        state <= IDLE;
                    end
                end
            endcase
        end
    end

endmodule

`default_nettype wire
