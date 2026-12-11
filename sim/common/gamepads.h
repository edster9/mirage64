// ============================================================================
// Mirage 64 — two simulated PS2 gamepads on the pins (sim/common/gamepads.h)
// ============================================================================
// Like the virtual SD card, these pads only see the wires: ATT (one per pad),
// CLK and CMD from the Mirage 64, and they answer on DAT. They speak the real
// PlayStation protocol (rtl/io/gamepad.v describes it): bits least significant
// first, a pad puts its bit on DAT when CLK falls and reads CMD when it rises.
// To a poll ($01 $42 $00 ...) a pad answers: -, its ID, $5A, its 16 buttons
// (0 = pressed), and in analog mode 4 more bytes: the sticks (right X, right Y,
// left X, left Y: 0..255, 128 in the middle, up = 0).
//
// Analog mode (Day 9), as a DualShock does it: $43 with 1 = "config mode"
// (the ID becomes $F3), $44 with 1 = analog (3 = locked), $43 with 0 = back.
// After that, ID $73 and the sticks. A pad with dualshock = false stays digital.
//
// What the buttons are: Buttons(n) = 16 bits, 1 = pressed, in the order the
// Mirage 64's $D700/$D701 show them (so a test or the lab bench can set them).
// ============================================================================
#pragma once
#include <cstdint>

class Gamepads {
public:
    uint16_t buttons[2] = {0, 0};      // 1 = pressed: bit 0 SELECT ... 7 LEFT, 8 L2 ... 15 SQUARE
    uint8_t sticks[2][4] = {{128, 128, 128, 128}, {128, 128, 128, 128}};   // RX, RY, LX, LY
    bool connected[2] = {true, true};
    bool dualshock[2] = {true, true};  // can be switched to analog mode
    bool analog[2] = {false, false};   // in analog mode now (the Mirage 64 switches it)
    uint64_t polls[2] = {0, 0};        // complete, correct exchanges (for the lab bench and tests)

    // One master clock: the pins as the Mirage 64 drives them -> DAT (1 = nobody pulls it low)
    uint8_t Clock(uint8_t att_n, bool clk, bool cmd) {
        if (att_n == att_ && clk == clk_) return sel_ >= 0 ? dat_ : 1;   // nothing changed (almost always)
        if (att_n != att_) {                                              // a pad selected, or let go
            att_ = att_n;
            sel_ = !(att_n & 1) ? 0 : !(att_n & 2) ? 1 : -1;
            if (sel_ >= 0 && !connected[sel_]) sel_ = -1;
            byte_ = bit_ = 0;
            rx_ = 0;
            ok_ = true;
            command_ = 0;
            tx_ = Answer(0);
            dat_ = 1;
        }
        if (clk != clk_) {
            clk_ = clk;
            if (sel_ >= 0) {
                if (!clk) {
                    dat_ = (tx_ >> bit_) & 1;                // falling edge: our bit onto DAT
                } else {
                    rx_ |= uint8_t((cmd ? 1 : 0) << bit_);   // rising edge: the Mirage 64's bit
                    if (++bit_ == 8) {
                        Received(rx_);
                        bit_ = 0;
                        rx_ = 0;
                        tx_ = Answer(byte_);
                    }
                }
            }
        }
        return sel_ >= 0 ? dat_ : 1;
    }

private:
    // A byte from the Mirage 64 has come in (byte_ is its number)
    void Received(uint8_t b) {
        if (byte_ == 0 && b != 0x01) ok_ = false;
        if (byte_ == 1) command_ = b;
        if (byte_ == 2 && b != 0x00) ok_ = false;                     // (a real pad ignores a command
        if (byte_ == 3 && dualshock[sel_] && ok_) {                   //  whose third byte isn't $00)
            if (command_ == 0x43) config_[sel_] = (b == 0x01);          // into / out of config mode
            if (command_ == 0x44 && config_[sel_]) analog[sel_] = (b & 1) != 0;   // analog or digital
        }
        ++byte_;
        if (command_ == 0x42 && ok_ && byte_ == (analog[sel_] ? 9 : 5)) ++polls[sel_];
    }
    uint8_t Answer(int i) const {
        if (sel_ < 0) return 0xFF;
        const bool an = analog[sel_];
        switch (i) {
            case 1: return config_[sel_] ? 0xF3 : an ? 0x73 : 0x41;    // the ID
            case 2: return 0x5A;                                         // "here come the data"
            case 3: return config_[sel_] ? 0x00 : uint8_t(~buttons[sel_]);   // 0 = pressed
            case 4: return config_[sel_] ? 0x00 : uint8_t(~(buttons[sel_] >> 8));
            case 5: case 6: case 7: case 8:
                if (config_[sel_]) return 0x00;
                return an ? sticks[sel_][i - 5] : 0xFF;                 // (a digital pad stops talking)
            default: return 0xFF;
        }
    }
    uint8_t att_ = 3;
    bool clk_ = true;
    int sel_ = -1, byte_ = 0, bit_ = 0;
    uint8_t rx_ = 0, tx_ = 0xFF, dat_ = 1, command_ = 0;
    bool ok_ = true;
    bool config_[2] = {false, false};
};
