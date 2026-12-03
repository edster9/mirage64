// ============================================================================
// Mirage 64 — the lab bench's serial port on the network (sim/common/link_server.h)
// ============================================================================
// On a real PC, the Mirage 64's USB-serial adapter shows up as a serial port
// (/dev/ttyUSB0, COM3) that ONE program at a time can open: a terminal, or
// m64. The lab bench's virtual adapter is offered the same way, as a TCP port
// on this computer only (127.0.0.1:6464 by default):
//
//     m64 ──TCP──▶ LinkServer ──▶ SerialPort (the virtual adapter) ──▶ uart_rx pin
//     m64 ◀──TCP── LinkServer ◀── SerialPort ◀── uart_tx pin
//
// While m64 is connected, what the Mirage 64 sends goes to m64 only (the
// Serial terminal panel says so), exactly like a real port in use.
//
// The byte stream follows the telnet convention used by serial-over-network
// servers (RFC 854, as ser2net does): byte 255 is IAC ("interpret as command").
//   IAC IAC  = a real 255 byte (both directions)
//   IAC BRK  = send a BREAK (243): resets the Mirage 64 (rtl/glue/reset_ctl.v)
// Other telnet commands are ignored, so `telnet localhost 6464` works as a terminal.
//
// Not in the browser: a web page can't open a listening socket.
// ============================================================================
#pragma once

#include <cstdint>
#include <string>

class SerialPort;

class LinkServer {
public:
    static constexpr int kDefaultPort = 6464;

    LinkServer() = default;
    ~LinkServer();
    LinkServer(const LinkServer&) = delete;
    LinkServer& operator=(const LinkServer&) = delete;

    // Start listening on 127.0.0.1:port. False (and why) if that isn't possible.
    bool Listen(int port, std::string* error);
    // Between batches of clocks: take a new connection, pass what it sent to the
    // adapter (a BREAK is held for `break_clocks` master clocks).
    void Poll(SerialPort& port, uint32_t break_clocks);
    // What the Mirage 64 sent. True if it went to the connected client; false if
    // nobody is connected (then it belongs to the terminal).
    bool Deliver(const std::string& bytes);

    bool Listening() const { return listen_ != kNone; }
    bool Connected() const { return client_ != kNone; }
    int Port() const { return port_; }
    std::string Status() const;
    uint64_t connections = 0;

private:
    static constexpr intptr_t kNone = -1;
    void Drop();
    void Receive(SerialPort& port, uint32_t break_clocks);   // what the connected program sent
    intptr_t listen_ = kNone, client_ = kNone;   // sockets (an int on Linux, a SOCKET on Windows)
    int port_ = 0;
    int iac_ = 0;                                // telnet parser state
    std::string error_;
};
