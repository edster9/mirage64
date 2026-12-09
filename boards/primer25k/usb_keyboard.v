// ============================================================================
// Mirage 64 — a USB keyboard on the dock's USB-A port (boards/primer25k/usb_keyboard.v)
// ============================================================================
// The dock's USB-A port is wired straight to two FPGA pins (D+ on L6, D- on K6).
// nand2mario's usb_hid_host (third_party/usb_hid_host, Apache-2.0) is a small USB
// 1.1 host: it finds a low-speed keyboard (or mouse, or gamepad) on those pins,
// at 12 MHz, and every ~10 ms passes on its "report":
//
//   the modifiers held (Ctrl, Shift, Alt, GUI, left and right: 8 bits)
//   + up to 4 keys held, as USB HID key numbers (4 = A, 40 = Enter ...)
//
// The Mirage 64's keyboard chip (rtl/io/keyboard.v) takes EVENTS instead: "key
// N went down", "key N went up", one per clock on key_valid/key_code/key_down,
// with the modifiers as keys 224-231. (It does the rest itself: the FIFO, the
// auto-repeat USB keyboards don't do, Ctrl+C.) So this module compares each
// report with the one before and sends the differences:
//
//   modifiers: each bit that changed   -> key 224 + bit, down or up
//   keys:      in the old report only  -> up;   in the new one only -> down
//
// A report crosses from the 12 MHz clock to the computer's 25.0 MHz clock as a
// snapshot plus a "new snapshot" flag that flips; the snapshot sits still for
// milliseconds, long after the flag's flip has been seen.
// ============================================================================

`default_nettype none

module usb_keyboard (
    input  wire       clk,          // the computer's clock, 25.0 MHz
    input  wire       reset,
    input  wire       clk_usb,      // 12 MHz
    inout  wire       usb_dp,
    inout  wire       usb_dm,

    output reg        key_valid,    // to system_top's keyboard pins
    output reg  [7:0] key_code,
    output reg        key_down,
    output wire [1:0] usb_type,     // what's plugged in: 0 nothing, 1 keyboard, 2 mouse, 3 gamepad
    output wire       usb_report    // flips with every report from the device (any type)
);
    // ---- The USB side, at 12 MHz ------------------------------------------------------
    reg rst_u1 = 1'b1, rst_u2 = 1'b1;
    always @(posedge clk_usb) {rst_u2, rst_u1} <= {rst_u1, reset};

    wire [1:0] typ;
    wire       report;
    wire [7:0] mods, k1, k2, k3, k4;
    usb_hid_host host (
        .usbclk(clk_usb), .usbrst_n(!rst_u2), .usb_dm(usb_dm), .usb_dp(usb_dp),
        .typ(typ), .report(report), .conerr(),
        .key_modifiers(mods), .key1(k1), .key2(k2), .key3(k3), .key4(k4),
        .mouse_btn(), .mouse_dx(), .mouse_dy(),
        .game_l(), .game_r(), .game_u(), .game_d(),
        .game_a(), .game_b(), .game_x(), .game_y(), .game_sel(), .game_sta(),
        .dbg_hid_report()
    );
    assign usb_type = typ;
    reg any_u = 1'b0;
    always @(posedge clk_usb) if (report) any_u <= ~any_u;
    assign usb_report = any_u;

    // The latest keyboard state; when the keyboard goes away: nothing held
    reg [39:0] snap_u = 40'd0;              // {key4, key3, key2, key1, modifiers}
    reg        flip_u = 1'b0;
    always @(posedge clk_usb) begin
        if (report && typ == 2'd1) begin
            snap_u <= {k4, k3, k2, k1, mods};
            flip_u <= ~flip_u;
        end else if (typ != 2'd1 && snap_u != 40'd0) begin
            snap_u <= 40'd0;
            flip_u <= ~flip_u;
        end
    end

    // ---- The computer's side, at 25.0 MHz ----------------------------------------------
    reg f1 = 1'b0, f2 = 1'b0, seen = 1'b0;  // the flag, brought over (2 flip-flops)
    reg [39:0] cur, prev;
    reg [3:0]  step;                        // 0-7 modifiers, 8-11 old keys, 12-15 new keys
    reg        busy;

    function held(input [7:0] k, input [39:0] s);   // is key k in report s?
        held = (k == s[15:8]) || (k == s[23:16]) || (k == s[31:24]) || (k == s[39:32]);
    endfunction

    wire [7:0] old_key = prev[8 + 8 * step[1:0] +: 8];
    wire [7:0] new_key = cur[8 + 8 * step[1:0] +: 8];

    always @(posedge clk) begin
        key_valid <= 1'b0;
        f1 <= flip_u;
        f2 <= f1;
        if (!busy) begin
            if (f2 != seen) begin           // a new report: walk through it
                seen <= f2;
                cur  <= snap_u;
                step <= 4'd0;
                busy <= 1'b1;
            end
        end else begin
            if (step < 4'd8) begin
                if (cur[step[2:0]] != prev[step[2:0]]) begin
                    key_valid <= 1'b1;
                    key_code  <= 8'd224 + {5'd0, step[2:0]};
                    key_down  <= cur[step[2:0]];
                end
            end else if (step < 4'd12) begin
                if (old_key >= 8'd4 && !held(old_key, cur)) begin  // (1-3 are error codes)
                    key_valid <= 1'b1;
                    key_code  <= old_key;
                    key_down  <= 1'b0;
                end
            end else begin
                if (new_key >= 8'd4 && !held(new_key, prev)) begin
                    key_valid <= 1'b1;
                    key_code  <= new_key;
                    key_down  <= 1'b1;
                end
            end
            step <= step + 4'd1;
            if (step == 4'd15) begin
                prev <= cur;
                busy <= 1'b0;
            end
        end
        if (reset) begin
            busy <= 1'b0;
            prev <= 40'd0;
            seen <= f2;
        end
    end
endmodule

// The core's ROM, as in third_party/usb_hid_host/usb_hid_host_rom.v but with the
// path to its contents from the project's top folder (where the build runs).
module usb_hid_host_rom (clk, adr, data);
    input clk;
    input [13:0] adr;
    output [3:0] data;
    reg [3:0] data;
    // (536 x 4 bits in a whole 18 Kbit block RAM. Built from logic instead, the
    // open-source placer can't place the design (its wide multiplexers, Day 8);
    // Gowin's tools can: the Gowin build adds syn_romstyle = "logic" here.)
    reg [3:0] mem [0:535];
    initial $readmemh("third_party/usb_hid_host/usb_hid_host_rom.hex", mem);
    always @(posedge clk) data <= mem[adr];
endmodule

`default_nettype wire
