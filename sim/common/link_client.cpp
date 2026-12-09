// ============================================================================
// Mirage 64 — Mirage Link, the PC side (sim/common/link_client.cpp)
// ============================================================================
#include "link_client.h"

#include "link_stubs.h"     // build/gen: sw/link/put.s + get.s, assembled (put_bin[], get_bin[])

namespace {
constexpr uint8_t kSoh = 0x01, kDle = 0x10;
constexpr size_t kPiece = 200;      // bytes per packet: well under the UART's 256-byte FIFO
}

static std::vector<uint8_t> Bytes(const unsigned char* p, unsigned n) { return std::vector<uint8_t>(p, p + n); }

std::string LinkClient::DosError(uint8_t code) {
    static const char* const kMessages[] = {"OK", "NO CARD", "CARD ERROR", "NOT FAT32", "FILE NOT FOUND",
                                            "DISK FULL", "FILE EXISTS", "BAD FILE NAME", "DIRECTORY",
                                            "DIRECTORY NOT EMPTY", "FILE NOT OPEN", "NO ROOM"};
    if (code < sizeof(kMessages) / sizeof(kMessages[0])) return kMessages[code];
    return "DOS ERROR " + std::to_string(code);
}

bool LinkClient::ReadExact(uint8_t* p, size_t n, int timeout_ms) {
    size_t got = 0;
    while (got < n) {
        const int r = t_.Read(p + got, n - got, timeout_ms);
        if (r <= 0) return false;
        got += size_t(r);
    }
    return true;
}

// One packet out, its answer back:
//   out:  SOH cmd addr-lo addr-hi len data[len] sum     (sum: cmd .. data)
//   back: SOH status len data[len] sum                  (sum: status .. data)
bool LinkClient::Transact(char cmd, uint16_t addr, const std::vector<uint8_t>& data, std::vector<uint8_t>* answer,
                          uint8_t* status, const std::vector<uint8_t>* raw_out, std::vector<uint8_t>* raw_in,
                          size_t raw_in_n, int timeout_ms) {
    std::vector<uint8_t> body = {uint8_t(cmd), uint8_t(addr), uint8_t(addr >> 8), uint8_t(data.size())};
    body.insert(body.end(), data.begin(), data.end());
    uint8_t sum = 0;
    for (uint8_t v : body) sum = uint8_t(sum + v);
    body.push_back(sum);
    if (raw_out) body.insert(body.end(), raw_out->begin(), raw_out->end());
    // Byte stuffing: no $03 on the wire (the UART would take it for Ctrl-C), so
    // $03 and DLE go as DLE, byte XOR $20 (see sw/rom/link.s).
    std::vector<uint8_t> pkt = {kSoh};
    for (uint8_t v : body) {
        if (v == 0x03 || v == kDle) {
            pkt.push_back(kDle);
            pkt.push_back(uint8_t(v ^ 0x20));
        } else {
            pkt.push_back(v);
        }
    }
    ++packets;
    if (!t_.Write(pkt.data(), pkt.size())) return Fail("the connection to the Mirage 64 is gone");

    if (raw_in_n) {
        raw_in->resize(raw_in_n);
        if (!ReadExact(raw_in->data(), raw_in_n, timeout_ms)) return Fail("no answer from the Mirage 64");
    }
    // The answer. Anything before its SOH is the Mirage 64's own output (an echo, READY.): skip it.
    uint8_t b = 0;
    for (int skipped = 0;; ++skipped) {
        if (!ReadExact(&b, 1, timeout_ms)) return Fail("no answer from the Mirage 64");
        if (b == kSoh) break;
        if (skipped > 100000) return Fail("no answer from the Mirage 64 (only other output)");
    }
    uint8_t head[2];
    if (!ReadExact(head, 2, timeout_ms)) return Fail("the answer stopped halfway");
    std::vector<uint8_t> reply(head[1]);
    uint8_t their_sum = 0;
    if (!ReadExact(reply.data(), reply.size(), timeout_ms) || !ReadExact(&their_sum, 1, timeout_ms))
        return Fail("the answer stopped halfway");
    uint8_t s = uint8_t(head[0] + head[1]);
    for (uint8_t v : reply) s = uint8_t(s + v);
    if (s != their_sum) return Fail("the answer's checksum is wrong");
    *status = head[0];
    if (answer) *answer = std::move(reply);
    return true;
}

// After a failed packet: let the 6502 give up on it (it waits ~0.3 s for the
// rest of a packet) and throw away whatever arrives meanwhile.
static void Drain(LinkTransport& t) {
    uint8_t junk[256];
    while (t.Read(junk, sizeof junk, 500) > 0) {
    }
}

bool LinkClient::ReadMem(uint16_t addr, size_t n, std::vector<uint8_t>& out) {
    out.clear();
    while (n > 0) {
        const uint8_t piece = uint8_t(n < kPiece ? n : kPiece);
        std::vector<uint8_t> answer;
        uint8_t status = 0;
        bool ok = false;
        for (int attempt = 0; attempt < 3 && !ok; ++attempt) {
            if (attempt) { ++retries; Drain(t_); }
            error_.clear();
            ok = Transact('R', addr, {piece}, &answer, &status) && status == 0 && answer.size() == piece;
            if (!ok && error_.empty()) error_ = "the Mirage 64 didn't understand (status " + std::to_string(status) + ")";
        }
        if (!ok) return false;
        out.insert(out.end(), answer.begin(), answer.end());
        addr = uint16_t(addr + piece);
        n -= piece;
    }
    return true;
}

bool LinkClient::WriteMem(uint16_t addr, const std::vector<uint8_t>& data) {
    for (size_t at = 0; at < data.size(); at += kPiece) {
        const size_t piece = data.size() - at < kPiece ? data.size() - at : kPiece;
        const std::vector<uint8_t> chunk(data.begin() + long(at), data.begin() + long(at + piece));
        uint8_t status = 0;
        bool ok = false;
        for (int attempt = 0; attempt < 3 && !ok; ++attempt) {    // (writing twice does no harm)
            if (attempt) { ++retries; Drain(t_); }
            error_.clear();
            ok = Transact('W', uint16_t(addr + at), chunk, nullptr, &status) && status == 0;
            if (!ok && error_.empty()) error_ = "the write arrived damaged (status " + std::to_string(status) + ")";
        }
        if (!ok) return false;
    }
    return true;
}

bool LinkClient::Call(uint16_t addr, uint8_t a, uint8_t x, uint8_t y, Regs* out) {
    std::vector<uint8_t> answer;
    uint8_t status = 0;
    for (int attempt = 0; attempt < 3; ++attempt) {
        if (attempt) { ++retries; Drain(t_); }
        // A call is NOT repeated after a timeout: it may have run already.
        if (!Transact('C', addr, {a, x, y}, &answer, &status)) return false;
        if (status == 0 && answer.size() == 4) {
            if (out) *out = Regs{answer[0], answer[1], answer[2], answer[3]};
            return true;
        }
        if (status != 1) break;          // 1 = the packet arrived damaged: it wasn't called
    }
    return Fail("the call didn't go through (status " + std::to_string(status) + ")");
}

bool LinkClient::Hello(int tries, int first_ms) {
    for (int i = 0; i < tries; ++i) {
        if (i) { ++retries; Drain(t_); }
        std::vector<uint8_t> answer;
        uint8_t status = 0;
        if (Transact('R', mlink::kSysId, {1}, &answer, &status, nullptr, nullptr, 0, i == 0 ? first_ms : 2000) &&
            status == 0 && answer.size() == 1) {
            if (answer[0] == 0x64) { error_.clear(); return true; }
            return Fail("that isn't a Mirage 64 (ID $" + std::to_string(answer[0]) + ")");
        }
    }
    return Fail("the Mirage 64 isn't listening. It answers whenever it waits for input (READY., INPUT, GET);"
                " if a program is running, `m64 reset` first");
}

bool LinkClient::Reset() {
    if (!t_.Break()) return Fail("couldn't send a BREAK");
    // The hello goes out at once: arriving in the ~60 ms after reset, it also
    // stops a BOOT.PRG from starting (sw/rom/main.s).
    return Hello(3);
}

bool LinkClient::SetPath(uint16_t at, const std::string& path) {
    if (path.size() > 47) return Fail("path too long (47 characters at most)");
    std::vector<uint8_t> bytes(path.begin(), path.end());
    bytes.push_back(0);
    return WriteMem(at, bytes);
}

bool LinkClient::NotBusy() {
    std::vector<uint8_t> mode;
    if (!ReadMem(mlink::kDosMode, 1, mode)) return false;
    if (mode[0] != 0) return Fail("the Mirage 64 is using the SD card (a program has a file open)");
    return true;
}

bool LinkClient::DosCall(uint16_t routine, uint8_t y, Regs* r) {
    if (!Call(routine, uint8_t(mlink::kLinkBuf), uint8_t(mlink::kLinkBuf >> 8), y, r)) return false;
    if (r->Carry()) return Fail(DosError(r->a));
    return true;
}

bool LinkClient::PathCall(uint16_t routine, const std::string& path) {
    Regs r;
    return NotBusy() && SetPath(mlink::kLinkBuf, path) && DosCall(routine, 0, &r);
}

bool LinkClient::Rename(const std::string& path, const std::string& new_name) {
    Regs r;
    const uint16_t second = mlink::kLinkBuf + 64;
    return NotBusy() && SetPath(mlink::kLinkBuf, path) && SetPath(second, new_name) &&
           WriteMem(mlink::kDosArg, {uint8_t(second), uint8_t(second >> 8)}) && DosCall(mlink::kRename, 0, &r);
}

bool LinkClient::List(const std::string& dir, std::vector<Entry>& out, uint32_t* free_kb) {
    out.clear();
    Regs r;
    if (!NotBusy() || !SetPath(mlink::kLinkBuf, dir) || !DosCall(mlink::kDirOpen, 0, &r)) return false;
    for (;;) {
        if (!Call(mlink::kDirNext, 0, 0, 0, &r)) return false;
        std::vector<uint8_t> m;
        if (r.Carry()) {                                  // the end (A = 0) or an error
            if (r.a != 0) return Fail(DosError(r.a));
            if (!ReadMem(mlink::kDosSize, 4, m)) return false;
            if (free_kb) *free_kb = uint32_t(m[0] | m[1] << 8 | m[2] << 16 | uint32_t(m[3]) << 24);
            return true;
        }
        // DOS_SIZE (4), DOS_ATTR (1), DOS_NAME (13) lie next to each other.
        if (!ReadMem(mlink::kDosSize, 18, m)) return false;
        Entry e;
        e.size = uint32_t(m[0] | m[1] << 8 | m[2] << 16 | uint32_t(m[3]) << 24);
        e.dir = m[4] & 0x10;
        for (int i = 5; i < 18 && m[size_t(i)]; ++i) e.name += char(m[size_t(i)]);
        out.push_back(e);
        if (out.size() > 65536) return Fail("the listing never ends");
    }
}

bool LinkClient::Put(const std::string& path, const std::vector<uint8_t>& data,
                     const std::function<void(size_t, size_t)>& progress) {
    Regs r;
    if (!NotBusy() || !SetPath(mlink::kLinkBuf, path) || !DosCall(mlink::kOpen, 1, &r)) return false;
    // The path has been taken: LINK_BUF now gets the stub.
    bool ok = WriteMem(mlink::kLinkBuf, Bytes(put_bin, put_bin_len));
    for (size_t at = 0; ok && at < data.size(); at += kPiece) {
        const size_t n = data.size() - at < kPiece ? data.size() - at : kPiece;
        const std::vector<uint8_t> piece(data.begin() + long(at), data.begin() + long(at + n));
        uint8_t sum = 0;
        for (uint8_t v : piece) sum = uint8_t(sum + v);
        std::vector<uint8_t> answer;
        uint8_t status = 0;
        ok = Transact('C', mlink::kLinkBuf, {0, uint8_t(n), 0}, &answer, &status, &piece);
        if (ok && (status != 0 || answer.size() != 4)) ok = Fail("the stub wasn't called (status " + std::to_string(status) + ")");
        if (ok && (answer[3] & 1))
            ok = Fail(answer[0] == 0xFF ? std::string("the data stopped arriving") : DosError(answer[0]));
        if (ok && (answer[1] != n || answer[2] != sum)) ok = Fail("the data arrived damaged");
        if (ok && progress) progress(at + n, data.size());
    }
    if (!ok) {                                            // don't leave half a file
        const std::string why = error_;
        Drain(t_);
        Call(mlink::kClose, 0, 0, 0, &r);
        PathCall(mlink::kDelete, path);
        error_ = why + " (nothing was saved)";
        return false;
    }
    return DosCall(mlink::kClose, 0, &r);
}

bool LinkClient::Get(const std::string& path, std::vector<uint8_t>& out, const std::function<void(size_t)>& progress) {
    out.clear();
    Regs r;
    if (!NotBusy() || !SetPath(mlink::kLinkBuf, path) || !DosCall(mlink::kOpen, 0, &r)) return false;
    bool ok = WriteMem(mlink::kLinkBuf, Bytes(get_bin, get_bin_len));
    for (bool more = true; ok && more;) {
        std::vector<uint8_t> raw, answer;
        uint8_t status = 0;
        ok = Transact('C', mlink::kLinkBuf, {0, uint8_t(kPiece), 0}, &answer, &status, nullptr, &raw, kPiece);
        if (ok && (status != 0 || answer.size() != 4)) ok = Fail("the stub wasn't called (status " + std::to_string(status) + ")");
        if (!ok) break;
        const uint8_t a = answer[0], got = answer[1], sum = answer[2];
        if ((answer[3] & 1) && a != 0) { ok = Fail(DosError(a)); break; }
        uint8_t s = 0;
        for (size_t i = 0; i < got; ++i) s = uint8_t(s + raw[i]);
        if (s != sum) { ok = Fail("the data arrived damaged"); break; }
        out.insert(out.end(), raw.begin(), raw.begin() + got);
        more = got == kPiece;
        if (progress) progress(out.size());
    }
    if (!ok) {
        const std::string why = error_;
        Drain(t_);
        Call(mlink::kClose, 0, 0, 0, &r);
        error_ = why;
        return false;
    }
    return DosCall(mlink::kClose, 0, &r);
}

bool LinkClient::Type(const std::string& line) {
    if (line.size() > 126) return Fail("line too long (126 characters at most)");
    std::vector<uint8_t> bytes(line.begin(), line.end());
    bytes.push_back('\r');
    // The line first, then LINK_TYPE: the kernel starts "typing" it at its next K_CHKIN.
    return WriteMem(mlink::kLinkBuf, bytes) && WriteMem(mlink::kLinkType, {0x80});
}
