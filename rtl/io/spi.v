// ============================================================================
// Mirage 64 — spi.v: SPI controller for the SD card (registers at $D500)
// ============================================================================
// SPI ("Serial Peripheral Interface") is four wires: the controller drives a
// clock (SCK) and a data line out (MOSI, "master out, slave in"), the device
// answers on MISO, and CS ("chip select", active low) says "I'm talking to
// you". Every clock pulse moves one bit each way at once: 8 pulses swap a
// byte. SD cards speak SPI (besides their own faster 4-bit bus), which is why
// almost every homebrew computer uses SD cards this way.
//
//   $D500 DATA     write: send this byte (and receive one at the same time)
//                  read:  the byte received by the last transfer
//   $D501 CTRL     write: bit 0 = CS (1 = select the card: sd_cs_n goes low)
//                         bit 1 = SLOW clock (~393 kHz, for starting a card up)
//         STATUS   read:  bit 7 = BUSY (a transfer is running)
//                         bit 6 = NO CARD (the card-detect switch says empty)
//                         bit 1 = SLOW, bit 0 = CS (as written)
//
// SPI mode 0: SCK rests low; MOSI is set up before each rising edge; MISO is
// sampled on the rising edge; MOSI moves to the next bit on the falling edge.
// Fast clock: 25.175 MHz / 2 = 12.6 MHz (a byte takes 16 master clocks, i.e.
// 2 CPU cycles at 3.15 MHz). Slow: / 64 = 393 kHz (an SD card must be started
// at 100-400 kHz).
//
// Reading DATA has no side effect, so the 6502's dummy reads can't disturb it.
// ============================================================================

`default_nettype none

module spi (
    input  wire       clk,
    input  wire       reset,
    input  wire       en,         // CPU clock enable (register read path)
    input  wire       addr,       // register: 0 = DATA, 1 = CTRL/STATUS
    input  wire       we,
    input  wire [7:0] din,
    output reg  [7:0] dout,

    // ---- The SD card socket
    output wire       sd_cs_n,
    output reg        sd_sck,
    output wire       sd_mosi,
    input  wire       sd_miso,
    input  wire       sd_cd_n     // card detect: 0 = a card is in the socket
);

    reg       cs, slow;
    reg       busy;
    reg [7:0] tx, rx;             // shift registers: out (MSB first) and in
    reg [2:0] bits;               // bits done in this byte
    reg [4:0] div;                // slow clock: a tick every 32 clocks

    assign sd_cs_n = ~cs;
    assign sd_mosi = tx[7];

    wire tick = slow ? (div == 5'd31) : 1'b1;

    always @(posedge clk) begin
        if (reset) begin
            cs <= 1'b0;
            slow <= 1'b1;
            busy <= 1'b0;
            sd_sck <= 1'b0;
            tx <= 8'hFF;
            div <= 5'd0;
        end else if (busy || we) begin               // (idle: nothing to do, nothing evaluated)
            div <= div + 5'd1;
            if (we && !addr && !busy) begin            // DATA: start a transfer
                tx <= din;
                busy <= 1'b1;
                bits <= 3'd0;
                div <= 5'd0;
            end else if (we && addr) begin             // CTRL
                cs <= din[0];
                slow <= din[1];
            end else if (busy && tick) begin
                if (!sd_sck) begin                     // rising edge: sample MISO
                    sd_sck <= 1'b1;
                    rx <= {rx[6:0], sd_miso};
                end else begin                         // falling edge: next bit out
                    sd_sck <= 1'b0;
                    tx <= {tx[6:0], 1'b1};
                    bits <= bits + 3'd1;
                    if (bits == 3'd7) busy <= 1'b0;
                end
            end
        end
    end

    // Registered reads, like the other chips.
    always @(posedge clk) begin
        if (en) dout <= addr ? {busy, sd_cd_n, 4'b0000, slow, cs} : rx;
    end

endmodule

`default_nettype wire
