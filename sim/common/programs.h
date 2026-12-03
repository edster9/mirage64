// ============================================================================
// Mirage 64 — loading and saving programs (sim/common/programs.h)
// ============================================================================
// What happens to a file you drop on the Mirage 64 (or open from File):
//
//   .bas / .txt   a BASIC listing: TYPED IN over the serial port, after NEW,
//                 exactly as if you pasted it into the terminal (the UART's
//                 flow control paces it). You see it arrive line by line.
//   .prg          a machine-code program in the classic Commodore format: the
//                 first two bytes are the load address (low, high), the rest
//                 goes into memory from there. Then: SYS <address>.
//
// And "Save program": type LIST, catch the listing as it comes back over the
// serial port, and keep it as a .bas file.
// ============================================================================
#pragma once

#include <cstdint>
#include <string>
#include <utility>
#include <vector>

// Turn pasted text into what a terminal sends: line ends become CR; only
// printable ASCII and tabs survive.
std::string PasteToSerial(const char* text);

struct LoadedProgram {
    bool ok = false;
    std::string message;                                // what happened (or why not), for the user
    std::string type_text;                              // bytes to send over serial (a listing)
    std::vector<std::pair<uint16_t, uint8_t>> pokes;    // bytes to put into memory (a .prg)
    uint16_t start = 0;                                 // .prg: where it goes (SYS address)
};

// Decide what a file is and how to load it. `name` is only used for its
// extension and in messages.
LoadedProgram LoadProgramFile(const std::string& name, const std::vector<uint8_t>& bytes);

// Catches a LIST as it comes back from BASIC over the serial port.
class ListingCatcher {
public:
    // The bytes to type to start: LIST + Enter.
    std::string Start();
    bool Active() const { return active_; }
    // Feed what the Mirage 64 sent. Returns true once the listing is complete
    // (BASIC said READY.); then Text() is the program, one line per "\n".
    bool Feed(const std::string& received);
    const std::string& Text() const { return text_; }

private:
    bool active_ = false;
    std::string raw_, text_;
};
