// ============================================================================
// Mirage 64 — two simulated PS2 gamepads on the pins (sim/common/gamepads.h)
// ============================================================================
// Like the virtual SD card, these pads only see the wires: ATT (one per pad),
// CLK and CMD from the Mirage 64, and they answer on DAT. They speak the real
// PlayStation protocol (rtl/io/gamepad.v describes it): bits least significant
// first, a pad puts its bit on DAT when CLK falls and reads CMD when it rises.
// To a poll ($01 $42 $00 $00 $00) a pad answers: -, $41 (digital pad), $5A,
// then its 16 buttons, 0 = pressed.
//
// What the buttons are: Buttons(n) = 16 bits, 1 = pressed, in the order the
// Mirage 64's $D700/$D701 show them (so a test or the lab bench can set them).
// ============================================================================
#pragma once
#include <cstdint>

class Gamepads {
public:
    uint16_t buttons[2] = {0, 0};      // 1 = pressed: bit 0 SELECT ... 7 LEFT, 8 L2 ... 15 SQUARE
    bool connected[2] = {true, true};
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
                        static const uint8_t kPoll[5] = {0x01, 0x42, 0x00, 0x00, 0x00};
                        if (byte_ < 5 && rx_ != kPoll[byte_]) ok_ = false;
                        if (++byte_ == 5 && ok_) ++polls[sel_];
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
    uint8_t Answer(int i) const {
        if (sel_ < 0) return 0xFF;
        switch (i) {
            case 1: return 0x41;                                  // "a digital pad"
            case 2: return 0x5A;                                  // "here come the buttons"
            case 3: return uint8_t(~buttons[sel_]);               // 0 = pressed
            case 4: return uint8_t(~(buttons[sel_] >> 8));
            default: return 0xFF;
        }
    }

    uint8_t att_ = 3;
    bool clk_ = true;
    int sel_ = -1, byte_ = 0, bit_ = 0;
    uint8_t rx_ = 0, tx_ = 0xFF, dat_ = 1;
    bool ok_ = true;
};
