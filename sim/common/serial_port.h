// ============================================================================
// Mirage 64 — virtual USB-serial adapter (sim/common/serial_port.h)
// ============================================================================
// On the real board, a little USB-serial chip sits between the FPGA's two UART
// pins and your PC. This class is that chip, clipped onto the simulated pins:
//
//      PC side (terminal panel, --term)         pin side (once per master clock)
//      ─────────────────────────────────        ────────────────────────────────
//      Send("HELLO")  ──▶ queue ──▶ bits ──▶    uart_rx pin   (into the Mirage 64)
//      TakeReceived() ◀── bytes ◀── bits ◀──    uart_tx pin   (out of the Mirage 64)
//      (pauses between bytes) ◀──────────────    uart_rts_n pin (flow control: "stop!")
//      SendBreak()  ─────────────────────────▶    uart_rx held at 0: a BREAK (resets the board)
//
// It works ONLY through the pins, bit by bit, with its own baud-rate clock —
// exactly like the real chip. In particular it has its own idea of how long a
// bit lasts: 115200 baud = 218.53 master clocks per bit, while the FPGA's UART
// counts a whole 219. The two ends disagree by 0.2% and it still works, because
// the receiver re-syncs on every start bit. (Try a different baud rate here
// and watch it break: that's the classic "wrong baud rate gives garbage".)
//
// Timing uses fixed point: 1 clock = 65536 units, so a bit = 218.53 clocks can
// be counted exactly enough without floating point in the hot path.
// ============================================================================
#pragma once

#include <cstdint>
#include <deque>
#include <string>

class SerialPort {
public:
    SerialPort(double clock_hz, double baud) { SetBaud(clock_hz, baud); }

    void SetBaud(double clock_hz, double baud) {
        baud_ = baud;
        bit_ = uint64_t(clock_hz / baud * 65536.0 + 0.5);
    }
    double Baud() const { return baud_; }

    // ---- PC side -------------------------------------------------------------
    // Queue bytes to send to the Mirage 64.
    void Send(const std::string& bytes) { for (char ch : bytes) out_.push_back(uint8_t(ch)); }
    // A BREAK: the line held at 0 for `clocks` master clocks, after the bytes
    // already queued. Longer than any byte, so the receiver can tell (the
    // Mirage 64 resets: rtl/glue/reset_ctl.v). Terminals call it "send break".
    void SendBreak(uint32_t clocks) { out_.push_back(kBreak | (clocks & ~kBreak)); }
    // Bytes the Mirage 64 has sent since the last call.
    std::string TakeReceived() { std::string s; s.swap(in_); return s; }
    size_t Queued() const { return out_.size() + (tx_bit_ >= 0 || break_left_ ? 1 : 0); }   // not yet fully sent
    void ClearQueue() { out_.clear(); }

    // Optional pause between the bytes we send, in master clocks — like a
    // terminal program's "character delay" for pasting into slow computers.
    uint64_t char_gap_clocks = 0;

    // Hardware flow control: before starting each byte, look at our CTS input
    // (wired to the Mirage 64's uart_rts_n) and wait while it says "stop".
    // Real adapters have the same setting ("RTS/CTS"); turn it off to see
    // what happens without it (OVERRUN when pasting long programs).
    bool flow_control = true;
    uint64_t flow_pauses = 0;     // clocks spent waiting for CTS (statistics)

    // Statistics (for the panel)
    uint64_t bytes_sent = 0, bytes_received = 0, framing_errors = 0, breaks_sent = 0;

    // ---- Pin side: call once per master clock -----------------------------------
    // `computer_tx` = level of the Mirage 64's uart_tx pin right now;
    // `clear_to_send` = its uart_rts_n pin says "send more" (pin low).
    // Returns the level to drive onto its uart_rx pin.
    inline bool Clock(bool computer_tx, bool clear_to_send = true) {
        Receive(computer_tx);
        return Transmit(clear_to_send);
    }
    bool Paused() const { return paused_; }   // waiting for CTS right now?

private:
    // Our transmitter (PC -> Mirage 64): start bit, 8 data bits LSB first, stop bit.
    inline bool Transmit(bool cts) {
        if (tx_bit_ < 0) {                                // idle
            if (break_left_) { --break_left_; return false; }   // sending a BREAK
            if (gap_ > 0) { --gap_; return true; }
            if (out_.empty()) return true;
            if (out_.front() & kBreak) {                  // (a BREAK ignores CTS: the
                break_left_ = out_.front() & ~kBreak;     //  other end may be stuck)
                out_.pop_front();
                ++breaks_sent;
                return true;
            }
            paused_ = flow_control && !cts;               // only checked BETWEEN bytes
            if (paused_) { ++flow_pauses; return true; }
            tx_byte_ = uint8_t(out_.front());
            out_.pop_front();
            tx_bit_ = 0;
            tx_t_ = 0;
        }
        // Which bit of the frame are we in? 0 = start, 1..8 = data, 9 = stop.
        const bool level = tx_bit_ == 0 ? false : tx_bit_ == 9 ? true : ((tx_byte_ >> (tx_bit_ - 1)) & 1);
        tx_t_ += 65536;
        if (tx_t_ >= bit_) {
            tx_t_ -= bit_;
            if (++tx_bit_ == 10) {                        // frame done
                tx_bit_ = -1;
                ++bytes_sent;
                gap_ = char_gap_clocks;
            }
        }
        return level;
    }

    // Our receiver (Mirage 64 -> PC): wait for the falling edge of a start bit,
    // then sample each bit in its middle: 0.5, 1.5, 2.5 ... 9.5 bit times later.
    inline void Receive(bool line) {
        if (rx_bit_ < 0) {
            if (line) return;                             // idle (the common case: cheap)
            rx_bit_ = 0;                                  // falling edge: a start bit begins
            rx_t_ = 0;
            rx_next_ = bit_ / 2;                          // first sample: middle of the start bit
            rx_byte_ = 0;
        }
        rx_t_ += 65536;
        if (rx_t_ < rx_next_) return;
        rx_next_ += bit_;
        if (rx_bit_ == 0) {
            if (line) { rx_bit_ = -1; return; }           // went high again: just a glitch
        } else if (rx_bit_ <= 8) {
            rx_byte_ |= uint8_t(line) << (rx_bit_ - 1);
        } else {                                          // middle of the stop bit
            if (line) {
                in_.push_back(char(rx_byte_));
                ++bytes_received;
            } else {
                ++framing_errors;                         // stop bit wasn't 1: garbage
            }
            rx_bit_ = -1;
            return;
        }
        ++rx_bit_;
    }

    double baud_ = 0;
    uint64_t bit_ = 0;            // one bit time, in 1/65536 clocks

    static constexpr uint32_t kBreak = 0x80000000u;   // an entry of out_ that is a BREAK (+ its length)
    std::deque<uint32_t> out_;    // waiting to be sent: bytes, and BREAKs
    uint32_t break_left_ = 0;     // clocks of BREAK still to send
    bool paused_ = false;
    int tx_bit_ = -1;             // -1 = idle
    uint8_t tx_byte_ = 0;
    uint64_t tx_t_ = 0, gap_ = 0;

    std::string in_;              // received, not yet taken
    int rx_bit_ = -1;             // -1 = waiting for a start bit
    uint8_t rx_byte_ = 0;
    uint64_t rx_t_ = 0, rx_next_ = 0;
};
