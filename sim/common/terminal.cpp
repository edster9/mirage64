// ============================================================================
// Mirage 64 — sim/common/terminal.cpp
// ============================================================================
#include "terminal.h"

#include <algorithm>
#include <cmath>

Terminal::Terminal(int columns, size_t max_lines) : columns_(columns), max_lines_(max_lines) { Clear(); }

void Terminal::Clear() {
    lines_.assign(1, std::string());
    col_ = 0;
    esc_ = 0;
}

void Terminal::NewLine() {
    lines_.emplace_back();
    if (lines_.size() > max_lines_) lines_.erase(lines_.begin(), lines_.begin() + (lines_.size() - max_lines_));
    col_ = 0;
}

void Terminal::Put(char ch) {
    if (col_ >= columns_) NewLine();                 // wrap at the right edge
    std::string& line = lines_.back();
    if (int(line.size()) <= col_) line.resize(size_t(col_) + 1, ' ');
    line[size_t(col_)] = ch;
    ++col_;
}

void Terminal::Feed(const std::string& bytes) {
    for (unsigned char ch : bytes) {
        // ANSI escape sequences (ESC [ ... letter): not supported yet — skip them
        // instead of printing garbage.
        if (esc_ == 1) { esc_ = (ch == '[') ? 2 : 0; continue; }
        if (esc_ == 2) { if (ch >= 0x40 && ch <= 0x7E) esc_ = 0; continue; }
        switch (ch) {
            case '\r': col_ = 0; break;                          // carriage return
            case '\n': NewLine(); break;                         // line feed (also back to column 0)
            case 0x08: if (col_ > 0) --col_; break;              // backspace: cursor left
            case '\t': do Put(' '); while (col_ % 8); break;     // tab: next multiple of 8
            case 0x07: bell_until_ = ImGui::GetTime() + 0.15; break;   // bell: flash
            case 0x0C: Clear(); break;                           // form feed: clear screen
            case 0x1B: esc_ = 1; break;
            default:
                if (ch >= 0x20 && ch < 0x7F) Put(char(ch));      // printable ASCII
                break;                                           // anything else: ignore
        }
    }
    if (!bytes.empty()) unseen_ = true;
}

std::string Terminal::Text() const {
    std::string s;
    for (size_t i = 0; i < lines_.size(); ++i) {
        s += lines_[i];
        if (i + 1 < lines_.size()) s += '\n';
    }
    return s;
}

std::string PasteToSerial(const char* text) {
    std::string out;
    for (const char* p = text; p && *p; ++p) {
        const unsigned char ch = static_cast<unsigned char>(*p);
        if (ch == '\r') {
            out += '\r';
            if (p[1] == '\n') ++p;                   // CR LF -> one CR
        } else if (ch == '\n') {
            out += '\r';
        } else if ((ch >= 0x20 && ch < 0x7F) || ch == '\t') {
            out += char(ch);
        }
    }
    return out;
}

std::string Terminal::Draw(ImVec2 size) {
    std::string typed;
    const bool bell = ImGui::GetTime() < bell_until_;
    ImGui::PushStyleColor(ImGuiCol_ChildBg, bell ? ImVec4(0.25f, 0.25f, 0.1f, 1) : ImVec4(0.02f, 0.05f, 0.03f, 1));
    if (want_focus_) {
        ImGui::SetNextWindowFocus();
        want_focus_ = false;
    }
    ImGui::BeginChild("##terminal", size, ImGuiChildFlags_Borders);
    const bool focused = ImGui::IsWindowFocused();

    // ---- Keyboard: only while the terminal has focus (click it) -------------
    if (focused) {
        ImGuiIO& io = ImGui::GetIO();
        if (io.KeyCtrl) {
            // Ctrl+letter = ASCII control code 1..26 (Ctrl+C = 3 "break"),
            // except Ctrl+V, which pastes like every terminal program does.
            if (ImGui::IsKeyPressed(ImGuiKey_V, false)) typed += PasteToSerial(ImGui::GetClipboardText());
            for (int k = ImGuiKey_A; k <= ImGuiKey_Z; ++k)
                if (k != ImGuiKey_V && ImGui::IsKeyPressed(ImGuiKey(k), false)) typed += char(k - ImGuiKey_A + 1);
        } else {
            for (ImWchar ch : io.InputQueueCharacters)
                if (ch >= 0x20 && ch < 0x7F) typed += char(ch);
        }
        if (ImGui::IsKeyPressed(ImGuiKey_Enter) || ImGui::IsKeyPressed(ImGuiKey_KeypadEnter)) typed += '\r';
        if (ImGui::IsKeyPressed(ImGuiKey_Backspace)) typed += '\x08';
        if (ImGui::IsKeyPressed(ImGuiKey_Escape, false)) typed += '\x1B';
        if (ImGui::IsKeyPressed(ImGuiKey_Tab)) typed += '\t';
        io.InputQueueCharacters.resize(0);            // consumed
    }

    // ---- Screen ----------------------------------------------------------------
    const bool at_bottom = ImGui::GetScrollY() >= ImGui::GetScrollMaxY() - 1.0f;
    const float line_h = ImGui::GetTextLineHeightWithSpacing();
    const float char_w = ImGui::CalcTextSize("M").x;
    const ImVec2 origin = ImGui::GetCursorScreenPos();       // where line 0 is drawn
    ImGui::PushStyleColor(ImGuiCol_Text, ImVec4(0.55f, 1.0f, 0.6f, 1));
    ImGuiListClipper clip;
    clip.Begin(int(lines_.size()), line_h);
    while (clip.Step())
        for (int i = clip.DisplayStart; i < clip.DisplayEnd; ++i) ImGui::TextUnformatted(lines_[size_t(i)].c_str());
    clip.End();
    ImGui::PopStyleColor();

    // Cursor: a blinking block while focused, an outline when not.
    const ImVec2 cp(origin.x + float(col_) * char_w, origin.y + float(lines_.size() - 1) * line_h);
    const ImVec2 ce(cp.x + char_w, cp.y + ImGui::GetTextLineHeight());
    ImDrawList* dl = ImGui::GetWindowDrawList();
    if (!focused) dl->AddRect(cp, ce, IM_COL32(140, 255, 150, 160));
    else if (std::fmod(ImGui::GetTime(), 1.0) < 0.6) dl->AddRectFilled(cp, ce, IM_COL32(140, 255, 150, 220));

    // Follow new output, unless the user has scrolled up to read something.
    if (unseen_ && follow_) ImGui::SetScrollHereY(1.0f);
    follow_ = at_bottom;
    unseen_ = false;                                  // drawn = seen
    if (!focused && lines_.size() == 1 && lines_[0].empty())
        ImGui::TextDisabled("(click here, then type — the computer echoes what you type)");
    ImGui::EndChild();
    ImGui::PopStyleColor();
    return typed;
}
