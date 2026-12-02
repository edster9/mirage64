// ============================================================================
// Mirage 64 — serial terminal panel (sim/common/terminal.h)
// ============================================================================
// A "dumb terminal", like the screen + keyboard you'd plug into a computer's
// serial port in 1978 (or PuTTY / minicom today):
//
//   - bytes FROM the computer are drawn as characters (with a few control
//     codes: CR = back to column 0, LF = next line, BS = cursor left, BEL, FF)
//   - keys you press are sent TO the computer — and NOT shown! The computer
//     decides what appears, by echoing ("remote echo"). If the 6502 is stuck,
//     your typing doesn't appear. That's a real-world debugging clue.
//
// GUI thread only; it never touches the Machine. Bytes go in with Feed() and
// typed bytes come out of Draw().
// ============================================================================
#pragma once

#include <cstdint>
#include <string>
#include <vector>

#include "imgui.h"

class Terminal {
public:
    explicit Terminal(int columns = 80, size_t max_lines = 5000);

    // Characters received from the computer.
    void Feed(const std::string& bytes);
    void Clear();

    // Draw in the current window (size: as ImGui::BeginChild). Returns the
    // bytes the user typed or pasted this frame, ready to send.
    std::string Draw(ImVec2 size);

    // New output since the terminal was last drawn? (for a "new output" hint on its tab)
    bool HasUnseenOutput() const { return unseen_; }
    // Ask for keyboard focus on the next Draw (e.g. when the tab is selected).
    void Focus() { want_focus_ = true; }
    // The whole screen as text (for tests and screenshots of the session).
    std::string Text() const;

private:
    void NewLine();
    void Put(char ch);

    int columns_;
    size_t max_lines_;
    std::vector<std::string> lines_;   // scrollback; the last line holds the cursor
    int col_ = 0;
    int esc_ = 0;                      // 0 normal, 1 after ESC, 2 inside ESC [ ... (ignored)
    bool unseen_ = false, follow_ = true, want_focus_ = true;
    double bell_until_ = 0;
};

// Turn pasted text into what a terminal sends: line ends become CR; only
// printable ASCII and tabs survive.
std::string PasteToSerial(const char* text);
