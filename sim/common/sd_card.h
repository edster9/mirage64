// ============================================================================
// Mirage 64 — a virtual SD card on the SPI pins (sim/common/sd_card.h)
// ============================================================================
// Like the virtual USB-serial adapter, this is lab equipment clipped onto the
// board's pins: it watches sd_cs_n / sd_sck / sd_mosi every clock and drives
// sd_miso, speaking the SD card SPI protocol, backed by a disk image file.
//
// What a card does in SPI mode (the parts we need):
//
//   Every command is 6 bytes: 01cccccc, a 32-bit argument, a CRC byte.
//   The card answers with an R1 byte (0 = fine, bit 0 = "idle": still starting
//   up, bit 2 = "illegal command"), sometimes followed by more bytes.
//
//   CMD0   go idle (reset)                      -> R1 = $01
//   CMD8   interface condition, arg $1AA          -> R1 $01 + $00 $00 $01 $AA (a v2 card)
//   CMD55  "the next command is an app command"   -> R1
//   ACMD41 start up (initialize)                  -> R1 $01 ("busy") a few times, then $00
//   CMD58  read OCR                               -> R1 + 4 bytes; CCS bit = SDHC (block addresses)
//   CMD9   read CSD (size)                        -> R1, $FE, 16 bytes, CRC
//   CMD16  block length 512                       -> R1 $00
//   CMD17  read block n                           -> R1, wait, $FE, 512 bytes, 2 CRC bytes
//   CMD24  write block n                          -> R1; host sends $FE + 512 bytes + CRC;
//                                                    card answers $05 ("accepted"), then busy ($00) a while
//
// The card is SDHC: block addresses (block n = bytes n*512...), like every
// card made since ~2008. CRCs are accepted without checking (as SD cards do in
// SPI mode, except for CMD0/CMD8).
// ============================================================================
#pragma once

#include <cstdint>
#include <cstdio>
#include <deque>
#include <string>
#include <vector>

class SdCard {
public:
    ~SdCard() { Close(); }

    // Put a card image in the socket (false: can't open it). Eject: take it out.
    bool Insert(const std::string& image_path);
    void Eject() { Close(); }
    bool Present() const { return file_ != nullptr; }
    const std::string& ImagePath() const { return path_; }
    uint64_t Blocks() const { return blocks_; }

    // One master clock: the pins as the board drives them now. Returns MISO.
    inline bool Clock(bool cs_n, bool sck, bool mosi) {
        if (cs_n || !file_) {                       // not selected: forget any half byte
            bit_ = 0;
            last_sck_ = sck;
            return true;                           // MISO idles high
        }
        if (sck && !last_sck_) {                    // rising edge: the host samples, we take MOSI
            in_ = uint8_t(in_ << 1 | (mosi ? 1 : 0));
            if (++bit_ == 8) {
                bit_ = 0;
                OnByte(in_);                       // decides out_ for the next byte
            } else {
                out_bit_ = uint8_t(out_ << bit_) >> 7;
            }
        }
        if (bit_ == 0) out_bit_ = out_ >> 7;
        last_sck_ = sck;
        return out_bit_ != 0;
    }

    // Statistics for the lab bench
    uint64_t reads = 0, writes = 0;
    uint64_t changes = 0;                           // +1 per block written (for listings to refresh)
    uint64_t bytes = 0;                             // +1 per byte exchanged (is the card in use?)

    // Direct block access (the lab bench's own tools use the same image).
    bool ReadBlock(uint64_t n, uint8_t* data);
    bool WriteBlock(uint64_t n, const uint8_t* data);

private:
    void Close();
    void OnByte(uint8_t b);                         // a byte arrived from the host
    void Command(uint8_t cmd, uint32_t arg);
    void Send(uint8_t b) { queue_.push_back(b); }

    std::FILE* file_ = nullptr;
    std::string path_;
    uint64_t blocks_ = 0;

    // Pin level
    bool last_sck_ = false;
    int bit_ = 0;
    uint8_t in_ = 0, out_ = 0xFF, out_bit_ = 1;

    // Protocol
    std::deque<uint8_t> queue_;                     // bytes to send next (else $FF)
    uint8_t cmd_[6] = {};
    int cmd_len_ = 0;
    bool idle_ = true, app_cmd_ = false;
    int init_polls_ = 0;
    enum class Rx { Command, WriteToken, WriteData } rx_ = Rx::Command;
    uint32_t write_block_ = 0;
    std::vector<uint8_t> write_buf_;
};
