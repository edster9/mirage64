// ============================================================================
// Mirage 64 — a virtual SD card on the SPI pins (sim/common/sd_card.cpp)
// ============================================================================
#include "sd_card.h"

bool SdCard::Insert(const std::string& image_path) {
    Close();
    file_ = std::fopen(image_path.c_str(), "r+b");
    if (!file_) return false;
    std::fseek(file_, 0, SEEK_END);
    blocks_ = uint64_t(std::ftell(file_)) / 512;
    path_ = image_path;
    idle_ = true;
    app_cmd_ = false;
    queue_.clear();
    rx_ = Rx::Command;
    cmd_len_ = 0;
    return true;
}

void SdCard::Close() {
    if (file_) std::fclose(file_);
    file_ = nullptr;
    blocks_ = 0;
}

bool SdCard::ReadBlock(uint64_t n, uint8_t* data) {
    if (!file_ || n >= blocks_) return false;
    std::fseek(file_, long(n * 512), SEEK_SET);
    return std::fread(data, 1, 512, file_) == 512;
}

bool SdCard::WriteBlock(uint64_t n, const uint8_t* data) {
    if (!file_ || n >= blocks_) return false;
    std::fseek(file_, long(n * 512), SEEK_SET);
    const bool ok = std::fwrite(data, 1, 512, file_) == 512;
    std::fflush(file_);
    ++changes;
    return ok;
}

// A byte arrived from the host. Whatever we answer goes out during the NEXT byte.
void SdCard::OnByte(uint8_t b) {
    ++bytes;
    switch (rx_) {
        case Rx::Command:
            if (cmd_len_ == 0 && (b & 0xC0) != 0x40) break;   // not a command start: filler
            cmd_[cmd_len_++] = b;
            if (cmd_len_ == 6) {
                cmd_len_ = 0;
                queue_.clear();
                Send(0xFF);                                    // "Ncr": a byte of thinking time
                Command(cmd_[0] & 0x3F, uint32_t(cmd_[1]) << 24 | cmd_[2] << 16 | cmd_[3] << 8 | cmd_[4]);
            }
            break;
        case Rx::WriteToken:                                   // waiting for $FE, then 512 bytes
            if (b == 0xFE) {
                rx_ = Rx::WriteData;
                write_buf_.clear();
            }
            break;
        case Rx::WriteData:
            write_buf_.push_back(b);
            if (write_buf_.size() == 512 + 2) {                // data + CRC
                const bool ok = WriteBlock(write_block_, write_buf_.data());
                ++writes;
                Send(ok ? 0x05 : 0x0D);                        // data response: accepted / write error
                for (int i = 0; i < 4; ++i) Send(0x00);        // busy (programming the flash)
                rx_ = Rx::Command;
            }
            break;
    }
    out_ = queue_.empty() ? 0xFF : queue_.front();
    if (!queue_.empty()) queue_.pop_front();
}

void SdCard::Command(uint8_t cmd, uint32_t arg) {
    const bool app = app_cmd_;
    app_cmd_ = false;
    const uint8_t r1 = idle_ ? 0x01 : 0x00;
    if (app && cmd == 41) {                                    // ACMD41: start up (takes a few tries)
        if (++init_polls_ >= 3) idle_ = false;
        Send(idle_ ? 0x01 : 0x00);
        return;
    }
    switch (cmd) {
        case 0:                                                // GO_IDLE_STATE
            idle_ = true;
            init_polls_ = 0;
            Send(0x01);
            break;
        case 8:                                                // SEND_IF_COND: echo the check pattern
            Send(r1);
            Send(0x00); Send(0x00); Send(uint8_t(arg >> 8 & 0x0F)); Send(uint8_t(arg));
            break;
        case 55:                                               // APP_CMD
            app_cmd_ = true;
            Send(r1);
            break;
        case 58:                                               // READ_OCR: powered up + CCS (SDHC)
            Send(r1);
            Send(idle_ ? 0x40 : 0xC0); Send(0xFF); Send(0x80); Send(0x00);
            break;
        case 16:                                               // SET_BLOCKLEN (512 only)
            Send(arg == 512 ? r1 : uint8_t(r1 | 0x40));
            break;
        case 9: {                                              // SEND_CSD (v2: size = (C_SIZE+1) * 512 KB)
            Send(r1);
            Send(0xFF);
            Send(0xFE);
            const uint32_t c_size = uint32_t(blocks_ / 1024) - 1;
            const uint8_t csd[16] = {0x40, 0x0E, 0x00, 0x32, 0x5B, 0x59, 0x00, uint8_t(c_size >> 16 & 0x3F),
                                     uint8_t(c_size >> 8), uint8_t(c_size), 0x7F, 0x80, 0x0A, 0x40, 0x00, 0x01};
            for (uint8_t v : csd) Send(v);
            Send(0xFF); Send(0xFF);
            break;
        }
        case 17: {                                             // READ_SINGLE_BLOCK
            if (idle_) { Send(0x05); break; }                  // (not started up: illegal)
            uint8_t data[512];
            if (!ReadBlock(arg, data)) { Send(0x20); break; }  // address error
            ++reads;
            Send(0x00);
            Send(0xFF);                                        // access time
            Send(0xFE);                                        // start token
            for (uint8_t v : data) Send(v);
            Send(0xFF); Send(0xFF);                            // CRC (not checked in SPI mode)
            break;
        }
        case 24:                                               // WRITE_BLOCK
            if (idle_) { Send(0x05); break; }
            if (arg >= blocks_) { Send(0x20); break; }
            write_block_ = arg;
            rx_ = Rx::WriteToken;
            Send(0x00);
            break;
        case 13:                                               // SEND_STATUS
            Send(r1);
            Send(0x00);
            break;
        default:
            Send(uint8_t(r1 | 0x04));                          // illegal command
            break;
    }
}
