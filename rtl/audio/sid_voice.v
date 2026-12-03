// ============================================================================
// Mirage 64 — sid_voice.v: one voice's oscillator and waveforms
// ============================================================================
// The heart of a SID voice is a 24-bit counter, the "accumulator". On every
// SID clock (~1 MHz) the FREQUENCY register is added to it, so it climbs from 0
// to $FFFFFF and wraps around, over and over: once per period of the note.
//
//   frequency of the note = FREQ * 985248 / 16777216     (FREQ 7493 -> 440 Hz, an A)
//
// Every waveform is read straight off the accumulator's top 12 bits:
//
//   sawtooth  /|/|/|   the top 12 bits themselves (they climb, then wrap)
//   triangle  /\/\/\   the same, folded: when the top bit is 1, invert the rest
//   pulse     _|‾|_|‾  1s while the top 12 bits are >= the PULSE WIDTH register
//   noise     ▚▞▚▞     a 23-bit shift register ("LFSR") stepped by bit 19
//
// Ring modulation replaces the triangle's fold bit with "my top bit XOR the
// previous voice's top bit": metallic, bell-like sounds. Hard sync restarts
// this voice's accumulator whenever the previous voice's wraps around.
// (Voice 1's "previous" is voice 3, like on the real chip.)
//
// Selecting several waveforms at once mixes them in a way the real chip does
// with analog accidents; we AND them, which is close for most real uses.
// ============================================================================

`default_nettype none

module sid_voice (
    input  wire        clk,
    input  wire        reset,
    input  wire        tick,         // the SID clock: ~1 MHz
    input  wire [15:0] freq,
    input  wire [11:0] pw,           // pulse width
    /* verilator lint_off UNUSEDSIGNAL */
    input  wire [7:0]  ctrl,         // noise pulse saw tri | test ring sync gate (gate: the envelope's)
    /* verilator lint_on UNUSEDSIGNAL */
    input  wire        src_msb,      // the previous voice's accumulator top bit (ring mod)
    input  wire        src_rise,     // ... it is wrapping around on this tick (sync)
    output wire        msb,          // ours, for the next voice
    output wire        rise,
    output reg  [11:0] wave          // the waveform output (unsigned, 12 bits)
);

    // (All the arithmetic happens inside the "if (tick)" blocks, on ~1 MHz ticks
    // only: in a simulation, logic written as plain wires is recalculated on
    // every one of the 25 MHz clocks. On an FPGA it makes no difference.)
    reg [23:0] acc;
    reg [22:0] lfsr;
    reg        rise_q;

    assign msb  = acc[23];
    assign rise = rise_q;          // (sync acts on the next tick: 1 us later than the real chip, inaudible)

    reg [23:0] acc_next;
    reg        fold;
    reg [11:0] w_tri, w_saw, w_pulse, w_noise;

    // Written "read first, write last": every register is read before it's
    // assigned, and the reset comes at the end (the last assignment wins). A
    // simulator can then update the registers in place; read after a "<=", it
    // must keep a shadow copy of each one and copy it on EVERY clock (Phase 9:
    // that cost 15% of the simulation's speed). Same hardware either way.
    always @(posedge clk) begin
        if (tick) begin
            // ---- The four waveforms (12 bits each), from the accumulator as it is now ----
            fold    = ctrl[2] ? (acc[23] ^ src_msb) : acc[23];      // RING: fold by both top bits
            w_tri   = {acc[22:12] ^ {11{fold}}, 1'b0};
            w_saw   = acc[23:12];
            w_pulse = (ctrl[3] || acc[23:12] >= pw) ? 12'hFFF : 12'h000;
            w_noise = {lfsr[22], lfsr[20], lfsr[16], lfsr[13], lfsr[11], lfsr[7], lfsr[4], lfsr[2], 4'b0000};
            acc_next = ctrl[3] ? 24'd0 : acc + {8'd0, freq};        // TEST holds the accumulator at 0

            if (ctrl[7:4] == 4'b0000)
                wave <= 12'd0;                                      // no waveform: silence
            else
                wave <= (ctrl[4] ? w_tri   : 12'hFFF) & (ctrl[5] ? w_saw   : 12'hFFF) &
                        (ctrl[6] ? w_pulse : 12'hFFF) & (ctrl[7] ? w_noise : 12'hFFF);
            // ---- The accumulator, sync, noise ----
            if (ctrl[3])
                lfsr <= 23'h7FFFF8;                                 // (TEST also resets the noise)
            else if (~acc[19] & acc_next[19])                       // noise steps when bit 19 rises
                lfsr <= {lfsr[21:0], lfsr[22] ^ lfsr[17]};
            rise_q <= ~acc[23] & acc_next[23];                      // the top bit goes 0 -> 1
            acc    <= (ctrl[1] & src_rise) ? 24'd0 : acc_next;      // SYNC: restart with the previous voice
        end
        if (reset) begin
            acc    <= 24'd0;
            lfsr   <= 23'h7FFFF8;
            rise_q <= 1'b0;
            wave   <= 12'd0;
        end
    end

endmodule

`default_nettype wire
