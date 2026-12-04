// ============================================================================
// Mirage 64 — a reference Z-machine in C++ (sim/tools/zref.h)
// ============================================================================
// The same Z-machine as sw/zmachine/zmachine.s (version 3), written the easy
// way, to check the 6502 one against: given the same story, the same random
// seed and the same typed commands, both must send the very same characters
// to the serial port. So this one copies the 6502's choices exactly:
//
//   - text is word-wrapped at 79 columns, lines end in CR LF;
//   - a typed command is echoed as typed, then CR LF;
//   - random numbers: the 16-bit xorshift (7, 9, 8); "random n" gives
//     (x & $7FFF) mod n + 1;
//   - SAVE / RESTORE ask "File name (empty: ZORKn.SAV)? " and keep their
//     files in memory here (the 6502 writes them to the SD card).
//
// Used by sim/test/zork_test.cpp, and by `build/tools/zref story.z3` (play in
// the terminal: sim/tools/zref.cpp).
// ============================================================================
#pragma once

#include <cstdint>
#include <functional>
#include <map>
#include <stdexcept>
#include <string>
#include <vector>

class ZRef {
public:
    static constexpr int kWidth = 79;

    // input(): the next typed line (no CR); returning false ends the game (like quitting)
    std::function<bool(std::string&)> input;
    std::string out;                          // everything "sent to the serial port"
    std::string status;                       // the last status line (80 characters)
    std::map<std::string, std::vector<uint8_t>> files;   // SAVE / RESTORE
    char story_no = '1';
    bool echo = true;                         // echo typed lines (a terminal already has: false)
    bool quit = false;

    ZRef(const std::vector<uint8_t>& story, uint16_t seed) : story_(story), seed_(seed) {
        if (story_.size() < 64 || story_[0] != 3) throw std::runtime_error("not a version 3 story");
        mem_ = story_;
        mem_.resize(0x20000, 0);
        rng_ = seed_ ? seed_ : 1;
        Restart();
    }

    // Run until the game quits or input() says stop
    void Run() {
        while (!quit) Step();
        FlushWord();
    }

private:
    std::vector<uint8_t> story_, mem_;
    uint16_t seed_, rng_;
    uint32_t pc_ = 0;
    std::vector<uint16_t> stack_;
    size_t fp_ = 0;
    int nlocals_ = 0;
    // output
    int col_ = 0;
    std::string word_;
    bool to_status_ = false;
    bool stream3_ = false;
    uint16_t s3_table_ = 0, s3_addr_ = 0, s3_count_ = 0;

    uint16_t W(uint32_t a) const { return uint16_t(mem_[a & 0x1FFFF] << 8 | mem_[(a + 1) & 0x1FFFF]); }
    uint8_t B(uint32_t a) const { return mem_[a & 0x1FFFF]; }
    void SetW(uint32_t a, uint16_t v) { mem_[a & 0x1FFFF] = uint8_t(v >> 8); mem_[(a + 1) & 0x1FFFF] = uint8_t(v); }
    void SetB(uint32_t a, uint8_t v) { mem_[a & 0x1FFFF] = v; }
    uint16_t StaticBase() const { return W(0x0E); }

    void Restart() {
        std::copy(story_.begin(), story_.begin() + StaticBase(), mem_.begin());
        stack_.clear();
        fp_ = 0;
        nlocals_ = 0;
        col_ = 0;
        word_.clear();
        stream3_ = false;
        to_status_ = false;
        pc_ = W(0x06);
    }

    [[noreturn]] void Fatal(const std::string& why) {
        char buf[64];
        std::snprintf(buf, sizeof buf, " at $%05X", pc_);
        throw std::runtime_error("Z-machine: " + why + buf);
    }

    uint8_t Fetch() { return B(pc_++); }

    // ---- variables ----
    void Push(uint16_t v) {
        if (stack_.size() >= 8192) Fatal("stack overflow");
        stack_.push_back(v);
    }
    uint16_t Pop() {
        if (stack_.empty()) Fatal("stack underflow");
        uint16_t v = stack_.back();
        stack_.pop_back();
        return v;
    }
    uint16_t Get(uint8_t v) {
        if (v == 0) return Pop();
        if (v < 16) return stack_[fp_ + v - 1];
        return W(W(0x0C) + 2u * (v - 16));
    }
    void Set(uint8_t v, uint16_t x) {
        if (v == 0) Push(x);
        else if (v < 16) stack_[fp_ + v - 1] = x;
        else SetW(W(0x0C) + 2u * (v - 16), x);
    }
    uint16_t GetInPlace(uint8_t v) {
        if (v == 0) { if (stack_.empty()) Fatal("stack underflow"); return stack_.back(); }
        return Get(v);
    }
    void SetInPlace(uint8_t v, uint16_t x) {
        if (v == 0) { if (stack_.empty()) Fatal("stack underflow"); stack_.back() = x; }
        else Set(v, x);
    }

    void Store(uint16_t x) { Set(Fetch(), x); }
    void Branch(bool cond) {
        const uint8_t b = Fetch();
        int off = b & 0x3F;
        if (!(b & 0x40)) {
            off = (off << 8) | Fetch();
            if (off & 0x2000) off -= 0x4000;
        }
        if (bool(b & 0x80) != cond) return;
        if (off == 0 || off == 1) { Return(uint16_t(off)); return; }
        pc_ = uint32_t(int32_t(pc_) + off - 2) & 0x1FFFF;
    }

    void Call(const std::vector<uint16_t>& ops) {
        const uint8_t sv = Fetch();
        if (ops[0] == 0) { Set(sv, 0); return; }
        Push(uint16_t(pc_ & 0xFFFF));
        Push(uint16_t(sv << 8 | (pc_ >> 16)));
        Push(uint16_t(fp_));
        Push(uint16_t(nlocals_));
        pc_ = 2u * ops[0];
        nlocals_ = Fetch();
        fp_ = stack_.size();
        for (int i = 0; i < nlocals_; ++i) { uint16_t v = Fetch() << 8; v |= Fetch(); Push(v); }
        for (size_t i = 1; i < ops.size() && int(i) <= nlocals_; ++i) stack_[fp_ + i - 1] = ops[i];
    }
    void Return(uint16_t x) {
        stack_.resize(fp_);
        nlocals_ = Pop();
        fp_ = Pop();
        const uint16_t hs = Pop();
        const uint16_t lo = Pop();
        pc_ = uint32_t(hs & 1) << 16 | lo;
        Set(uint8_t(hs >> 8), x);
    }

    // ---- random numbers ----
    uint16_t RngNext() {
        rng_ ^= uint16_t(rng_ << 7);
        rng_ ^= uint16_t(rng_ >> 9);
        rng_ ^= uint16_t(rng_ << 8);
        return rng_;
    }

    // ---- objects ----
    uint32_t Obj(uint16_t o) const { return W(0x0A) + 62u + 9u * (o - 1); }
    uint8_t Parent(uint16_t o) const { return B(Obj(o) + 4); }
    uint8_t Sibling(uint16_t o) const { return B(Obj(o) + 5); }
    uint8_t Child(uint16_t o) const { return B(Obj(o) + 6); }
    void Unlink(uint16_t o) {
        const uint8_t p = Parent(o);
        if (!p) return;
        if (Child(p) == o) SetB(Obj(p) + 6, Sibling(o));
        else {
            uint8_t c = Child(p);
            while (Sibling(c) != o) c = Sibling(c);
            SetB(Obj(c) + 5, Sibling(o));
        }
        SetB(Obj(o) + 4, 0);
        SetB(Obj(o) + 5, 0);
    }
    uint32_t Props(uint16_t o) const { const uint32_t t = W(Obj(o) + 7); return t + 1 + 2u * B(t); }
    // the property's data address (0: none) and its length
    uint32_t FindProp(uint16_t o, uint8_t n, int& len) const {
        uint32_t a = Props(o);
        for (uint8_t sz; (sz = B(a)) != 0; a += 1 + (sz >> 5) + 1) {
            if ((sz & 31) == n) { len = (sz >> 5) + 1; return a + 1; }
            if ((sz & 31) < n) break;
        }
        return 0;
    }

    // ---- text ----
    static constexpr const char* kA2 = " \r0123456789.,!?_#'\"/\\-:()";
    void PrintZ(uint32_t& a, bool from_pc) {
        int alpha = 0, abbr = 0, esc = 0, esc_hi = 0;
        for (;;) {
            const uint16_t w = from_pc ? uint16_t(Fetch() << 8 | Fetch()) : W(a);
            if (!from_pc) a += 2;
            const int zc[3] = {(w >> 10) & 31, (w >> 5) & 31, w & 31};
            for (int c : zc) {
                if (esc == 2) { esc_hi = c; esc = 1; continue; }
                if (esc == 1) { esc = 0; OutChar(uint8_t(esc_hi << 5 | c)); continue; }
                if (abbr) {
                    const uint32_t e = W(0x18) + 2u * (32 * (abbr - 1) + c);
                    uint32_t sa = 2u * W(e);
                    abbr = 0;
                    PrintZ(sa, false);
                    alpha = 0;
                    continue;
                }
                if (c == 0) { OutChar(' '); continue; }
                if (c < 4) { abbr = c; continue; }
                if (c == 4) { alpha = 1; continue; }
                if (c == 5) { alpha = 2; continue; }
                const int al = alpha;
                alpha = 0;
                if (al == 2) {
                    if (c == 6) { esc = 2; continue; }
                    OutChar(c == 7 ? 13 : uint8_t(kA2[c - 6]));
                } else OutChar(uint8_t((al ? 'A' : 'a') + c - 6));
            }
            if (w & 0x8000) return;
        }
    }
    void PrintNum(int16_t v) {
        if (v < 0) OutChar('-');
        const std::string d = std::to_string(v < 0 ? -int(v) : int(v));
        for (char c : d) OutChar(uint8_t(c));
    }
    void ObjName(uint16_t o) {
        uint32_t t = W(Obj(o) + 7);
        if (B(t) == 0) return;
        ++t;
        PrintZ(t, false);
    }

    // ---- output (exactly as the 6502 does it) ----
    void OutChar(uint8_t c) {
        if (to_status_) { if (status.size() < 80) status += char(c); return; }
        if (stream3_) { SetB(s3_addr_++, c); ++s3_count_; return; }
        if (c == 13) { NewLine(); return; }
        if (c == ' ') {
            FlushWord();
            if (col_ >= kWidth) { NewLine(); return; }
            out += ' ';
            ++col_;
            return;
        }
        word_ += char(c);
        if (int(word_.size()) >= kWidth) FlushWord();
    }
    void FlushWord() {
        if (word_.empty()) return;
        if (col_ + int(word_.size()) > kWidth) LineEnd();
        out += word_;
        col_ += int(word_.size());
        word_.clear();
    }
    void NewLine() { FlushWord(); LineEnd(); }
    void LineEnd() { out += "\r\n"; col_ = 0; }

    void MakeStatus() {
        status.assign(1, ' ');
        to_status_ = true;
        const uint16_t room = Get(16);
        if (room) ObjName(room);
        auto at = [&](size_t c) { if (status.size() < c) status.resize(c, ' '); };
        if (!(B(1) & 2)) {
            at(52); status += "Score: "; PrintNum(int16_t(Get(17)));
            at(66); status += "Moves: "; PrintNum(int16_t(Get(18)));
        } else {
            at(60); status += "Time: "; PrintNum(int16_t(Get(17)));
            OutChar(':');
            const uint16_t m = Get(18);
            if (m < 10) OutChar('0');
            PrintNum(int16_t(m));
        }
        to_status_ = false;
        status.resize(80, ' ');
    }

    // ---- input ----
    std::string ReadLine() {
        std::string line;
        if (!input || !input(line)) { quit = true; return ""; }
        if (echo) out += line + "\r\n";       // (the kernel's echo, then our new line)
        col_ = 0;
        return line;
    }
    bool IsSep(uint8_t c) const {
        const uint32_t d = W(0x08);
        for (int i = 0; i < B(d); ++i) if (B(d + 1 + i) == c) return true;
        return false;
    }
    uint16_t Lookup(const std::string& w) const {
        std::vector<int> z;
        for (unsigned char c : w) {
            if (z.size() >= 6) break;
            if (c >= 'a' && c <= 'z') { z.push_back(c - 'a' + 6); continue; }
            const char* p = nullptr;
            for (int i = 2; i < 26; ++i) if (uint8_t(kA2[i]) == c) { p = kA2 + i; break; }
            if (p) { z.push_back(5); z.push_back(int(p - kA2) + 6); }
            else { z.push_back(5); z.push_back(6); z.push_back(c >> 5); z.push_back(c & 31); }
        }
        z.resize(6, 5);
        const uint16_t w1 = uint16_t(z[0] << 10 | z[1] << 5 | z[2]);
        const uint16_t w2 = uint16_t(0x8000 | z[3] << 10 | z[4] << 5 | z[5]);
        const uint32_t d = W(0x08);
        uint32_t e = d + 1 + B(d);
        const int len = B(e);
        const int n = W(e + 1);
        e += 3;
        for (int i = 0; i < n; ++i, e += len)
            if (W(e) == w1 && W(e + 2) == w2) return uint16_t(e);
        return 0;
    }
    void Sread(uint16_t text, uint16_t parse) {
        MakeStatus();
        FlushWord();
        std::string line = ReadLine();
        if (quit) return;
        int max = B(text) - 1;
        if (max > kWidth - 2) max = kWidth - 2;
        if (int(line.size()) > max) line.resize(size_t(max));
        for (auto& c : line) if (c >= 'A' && c <= 'Z') c = char(c | 0x20);
        for (size_t i = 0; i < line.size(); ++i) SetB(text + 1 + i, uint8_t(line[i]));
        SetB(text + 1 + line.size(), 0);
        // tokenise
        const int maxw = B(parse);
        int n = 0;
        size_t x = 0;
        while (x < line.size() && n < maxw) {
            if (line[x] == ' ') { ++x; continue; }
            const size_t start = x;
            if (IsSep(uint8_t(line[x]))) ++x;
            else
                do ++x; while (x < line.size() && line[x] != ' ' && !IsSep(uint8_t(line[x])));
            const uint32_t e = parse + 2u + 4u * n;
            SetW(e, Lookup(line.substr(start, x - start)));
            SetB(e + 2, uint8_t(x - start));
            SetB(e + 3, uint8_t(start + 1));
            ++n;
        }
        SetB(parse + 1, uint8_t(n));
    }

    std::string AskName() {
        FlushWord();
        out += "File name (empty: ZORKn.SAV)? ";
        std::string n = ReadLine();
        for (auto& c : n) if (c >= 'a' && c <= 'z') c = char(c & ~0x20);
        if (n.empty()) { n = "ZORK1.SAV"; n[4] = story_no; }
        return n;
    }
    bool Save() {
        const std::string name = AskName();
        if (quit) return false;
        std::vector<uint8_t> f = {'M', 'Z', '3'};
        f.push_back(uint8_t(pc_));
        f.push_back(uint8_t(pc_ >> 8));
        f.push_back(uint8_t(pc_ >> 16));
        f.push_back(uint8_t(stack_.size()));
        f.push_back(uint8_t(stack_.size() >> 8));
        f.push_back(uint8_t(fp_));
        f.push_back(uint8_t(fp_ >> 8));
        f.push_back(uint8_t(nlocals_));
        for (uint16_t v : stack_) { f.push_back(uint8_t(v)); f.push_back(uint8_t(v >> 8)); }
        f.insert(f.end(), mem_.begin(), mem_.begin() + StaticBase());
        files[name] = f;
        return true;
    }
    bool Restore() {
        const std::string name = AskName();
        if (quit) return false;
        auto it = files.find(name);
        if (it == files.end()) return false;
        const auto& f = it->second;
        if (f.size() < 11 || f[0] != 'M' || f[1] != 'Z' || f[2] != '3') return false;
        pc_ = f[3] | f[4] << 8 | (f[5] & 1) << 16;
        const size_t sp = f[6] | f[7] << 8;
        fp_ = f[8] | f[9] << 8;
        nlocals_ = f[10];
        stack_.assign(sp, 0);
        size_t i = 11;
        for (size_t k = 0; k < sp; ++k, i += 2) stack_[k] = uint16_t(f[i] | f[i + 1] << 8);
        std::copy(f.begin() + long(i), f.begin() + long(i) + StaticBase(), mem_.begin());
        return true;
    }

    // ---- one instruction ----
    void Step() {
        const uint8_t op = Fetch();
        std::vector<uint16_t> o;
        auto operand = [&](int type) {
            if (type == 0) { uint16_t v = Fetch() << 8; v |= Fetch(); o.push_back(v); }
            else if (type == 1) o.push_back(Fetch());
            else o.push_back(Get(Fetch()));
        };
        int kind, num;                                 // kind: 0 = 0OP, 1 = 1OP, 2 = 2OP, 3 = VAR
        if (op < 0x80) {
            operand(op & 0x40 ? 2 : 1);
            operand(op & 0x20 ? 2 : 1);
            kind = 2;
            num = op & 31;
        } else if (op < 0xC0) {
            const int t = (op >> 4) & 3;
            if (t == 3) kind = 0;
            else { operand(t); kind = 1; }
            num = op & 15;
        } else {
            const uint8_t types = Fetch();
            for (int i = 0; i < 4; ++i) {
                const int t = (types >> (6 - 2 * i)) & 3;
                if (t == 3) break;
                operand(t);
            }
            kind = op & 0x20 ? 3 : 2;
            num = op & 31;
        }
        auto a = [&](size_t i) -> uint16_t { return i < o.size() ? o[i] : 0; };
        auto s = [&](size_t i) -> int16_t { return int16_t(a(i)); };
        switch (kind * 32 + num) {
        // ---- 2OP ----
        case 64 + 1: { bool eq = false; for (size_t i = 1; i < o.size(); ++i) eq |= o[0] == o[i]; Branch(eq); break; }
        case 64 + 2: Branch(s(0) < s(1)); break;
        case 64 + 3: Branch(s(0) > s(1)); break;
        case 64 + 4: { const uint16_t v = uint16_t(GetInPlace(uint8_t(a(0))) - 1); SetInPlace(uint8_t(a(0)), v); Branch(int16_t(v) < s(1)); break; }
        case 64 + 5: { const uint16_t v = uint16_t(GetInPlace(uint8_t(a(0))) + 1); SetInPlace(uint8_t(a(0)), v); Branch(int16_t(v) > s(1)); break; }
        case 64 + 6: Branch(Parent(a(0)) == a(1)); break;
        case 64 + 7: Branch((a(0) & a(1)) == a(1)); break;
        case 64 + 8: Store(a(0) | a(1)); break;
        case 64 + 9: Store(a(0) & a(1)); break;
        case 64 + 10: Branch(B(Obj(a(0)) + a(1) / 8) & (0x80 >> (a(1) & 7))); break;
        case 64 + 11: SetB(Obj(a(0)) + a(1) / 8, uint8_t(B(Obj(a(0)) + a(1) / 8) | (0x80 >> (a(1) & 7)))); break;
        case 64 + 12: SetB(Obj(a(0)) + a(1) / 8, uint8_t(B(Obj(a(0)) + a(1) / 8) & ~(0x80 >> (a(1) & 7)))); break;
        case 64 + 13: SetInPlace(uint8_t(a(0)), a(1)); break;
        case 64 + 14:
            Unlink(a(0));
            SetB(Obj(a(0)) + 5, Child(a(1)));
            SetB(Obj(a(1)) + 6, uint8_t(a(0)));
            SetB(Obj(a(0)) + 4, uint8_t(a(1)));
            break;
        case 64 + 15: Store(W(uint16_t(a(0) + 2 * a(1)))); break;
        case 64 + 16: Store(B(uint16_t(a(0) + a(1)))); break;
        case 64 + 17: {
            int len;
            const uint32_t p = FindProp(a(0), uint8_t(a(1)), len);
            Store(!p ? W(W(0x0A) + 2u * (a(1) - 1)) : len == 1 ? B(p) : W(p));
            break;
        }
        case 64 + 18: { int len; Store(uint16_t(FindProp(a(0), uint8_t(a(1)), len))); break; }
        case 64 + 19: {
            uint32_t p = Props(a(0));
            if (a(1)) {
                for (uint8_t sz; (sz = B(p)) != 0;) {
                    p += 1 + (sz >> 5) + 1;
                    if ((sz & 31) == a(1)) break;
                }
            }
            Store(B(p) & 31);
            break;
        }
        case 64 + 20: Store(uint16_t(a(0) + a(1))); break;
        case 64 + 21: Store(uint16_t(a(0) - a(1))); break;
        case 64 + 22: Store(uint16_t(a(0) * a(1))); break;
        case 64 + 23: if (!s(1)) Fatal("division by zero"); Store(uint16_t(s(0) / s(1))); break;
        case 64 + 24: if (!s(1)) Fatal("division by zero"); Store(uint16_t(s(0) % s(1))); break;
        // ---- 1OP ----
        case 32 + 0: Branch(a(0) == 0); break;
        case 32 + 1: { const uint8_t v = Sibling(a(0)); Store(v); Branch(v != 0); break; }
        case 32 + 2: { const uint8_t v = Child(a(0)); Store(v); Branch(v != 0); break; }
        case 32 + 3: Store(Parent(a(0))); break;
        case 32 + 4: Store(a(0) ? uint16_t((B(a(0) - 1u) >> 5) + 1) : 0); break;
        case 32 + 5: SetInPlace(uint8_t(a(0)), uint16_t(GetInPlace(uint8_t(a(0))) + 1)); break;
        case 32 + 6: SetInPlace(uint8_t(a(0)), uint16_t(GetInPlace(uint8_t(a(0))) - 1)); break;
        case 32 + 7: { uint32_t t = a(0); PrintZ(t, false); break; }
        case 32 + 9: Unlink(a(0)); break;
        case 32 + 10: ObjName(a(0)); break;
        case 32 + 11: Return(a(0)); break;
        case 32 + 12: pc_ = uint32_t(int32_t(pc_) + s(0) - 2) & 0x1FFFF; break;
        case 32 + 13: { uint32_t t = 2u * a(0); PrintZ(t, false); break; }
        case 32 + 14: Store(GetInPlace(uint8_t(a(0)))); break;
        case 32 + 15: Store(uint16_t(~a(0))); break;
        // ---- 0OP ----
        case 0: Return(1); break;
        case 1: Return(0); break;
        case 2: { uint32_t t = 0; PrintZ(t, true); break; }
        case 3: { uint32_t t = 0; PrintZ(t, true); OutChar(13); Return(1); break; }
        case 4: break;
        case 5: Branch(Save()); break;
        case 6: {
            const bool ok = Restore();       // (success: continue at the SAVE's branch byte)
            Branch(ok);
            break;
        }
        case 7: FlushWord(); Restart(); break;
        case 8: Return(Pop()); break;
        case 9: Pop(); break;
        case 10: FlushWord(); out += "\r\n"; quit = true; break;
        case 11: OutChar(13); break;
        case 12: MakeStatus(); break;
        case 13: {
            uint16_t sum = 0;
            const uint32_t end = 2u * W(0x1A);
            for (uint32_t i = 0x40; i < end; ++i) sum = uint16_t(sum + story_[i]);
            Branch(sum == W(0x1C));
            break;
        }
        // ---- VAR ----
        case 96 + 0: Call(o); break;
        case 96 + 1: SetW(uint16_t(a(0) + 2 * a(1)), a(2)); break;
        case 96 + 2: SetB(uint16_t(a(0) + a(1)), uint8_t(a(2))); break;
        case 96 + 3: {
            int len;
            const uint32_t p = FindProp(a(0), uint8_t(a(1)), len);
            if (!p) Fatal("no such property");
            if (len == 1) SetB(p, uint8_t(a(2))); else SetW(p, a(2));
            break;
        }
        case 96 + 4: Sread(a(0), a(1)); break;
        case 96 + 5: OutChar(uint8_t(a(0))); break;
        case 96 + 6: PrintNum(s(0)); break;
        case 96 + 7: {
            if (s(0) > 0) Store(uint16_t((RngNext() & 0x7FFF) % a(0) + 1));
            else {
                if (s(0) < 0) rng_ = uint16_t(-s(0)) ? uint16_t(-s(0)) : 1;
                else rng_ = seed_ ? seed_ : 1;
                Store(0);
            }
            break;
        }
        case 96 + 8: Push(a(0)); break;
        case 96 + 9: { const uint16_t v = Pop(); SetInPlace(uint8_t(a(0)), v); break; }
        case 96 + 10: case 96 + 11: case 96 + 20: case 96 + 21: break;
        case 96 + 19:
            if (a(0) == 3) {
                stream3_ = true;
                s3_table_ = a(1);
                s3_addr_ = uint16_t(a(1) + 2);
                s3_count_ = 0;
            } else if (s(0) == -3 && stream3_) {
                stream3_ = false;
                SetW(s3_table_, s3_count_);
            }
            break;
        default: Fatal("unknown instruction");
        }
    }
};
