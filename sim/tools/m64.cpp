// ============================================================================
// Mirage 64 — m64, the PC-side tool (sim/tools/m64.cpp)
// ============================================================================
// Two halves:
//
// 1. Mirage Link (Phase 8b): talk to a RUNNING Mirage 64 over its serial port.
//    The lab bench offers its virtual one at localhost:6464 (the default); a
//    real board is a serial device (--tty /dev/ttyUSB0).
//
//   m64 ls    [DIR]                 list a directory on its SD card
//   m64 put   FILE [PATH]           copy a PC file onto the card (PATH: a name, or a DIR/)
//   m64 get   PATH [FILE]           copy a file off the card
//   m64 rm    PATH                  a file or an empty directory
//   m64 mkdir PATH  |  ren PATH NEWNAME  |  cd PATH
//   m64 run   FILE | PATH           reset, (put the PC file,) RUN it   (--no-reset: just RUN)
//   m64 type  TEXT ...              type a line at its keyboard (+ Enter)
//   m64 reset                       a BREAK on the line: it starts again (BOOT.PRG doesn't run)
//   m64 peek  ADDR [N]   |  poke ADDR BYTE ...  |  sys ADDR [A X Y]     (numbers in hex)
//   m64 hello                       is a Mirage 64 listening?
//
//   --port HOST:PORT   the lab bench (default localhost:6464, or $M64_PORT)
//   --tty DEVICE       a real board's USB-serial adapter (or $M64_TTY); --rtscts for flow control
//
// 2. SD card IMAGES (the lab bench's card, or a real card copied to a file):
//
//   m64 img new   CARD.img [MB [KB]]     a new, empty FAT32 card (default 64 MB; KB = cluster size)
//   m64 img ls    CARD.img [DIR]         list a directory
//   m64 img put   CARD.img FILE [PATH]   copy a PC file onto the card
//   m64 img get   CARD.img PATH [FILE]   copy a file off the card
//   m64 img mkdir CARD.img PATH
//   m64 img rm    CARD.img PATH          a file or an empty directory
//   m64 img ren   CARD.img PATH NEWNAME
//   m64 img check CARD.img               a consistency check (like fsck)
//
// Names on the card are 8.3 (PACMAN.PRG): FAT32's short names.
// ============================================================================
#include <cctype>
#include <chrono>
#include <cstdio>
#include <cstdlib>
#include <fstream>
#include <iterator>
#include <string>
#include <vector>

#include "fat32.h"
#include "link_client.h"

#ifndef _WIN32
#include <fcntl.h>
#include <netdb.h>
#include <netinet/in.h>
#include <netinet/tcp.h>
#include <poll.h>
#include <sys/socket.h>
#include <termios.h>
#include <unistd.h>
#endif

static int Usage() {
    std::fprintf(stderr,
                 "usage: m64 [--port HOST:PORT | --tty DEVICE [--rtscts]] COMMAND\n"
                 "  Mirage Link, to a running Mirage 64 (default: the lab bench, localhost:6464):\n"
                 "       m64 ls    [DIR]\n"
                 "       m64 put   FILE [PATH]          (PATH: a name, or a directory ending in /)\n"
                 "       m64 get   PATH [FILE]\n"
                 "       m64 rm    PATH\n"
                 "       m64 mkdir PATH\n"
                 "       m64 ren   PATH NEWNAME\n"
                 "       m64 cd    PATH\n"
                 "       m64 run   FILE|PATH [--no-reset]\n"
                 "       m64 type  TEXT...\n"
                 "       m64 reset\n"
                 "       m64 peek  ADDR [N]             (hex)\n"
                 "       m64 poke  ADDR BYTE...\n"
                 "       m64 sys   ADDR [A [X [Y]]]\n"
                 "       m64 hello\n"
                 "  SD card images:\n"
                 "       m64 img new   CARD.img [MB [CLUSTER_KB]]\n"
                 "       m64 img ls    CARD.img [DIR]\n"
                 "       m64 img put   CARD.img FILE [PATH]\n"
                 "       m64 img get   CARD.img PATH [FILE]\n"
                 "       m64 img mkdir CARD.img PATH\n"
                 "       m64 img rm    CARD.img PATH\n"
                 "       m64 img ren   CARD.img PATH NEWNAME\n"
                 "       m64 img check CARD.img\n");
    return 2;
}

static std::string BaseName(const std::string& p) {
    const size_t s = p.find_last_of("/\\");
    return s == std::string::npos ? p : p.substr(s + 1);
}

static bool ReadPcFile(const std::string& path, std::vector<uint8_t>& data) {
    std::ifstream in(path, std::ios::binary);
    if (!in) return false;
    data.assign(std::istreambuf_iterator<char>(in), std::istreambuf_iterator<char>());
    return true;
}

static bool WritePcFile(const std::string& path, const std::vector<uint8_t>& data) {
    std::ofstream f(path, std::ios::binary);
    f.write(reinterpret_cast<const char*>(data.data()), std::streamsize(data.size()));
    return bool(f);
}

// ============================================================================
// SD card images
// ============================================================================
static int ImgMain(int argc, char** argv) {
    if (argc < 4) return Usage();
    const std::string cmd = argv[2], image = argv[3];
    const std::string a = argc > 4 ? argv[4] : "", b = argc > 5 ? argv[5] : "";

    if (cmd == "new") {
        std::string err;
        const int mb = a.empty() ? 64 : std::stoi(a);
        if (!CreateCardImage(image, mb, &err, b.empty() ? 0 : std::stoi(b))) { std::fprintf(stderr, "m64: %s\n", err.c_str()); return 1; }
        std::printf("%s: a new %d MB FAT32 card\n", image.c_str(), mb < 40 ? 40 : mb);
        return 0;
    }

    FileDevice dev;
    if (!dev.Open(image)) { std::fprintf(stderr, "m64: can't open %s\n", image.c_str()); return 1; }
    Fat32 fs(dev);
    if (!fs.Mount()) { std::fprintf(stderr, "m64: %s: %s\n", image.c_str(), fs.Error().c_str()); return 1; }
    auto fail = [&]() { std::fprintf(stderr, "m64: %s\n", fs.Error().c_str()); return 1; };

    if (cmd == "ls") {
        std::vector<Fat32::Entry> list;
        if (!fs.List(a.empty() ? "/" : a, list)) return fail();
        for (const auto& e : list) {
            if (e.dir) std::printf("  %-12s  <DIR>\n", e.name.c_str());
            else std::printf("  %-12s  %8u\n", e.name.c_str(), e.size);
        }
        std::printf("%zu entries, %llu KB free\n", list.size(), (unsigned long long)(fs.FreeBytes() / 1024));
    } else if (cmd == "put" && !a.empty()) {
        std::vector<uint8_t> data;
        if (!ReadPcFile(a, data)) { std::fprintf(stderr, "m64: can't read %s\n", a.c_str()); return 1; }
        std::string dest = b.empty() ? "/" + BaseName(a) : b;
        Fat32::Entry st;
        if (!b.empty() && (b.back() == '/' || (fs.Stat(b, st) && st.dir))) dest = b + "/" + BaseName(a);
        if (!fs.WriteFile(dest, data)) return fail();
        std::printf("%s -> %s (%zu bytes)\n", a.c_str(), dest.c_str(), data.size());
    } else if (cmd == "get" && !a.empty()) {
        std::vector<uint8_t> data;
        if (!fs.ReadFile(a, data)) return fail();
        const std::string out = b.empty() ? BaseName(a) : b;
        WritePcFile(out, data);
        std::printf("%s -> %s (%zu bytes)\n", a.c_str(), out.c_str(), data.size());
    } else if (cmd == "mkdir" && !a.empty()) {
        if (!fs.MakeDir(a)) return fail();
    } else if (cmd == "rm" && !a.empty()) {
        if (!fs.Remove(a)) return fail();
    } else if (cmd == "ren" && !b.empty()) {
        if (!fs.Rename(a, b)) return fail();
    } else if (cmd == "check") {
        const std::string report = fs.Check();
        if (!report.empty()) { std::printf("%s", report.c_str()); return 1; }
        std::printf("%s: OK (%llu KB free, %u-byte clusters)\n", image.c_str(),
                    (unsigned long long)(fs.FreeBytes() / 1024), fs.ClusterBytes());
    } else {
        return Usage();
    }
    return 0;
}

// ============================================================================
// Mirage Link transports
// ============================================================================
#ifndef _WIN32
// Wait up to timeout_ms for fd to have something to read.
static bool WaitReadable(int fd, int timeout_ms) {
    pollfd p{fd, POLLIN, 0};
    return poll(&p, 1, timeout_ms) > 0;
}

// The lab bench (or anything speaking its telnet-style serial-over-TCP:
// 255 = IAC; IAC IAC = a 255 byte, IAC BRK = send a BREAK). See link_server.h.
class TcpTransport : public LinkTransport {
public:
    ~TcpTransport() override { if (fd_ >= 0) close(fd_); }
    bool Open(const std::string& host, const std::string& port, std::string* err) {
        addrinfo hints{}, *res = nullptr;
        hints.ai_family = AF_UNSPEC;
        hints.ai_socktype = SOCK_STREAM;
        if (getaddrinfo(host.c_str(), port.c_str(), &hints, &res) != 0) { *err = "unknown host " + host; return false; }
        for (addrinfo* r = res; r && fd_ < 0; r = r->ai_next) {
            fd_ = socket(r->ai_family, r->ai_socktype, r->ai_protocol);
            if (fd_ >= 0 && connect(fd_, r->ai_addr, r->ai_addrlen) != 0) { close(fd_); fd_ = -1; }
        }
        freeaddrinfo(res);
        if (fd_ < 0) {
            *err = "nothing at " + host + ":" + port + " (is the lab bench running? `make run`, or `mirage64 --serve`)";
            return false;
        }
        int one = 1;
        setsockopt(fd_, IPPROTO_TCP, TCP_NODELAY, &one, sizeof one);
        return true;
    }
    bool Write(const uint8_t* p, size_t n) override {
        std::string out;
        for (size_t i = 0; i < n; ++i) {
            out += char(p[i]);
            if (p[i] == 255) out += char(255);
        }
        return SendAll(out);
    }
    int Read(uint8_t* p, size_t n, int timeout_ms) override {
        const auto deadline = std::chrono::steady_clock::now() + std::chrono::milliseconds(timeout_ms);
        while (in_.empty()) {
            const auto left = std::chrono::duration_cast<std::chrono::milliseconds>(deadline - std::chrono::steady_clock::now()).count();
            if (left <= 0 || !WaitReadable(fd_, int(left))) return 0;
            char buf[4096];
            const ssize_t got = recv(fd_, buf, sizeof buf, 0);
            if (got <= 0) return -1;
            for (ssize_t i = 0; i < got; ++i) {
                const uint8_t b = uint8_t(buf[i]);
                if (iac_ == 0) { if (b == 255) iac_ = 1; else in_ += char(b); }
                else { if (b == 255) in_ += char(b); iac_ = 0; }
            }
        }
        const size_t k = n < in_.size() ? n : in_.size();
        in_.copy(reinterpret_cast<char*>(p), k);
        in_.erase(0, k);
        return int(k);
    }
    bool Break() override { return SendAll(std::string("\xFF\xF3", 2)); }   // IAC BRK

private:
    bool SendAll(const std::string& s) {
        for (size_t at = 0; at < s.size();) {
            const ssize_t n = send(fd_, s.data() + at, s.size() - at, MSG_NOSIGNAL);
            if (n <= 0) return false;
            at += size_t(n);
        }
        return true;
    }
    int fd_ = -1, iac_ = 0;
    std::string in_;
};

// A real board: its USB-serial adapter, 115200 baud 8N1.
class TtyTransport : public LinkTransport {
public:
    ~TtyTransport() override { if (fd_ >= 0) close(fd_); }
    bool Open(const std::string& dev, bool rtscts, std::string* err) {
        fd_ = open(dev.c_str(), O_RDWR | O_NOCTTY | O_NONBLOCK);
        if (fd_ < 0) {
            *err = "can't open " + dev + " (in WSL: attach the adapter with usbipd first; and are you in the dialout group?)";
            return false;
        }
        fcntl(fd_, F_SETFL, 0);                                      // blocking again (reads use poll)
        termios t{};
        tcgetattr(fd_, &t);
        cfmakeraw(&t);                                               // bytes as they are: no echo, no line editing
        cfsetispeed(&t, B115200);
        cfsetospeed(&t, B115200);
        t.c_cflag |= CLOCAL | CREAD;
        if (rtscts) t.c_cflag |= CRTSCTS;
        else t.c_cflag &= tcflag_t(~CRTSCTS);
        t.c_cc[VMIN] = 0;
        t.c_cc[VTIME] = 0;
        tcsetattr(fd_, TCSANOW, &t);
        tcflush(fd_, TCIOFLUSH);
        return true;
    }
    bool Write(const uint8_t* p, size_t n) override {
        for (size_t at = 0; at < n;) {
            const ssize_t w = write(fd_, p + at, n - at);
            if (w <= 0) return false;
            at += size_t(w);
        }
        return true;
    }
    int Read(uint8_t* p, size_t n, int timeout_ms) override {
        if (!WaitReadable(fd_, timeout_ms)) return 0;
        const ssize_t r = read(fd_, p, n);
        return r < 0 ? -1 : int(r);
    }
    bool Break() override { return tcsendbreak(fd_, 0) == 0; }      // 0.25-0.5 s of BREAK

private:
    int fd_ = -1;
};
#endif

// ============================================================================
// Mirage Link commands
// ============================================================================
static bool ParseHex(const std::string& s, unsigned long* v) {
    std::string t = s;
    if (!t.empty() && t[0] == '$') t.erase(0, 1);
    else if (t.size() > 2 && t[0] == '0' && (t[1] == 'x' || t[1] == 'X')) t.erase(0, 2);
    if (t.empty()) return false;
    char* end = nullptr;
    *v = std::strtoul(t.c_str(), &end, 16);
    return *end == 0;
}

static std::string Upper(std::string s) {
    for (char& c : s) c = char(std::toupper(uint8_t(c)));
    return s;
}

int main(int argc, char** argv) {
    if (argc >= 2 && std::string(argv[1]) == "img") return ImgMain(argc, argv);

    std::string port = std::getenv("M64_PORT") ? std::getenv("M64_PORT") : "localhost:6464";
    std::string tty = std::getenv("M64_TTY") ? std::getenv("M64_TTY") : "";
    bool rtscts = false, no_reset = false;
    std::vector<std::string> args;
    for (int i = 1; i < argc; ++i) {
        const std::string a = argv[i];
        if (a == "--port" && i + 1 < argc) { port = argv[++i]; tty.clear(); }
        else if (a == "--tty" && i + 1 < argc) tty = argv[++i];
        else if (a == "--rtscts") rtscts = true;
        else if (a == "--no-reset") no_reset = true;
        else if (a == "-h" || a == "--help") return Usage();
        else args.push_back(a);
    }
    if (args.empty()) return Usage();
    const std::string cmd = args[0];
    const std::string a = args.size() > 1 ? args[1] : "", b = args.size() > 2 ? args[2] : "";

#ifdef _WIN32
    std::fprintf(stderr, "m64: Mirage Link isn't in the Windows build yet (use m64 in WSL)\n");
    return 1;
#else
    std::string err;
    TcpTransport tcp;
    TtyTransport serial;
    LinkTransport* t = nullptr;
    if (!tty.empty()) {
        if (!serial.Open(tty, rtscts, &err)) { std::fprintf(stderr, "m64: %s\n", err.c_str()); return 1; }
        t = &serial;
    } else {
        const size_t colon = port.rfind(':');
        const std::string host = colon == std::string::npos ? "localhost" : port.substr(0, colon);
        const std::string num = colon == std::string::npos ? port : port.substr(colon + 1);
        if (!tcp.Open(host, num, &err)) { std::fprintf(stderr, "m64: %s\n", err.c_str()); return 1; }
        t = &tcp;
    }
    LinkClient link(*t);
    auto fail = [&]() {
        std::fprintf(stderr, "m64: %s\n", link.Error().c_str());
        return 1;
    };
    const bool show_progress = isatty(STDERR_FILENO);
    using Clock = std::chrono::steady_clock;
    auto rate = [](size_t bytes, Clock::time_point t0) {
        const double s = std::chrono::duration<double>(Clock::now() - t0).count();
        char buf[64];
        std::snprintf(buf, sizeof buf, "%.1f s, %.1f KB/s", s, s > 0 ? bytes / 1024.0 / s : 0.0);
        return std::string(buf);
    };

    // reset first: it works even when a program is running (and isn't listening).
    if (cmd == "reset" || (cmd == "run" && !no_reset)) {
        if (!link.Reset()) return fail();
        if (cmd == "reset") { std::printf("reset: the Mirage 64 is listening again\n"); return 0; }
    } else if (!link.Hello()) {
        return fail();
    }

    if (cmd == "hello") {
        std::printf("a Mirage 64 is listening (%s)\n", tty.empty() ? port.c_str() : tty.c_str());
    } else if (cmd == "ls") {
        std::vector<LinkClient::Entry> list;
        uint32_t free_kb = 0;
        if (!link.List(a, list, &free_kb)) return fail();
        for (const auto& e : list) {
            if (e.dir) std::printf("  %-12s  <DIR>\n", e.name.c_str());
            else std::printf("  %-12s  %8u\n", e.name.c_str(), e.size);
        }
        std::printf("%zu entries, %u KB free\n", list.size(), free_kb);
    } else if ((cmd == "put" || cmd == "run") && !a.empty()) {
        std::vector<uint8_t> data;
        const bool local = ReadPcFile(a, data);
        std::string dest = a;                                     // (run: a path on the card)
        if (local) {
            dest = b.empty() ? Upper(BaseName(a)) : b.back() == '/' ? b + Upper(BaseName(a)) : b;
            const auto t0 = Clock::now();
            auto progress = [&](size_t done, size_t total) {
                if (show_progress) std::fprintf(stderr, "\r  %zu / %zu bytes", done, total);
            };
            const bool ok = link.Put(dest, data, progress);
            if (show_progress && !data.empty()) std::fprintf(stderr, "\r                                  \r");
            if (!ok) return fail();
            std::printf("%s -> %s (%zu bytes, %s)\n", a.c_str(), dest.c_str(), data.size(), rate(data.size(), t0).c_str());
        } else if (cmd == "put") {
            std::fprintf(stderr, "m64: can't read %s\n", a.c_str());
            return 1;
        }
        if (cmd == "run") {
            if (!link.Type("RUN \"" + dest + "\"")) return fail();
            std::printf("RUN \"%s\"\n", dest.c_str());
        }
    } else if (cmd == "get" && !a.empty()) {
        std::vector<uint8_t> data;
        const auto t0 = Clock::now();
        auto progress = [&](size_t done) {
            if (show_progress) std::fprintf(stderr, "\r  %zu bytes", done);
        };
        const bool ok = link.Get(a, data, progress);
        if (show_progress) std::fprintf(stderr, "\r                    \r");
        if (!ok) return fail();
        const std::string out = b.empty() ? BaseName(a) : b;
        if (!WritePcFile(out, data)) { std::fprintf(stderr, "m64: can't write %s\n", out.c_str()); return 1; }
        std::printf("%s -> %s (%zu bytes, %s)\n", a.c_str(), out.c_str(), data.size(), rate(data.size(), t0).c_str());
    } else if (cmd == "rm" && !a.empty()) {
        if (!link.Delete(a)) return fail();
    } else if (cmd == "mkdir" && !a.empty()) {
        if (!link.MkDir(a)) return fail();
    } else if (cmd == "cd" && !a.empty()) {
        if (!link.ChDir(a)) return fail();
    } else if (cmd == "ren" && !b.empty()) {
        if (!link.Rename(a, b)) return fail();
    } else if (cmd == "type" && !a.empty()) {
        std::string line;
        for (size_t i = 1; i < args.size(); ++i) line += (i > 1 ? " " : "") + args[i];
        if (!link.Type(line)) return fail();
    } else if (cmd == "peek" && !a.empty()) {
        unsigned long addr = 0, n = 16;
        if (!ParseHex(a, &addr) || (!b.empty() && !ParseHex(b, &n)) || addr > 0xFFFF) return Usage();
        std::vector<uint8_t> mem;
        if (!link.ReadMem(uint16_t(addr), n, mem)) return fail();
        for (size_t i = 0; i < mem.size(); i += 16) {
            std::printf("%04lX:", (addr + i) & 0xFFFF);
            std::string text;
            for (size_t j = i; j < i + 16 && j < mem.size(); ++j) {
                std::printf(" %02X", mem[j]);
                text += mem[j] >= 32 && mem[j] < 127 ? char(mem[j]) : '.';
            }
            std::printf("%*s  %s\n", int(3 * (16 - text.size())), "", text.c_str());
        }
    } else if (cmd == "poke" && args.size() >= 3) {
        unsigned long addr = 0;
        std::vector<uint8_t> bytes;
        if (!ParseHex(a, &addr) || addr > 0xFFFF) return Usage();
        for (size_t i = 2; i < args.size(); ++i) {
            unsigned long v = 0;
            if (!ParseHex(args[i], &v) || v > 255) return Usage();
            bytes.push_back(uint8_t(v));
        }
        if (!link.WriteMem(uint16_t(addr), bytes)) return fail();
    } else if (cmd == "sys" && !a.empty()) {
        unsigned long addr = 0, r[3] = {0, 0, 0};
        if (!ParseHex(a, &addr) || addr > 0xFFFF) return Usage();
        for (size_t i = 2; i < args.size() && i < 5; ++i)
            if (!ParseHex(args[i], &r[i - 2]) || r[i - 2] > 255) return Usage();
        LinkClient::Regs out;
        if (!link.Call(uint16_t(addr), uint8_t(r[0]), uint8_t(r[1]), uint8_t(r[2]), &out)) return fail();
        std::printf("A=%02X X=%02X Y=%02X P=%02X (C=%d)\n", out.a, out.x, out.y, out.p, out.p & 1);
    } else {
        return Usage();
    }
    return 0;
#endif
}
