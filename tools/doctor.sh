#!/usr/bin/env bash
# ============================================================================
# Mirage 64 — is everything this project needs here? (tools/doctor.sh)
# ============================================================================
# Run by `make doctor` (after make has loaded tools/env.sh, so the toolchains
# next to the repository count). Lists each need, found or missing, and how to
# get what's missing. Exit code 1 if something REQUIRED is missing.
# ============================================================================
cd "$(dirname "${BASH_SOURCE[0]}")/.."

missing=0
ok()   { printf '  \033[32mok\033[0m       %-30s %s\n' "$1" "$2"; }
miss() { printf '  \033[31mMISSING\033[0m  %-30s %s\n' "$1" "$2"; missing=1; }
opt()  { printf '  \033[33moptional\033[0m %-30s %s\n' "$1" "$2"; }
ver()  { "$@" 2>/dev/null | head -1; }

APT="sudo apt-get install -y build-essential git python3 libsdl2-dev xxd zip"

echo "System packages (Ubuntu / Debian / WSL 2: $APT)"
command -v g++ >/dev/null         && ok "g++ (C++17)" "$(ver g++ --version)"          || miss "g++ (C++17)" "build-essential"
command -v make >/dev/null        && ok "make" "$(ver make --version)"                 || miss "make" "build-essential"
command -v sdl2-config >/dev/null && ok "SDL2 (development)" "$(sdl2-config --version)" || miss "SDL2 (development)" "libsdl2-dev"
command -v python3 >/dev/null     && ok "python3" "$(ver python3 --version)"           || miss "python3" "python3"
command -v git >/dev/null         && ok "git" "$(ver git --version)"                   || miss "git" "git"
command -v xxd >/dev/null         && ok "xxd" "found"                                  || miss "xxd" "xxd"
command -v zip >/dev/null         && ok "zip" "found"                                  || miss "zip" "zip"

echo "Toolchains (tools/setup-toolchains.sh installs them next to the repository)"
command -v verilator >/dev/null && ok "Verilator 5" "$(ver verilator --version)" \
    || miss "Verilator 5" "the OSS CAD Suite: tools/setup-toolchains.sh oss-cad-suite"
command -v yosys >/dev/null && ok "Yosys" "$(ver yosys -V)" \
    || miss "Yosys" "the OSS CAD Suite: tools/setup-toolchains.sh oss-cad-suite"
command -v ca65 >/dev/null && command -v ld65 >/dev/null && ok "cc65 (ca65, ld65)" "$(ca65 --version 2>&1 | head -1)" \
    || miss "cc65 (ca65, ld65)" "tools/setup-toolchains.sh cc65"

echo "Git submodules (git submodule update --init)"
for m in third_party/imgui third_party/6502_tests third_party/msbasic; do
    [ -n "$(ls -A "$m" 2>/dev/null)" ] && ok "$m" "present" || miss "$m" "git submodule update --init"
done

echo "Optional"
[ -n "${DISPLAY-}${WAYLAND_DISPLAY-}" ] && ok "a display (make run)" "${WAYLAND_DISPLAY:-$DISPLAY}" \
    || opt "a display (make run)" "make run opens a window (WSL 2: WSLg); make test needs none"
command -v em++ >/dev/null && ok "Emscripten (make web)" "$(ver em++ --version | cut -c1-50)" \
    || opt "Emscripten (make web)" "tools/setup-toolchains.sh emsdk"
command -v clang++ >/dev/null && ok "clang + lld (a faster build)" "$(ver clang++ --version | cut -c1-40)" \
    || opt "clang + lld (a faster build)" "sudo apt-get install -y clang lld llvm"
command -v convert >/dev/null && ok "ImageMagick (make screenshots)" "$(ver convert --version | cut -c1-40)" \
    || opt "ImageMagick (make screenshots)" "sudo apt-get install -y imagemagick"
{ /usr/bin/python3 -c "import markdown" 2>/dev/null || python3 -c "import markdown" 2>/dev/null; } \
    && ok "Python markdown (make site)" "installed" || opt "Python markdown (make site)" "sudo apt-get install -y python3-markdown"
command -v openFPGALoader >/dev/null && ok "openFPGALoader (the board)" "found" \
    || opt "openFPGALoader (the board)" "the OSS CAD Suite (docs/GETTING_STARTED.md, section 6)"

if [ $missing = 0 ]; then
    echo; echo "Everything required is here: make run (the lab bench), make test (every test)."
else
    echo; echo "Something required is missing (above). Then: make doctor again."
fi
exit $missing
