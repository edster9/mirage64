// ============================================================================
// Mirage 64 — zref: play a version 3 story in the terminal (sim/tools/zref.cpp)
// ============================================================================
//   build/tools/zref third_party/zork/zork1.z3 [--seed N] [--script FILE]
//
// The reference Z-machine (zref.h) on its own: what the Mirage 64's 6502
// interpreter should print, character for character. --script reads the
// commands from a file (one per line) instead of the keyboard, and echoes
// them like the Mirage 64 does: a handy way to make a test transcript.
// ============================================================================
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <iostream>

#include "zref.h"

int main(int argc, char** argv) {
    const char* story = nullptr;
    const char* script = nullptr;
    unsigned seed = 1234;
    for (int i = 1; i < argc; ++i) {
        if (!std::strcmp(argv[i], "--seed") && i + 1 < argc) seed = unsigned(std::strtoul(argv[++i], nullptr, 0));
        else if (!std::strcmp(argv[i], "--script") && i + 1 < argc) script = argv[++i];
        else story = argv[i];
    }
    if (!story) {
        std::fprintf(stderr, "usage: zref story.z3 [--seed N] [--script commands.txt]\n");
        return 2;
    }
    std::vector<uint8_t> data;
    if (FILE* f = std::fopen(story, "rb")) {
        int c;
        while ((c = std::fgetc(f)) != EOF) data.push_back(uint8_t(c));
        std::fclose(f);
    }
    FILE* in = script ? std::fopen(script, "r") : stdin;
    if (!in) { std::perror(script); return 2; }
    try {
        ZRef z(data, uint16_t(seed));
        z.echo = script != nullptr;
        z.input = [&](std::string& line) {
            std::fwrite(z.out.data(), 1, z.out.size(), stdout);   // (what's been printed so far)
            z.out.clear();
            std::fflush(stdout);
            char buf[256];
            if (!std::fgets(buf, sizeof buf, in)) return false;
            line = buf;
            while (!line.empty() && (line.back() == '\n' || line.back() == '\r')) line.pop_back();
            return true;
        };
        z.Run();
        std::fwrite(z.out.data(), 1, z.out.size(), stdout);
    } catch (const std::exception& e) {
        std::fprintf(stderr, "\n%s\n", e.what());
        return 1;
    }
    return 0;
}
