// ============================================================================
// Mirage 64 — 6502 disassembler + symbol table (sim/common/disasm.h)
// ============================================================================
// Turns bytes back into assembly: A9 FF -> "LDA #$FF", 20 23 E0 -> "JSR delay".
//
// Every 6502 instruction is one opcode byte, followed by 0, 1 or 2 operand
// bytes. The opcode alone decides the mnemonic AND the addressing mode, and the
// addressing mode decides how many operand bytes follow and how to print them.
// ============================================================================
#pragma once

#include <cstdint>
#include <functional>
#include <map>
#include <string>

// Names for addresses: labels from the linker (build/sw/rom.lbl, VICE format
// "al 00E000 .reset") plus hardware registers from sw/include/mirage64.inc.
class Symbols {
public:
    bool LoadViceLabels(const std::string& path);    // ld65 -Ln output
    bool LoadIncludeEquates(const std::string& path); // lines like "LEDS = $D600"
    // Name for an address, or "" if none.
    const std::string& Name(uint16_t addr) const;
    const std::map<uint16_t, std::string>& All() const { return names_; }
    // Address for a name, or -1.
    int Find(const std::string& name) const;

private:
    void Add(uint16_t addr, const std::string& name);
    std::map<uint16_t, std::string> names_;
};

struct DisasmLine {
    uint16_t addr = 0;
    uint8_t bytes[3] = {};
    int length = 1;          // 1..3
    std::string text;        // e.g. "LDA greeting,X"
};

// `peek` reads a byte the way the CPU would see it (no side effects).
using PeekFn = std::function<uint8_t(uint16_t)>;

DisasmLine Disassemble(uint16_t addr, const PeekFn& peek, const Symbols* syms = nullptr);
