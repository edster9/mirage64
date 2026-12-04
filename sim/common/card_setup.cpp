// ============================================================================
// Mirage 64 — the lab bench's SD card image (sim/common/card_setup.cpp)
// ============================================================================
#include "card_setup.h"

#include <cstdlib>
#include <filesystem>
#include <fstream>
#include <iterator>

#include "fat32.h"

namespace fs = std::filesystem;

std::string DefaultCardPath() {
#ifdef _WIN32
    const char* base = std::getenv("APPDATA");
    const std::string dir = std::string(base ? base : ".") + "/mirage64";
#else
    const char* xdg = std::getenv("XDG_DATA_HOME");
    const char* home = std::getenv("HOME");
    const std::string dir = (xdg && *xdg) ? std::string(xdg) + "/mirage64"
                                          : std::string(home ? home : ".") + "/.local/share/mirage64";
#endif
    std::error_code ec;
    fs::create_directories(dir, ec);
    return dir + "/sdcard.img";
}

static std::vector<uint8_t> ReadPc(const fs::path& p) {
    std::ifstream in(p, std::ios::binary);
    return std::vector<uint8_t>((std::istreambuf_iterator<char>(in)), std::istreambuf_iterator<char>());
}

// The system files (on any card, old or new): added if missing, replaced if this
// build's copy is different. They belong to the machine, like its ROM, and must
// match it: SIDPLAY from before Phase 10 used RAM where the interrupt vectors are now.
static void AddSystemFiles(Fat32& fat, const CardFiles& system) {
    for (const auto& [card_path, pc_path] : system) {
        std::error_code ec;
        if (!fs::exists(pc_path, ec)) continue;
        const std::vector<uint8_t> want = ReadPc(pc_path);
        std::vector<uint8_t> have;
        if (fat.ReadFile(card_path, have) && have == want) continue;   // up to date
        const size_t slash = card_path.find_last_of('/');
        if (slash > 0 && slash != std::string::npos) fat.MakeDir(card_path.substr(0, slash));
        fat.WriteFile(card_path, want);
    }
}

bool EnsureCard(const std::string& path, const std::vector<std::string>& example_dirs, int megabytes,
                std::string* error, const CardFiles& system) {
    std::error_code ec;
    if (fs::exists(path, ec)) {                                     // an old card: just the system files
        FileDevice dev;
        if (dev.Open(path)) {
            Fat32 fat(dev);
            if (fat.Mount()) AddSystemFiles(fat, system);
        }
        return true;
    }
    if (!CreateCardImage(path, megabytes, error)) return false;
    FileDevice dev;
    if (!dev.Open(path)) return false;
    Fat32 fat(dev);
    if (!fat.Mount()) return false;
    AddSystemFiles(fat, system);
    fat.MakeDir("/EXAMPLES");
    fat.MakeDir("/GAMES");
    for (const std::string& d : example_dirs) {
        for (const auto& e : fs::directory_iterator(d, ec)) {
            std::string ext = e.path().extension().string();
            for (char& ch : ext) ch = char(std::toupper(static_cast<unsigned char>(ch)));
            if (ext != ".BAS" && ext != ".PRG") continue;
            fat.WriteFile("/EXAMPLES/" + e.path().filename().string(), ReadPc(e.path()));   // (non-8.3 names are skipped)
        }
    }
    return true;
}
