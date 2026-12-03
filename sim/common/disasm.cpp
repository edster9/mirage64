// ============================================================================
// Mirage 64 — 6502 disassembler + symbol table (sim/common/disasm.cpp)
// ============================================================================
#include "disasm.h"

#include <cstdio>
#include <fstream>
#include <sstream>

namespace {

// The 13 addressing modes of the NMOS 6502, and how many operand bytes each has.
enum Mode { IMP, ACC, IMM, ZP, ZPX, ZPY, ABS, ABX, ABY, IND, IZX, IZY, REL };
constexpr int kOperandBytes[] = {0, 0, 1, 1, 1, 1, 2, 2, 2, 2, 1, 1, 1};

struct Op {
    const char* name = "???";   // undocumented opcodes stay "???"
    Mode mode = IMP;
};

// Build the 256-entry opcode table from the 151 documented opcodes.
struct OpTable {
    Op op[256];
    OpTable() {
        struct E { uint8_t code; const char* name; Mode mode; };
        static const E list[] = {
            {0x00,"BRK",IMP},{0x01,"ORA",IZX},{0x05,"ORA",ZP },{0x06,"ASL",ZP },{0x08,"PHP",IMP},{0x09,"ORA",IMM},
            {0x0A,"ASL",ACC},{0x0D,"ORA",ABS},{0x0E,"ASL",ABS},
            {0x10,"BPL",REL},{0x11,"ORA",IZY},{0x15,"ORA",ZPX},{0x16,"ASL",ZPX},{0x18,"CLC",IMP},{0x19,"ORA",ABY},
            {0x1D,"ORA",ABX},{0x1E,"ASL",ABX},
            {0x20,"JSR",ABS},{0x21,"AND",IZX},{0x24,"BIT",ZP },{0x25,"AND",ZP },{0x26,"ROL",ZP },{0x28,"PLP",IMP},
            {0x29,"AND",IMM},{0x2A,"ROL",ACC},{0x2C,"BIT",ABS},{0x2D,"AND",ABS},{0x2E,"ROL",ABS},
            {0x30,"BMI",REL},{0x31,"AND",IZY},{0x35,"AND",ZPX},{0x36,"ROL",ZPX},{0x38,"SEC",IMP},{0x39,"AND",ABY},
            {0x3D,"AND",ABX},{0x3E,"ROL",ABX},
            {0x40,"RTI",IMP},{0x41,"EOR",IZX},{0x45,"EOR",ZP },{0x46,"LSR",ZP },{0x48,"PHA",IMP},{0x49,"EOR",IMM},
            {0x4A,"LSR",ACC},{0x4C,"JMP",ABS},{0x4D,"EOR",ABS},{0x4E,"LSR",ABS},
            {0x50,"BVC",REL},{0x51,"EOR",IZY},{0x55,"EOR",ZPX},{0x56,"LSR",ZPX},{0x58,"CLI",IMP},{0x59,"EOR",ABY},
            {0x5D,"EOR",ABX},{0x5E,"LSR",ABX},
            {0x60,"RTS",IMP},{0x61,"ADC",IZX},{0x65,"ADC",ZP },{0x66,"ROR",ZP },{0x68,"PLA",IMP},{0x69,"ADC",IMM},
            {0x6A,"ROR",ACC},{0x6C,"JMP",IND},{0x6D,"ADC",ABS},{0x6E,"ROR",ABS},
            {0x70,"BVS",REL},{0x71,"ADC",IZY},{0x75,"ADC",ZPX},{0x76,"ROR",ZPX},{0x78,"SEI",IMP},{0x79,"ADC",ABY},
            {0x7D,"ADC",ABX},{0x7E,"ROR",ABX},
            {0x81,"STA",IZX},{0x84,"STY",ZP },{0x85,"STA",ZP },{0x86,"STX",ZP },{0x88,"DEY",IMP},{0x8A,"TXA",IMP},
            {0x8C,"STY",ABS},{0x8D,"STA",ABS},{0x8E,"STX",ABS},
            {0x90,"BCC",REL},{0x91,"STA",IZY},{0x94,"STY",ZPX},{0x95,"STA",ZPX},{0x96,"STX",ZPY},{0x98,"TYA",IMP},
            {0x99,"STA",ABY},{0x9A,"TXS",IMP},{0x9D,"STA",ABX},
            {0xA0,"LDY",IMM},{0xA1,"LDA",IZX},{0xA2,"LDX",IMM},{0xA4,"LDY",ZP },{0xA5,"LDA",ZP },{0xA6,"LDX",ZP },
            {0xA8,"TAY",IMP},{0xA9,"LDA",IMM},{0xAA,"TAX",IMP},{0xAC,"LDY",ABS},{0xAD,"LDA",ABS},{0xAE,"LDX",ABS},
            {0xB0,"BCS",REL},{0xB1,"LDA",IZY},{0xB4,"LDY",ZPX},{0xB5,"LDA",ZPX},{0xB6,"LDX",ZPY},{0xB8,"CLV",IMP},
            {0xB9,"LDA",ABY},{0xBA,"TSX",IMP},{0xBC,"LDY",ABX},{0xBD,"LDA",ABX},{0xBE,"LDX",ABY},
            {0xC0,"CPY",IMM},{0xC1,"CMP",IZX},{0xC4,"CPY",ZP },{0xC5,"CMP",ZP },{0xC6,"DEC",ZP },{0xC8,"INY",IMP},
            {0xC9,"CMP",IMM},{0xCA,"DEX",IMP},{0xCC,"CPY",ABS},{0xCD,"CMP",ABS},{0xCE,"DEC",ABS},
            {0xD0,"BNE",REL},{0xD1,"CMP",IZY},{0xD5,"CMP",ZPX},{0xD6,"DEC",ZPX},{0xD8,"CLD",IMP},{0xD9,"CMP",ABY},
            {0xDD,"CMP",ABX},{0xDE,"DEC",ABX},
            {0xE0,"CPX",IMM},{0xE1,"SBC",IZX},{0xE4,"CPX",ZP },{0xE5,"SBC",ZP },{0xE6,"INC",ZP },{0xE8,"INX",IMP},
            {0xE9,"SBC",IMM},{0xEA,"NOP",IMP},{0xEC,"CPX",ABS},{0xED,"SBC",ABS},{0xEE,"INC",ABS},
            {0xF0,"BEQ",REL},{0xF1,"SBC",IZY},{0xF5,"SBC",ZPX},{0xF6,"INC",ZPX},{0xF8,"SED",IMP},{0xF9,"SBC",ABY},
            {0xFD,"SBC",ABX},{0xFE,"INC",ABX},
        };
        for (const E& e : list) op[e.code] = Op{e.name, e.mode};
    }
};

const OpTable& Table() {
    static const OpTable t;
    return t;
}

// "$12" / "$1234", or the symbol name if we have one.
std::string Addr(uint16_t a, bool zero_page, const Symbols* syms) {
    if (syms && !syms->Name(a).empty()) return syms->Name(a);
    char buf[8];
    std::snprintf(buf, sizeof buf, zero_page ? "$%02X" : "$%04X", a);
    return buf;
}

}  // namespace

DisasmLine Disassemble(uint16_t addr, const PeekFn& peek, const Symbols* syms) {
    DisasmLine d;
    d.addr = addr;
    const uint8_t opcode = peek(addr);
    const Op& op = Table().op[opcode];
    d.length = 1 + kOperandBytes[op.mode];
    for (int i = 0; i < d.length && i < 3; ++i) d.bytes[i] = peek(uint16_t(addr + i));   // (6502: 1-3 bytes)

    const uint8_t lo = d.bytes[1];
    const uint16_t word = uint16_t(d.bytes[1] | d.bytes[2] << 8);   // little-endian!
    char hex[8];
    std::string arg;
    switch (op.mode) {
        case IMP: break;
        case ACC: arg = "A"; break;
        case IMM: std::snprintf(hex, sizeof hex, "#$%02X", lo); arg = hex; break;
        case ZP:  arg = Addr(lo, true, syms); break;
        case ZPX: arg = Addr(lo, true, syms) + ",X"; break;
        case ZPY: arg = Addr(lo, true, syms) + ",Y"; break;
        case ABS: arg = Addr(word, false, syms); break;
        case ABX: arg = Addr(word, false, syms) + ",X"; break;
        case ABY: arg = Addr(word, false, syms) + ",Y"; break;
        case IND: arg = "(" + Addr(word, false, syms) + ")"; break;
        case IZX: arg = "(" + Addr(lo, true, syms) + ",X)"; break;
        case IZY: arg = "(" + Addr(lo, true, syms) + "),Y"; break;
        case REL: {
            // Branch offset: signed byte, relative to the address AFTER the branch.
            const uint16_t target = uint16_t(addr + 2 + int8_t(lo));
            arg = Addr(target, false, syms);
            break;
        }
    }
    d.text = op.name;
    if (!arg.empty()) d.text += " " + arg;
    return d;
}

// ---- Symbols -------------------------------------------------------------------
void Symbols::Add(uint16_t addr, const std::string& name) {
    if (name.empty() || name.rfind("__", 0) == 0) return;      // skip linker internals
    auto it = names_.find(addr);
    // Prefer a global name ("loop") over a local one ("@copied") at the same address.
    if (it == names_.end() || (it->second[0] == '@' && name[0] != '@')) names_[addr] = name;
}

bool Symbols::LoadViceLabels(const std::string& path) {
    std::ifstream f(path);
    if (!f) return false;
    std::string al, hexaddr, name;
    while (f >> al >> hexaddr >> name) {
        if (al != "al") continue;
        if (!name.empty() && name[0] == '.') name.erase(0, 1);
        const unsigned long a = std::stoul(hexaddr, nullptr, 16);
        if (a <= 0xFFFF) Add(uint16_t(a), name);
    }
    return true;
}

bool Symbols::LoadIncludeEquates(const std::string& path) {
    std::ifstream f(path);
    if (!f) return false;
    std::string line;
    while (std::getline(f, line)) {
        line = line.substr(0, line.find(';'));                 // drop comments
        const size_t eq = line.find('='), dollar = line.find('$');
        if (eq == std::string::npos || dollar == std::string::npos || dollar < eq) continue;
        std::istringstream name_in(line.substr(0, eq));
        std::string name;
        name_in >> name;
        const unsigned long a = std::stoul(line.substr(dollar + 1), nullptr, 16);
        if (a <= 0xFFFF && a >= 0x100) Add(uint16_t(a), name);   // ignore small constants
    }
    return true;
}

const std::string& Symbols::Name(uint16_t addr) const {
    static const std::string none;
    auto it = names_.find(addr);
    return it == names_.end() ? none : it->second;
}

int Symbols::Find(const std::string& name) const {
    for (const auto& [a, n] : names_)
        if (n == name) return a;
    return -1;
}
