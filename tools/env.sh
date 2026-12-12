# ============================================================================
# Mirage 64 — the toolchains this project needs, in one shell (tools/env.sh)
# ============================================================================
#   source tools/env.sh            (bash or zsh; or just use make: it loads this itself)
#
# Looks for the toolchains in $TOOLCHAINS, by default the folder this repository
# sits in (put the toolchains next to the project: tools/setup-toolchains.sh
# installs them there):
#
#   $TOOLCHAINS/oss-cad-suite/   the OSS CAD Suite: Verilator, Yosys, openFPGALoader ...
#   $TOOLCHAINS/cc65/            cc65: the 6502 assembler and linker (ca65, ld65)
#   $TOOLCHAINS/emsdk/           Emscripten (only for the browser version: make web)
#
# A tool already on your PATH wins: nothing is added for it. Missing folders are
# skipped quietly; `make doctor` says what's missing and how to get it.
# ============================================================================

if [ -n "${ZSH_VERSION-}" ]; then
    _M64_REPO="$(cd "$(dirname "${(%):-%x}")/.." && pwd)"
else
    _M64_REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
fi
_M64_TC="${TOOLCHAINS:-$(dirname "$_M64_REPO")}"

# The OSS CAD Suite: its own script sets PATH, VERILATOR_ROOT and friends.
if ! command -v verilator >/dev/null 2>&1 && [ -f "$_M64_TC/oss-cad-suite/environment" ]; then
    . "$_M64_TC/oss-cad-suite/environment"
fi

# cc65, built from source: its bin/ on the PATH.
if ! command -v ca65 >/dev/null 2>&1 && [ -d "$_M64_TC/cc65/bin" ]; then
    export CC65_HOME="$_M64_TC/cc65"
    export PATH="$CC65_HOME/bin:$PATH"
fi

# Emscripten (optional): its own script, quietly.
if ! command -v em++ >/dev/null 2>&1 && [ -f "$_M64_TC/emsdk/emsdk_env.sh" ]; then
    export EMSDK_QUIET=1
    . "$_M64_TC/emsdk/emsdk_env.sh" >/dev/null 2>&1
fi

unset _M64_REPO _M64_TC
