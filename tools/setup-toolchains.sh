#!/usr/bin/env bash
# ============================================================================
# Install the toolchains this project needs (tools/setup-toolchains.sh)
# ============================================================================
#   tools/setup-toolchains.sh                 everything this project needs
#   tools/setup-toolchains.sh riscv-gcc       just one (oss-cad-suite, riscv-gcc, cc65, emsdk)
#   TOOLCHAINS=~/somewhere tools/setup-toolchains.sh
#
# Installs into $TOOLCHAINS, by default the folder this repository sits in (so
# several projects next to each other share one copy), at the versions the
# project is built and tested with. A toolchain whose folder already exists is
# left alone (delete the folder to reinstall). Then tools/env.sh, and make,
# find them there.
#
# For Linux on x86-64 (WSL 2 included). Needs curl, tar, git, make, gcc and
# sha256sum; the system packages a project needs are listed by `make doctor`
# and in the README (this script never uses sudo).
# ============================================================================
set -euo pipefail

# ---- What this project needs, and the versions it's tested with ----------------
NEEDED="oss-cad-suite cc65"          # + emsdk for the browser version: tools/setup-toolchains.sh emsdk

OSS_CAD_DATE=2026-12-01                       # https://github.com/YosysHQ/oss-cad-suite-build/releases
RISCV_GCC_VERSION=15.2.0-1                    # https://github.com/xpack-dev-tools/riscv-none-elf-gcc-xpack/releases
CC65_COMMIT=2fa92f960                         # https://github.com/cc65/cc65 (built from source)
EMSDK_VERSION=7.0.1                           # https://github.com/emscripten-core/emsdk

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TC="${TOOLCHAINS:-$(dirname "$REPO")}"

say()  { printf '\033[1m%s\033[0m\n' "$*"; }
fail() { printf 'setup-toolchains: %s\n' "$*" >&2; exit 1; }

[ "$(uname -s)" = Linux ] && [ "$(uname -m)" = x86_64 ] ||
    fail "this script installs the Linux x86-64 builds; on other systems install the tools yourself (see the README)"
for t in curl tar git make gcc sha256sum; do
    command -v "$t" >/dev/null || fail "needs '$t' (on Ubuntu: sudo apt-get install -y curl tar git build-essential coreutils)"
done

mkdir -p "$TC"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

install_oss_cad_suite() {
    local d=${OSS_CAD_DATE//-/}
    local url="https://github.com/YosysHQ/oss-cad-suite-build/releases/download/$OSS_CAD_DATE/oss-cad-suite-linux-x64-$d.tgz"
    say "OSS CAD Suite $OSS_CAD_DATE (Verilator, Yosys, nextpnr ...: about 750 MB to download, 2.5 GB unpacked)"
    curl -fL --progress-bar -o "$TMP/oss.tgz" "$url"
    tar -xzf "$TMP/oss.tgz" -C "$TC"               # unpacks as oss-cad-suite/
}

install_riscv_gcc() {
    local base="https://github.com/xpack-dev-tools/riscv-none-elf-gcc-xpack/releases/download/v$RISCV_GCC_VERSION"
    local file="xpack-riscv-none-elf-gcc-$RISCV_GCC_VERSION-linux-x64.tar.gz"
    say "RISC-V GCC (xPack riscv-none-elf-gcc $RISCV_GCC_VERSION)"
    curl -fL --progress-bar -o "$TMP/$file" "$base/$file"
    curl -fsSL -o "$TMP/$file.sha" "$base/$file.sha"
    (cd "$TMP" && sha256sum -c "$file.sha") || fail "the download's checksum is wrong"
    tar -xzf "$TMP/$file" -C "$TMP"
    mv "$TMP/xpack-riscv-none-elf-gcc-$RISCV_GCC_VERSION" "$TC/riscv-gcc"
}

install_cc65() {
    say "cc65 (built from source at $CC65_COMMIT)"
    git clone -q https://github.com/cc65/cc65.git "$TC/cc65"
    git -C "$TC/cc65" checkout -q "$CC65_COMMIT"
    make -C "$TC/cc65" -j"$(nproc)" >/dev/null
}

install_emsdk() {
    say "Emscripten $EMSDK_VERSION (emsdk)"
    git clone -q https://github.com/emscripten-core/emsdk.git "$TC/emsdk"
    (cd "$TC/emsdk" && ./emsdk install "$EMSDK_VERSION" && ./emsdk activate "$EMSDK_VERSION") >/dev/null
}

wanted="${*:-$NEEDED}"
for tc in $wanted; do
    case "$tc" in
        oss-cad-suite|riscv-gcc|cc65|emsdk) ;;
        *) fail "unknown toolchain '$tc' (oss-cad-suite, riscv-gcc, cc65, emsdk)" ;;
    esac
    if [ -e "$TC/$tc" ]; then
        echo "$tc: already in $TC/$tc (delete it to reinstall)"
        continue
    fi
    "install_${tc//-/_}"
    echo "$tc: installed in $TC/$tc"
done
say "Done. 'make doctor' checks everything; 'make run' builds and starts the lab bench."
