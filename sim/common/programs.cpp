// ============================================================================
// Mirage 64 — loading and saving programs (sim/common/programs.cpp)
// ============================================================================
#include "programs.h"

#include <algorithm>
#include <cctype>
#include <cstdio>


namespace {

std::string Extension(const std::string& name) {
    const size_t dot = name.find_last_of('.');
    std::string ext = dot == std::string::npos ? "" : name.substr(dot + 1);
    for (char& ch : ext) ch = char(std::tolower(static_cast<unsigned char>(ch)));
    return ext;
}

std::string BaseName(const std::string& name) {
    const size_t slash = name.find_last_of("/\\");
    return slash == std::string::npos ? name : name.substr(slash + 1);
}

bool LooksLikeText(const std::vector<uint8_t>& bytes) {
    for (uint8_t b : bytes)
        if (b < 0x20 && b != '\r' && b != '\n' && b != '\t') return false;
    return true;
}

// The RAM a .prg may load into: everything except the ROMs and the I/O page.
bool InRam(unsigned lo, unsigned hi) {
    return hi <= 0x9FFF || (lo >= 0xC000 && hi <= 0xCFFF);
}

std::string Hex4(unsigned v) {
    char buf[8];
    std::snprintf(buf, sizeof buf, "$%04X", v);
    return buf;
}

}  // namespace

LoadedProgram LoadProgramFile(const std::string& name, const std::vector<uint8_t>& bytes) {
    LoadedProgram r;
    const std::string ext = Extension(name), base = BaseName(name);

    if (ext == "prg") {
        if (bytes.size() < 3) {
            r.message = base + ": too short for a .prg (2-byte load address + program)";
            return r;
        }
        const unsigned start = bytes[0] | bytes[1] << 8;
        const unsigned end = start + unsigned(bytes.size()) - 3;
        if (end > 0xFFFF || !InRam(start, end)) {
            r.message = base + ": wants " + Hex4(start) + "-" + Hex4(std::min(end, 0xFFFFu)) +
                        ", which isn't free RAM ($0000-$9FFF or $C000-$CFFF)";
            return r;
        }
        for (size_t i = 2; i < bytes.size(); ++i) r.pokes.emplace_back(uint16_t(start + i - 2), bytes[i]);
        r.ok = true;
        r.start = uint16_t(start);
        r.message = "Loaded " + base + " into " + Hex4(start) + "-" + Hex4(end) + " (" +
                    std::to_string(bytes.size() - 2) + " bytes). Start it: SYS " + std::to_string(start);
        return r;
    }

    if (ext == "bas" || ext == "txt" || (ext.empty() && LooksLikeText(bytes))) {
        if (!LooksLikeText(bytes)) {
            r.message = base + ": not a text file";
            return r;
        }
        const std::string text(bytes.begin(), bytes.end());
        r.type_text = "NEW\r" + PasteToSerial(text.c_str());
        if (!r.type_text.empty() && r.type_text.back() != '\r') r.type_text += '\r';
        const long lines = std::count(r.type_text.begin(), r.type_text.end(), '\r') - 1;
        r.ok = true;
        r.message = "Typing " + base + " (" + std::to_string(lines) + " lines)... then RUN";
        return r;
    }

    r.message = base + ": unknown kind of file (BASIC: .bas or .txt, machine code: .prg)";
    return r;
}

// ---------------------------------------------------------------------------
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

std::string ListingCatcher::Start() {
    active_ = true;
    raw_.clear();
    text_.clear();
    return "LIST\r";
}

bool ListingCatcher::Feed(const std::string& received) {
    if (!active_) return false;
    raw_ += received;
    // The Mirage 64 answers:  LIST <CR><LF>  line <CR><LF> ...  <CR><LF> READY. <CR><LF>
    // (Anything before the echoed LIST, e.g. the end of a program still being
    // typed in, isn't part of the listing.)
    size_t list = raw_.find("LIST\r\n");
    if (list == std::string::npos) return false;
    const size_t first = list + 5;                          // the '\n' after LIST
    const size_t ready = raw_.find("READY.", first);
    if (ready == std::string::npos) return false;
    std::string body = raw_.substr(first + 1, ready - first - 1);
    text_.clear();
    for (char ch : body)
        if (ch != '\r') text_ += ch;
    while (!text_.empty() && text_.back() == '\n') text_.pop_back();   // BASIC's blank line before READY.
    // BASIC lists lines with a leading space (" 10 PRINT"): keep files tidy.
    std::string tidy;
    size_t pos = 0;
    while (pos <= text_.size()) {
        size_t nl = text_.find('\n', pos);
        if (nl == std::string::npos) nl = text_.size();
        std::string line = text_.substr(pos, nl - pos);
        if (!line.empty() && line[0] == ' ') line.erase(0, 1);
        if (!line.empty()) tidy += line + "\n";
        pos = nl + 1;
    }
    text_ = tidy;
    active_ = false;
    return true;
}
