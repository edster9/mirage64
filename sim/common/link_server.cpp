// ============================================================================
// Mirage 64 — the lab bench's serial port on the network (sim/common/link_server.cpp)
// ============================================================================
#include "link_server.h"

#include "serial_port.h"

#if defined(__EMSCRIPTEN__)
// ---- The browser: no listening sockets ---------------------------------------
LinkServer::~LinkServer() = default;
bool LinkServer::Listen(int, std::string* error) {
    if (error) *error = "not in the browser";
    return false;
}
void LinkServer::Poll(SerialPort&, uint32_t) {}
bool LinkServer::Deliver(const std::string&) { return false; }
std::string LinkServer::Status() const { return "Mirage Link: not in the browser"; }
void LinkServer::Drop() {}

#else

#ifdef _WIN32
#include <winsock2.h>
#include <ws2tcpip.h>
using Sock = SOCKET;
static void CloseSocket(intptr_t s) { closesocket(SOCKET(s)); }
static bool WouldBlock() { return WSAGetLastError() == WSAEWOULDBLOCK; }
static void NonBlocking(intptr_t s) {
    u_long on = 1;
    ioctlsocket(SOCKET(s), FIONBIO, &on);
}
static bool StartSockets() {
    static bool started = [] {
        WSADATA w;
        return WSAStartup(MAKEWORD(2, 2), &w) == 0;
    }();
    return started;
}
#else
#include <arpa/inet.h>
#include <cerrno>
#include <fcntl.h>
#include <netinet/in.h>
#include <netinet/tcp.h>
#include <sys/socket.h>
#include <unistd.h>
using Sock = int;
static void CloseSocket(intptr_t s) { close(int(s)); }
static bool WouldBlock() { return errno == EAGAIN || errno == EWOULDBLOCK; }
static void NonBlocking(intptr_t s) { fcntl(int(s), F_SETFL, fcntl(int(s), F_GETFL) | O_NONBLOCK); }
static bool StartSockets() { return true; }
#endif

namespace {
#ifdef MSG_NOSIGNAL
constexpr int kSendFlags = MSG_NOSIGNAL;     // Linux: no SIGPIPE (it would end the lab bench) if m64 hung up
#else
constexpr int kSendFlags = 0;
#endif
constexpr uint8_t kIac = 255, kBrk = 243, kSb = 250, kSe = 240, kWill = 251;
}

LinkServer::~LinkServer() {
    Drop();
    if (listen_ != kNone) CloseSocket(listen_);
}

bool LinkServer::Listen(int port, std::string* error) {
    if (!StartSockets()) {
        if (error) *error = "no network support";
        return false;
    }
    const intptr_t s = intptr_t(socket(AF_INET, SOCK_STREAM, IPPROTO_TCP));
    if (s < 0) {
        if (error) *error = "can't make a socket";
        return false;
    }
    int one = 1;
    setsockopt(Sock(s), SOL_SOCKET, SO_REUSEADDR, reinterpret_cast<const char*>(&one), sizeof one);
    sockaddr_in a{};
    a.sin_family = AF_INET;
    a.sin_port = htons(uint16_t(port));
    a.sin_addr.s_addr = htonl(INADDR_LOOPBACK);          // this computer only
    if (bind(Sock(s), reinterpret_cast<sockaddr*>(&a), sizeof a) != 0 ||
        listen(Sock(s), 1) != 0) {
        CloseSocket(s);
        error_ = "port " + std::to_string(port) + " is in use (another lab bench?)";
        if (error) *error = error_;
        return false;
    }
    NonBlocking(s);
    listen_ = s;
    port_ = port;
    return true;
}

void LinkServer::Drop() {
    if (client_ != kNone) CloseSocket(client_);
    client_ = kNone;
}

void LinkServer::Poll(SerialPort& port, uint32_t break_clocks) {
    if (listen_ == kNone) return;
    // The connected program first: has it sent something, or hung up? (So the
    // program that just finished doesn't make the next one look like a second user.)
    if (client_ != kNone) Receive(port, break_clocks);
    // A new connection? One at a time, like a real serial port.
    const intptr_t c = intptr_t(accept(Sock(listen_), nullptr, nullptr));
    if (c >= 0) {                                         // (Windows: INVALID_SOCKET is -1 here too)
        if (client_ != kNone) {
            static const char kBusy[] = "Mirage Link: the serial port is in use by another program\r\n";
            send(Sock(c), kBusy, int(sizeof kBusy - 1), kSendFlags);
            CloseSocket(c);
        } else {
            client_ = c;
            NonBlocking(c);
            int one = 1;                                  // small packets go out at once
            setsockopt(Sock(c), IPPROTO_TCP, TCP_NODELAY, reinterpret_cast<const char*>(&one), sizeof one);
            iac_ = 0;
            ++connections;
            Receive(port, break_clocks);
        }
    }
}

void LinkServer::Receive(SerialPort& port, uint32_t break_clocks) {
    char buf[4096];
    for (;;) {
        const int n = int(recv(Sock(client_), buf, sizeof buf, 0));
        if (n == 0 || (n < 0 && !WouldBlock())) { Drop(); return; }   // the other end hung up
        if (n < 0) return;                                             // nothing more for now
        std::string bytes;
        for (int i = 0; i < n; ++i) {
            const uint8_t b = uint8_t(buf[i]);
            switch (iac_) {
                case 0:                                   // data
                    if (b == kIac) iac_ = 1;
                    else bytes += char(b);
                    break;
                case 1:                                   // after IAC
                    iac_ = 0;
                    if (b == kIac) bytes += char(b);
                    else if (b == kBrk) {
                        port.Send(bytes);                 // (what came before goes first)
                        bytes.clear();
                        port.SendBreak(break_clocks);
                    } else if (b == kSb) iac_ = 3;
                    else if (b >= kWill) iac_ = 2;
                    break;
                case 2: iac_ = 0; break;                  // WILL/WONT/DO/DONT's option: ignored
                case 3: if (b == kIac) iac_ = 4; break;   // subnegotiation: skipped up to IAC SE
                case 4: iac_ = b == kSe ? 0 : 3; break;
            }
        }
        port.Send(bytes);
    }
}

bool LinkServer::Deliver(const std::string& bytes) {
    if (client_ == kNone) return false;
    std::string out;
    out.reserve(bytes.size());
    for (char ch : bytes) {
        out += ch;
        if (uint8_t(ch) == kIac) out += ch;               // a real 255: IAC IAC
    }
    size_t at = 0;
    while (at < out.size()) {
        const int n = int(send(Sock(client_), out.data() + at, int(out.size() - at), kSendFlags));
        if (n > 0) { at += size_t(n); continue; }
        if (n < 0 && WouldBlock()) continue;              // (a full socket buffer: rare, brief)
        Drop();
        break;
    }
    return true;
}

std::string LinkServer::Status() const {
    if (listen_ == kNone) return error_.empty() ? "Mirage Link: off" : "Mirage Link: off, " + error_;
    if (client_ != kNone) return "Mirage Link: m64 is using the serial port (localhost:" + std::to_string(port_) + ")";
    return "Mirage Link: localhost:" + std::to_string(port_);
}

#endif
