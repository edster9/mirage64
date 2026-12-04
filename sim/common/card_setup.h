// ============================================================================
// Mirage 64 — the lab bench's SD card image (sim/common/card_setup.h)
// ============================================================================
#pragma once

#include <string>
#include <utility>
#include <vector>

// Where the lab bench keeps its card: ~/.local/share/mirage64/sdcard.img
// (Windows: %APPDATA%\mirage64\sdcard.img).
std::string DefaultCardPath();

// Files the card should always have: {path on the card, file on the PC}.
using CardFiles = std::vector<std::pair<std::string, std::string>>;

// Make a new card image (if `path` doesn't exist yet): FAT32, with the example
// programs copied into /EXAMPLES and an empty /GAMES. Then, on a new or an old
// card, make sure each of `system` is there and up to date (SIDPLAY.PRG,
// MUSIC/DEMO.SID ...: the machine's own programs, replaced when this build's
// copy differs; the user's files are never touched). false + error on failure.
bool EnsureCard(const std::string& path, const std::vector<std::string>& example_dirs, int megabytes,
                std::string* error, const CardFiles& system = {});
