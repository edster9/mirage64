// ============================================================================
// Mirage 64 — keyboard.v: the keyboard controller at $D200-$D2FF
// ============================================================================
// Key EVENTS come in on three pins: "key `code` went down / up". The codes are
// USB HID usage IDs (the USB standard's key numbers: 4 = A, 40 = Enter, 224 =
// left Ctrl ...). Where the events come from is not this chip's business:
//   - in the simulator, the lab bench sends them from your PC's keyboard
//     (SDL's key numbers ARE the USB HID numbers);
//   - on the Primer 25K, a USB keyboard host core in the board wrapper
//     (hardware phase) decodes the real USB keyboard into the same events.
//
// What this chip adds for the 6502:
//   - a FIFO of events, so no key is lost while the CPU is busy
//   - the state of every key ("is it held right now?") and of the modifiers
//   - typematic: a held key repeats (USB keyboards don't do that themselves:
//     on a PC the operating system does it; here this chip does)
//   - INTR: a flag raised when Ctrl+C is pressed, so BASIC can check for
//     "stop!" without taking keys out of the FIFO (like the UART's INTR)
//   - RESTORE (Day 9): Page Up is the C64's RESTORE key (as in the VICE
//     emulator): it raises the NMI (and sysctl switches the ROMs back on), so
//     a program that hangs can always be stopped
//
// Registers. Unlike the UART, READING never changes anything here — removing
// an event is a separate WRITE — so 6502 dummy reads are harmless by design.
//   $D200 STATUS  R: bit 7 EVENT (an event is waiting), bit 6 RESTORE (Page
//                    Up was pressed: the NMI), bit 4 OVERRUN, bit 3 INTR (Ctrl+C)
//                 W: a 1 in bit 6 / 4 / 3 clears RESTORE / OVERRUN / INTR
//   $D201 CODE    R: the oldest event's key code
//   $D202 EVENT   R: bit 0 = 1 pressed / 0 released, bit 1 = made by typematic
//                 W: (any value) remove the oldest event: the next one shows
//   $D203 MODS    R: modifiers held NOW: bit 0 L-Ctrl, 1 L-Shift, 2 L-Alt,
//                    3 L-GUI, 4 R-Ctrl, 5 R-Shift, 6 R-Alt, 7 R-GUI (USB's order)
//   $D204 REPEAT  R/W: bit 0 = typematic on (power-on: on)
//   $D205 EVMODS  R: the modifiers that were held when the oldest event
//                    HAPPENED. Use this to turn an event into a character:
//                    by the time the CPU gets to "8 pressed", Shift may
//                    already have been let go (USB keyboards send the
//                    modifiers with every report for the same reason).
//   $D210-$D22F KEYS R: 256 bits, bit (code & 7) of $D210 + code/8 = key held
// ============================================================================

`default_nettype none

module keyboard #(
    parameter integer CLK_HZ       = 25_175_000,
    parameter integer REPEAT_DELAY = CLK_HZ / 2,    // hold 0.5 s ...
    parameter integer REPEAT_EVERY = CLK_HZ / 30    // ... then 30 repeats per second
) (
    input  wire       clk,
    input  wire       reset,

    // ---- CPU side
    input  wire       en,         // CPU clock enable (register read path)
    input  wire [5:0] addr,
    input  wire       we,
    /* verilator lint_off UNUSEDSIGNAL */
    input  wire [7:0] din,        // (only bits 6, 4, 3 and 0 mean something)
    /* verilator lint_on UNUSEDSIGNAL */
    output reg  [7:0] dout,

    // ---- Key events (pins: from the lab bench, or the USB keyboard core)
    input  wire       key_valid,  // one-clock pulse: an event
    input  wire [7:0] key_code,   // USB HID usage ID
    input  wire       key_down,   // 1 = pressed, 0 = released

    // ---- RESTORE (Day 9)
    output wire       restore_press,   // one clock: Page Up went down (the ROMs on: sysctl)
    output reg        restore          // the flag: the NMI request until the CPU clears it
);
    assign restore_press = key_valid && key_down && key_code == 8'h4B;   // Page Up

    // ========================================================================
    // Key state: 256 "held" bits as 32 bytes (byte = code / 8, bit = code % 8).
    // The modifiers are among them: codes $E0-$E7 = byte 28.
    // (Bytes rather than one 256-bit register: it reads naturally as $D210-$D22F,
    // and the simulator handles it far faster — see the Phase 6 lesson.)
    // ========================================================================
    reg [7:0] held [0:31];
    reg [7:0] mods;              // a copy of byte 28, kept up to date
    integer i;

    always @(posedge clk) begin
        if (reset) begin
            for (i = 0; i < 32; i = i + 1) held[i] <= 8'd0;
            mods <= 8'd0;
        end else if (key_valid) begin
            held[key_code[7:3]][key_code[2:0]] <= key_down;
            if (key_code[7:3] == 5'd28) mods[key_code[2:0]] <= key_down;
        end
    end

    // ========================================================================
    // Typematic: repeat the most recently pressed key while it is held
    // ========================================================================
    reg        repeat_on;
    reg [7:0]  last_key;
    reg        last_valid;
    reg [24:0] repeat_count;
    reg        repeat_fire;       // one-clock pulse: add a repeat event

    wire is_modifier = (key_code[7:3] == 5'b11100);  // $E0-$E7

    always @(posedge clk) begin
        repeat_fire <= 1'b0;
        if (reset) begin
            last_valid <= 1'b0;
            repeat_count <= 25'd0;
        end else if (key_valid && key_down && !is_modifier) begin
            last_key <= key_code;                    // a new key: start the delay
            last_valid <= 1'b1;
            repeat_count <= REPEAT_DELAY[24:0];
        end else if (key_valid && !key_down && key_code == last_key) begin
            last_valid <= 1'b0;                      // it was let go
        end else if (last_valid && repeat_on) begin
            if (repeat_count == 25'd0) begin
                repeat_fire <= 1'b1;
                repeat_count <= REPEAT_EVERY[24:0];
            end else begin
                repeat_count <= repeat_count - 25'd1;
            end
        end
    end

    // ========================================================================
    // The event FIFO: 16 events of {typematic, pressed, modifiers, code}
    // ========================================================================
    // A real event and a repeat on the same clock: the real one wins (the
    // repeat would be for a key that was just replaced or let go anyway).
    wire       push      = key_valid | repeat_fire;
    wire [17:0] push_data = key_valid ? {1'b0, key_down, mods, key_code} : {1'b1, 1'b1, mods, last_key};

    // (288 bits: flip-flops, not a block RAM of 18 Kbit: "registers" for both Yosys
    // and Gowin's tools. Day 8, winning block RAMs back.)
    (* syn_ramstyle = "registers" *) reg [17:0] fifo [0:15];
    reg [4:0] wptr, rptr;
    wire      empty = (wptr == rptr);
    wire      full  = (wptr == {~rptr[4], rptr[3:0]});
    wire      pop   = we && addr == 6'h02 && !empty;
    wire [17:0] front = fifo[rptr[3:0]];

    reg overrun, intr;
    wire clear = we && addr == 6'h00;

    always @(posedge clk) begin
        if (push && !full) fifo[wptr[3:0]] <= push_data;
    end

    always @(posedge clk) begin
        if (reset) begin
            wptr <= 5'd0;
            rptr <= 5'd0;
            overrun <= 1'b0;
            intr <= 1'b0;
            restore <= 1'b0;
            repeat_on <= 1'b1;
        end else begin
            if (push && !full) wptr <= wptr + 5'd1;
            if (pop)           rptr <= rptr + 5'd1;
            if (push && full)  overrun <= 1'b1;
            else if (clear && din[4]) overrun <= 1'b0;
            // Ctrl+C: "c" (code 6) pressed while either Ctrl is held
            if (key_valid && key_down && key_code == 8'h06 && (mods[0] | mods[4])) intr <= 1'b1;
            else if (clear && din[3]) intr <= 1'b0;
            if (restore_press) restore <= 1'b1;
            else if (clear && din[6]) restore <= 1'b0;
            if (we && addr == 6'h04) repeat_on <= din[0];
        end
    end

    // ========================================================================
    // Register reads (registered, like RAM: valid one CPU cycle later)
    // ========================================================================
    always @(posedge clk) begin
        if (en) begin
            if (addr[5:4] == 2'b01 || addr[5:4] == 2'b10)  // $D210-$D22F: KEYS
                dout <= held[{addr[5], addr[3:0]}];
            else case (addr)
                6'h00: dout <= {~empty, restore, 1'b0, overrun, intr, 3'b000};
                6'h01: dout <= front[7:0];
                6'h02: dout <= {6'd0, front[17], front[16]};
                6'h03: dout <= mods;
                6'h04: dout <= {7'd0, repeat_on};
                6'h05: dout <= front[15:8];
                default: dout <= 8'd0;
            endcase
        end
    end

endmodule

`default_nettype wire
