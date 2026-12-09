// ============================================================================
// Mirage 64 — "first light": the computer without a monitor (boards/primer25k/serial_top.v)
// ============================================================================
// The whole Mirage 64 (system_top.v, unchanged) on the bare Tang Primer 25K,
// before any modules arrive: the 6502, 64K of RAM, the BASIC and kernel ROMs,
// the timer, the serial port. You talk to it through the dock's USB-C port,
// which has a USB-serial bridge built in (115,200 baud, 8N1): BASIC answers
// there, exactly as in Phase 4.
//
// Since then it grew into the whole machine: the video chip with both layers and
// the sprites (its 128 KB of video memory on the SDRAM module), and since Phase 13
// the sound chip, whose samples go out over HDMI with the picture.
//
// Pins (serial.cst): 50 MHz on E2, button on H11 (reset), serial on B3 (in) /
// C3 (out), LED on L6 (the heartbeat). Sipeed's modules (since 2026-12-07):
//   the TF card module (PMOD j5)  <- the SPI chip $D500: the SD card, in SPI mode
//   the Game Module (PMOD j6)     <- the gamepad chip $D700: two PlayStation pads
//   the SDRAM module (2x20 header) <- the banked RAM and the video memory, through sdram16.v
//   the HDMI module (PMOD j4)     <- the picture and the sound, through hdmi.v / hdmi_encode.v
//   a USB keyboard (dock's USB-A) -> the keyboard chip $D200, through usb_keyboard.v
//     (its D+ pin, L6, was our "heartbeat LED" until then: never a visible LED)
//     The switches register shows the USB port: PEEK(54786) bits 0-1 = what's plugged
//     in (0 nothing, 1 keyboard, 2 mouse, 3 gamepad), bit 2 flips with every report.
// The first-light LED and 2-digit display modules are gone (their balls now
// belong to the HDMI and TF card modules); hex_display.v stays for later.
// ============================================================================

`default_nettype none

module primer25k_serial #(
    parameter PLL_25_2 = 0,                                     // 1 = the old 25.2 MHz clock (clock.v)
    parameter integer CLK_HZ = PLL_25_2 ? 25_200_000 : 25_000_000,
    parameter [7:0] BUILD = 8'd2                                // the BUILD register: 2 = Gowin's tools
                                                                //   (1 = the open-source tools, until Day 8)
) (
    input  wire clk50,
    input  wire btn_reset,
    input  wire uart_rx,
    output wire uart_tx,

    // the dock's USB-A port: a USB keyboard
    inout  wire usb_dp,
    inout  wire usb_dm,

    // the HDMI (DVI) module: blue, green, red, clock; each a pair of pins
    output wire [2:0] tmds_d_p, tmds_d_n,
    output wire       tmds_clk_p, tmds_clk_n,

    // the TF card module, in SPI mode
    output wire       sd_cs_n,     // DAT3
    output wire       sd_sck,      // CLK
    output wire       sd_mosi,     // CMD
    input  wire       sd_miso,     // DAT0
    input  wire [1:0] sd_dat12,    // DAT1, DAT2: unused in SPI mode (pulled up)
    input  wire       sd_cd_n,     // card detect: 0 = a card is in
    input  wire       sd_wp,       // write protect (microSD has none): unused

    // the Game Module: each pad has its own four wires
    output wire [1:0] pad_att_n,
    output wire [1:0] pad_clk,
    output wire [1:0] pad_cmd,
    input  wire [1:0] pad_dat,

    // Sipeed's SDRAM module on the 2x20 header: the video memory (128 KB) and the banked
    // RAM (2 MB), through sdram16.v at 50.0 MHz
    output wire        sdram_clk,
    output wire        sdram_cs_n,
    output wire        sdram_ras_n,
    output wire        sdram_cas_n,
    output wire        sdram_we_n,
    output wire [1:0]  sdram_ba,
    output wire [12:0] sdram_a,
    output wire [1:0]  sdram_dqm,
    inout  wire [15:0] sdram_dq
);
    wire        p_clk, p_cmd;
    wire        xm_req, xm_we, xm_ack;
    wire [23:0] xm_addr;
    wire [7:0]  xm_wdata, xm_rdata;
    wire        vm_req, vm_ready, vm_we, vm_rvalid;
    wire [16:0] vm_addr;
    wire [7:0]  vm_wdata, vm_rdata;
    wire clk, clk_5x, clk_usb, clk_2x, reset;
    primer25k_clock #(.PLL_25_2(PLL_25_2)) clocks (.clk50(clk50), .btn_reset(btn_reset), .clk(clk), .clk_5x(clk_5x), .clk_usb(clk_usb),
                            .clk_2x(clk_2x), .reset(reset));
    wire       key_valid, key_down, usb_report;
    wire [1:0] usb_type;
    wire [7:0] key_code;
    wire       hs_n, vs_n, de;
    wire [3:0] vr, vg, vb;
    wire [15:0] audio_sample;
    wire        audio_valid;

    system_top #(
        .CLK_HZ(CLK_HZ), .BUILD(BUILD),     // the clock (serial, sound, key repeat) and who built it
        .VRAM_EXTERNAL(1), .VRAM_BITS(1),   // the video memory: on the SDRAM module
        .HAS_SOUND(1),                      // the sound chip: out over HDMI (hdmi_encode.v)
        .HAS_SPRITES(1), .HAS_LAYER0(1), .HAS_PADS(1)
    ) mirage64 (
        .clk(clk), .reset(reset), .sw({usb_report, usb_type}),   // the USB port, see above
        .led(), .leds(),
        .vga_hsync(hs_n), .vga_vsync(vs_n), .vga_de(de), .vga_r(vr), .vga_g(vg), .vga_b(vb),
        .uart_rx(uart_rx), .uart_tx(uart_tx), .uart_rts_n(),     // (the bridge has no flow control)
        .key_valid(key_valid), .key_code(key_code), .key_down(key_down),   // the USB keyboard
        .sd_cs_n(sd_cs_n), .sd_sck(sd_sck), .sd_mosi(sd_mosi), .sd_miso(sd_miso), .sd_cd_n(sd_cd_n),
        .audio_sample(audio_sample), .audio_valid(audio_valid),
        .pad_att_n(pad_att_n), .pad_clk(p_clk), .pad_cmd(p_cmd), .pad_dat(&pad_dat),   // (a pad only pulls DAT low)
        .xm_req(xm_req), .xm_we(xm_we), .xm_addr(xm_addr), .xm_wdata(xm_wdata), .xm_ack(xm_ack), .xm_rdata(xm_rdata),
        .vm_req(vm_req), .vm_ready(vm_ready), .vm_we(vm_we), .vm_addr(vm_addr), .vm_wdata(vm_wdata),
        .vm_rdata(vm_rdata), .vm_rvalid(vm_rvalid)
    );

    // The memory module: video memory + banked RAM -> the SDRAM controller -> the SDRAM module
    sdram16 sdram (
        .clk(clk), .clk2(clk_2x), .reset(reset),
        .vm_req(vm_req), .vm_ready(vm_ready), .vm_we(vm_we), .vm_addr(vm_addr), .vm_wdata(vm_wdata),
        .vm_rdata(vm_rdata), .vm_rvalid(vm_rvalid),
        .xm_req(xm_req), .xm_we(xm_we), .xm_addr(xm_addr), .xm_wdata(xm_wdata), .xm_ack(xm_ack), .xm_rdata(xm_rdata),
        .sdram_clk(sdram_clk), .sdram_cs_n(sdram_cs_n), .sdram_ras_n(sdram_ras_n), .sdram_cas_n(sdram_cas_n),
        .sdram_we_n(sdram_we_n), .sdram_ba(sdram_ba), .sdram_a(sdram_a), .sdram_dqm(sdram_dqm), .sdram_dq(sdram_dq)
    );

    // The USB keyboard -> key events
    usb_keyboard keyboard (
        .clk(clk), .reset(reset), .clk_usb(clk_usb), .usb_dp(usb_dp), .usb_dm(usb_dm),
        .key_valid(key_valid), .key_code(key_code), .key_down(key_down), .usb_type(usb_type), .usb_report(usb_report)
    );

    // The picture, out over HDMI
    hdmi_out #(.CTS_ACR(CLK_HZ / 1000)) hdmi (
        .clk(clk), .clk_5x(clk_5x), .reset(reset),
        .r(vr), .g(vg), .b(vb), .hsync_n(hs_n), .vsync_n(vs_n), .de(de),
        .audio_sample(audio_sample), .audio_valid(audio_valid),
        .tmds_d_p(tmds_d_p), .tmds_d_n(tmds_d_n), .tmds_clk_p(tmds_clk_p), .tmds_clk_n(tmds_clk_n)
    );

    // Our gamepad chip shares CLK and CMD between the pads (one ATT each); the
    // Game Module gives each pad its own: send the same to both.
    assign pad_clk = {2{p_clk}};
    assign pad_cmd = {2{p_cmd}};
endmodule

`default_nettype wire
