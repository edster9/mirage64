// ============================================================================
// Mirage 64 — which chips this simulation build has (sim/common/build_profile.h)
// ============================================================================
// `make run PROFILE=lean` or `make run NO="sound sprites"` builds the lab bench
// with some chips left out (system_top.v's HAS_* parameters), for speed. The
// same choice reaches the C++ as MIRAGE_NO_* defines, so the lab bench can say
// what's missing: in the window title, on the board panel, on the schematic.
// ============================================================================
#pragma once
#include <cstring>
#include <string>

namespace build {

#ifdef MIRAGE_NO_SOUND
constexpr bool kSound = false;
#else
constexpr bool kSound = true;
#endif
#ifdef MIRAGE_NO_SPRITES
constexpr bool kSprites = false;
#else
constexpr bool kSprites = true;
#endif
#ifdef MIRAGE_NO_LAYER0
constexpr bool kLayer0 = false;
#else
constexpr bool kLayer0 = true;
#endif
#ifdef MIRAGE_NO_PADS
constexpr bool kPads = false;
#else
constexpr bool kPads = true;
#endif

constexpr bool kFull = kSound && kSprites && kLayer0 && kPads;

// "sound, sprites" (what's left out), or "" for the whole machine
inline std::string LeftOut() {
    std::string s;
    auto add = [&](bool has, const char* name) {
        if (!has) s += (s.empty() ? "" : ", ") + std::string(name);
    };
    add(kSound, "sound");
    add(kSprites, "sprites");
    add(kLayer0, "layer 0");
    add(kPads, "gamepads");
    return s;
}

// Is this schematic chip (by instance name) in this build?
inline bool Fitted(const char* id) {
    if (!std::strcmp(id, "sid")) return kSound;
    if (!std::strcmp(id, "gamepad")) return kPads;
    return true;
}

}  // namespace build
