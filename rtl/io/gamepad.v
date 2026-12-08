// ============================================================================
// Mirage 64 — gamepad.v: two PlayStation (PS2 / DualShock) gamepads at $D700
// ============================================================================
// A PS2 pad talks a simple serial protocol, the same family as SPI (Phase 8):
//
//   ATT  "attention": the host pulls it low to talk to one pad (one wire per pad)
//   CLK  the host's clock, ~62 kHz here (pads take up to ~500); idle high
//   CMD  host -> pad, one bit per clock, least significant bit first
//   DAT  pad -> host, at the same time (the pad only pulls it low: "open drain")
//
// Bits change while CLK is low and are read as it rises. To read the buttons
// the host sends 5 bytes and gets 5 back:
//
//   host:  $01   $42   $00      $00        $00
//   pad:   --    ID    $5A      buttons    buttons     (ID $41: digital, $73: analog)
//
// The buttons come as 16 bits, 0 = pressed. This chip asks both pads about 90
// times a second, all by itself, and keeps the answers for the CPU, turned
// around: 1 = pressed. It counts time in ticks of the C64 clock (~1 MHz, from
// clock_gen): plenty for a 62 kHz bit clock, and 25 times less work than
// counting the 25 MHz master clock (lesson "speed").
//
//   $D700 PAD1     bit 0 SELECT  1 L3  2 R3  3 START  4 UP  5 RIGHT  6 DOWN  7 LEFT
//   $D701 PAD1_HI  bit 0 L2  1 R2  2 L1  3 R1  4 TRIANGLE  5 CIRCLE  6 CROSS  7 SQUARE
//   $D702 PAD2, $D703 PAD2_HI: the same for pad 2
//   $D704 STATUS   bit 0: pad 1 answered (connected), bit 1: pad 2
//   $D705 ID1      $D706 ID2: what kind of pad answered ($41 digital, $73 analog)
//   $D707 RAW      the ID byte of the last exchange as it came off the wire, even
//                  when nothing valid answered ($FF: DAT never went low): for
//                  checking the wiring on a real board
//   (The registers repeat every 8 bytes.)
//
// On the board: the Sipeed Game Module on PMOD 3 (two pads, one ATT each,
// shared CLK, CMD, DAT). In the simulation the lab bench plays the two pads on
// exactly these wires.
// ============================================================================

`default_nettype none

module gamepad #(
    parameter ENABLE = 1               // 0: no pads ever answer (build profiles, system_top.v)
) (
    input  wire       clk,
    input  wire       reset,
    input  wire       en,          // CPU clock enable (register reads)
    input  wire       tick,        // the C64 clock, ~985 kHz: the controller's time base
    input  wire [2:0] addr,
    output reg  [7:0] dout,

    output reg  [1:0] att_n,       // pad 2, pad 1: "attention", low = talking to it
    output reg        pad_clk,
    output reg        cmd,
    input  wire       dat          // (pulled up on the board: 1 when no pad answers)
);

    // ---- Timing, in ticks of the C64 clock (985,248 a second) ------------------------
    // Half a bit: 8 ticks -> a 62 kHz bit clock. (It was 246 kHz, which the lab
    // bench's pads took happily; a real pad on the Game Module didn't: DAT is
    // only ever pulled LOW by the pad, and the weak pull-up couldn't get it back
    // up within a 4 us bit. The first ID read $01 instead of $41.)
    localparam [5:0]  HALF  = 6'd7;
    localparam [9:0]  GAP   = 10'd20;      // ~20 us after ATT, between bytes, after the last
    // Ask again every ~11 ms, ~90 times a second: the wait plus both pads' exchanges
    // (~766 ticks each at 62 kHz) add up to ~10,850 ticks.
    localparam [17:0] EVERY = 18'd9290;

    reg [17:0] wait_cnt;
    reg [9:0]  gap_cnt;
    reg [5:0]  half_cnt;
    reg        pad;                        // which pad: 0 = pad 1
    reg [2:0]  byte_i;                     // 0..4
    reg [2:0]  bit_i;
    reg [7:0]  tx, rx;
    reg [7:0]  id_rx, sig_rx, b3_rx;       // this exchange's ID, $5A, first button byte
    reg [2:0]  state;
    localparam [2:0] S_WAIT = 3'd0, S_GAP = 3'd1, S_LOW = 3'd2, S_HIGH = 3'd3, S_NEXT = 3'd4;

    reg [15:0] buttons [0:1];              // 1 = pressed
    reg [7:0]  id [0:1];
    reg [1:0]  present;

    function [7:0] command(input [2:0] i);
        case (i)
            3'd0:    command = 8'h01;      // "pad, listen"
            3'd1:    command = 8'h42;      // "read the buttons"
            default: command = 8'h00;
        endcase
    endfunction

    always @(posedge clk) begin
        if (ENABLE && tick) case (state)
            S_WAIT: begin                  // between exchanges: both pads deselected
                wait_cnt <= wait_cnt + 18'd1;
                if (wait_cnt == EVERY) begin
                    att_n[pad] <= 1'b0;    // talk to this pad
                    byte_i   <= 3'd0;
                    gap_cnt  <= GAP;
                    state    <= S_GAP;
                end
            end
            S_GAP: begin                   // a pause before each byte (pads need it)
                gap_cnt <= gap_cnt - 10'd1;
                if (gap_cnt == 10'd0) begin
                    if (byte_i == 3'd5) begin          // all 5 done: let go of the pad
                        att_n    <= 2'b11;
                        state    <= S_WAIT;
                        wait_cnt <= pad ? 18'd0 : EVERY - 18'd25;    // pad 2 right after pad 1
                        pad      <= ~pad;
                    end else begin
                        tx       <= command(byte_i);
                        bit_i    <= 3'd0;
                        pad_clk  <= 1'b0;                     // the first bit
                        cmd      <= command(byte_i) == 8'h01;   // (bit 0 of the command)
                        half_cnt <= HALF;
                        state    <= S_LOW;
                    end
                end
            end
            S_LOW: begin                   // CLK low: the bit is on the wires
                half_cnt <= half_cnt - 6'd1;
                if (half_cnt == 6'd0) begin
                    pad_clk  <= 1'b1;      // rising edge: both sides read
                    rx       <= {dat, rx[7:1]};               // least significant bit first
                    half_cnt <= HALF;
                    state    <= S_HIGH;
                end
            end
            S_HIGH: begin
                half_cnt <= half_cnt - 6'd1;
                if (half_cnt == 6'd0) begin
                    if (bit_i == 3'd7) begin
                        state <= S_NEXT;
                    end else begin
                        bit_i    <= bit_i + 3'd1;
                        pad_clk  <= 1'b0;
                        cmd      <= tx[bit_i + 3'd1];
                        half_cnt <= HALF;
                        state    <= S_LOW;
                    end
                end
            end
            default: begin                 // S_NEXT: a byte is complete
                case (byte_i)
                    3'd1: id_rx  <= rx;
                    3'd2: sig_rx <= rx;
                    3'd3: b3_rx  <= rx;
                    3'd4: begin
                        // A pad answered if the third byte was $5A ("here come the buttons").
                        // No pad: DAT stays high, every byte reads $FF.
                        present[pad] <= (sig_rx == 8'h5A);
                        buttons[pad] <= (sig_rx == 8'h5A) ? ~{rx, b3_rx} : 16'd0;
                        id[pad]      <= (sig_rx == 8'h5A) ? id_rx : 8'd0;
                    end
                    default: ;
                endcase
                byte_i  <= byte_i + 3'd1;
                cmd     <= 1'b1;
                gap_cnt <= GAP;
                state   <= S_GAP;
            end
        endcase
        if (reset) begin
            state    <= S_WAIT;
            wait_cnt <= 18'd0;
            att_n    <= 2'b11;
            pad_clk  <= 1'b1;
            cmd      <= 1'b1;
            pad      <= 1'b0;
            present  <= 2'b00;
            buttons[0] <= 16'd0;
            buttons[1] <= 16'd0;
        end
    end

    // Register reads (registered, like the other chips)
    always @(posedge clk) begin
        if (en) begin
            case (addr)
                3'd0: dout <= buttons[0][7:0];
                3'd1: dout <= buttons[0][15:8];
                3'd2: dout <= buttons[1][7:0];
                3'd3: dout <= buttons[1][15:8];
                3'd4: dout <= {6'd0, present};
                3'd5: dout <= id[0];
                3'd6: dout <= id[1];
                default: dout <= id_rx;
            endcase
        end
    end

endmodule

`default_nettype wire
