#!/bin/bash
# ============================================================================
# Mirage 64 — native Windows build (sim/windows/build.sh), run in MSYS2 MINGW64
# ============================================================================
# `make win` (on the WSL side) translates the Verilog to C++ with Verilator,
# copies everything into a Windows folder (default C:\temp\mirage64-win) and
# runs this script there with MSYS2's MinGW-w64 gcc + SDL2:
#
#   ./build.sh          plain -O3 build
#   ./build.sh pgo      profile-guided: instrumented build, short benchmark, rebuild
#
# Result: mirage64.exe + the DLLs it needs, runnable from Explorer too.
# ============================================================================
set -e
cd "$(dirname "$0")"

compile_all() {   # $1 = extra flags
    local opt="-O3 -march=native -flto=auto $1"
    local defs="-DVERILATOR=1 -DVM_COVERAGE=0 -DVM_SC=0 -DVM_TIMING=0 -DVM_TRACE=0 -DVM_TRACE_FST=0 \
                -DVM_TRACE_VCD=0 -DVM_TRACE_SAIF=0 -DVM_VPI=0"
    local inc="-Ivobj -Iverilator/include -Iverilator/include/vltstd -Isim/common -Igen -Iimgui -Iimgui/backends \
               $(sdl2-config --cflags | sed 's/-Dmain=SDL_main//')"
    mkdir -p obj
    rm -f obj/*.o
    ls vobj/*.cpp verilator/include/verilated.cpp verilator/include/verilated_threads.cpp sim/common/*.cpp \
       sim/native/main.cpp sim/native/term_mode.cpp sim/windows/win_stubs.cpp imgui/imgui.cpp imgui/imgui_draw.cpp imgui/imgui_tables.cpp \
       imgui/imgui_widgets.cpp imgui/backends/imgui_impl_sdl2.cpp imgui/backends/imgui_impl_sdlrenderer2.cpp |
      xargs -P "$(nproc)" -I{} sh -c 'g++ '"$opt"' -std=c++17 -include cstdint '"$defs"' '"$inc"' \
                                     -c {} -o obj/$(echo {} | tr "/" "_").o || exit 255'
    # (console program: no -mwindows, so --bench output appears; no SDL_main either)
    g++ $opt obj/*.o -o mirage64.exe $(sdl2-config --libs | sed -e 's/-mwindows//' -e 's/-lSDL2main//') \
        -lws2_32 -static-libgcc -static-libstdc++
}

if [ "$1" = "pgo" ]; then
    echo "Windows build: PGO step 1 (instrumented)..."
    rm -rf pgo
    compile_all "-fprofile-generate=pgo -fprofile-update=single"
    cp /mingw64/bin/SDL2.dll /mingw64/bin/libwinpthread-1.dll . 2>/dev/null || true
    ./mirage64.exe --bench --short > /dev/null
    echo "Windows build: PGO step 2 (with the profile)..."
    compile_all "-fprofile-use=pgo -fprofile-partial-training -Wno-missing-profile -Wno-coverage-mismatch"
else
    compile_all ""
fi
# The DLLs mirage64.exe needs (from MSYS2), next to it.
for dll in $(ldd mirage64.exe | grep -i '/mingw64/' | awk '{print $3}'); do cp -u "$dll" .; done
echo "Built: $(pwd -W)/mirage64.exe   ($(gcc --version | head -1))"
