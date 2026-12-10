// ============================================================================
// Mirage 64 — timer.v: a C64-style timer chip (the CIA's timers A and B), at $DC00 and $DD00
// ============================================================================
// Music needs a steady beat: a C64 tune's "play" routine must run exactly 50
// times a second. On the C64 that beat comes from timer A of the CIA chip at
// $DC00. This is that timer, with the same registers, so C64 music players
// that set their own speed by programming it work unchanged.
//
//   $DC04/$DC05  TIMER A lo/hi   write: the LATCH (the start value)
//                                read:  the counter as it is now
//   $DC0D  ICR   read:  bit 0 = timer A ran out (since the last read),
//                       bit 7 = an enabled flag is set; READING CLEARS them
//                write: bit 7 = 1: set the mask bits given, 0: clear them
//                       (the mask says which flags request an interrupt)
//   $DC0E  CRA   bit 0 START, bit 3 ONE-SHOT, bit 4 LOAD (write 1: copy the
//                latch into the counter now; reads as 0)
//   $DC06/$DC07  TIMER B lo/hi, $DC0F CRB: the same (Day 9), plus CRB bits 6-5:
//                00 = count the C64 clock, 10 = count timer A's run-outs (a
//                32-bit timer, or "every Nth"); its flag is ICR bit 1
//
// Two of these (Day 9), as on the C64: $DC00 on the interrupt line (IRQ),
// $DD00 on the CPU's NMI pin, the one interrupt that can't be switched off:
// C64 programs play SAMPLED SOUND with it (speech!), thousands of NMIs a
// second, each writing the next 4-bit sample to the sound chip's volume.
//
// The counter counts down on every C64 clock (985,248 Hz, the same tick as the
// sound chip). When it would go below 0 it sets the flag and starts again from
// the latch: one run-out every LATCH+1 ticks. A tune's speed: 985,248 / 50
// = 19,705 ticks between calls; the C64's own 60 Hz default: $4025.
//
// The interrupt output (irq) is wired up in Phase 10; until then programs
// check the flag (they "poll" it).
// ============================================================================

`default_nettype none

module timer (
    input  wire       clk,
    input  wire       reset,
    input  wire       en,          // CPU clock enable (register read path)
    input  wire [3:0] addr,        // register (the page mirrors every 16 bytes, like the CIA)
    input  wire       we,
    input  wire       re,          // a CPU read of ICR is committed: clear the flags
    input  wire [3:0] re_addr,
    input  wire [7:0] din,
    output reg  [7:0] dout,
    input  wire       tick,        // the C64 clock (~1 MHz)
    output wire       irq          // an enabled flag is set (Phase 10: IRQ; the second chip: NMI)
);

    reg [15:0] latch, count;
    reg        start, one_shot;
    reg        flag;               // timer A ran out
    reg        mask;               // ... and that requests an interrupt
    reg        flag_seen;          // the flag as the CPU's last read of ICR returned it
    reg [15:0] latch_b, count_b;   // timer B (Day 9)
    reg        start_b, one_shot_b, count_a;   // count_a: counts timer A's run-outs (CRB bits 6-5 = 10)
    reg        flag_b, mask_b, flag_b_seen;

    assign irq = (flag & mask) | (flag_b & mask_b);
    wire a_out = tick && start && count == 16'd0;          // timer A runs out now
    wire b_step = start_b && (count_a ? a_out : tick);

    // (The later of two "<=" to the same register wins: the CPU's writes beat the
    // counting.) Reading ICR clears only a flag the read actually RETURNED: the
    // clear comes a CPU cycle after the read (the dummy-read protection, see
    // addr_decoder.v), and if the timer ran out in between, that's a new beat
    // the CPU hasn't seen yet. It stays. The real CIA loses it: a famous bug.
    always @(posedge clk) begin
        if (reset) begin
            latch    <= 16'hFFFF;
            count    <= 16'hFFFF;
            start    <= 1'b0;
            one_shot <= 1'b0;
            flag     <= 1'b0;
            mask     <= 1'b0;
            latch_b  <= 16'hFFFF;
            count_b  <= 16'hFFFF;
            start_b  <= 1'b0;
            one_shot_b <= 1'b0;
            count_a  <= 1'b0;
            flag_b   <= 1'b0;
            mask_b   <= 1'b0;
        end else begin
            if (re && re_addr == 4'hD && flag_seen) flag <= 1'b0;  // reading ICR clears what it saw ...
            if (re && re_addr == 4'hD && flag_b_seen) flag_b <= 1'b0;
            if (b_step) begin                                   // timer B: the same, on its own input
                if (count_b == 16'd0) begin
                    count_b <= latch_b;
                    flag_b  <= 1'b1;
                    if (one_shot_b) start_b <= 1'b0;
                end else begin
                    count_b <= count_b - 16'd1;
                end
            end
            if (tick && start) begin
                if (count == 16'd0) begin           // ran out: flag it (... unless it runs out now), start again
                    count <= latch;
                    flag  <= 1'b1;
                    if (one_shot) start <= 1'b0;
                end else begin
                    count <= count - 16'd1;
                end
            end
            if (we) begin
                case (addr)
                    4'h4: latch[7:0] <= din;
                    4'h5: begin
                        latch[15:8] <= din;
                        if (!start) count <= {din, latch[7:0]};   // (stopped: the counter loads too, as on the CIA)
                    end
                    4'h6: latch_b[7:0] <= din;
                    4'h7: begin
                        latch_b[15:8] <= din;
                        if (!start_b) count_b <= {din, latch_b[7:0]};
                    end
                    4'hD: begin
                        if (din[0]) mask   <= din[7];
                        if (din[1]) mask_b <= din[7];
                    end
                    4'hE: begin
                        start    <= din[0];
                        one_shot <= din[3];
                        if (din[4]) count <= latch;
                    end
                    4'hF: begin
                        start_b    <= din[0];
                        one_shot_b <= din[3];
                        count_a    <= din[6:5] == 2'b10;
                        if (din[4]) count_b <= latch_b;
                    end
                    default: ;
                endcase
            end
        end
    end

    // Reads (registered like the other chips). The ICR clears on the committed read.
    always @(posedge clk) begin
        if (en) begin
            case (addr)
                4'h4:    dout <= count[7:0];
                4'h5:    dout <= count[15:8];
                4'h6:    dout <= count_b[7:0];
                4'h7:    dout <= count_b[15:8];
                4'hD:    begin
                    dout        <= {irq, 5'd0, flag_b, flag};
                    flag_seen   <= flag;
                    flag_b_seen <= flag_b;
                end
                4'hE:    dout <= {4'd0, one_shot, 2'd0, start};
                4'hF:    dout <= {1'b0, count_a, 1'b0, 1'b0, one_shot_b, 2'd0, start_b};
                default: dout <= 8'h00;
            endcase
        end
    end

endmodule

`default_nettype wire
