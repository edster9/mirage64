// ============================================================================
// Mirage 64 — Mirage Link, the PC side (sim/common/link_client.h)
// ============================================================================
// Talks to a RUNNING Mirage 64 over its serial port: the lab bench (over TCP,
// see link_server.h) or the real board (a USB-serial adapter). The 6502 side
// (sw/rom/link.s) only knows three packets:
//
//   R  read memory      W  write memory      C  call a routine (A, X, Y -> A, X, Y, P)
//
// Everything here is built from those three: files are opened, listed and
// deleted by calling the kernel's DOS through its jump table (K_OPEN ...),
// exactly as a 6502 program would. Streaming a file uses a stub, a small 6502
// helper written into RAM first (sw/link/put.s, get.s).
//
// The transport is abstract, so the same client drives a TCP socket (m64 and
// the lab bench), a serial device (m64 and the real board) or, in the tests,
// a simulated Machine directly.
// ============================================================================
#pragma once

#include <cstdint>
#include <functional>
#include <string>
#include <vector>

// How bytes get to and from the Mirage 64's serial port.
class LinkTransport {
public:
    virtual ~LinkTransport() = default;
    virtual bool Write(const uint8_t* data, size_t n) = 0;
    // Up to n bytes; waits at most timeout_ms for the first one. Returns how
    // many were read: 0 = nothing came, -1 = the connection is gone.
    virtual int Read(uint8_t* data, size_t n, int timeout_ms) = 0;
    // A BREAK: holds the line at 0 long enough to reset the Mirage 64.
    virtual bool Break() = 0;
};

// Addresses from sw/include/mirage64.inc (the jump table never moves).
namespace mlink {
constexpr uint16_t kLinkBuf = 0x0200, kLinkType = 0x9BFB;
constexpr uint16_t kDosMode = 0x9BFA, kDosArg = 0x9BE5, kDosSize = 0x9BE7;
constexpr uint16_t kOpen = 0xFFDA, kClose = 0xFFD7, kDirOpen = 0xFFC8, kDirNext = 0xFFC5,
                   kChDir = 0xFFC2, kMkDir = 0xFFBF, kDelete = 0xFFBC, kRename = 0xFFB9;
constexpr uint16_t kSysId = 0xD603;          // sysctl's ID register: reads $64
}  // namespace mlink

class LinkClient {
public:
    explicit LinkClient(LinkTransport& t) : t_(t) {}

    // The last error, for the user.
    const std::string& Error() const { return error_; }

    // Is a Mirage 64 listening? (Reads the ID register, a few tries.)
    bool Hello(int tries = 3, int first_ms = 5000);   // (first_ms: how long the first try waits)
    // Reset the Mirage 64 (a BREAK), then wait for it to listen again.
    bool Reset();

    // ---- The three packets (chunked and retried where that is safe) -----------
    bool ReadMem(uint16_t addr, size_t n, std::vector<uint8_t>& out);
    bool WriteMem(uint16_t addr, const std::vector<uint8_t>& data);
    struct Regs { uint8_t a = 0, x = 0, y = 0, p = 0; bool Carry() const { return p & 1; } };
    bool Call(uint16_t addr, uint8_t a, uint8_t x, uint8_t y, Regs* out);

    // ---- Files on the Mirage 64's SD card (through its DOS) ---------------------
    struct Entry { std::string name; uint32_t size = 0; bool dir = false; };
    bool List(const std::string& dir, std::vector<Entry>& out, uint32_t* free_kb);
    // progress(done, total) is called after each piece.
    bool Put(const std::string& path, const std::vector<uint8_t>& data,
             const std::function<void(size_t, size_t)>& progress = nullptr);
    bool Get(const std::string& path, std::vector<uint8_t>& out,
             const std::function<void(size_t)>& progress = nullptr);
    bool ChDir(const std::string& path) { return PathCall(mlink::kChDir, path); }
    bool MkDir(const std::string& path) { return PathCall(mlink::kMkDir, path); }
    bool Delete(const std::string& path) { return PathCall(mlink::kDelete, path); }
    bool Rename(const std::string& path, const std::string& new_name);

    // "Type" a line at the Mirage 64's keyboard (a CR is added): e.g. RUN"GAME".
    bool Type(const std::string& line);

    // The DOS's error messages (sw/include/mirage64.inc).
    static std::string DosError(uint8_t code);

    // Statistics.
    uint64_t packets = 0, retries = 0;

private:
    // One packet and its answer. `raw_out` is sent right after the packet (a
    // stub reads it); `raw_in_n` raw bytes are read before the answer (a stub
    // sent them). Returns false on a timeout or a bad answer.
    bool Transact(char cmd, uint16_t addr, const std::vector<uint8_t>& data, std::vector<uint8_t>* answer,
                  uint8_t* status, const std::vector<uint8_t>* raw_out = nullptr,
                  std::vector<uint8_t>* raw_in = nullptr, size_t raw_in_n = 0, int timeout_ms = 3000);
    bool ReadExact(uint8_t* p, size_t n, int timeout_ms);
    bool SetPath(uint16_t at, const std::string& path);
    bool NotBusy();
    bool DosCall(uint16_t routine, uint8_t y, Regs* r);       // A/X = LINK_BUF
    bool PathCall(uint16_t routine, const std::string& path);
    bool Fail(const std::string& message) { error_ = message; return false; }

    LinkTransport& t_;
    std::string error_;
};
