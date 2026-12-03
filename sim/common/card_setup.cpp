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

bool EnsureCard(const std::string& path, const std::vector<std::string>& example_dirs, int megabytes,
                std::string* error) {
    std::error_code ec;
    if (fs::exists(path, ec)) return true;
    if (!CreateCardImage(path, megabytes, error)) return false;
    FileDevice dev;
    if (!dev.Open(path)) return false;
    Fat32 fat(dev);
    if (!fat.Mount()) return false;
    fat.MakeDir("/EXAMPLES");
    fat.MakeDir("/GAMES");
    for (const std::string& d : example_dirs) {
        for (const auto& e : fs::directory_iterator(d, ec)) {
            std::string ext = e.path().extension().string();
            for (char& ch : ext) ch = char(std::toupper(static_cast<unsigned char>(ch)));
            if (ext != ".BAS" && ext != ".PRG") continue;
            std::ifstream in(e.path(), std::ios::binary);
            std::vector<uint8_t> data((std::istreambuf_iterator<char>(in)), std::istreambuf_iterator<char>());
            fat.WriteFile("/EXAMPLES/" + e.path().filename().string(), data);   // (non-8.3 names are skipped)
        }
    }
    return true;
}
