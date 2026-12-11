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
// ANALOG (Day 9): a DualShock in analog mode answers 4 more bytes, its sticks
// (right X, right Y, left X, left Y: 0..255, 128 in the middle, up = 0), so
// every exchange is 9 bytes now (a digital pad stops talking after 5: DAT stays
// high, $FF). A pad that answers as digital is switched to analog mode, the way
// a PlayStation game does it, with three exchanges:
//   $01 $43 $00 $01 ...    "config mode" (the pad answers ID $F3)
//   $01 $44 $00 $01 $03    analog, and locked (the ANALOG button can't undo it)
//   $01 $43 $00 $00 $5A..  back to normal
// and tried again about once a second while it still answers as digital (a pad
// plugged in later; a pad that has no sticks simply stays digital).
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
//   $D708-$D70B    (Day 9) pad 1's sticks: RIGHT X, RIGHT Y, LEFT X, LEFT Y
//                  (0..255, 128 = the middle, up and left = 0; 128 when digital)
//   $D70C-$D70F    pad 2's
//   (The registers repeat every 16 bytes.)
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
    input  wire [3:0] addr,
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
    // (9 bytes, ~1,380 ticks each at 62 kHz) add up to ~11,000 ticks.
    localparam [17:0] EVERY = 18'd8100;
    localparam [3:0]  NBYTES = 4'd9;

    reg [17:0] wait_cnt;
    reg [9:0]  gap_cnt;
    reg [5:0]  half_cnt;
    reg        pad;                        // which pad: 0 = pad 1
    reg [3:0]  byte_i;                     // 0..8
    reg [2:0]  bit_i;
    reg [7:0]  tx, rx;
    reg [7:0]  id_rx, sig_rx, b3_rx;       // this exchange's ID, $5A, first button byte
    reg [2:0]  state;
    localparam [2:0] S_WAIT = 3'd0, S_GAP = 3'd1, S_LOW = 3'd2, S_HIGH = 3'd3, S_NEXT = 3'd4;

    reg [15:0] buttons [0:1];              // 1 = pressed
    reg [7:0]  id [0:1];
    reg [1:0]  present;
    reg [7:0]  stick [0:7];                // pad 1: RX RY LX LY, pad 2: the same
    reg [7:0]  an_rx [0:3];                // this exchange's stick bytes
    // This exchange's kind: 0 read, 1 config mode, 2 analog + lock, 3 back to normal
    reg [1:0]  kind;
    reg [1:0]  cfg [0:1];                  // per pad: the next config step (0: none due)
    reg [6:0]  retry [0:1];                // per pad: reads until the next try (~1 s)
    integer    s_i;
    wire [7:0] next_cmd = command(kind, byte_i);

    function [7:0] command(input [1:0] k, input [3:0] i);
        if (i == 4'd0)      command = 8'h01;                       // "pad, listen"
        else if (i == 4'd1) command = (k == 2'd0) ? 8'h42 :        // "read the buttons"
                                      (k == 2'd2) ? 8'h44 : 8'h43; // "set the mode" / "config"
        else if (i == 4'd2) command = 8'h00;                       // (always: the exit too)
        else if (i == 4'd3) command = (k == 2'd1 || k == 2'd2) ? 8'h01 : 8'h00;
        else if (i == 4'd4) command = (k == 2'd2) ? 8'h03 : (k == 2'd3) ? 8'h5A : 8'h00;
        else                command = (k == 2'd3) ? 8'h5A : 8'h00;
    endfunction

    always @(posedge clk) begin
        if (ENABLE && tick) case (state)
            S_WAIT: begin                  // between exchanges: both pads deselected
                wait_cnt <= wait_cnt + 18'd1;
                if (wait_cnt == EVERY) begin
                    att_n[pad] <= 1'b0;    // talk to this pad
                    kind     <= cfg[pad];  // (a config step due: that; else a read)
                    byte_i   <= 4'd0;
                    gap_cnt  <= GAP;
                    state    <= S_GAP;
                end
            end
            S_GAP: begin                   // a pause before each byte (pads need it)
                gap_cnt <= gap_cnt - 10'd1;
                if (gap_cnt == 10'd0) begin
                    if (byte_i == NBYTES) begin        // all 9 done: let go of the pad
                        att_n    <= 2'b11;
                        state    <= S_WAIT;
                        wait_cnt <= pad ? 18'd0 : EVERY - 18'd25;    // pad 2 right after pad 1
                        pad      <= ~pad;
                    end else begin
                        tx       <= next_cmd;
                        bit_i    <= 3'd0;
                        pad_clk  <= 1'b0;                     // the first bit
                        cmd      <= next_cmd[0];              // (bit 0 of the command)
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
                    4'd1: id_rx  <= rx;
                    4'd2: sig_rx <= rx;
                    4'd3: b3_rx  <= rx;
                    4'd4: if (kind == 2'd0) begin
                        // A pad answered if the third byte was $5A ("here come the buttons").
                        // No pad: DAT stays high, every byte reads $FF.
                        present[pad] <= (sig_rx == 8'h5A);
                        buttons[pad] <= (sig_rx == 8'h5A) ? ~{rx, b3_rx} : 16'd0;
                        id[pad]      <= (sig_rx == 8'h5A) ? id_rx : 8'd0;
                    end
                    4'd5: an_rx[0] <= rx;
                    4'd6: an_rx[1] <= rx;
                    4'd7: an_rx[2] <= rx;
                    4'd8: begin
                        if (kind == 2'd0) begin
                            // The sticks: only from an analog pad ($73); else the middle
                            stick[{pad, 2'd0}] <= (id_rx == 8'h73 || id_rx == 8'hF3) ? an_rx[0] : 8'd128;
                            stick[{pad, 2'd1}] <= (id_rx == 8'h73 || id_rx == 8'hF3) ? an_rx[1] : 8'd128;
                            stick[{pad, 2'd2}] <= (id_rx == 8'h73 || id_rx == 8'hF3) ? an_rx[2] : 8'd128;
                            stick[{pad, 2'd3}] <= (id_rx == 8'h73 || id_rx == 8'hF3) ? rx : 8'd128;
                            // A digital pad that answered: switch it to analog now and then
                            if (sig_rx == 8'h5A && id_rx == 8'h41) begin
                                retry[pad] <= retry[pad] - 7'd1;
                                if (retry[pad] == 7'd0) cfg[pad] <= 2'd1;
                            end
                            // Still in config mode ($F3: a real pad on the board ignored the
                            // first "back to normal"): say it again, until it listens
                            if (id_rx == 8'hF3) cfg[pad] <= 2'd3;
                        end else begin
                            cfg[pad] <= (kind == 2'd3) ? 2'd0 : kind + 2'd1;   // the next step
                        end
                    end
                    default: ;
                endcase
                byte_i  <= byte_i + 4'd1;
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
            kind     <= 2'd0;
            cfg[0]   <= 2'd1;          // at power-on: switch both to analog straight away
            cfg[1]   <= 2'd1;
            retry[0] <= 7'd0;
            retry[1] <= 7'd0;
            for (s_i = 0; s_i < 8; s_i = s_i + 1) stick[s_i] <= 8'd128;
        end
    end

    // Register reads (registered, like the other chips)
    always @(posedge clk) begin
        if (en) begin
            if (addr[3]) dout <= stick[addr[2:0]];       // $D708-$D70F: the sticks
            else case (addr[2:0])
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
