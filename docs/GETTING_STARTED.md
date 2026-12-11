# Getting started with Mirage 64

This guide takes you from nothing to the Mirage 64 booting into BASIC on your screen, on Linux, on Windows with WSL,
or as a native Windows program.

## 1. Pick your path

| You have | Path | Result |
|---|---|---|
| **Linux** (Ubuntu/Debian; others work with their own package names) | [Section 2](#2-linux-and-wsl) | the lab bench, tests, browser version |
| **Windows 10/11** | [Section 2](#2-linux-and-wsl) inside **WSL 2** (recommended) | the same, in a normal Windows window, drawn by your GPU |
| **Windows**, and you also want a double-clickable `.exe` | Section 2, then [Section 3](#3-a-native-windows-exe) | `mirage64.exe` (built from WSL with MSYS2) |
| **Windows without WSL** | not yet: [Section 4](#4-windows-without-wsl-planned) | planned |
| just a **browser** | someone runs `make dist` and shares the folder: [Section 5](#5-the-browser-version) | the Mirage 64 in a web page |
| the **real board** (optional) | Section 2, then [Section 6](#6-the-real-board-optional) | the Mirage 64 on a Tang Primer 25K, on your TV |

Why WSL on Windows? WSL 2 runs Linux programs directly on your processor (hardware virtualization, not emulation), so
the simulator is as fast as on Linux. It was measured ~25% faster than the native Windows build (see
[the speed notes](lessons/notes-simulation-speed.md), section 8d).

## 2. Linux and WSL

### 2.1 Windows only: install WSL 2

In **PowerShell as Administrator**:

```powershell
wsl --install -d Ubuntu-24.04
```

Restart when asked, then open **Ubuntu 24.04** from the Start menu and choose a user name and password. Windows 11
(and recent Windows 10) include **WSLg**, so Linux windows appear as normal Windows windows. Keep your graphics driver
(NVIDIA, AMD or Intel) up to date: WSL's GPU support comes with it.

Everything below happens in the Ubuntu terminal.

### 2.2 System packages

```sh
sudo apt update
sudo apt install -y build-essential git python3 python3-pip libsdl2-dev xxd zip
sudo apt install -y clang lld llvm        # optional: a ~5% faster lab bench (used automatically when present)
```

### 2.3 Verilator and Yosys: OSS CAD Suite

The [OSS CAD Suite](https://github.com/YosysHQ/oss-cad-suite-build/releases) bundles Verilator (Verilog -> C++), Yosys
(synthesis, schematics) and the FPGA tools, in one folder. Download the newest `oss-cad-suite-linux-x64-*.tgz`, then:

```sh
mkdir -p ~/tools
tar -xzf ~/Downloads/oss-cad-suite-linux-x64-*.tgz -C ~/tools      # -> ~/tools/oss-cad-suite
```

(In WSL your Windows Downloads folder is `/mnt/c/Users/<you>/Downloads`.)

Ubuntu's own `verilator` package is older than this project was tested with. Use the OSS CAD Suite.

### 2.4 cc65: the 6502 assembler

The kernel ROM and BASIC are assembled with [cc65](https://cc65.github.io/). Build it from source (about a minute):

```sh
git clone https://github.com/cc65/cc65.git ~/tools/cc65
make -C ~/tools/cc65 -j"$(nproc)"
```

### 2.5 Optional: Emscripten (only for the browser version)

```sh
git clone https://github.com/emscripten-core/emsdk.git ~/tools/emsdk
cd ~/tools/emsdk && ./emsdk install latest && ./emsdk activate latest && cd -
```

### 2.6 One script that puts the tools on your PATH

Create `~/tools/mirage64-env.sh`:

```sh
# Mirage 64 toolchain: run `source ~/tools/mirage64-env.sh` in each new terminal
source ~/tools/oss-cad-suite/environment                      # Verilator, Yosys, FPGA tools
export PATH="$HOME/tools/cc65/bin:$PATH"                      # ca65, ld65
[ -f ~/tools/emsdk/emsdk_env.sh ] && source ~/tools/emsdk/emsdk_env.sh >/dev/null 2>&1   # em++ (optional)
```

Then, in every new terminal (or add the line to `~/.bashrc`):

```sh
source ~/tools/mirage64-env.sh
```

Check: `verilator --version`, `yosys -V` and `ca65 --version` all answer.

**Or let make do it.** If `verilator` isn't on your PATH, the Makefile sources an `env.sh` itself, for its own
commands, so plain `make run` works in a fresh terminal. By default it looks for `env.sh` in the folder above the
Mirage 64's (the layout used while building it); anywhere else, name your script: `make run
ENV_SH=$HOME/tools/mirage64-env.sh`. `make shell` opens a terminal with the tools loaded (`exit` leaves it).

### 2.7 Get the code and run it

```sh
git clone --recurse-submodules https://github.com/edster9/mirage64.git
cd mirage64
make run
```

The first build takes about a minute: it records a speed profile for profile-guided optimization and builds again with
it (see [the speed notes](lessons/notes-simulation-speed.md), section 8). After that, builds take seconds.

The lab bench opens and the Mirage 64 boots into BASIC. **Click the screen and type.** (*View > Computer view* hides the
panels.)

Check everything works: `make test` (a few minutes; every suite should say PASS).

### 2.8 WSL notes

- **The window** is a normal Windows window (WSLg). On startup the lab bench prints how it draws:
  `drawing with SDL opengl, Mesa driver d3d12` means your GPU is drawing it (fast). Under WSL the lab bench asks for the
  GPU itself; `GALLIUM_DRIVER=llvmpipe make run` forces software drawing, which costs the simulation ~40%.
- **Your files:** the Ubuntu home folder is `\\wsl$\Ubuntu-24.04\home\<you>` in Windows Explorer; Windows' drives are
  `/mnt/c`, `/mnt/d` ... in Ubuntu.
- **Drag and drop** from Explorer into a WSL window doesn't work (a WSL limitation): use *File > Open program* (a
  built-in file browser), or the browser version, which takes dropped files.
- **The browser version**: `make serve` in WSL, then open `http://localhost:8064` in your Windows browser.

## 3. A native Windows `.exe`

`make win` builds the lab bench as a real Windows program with **MSYS2**'s MinGW-w64 compiler. Verilator, cc65 and Yosys
still run in WSL (Section 2): they translate the Verilog to C++ and assemble the ROMs; the Windows compiler then builds
the program.

1. Install [MSYS2](https://www.msys2.org/) to the default `C:\msys64`.
2. Open **MSYS2 MINGW64** from the Start menu and install the compiler and SDL2:

   ```sh
   pacman -S --needed mingw-w64-x86_64-gcc mingw-w64-x86_64-SDL2 mingw-w64-x86_64-pkgconf
   ```

3. In WSL, in the `mirage64` folder (with `source ~/tools/mirage64-env.sh` done):

   ```sh
   make win                    # plain build, about 1 minute
   make win WIN_PGO=pgo        # profile-guided: ~20% faster, about 2 minutes
   ```

4. Run **`C:\temp\mirage64-win\mirage64.exe`** (double-click it).

The folder is self-contained: `mirage64.exe`, its DLLs, and the ROM and font files (`build\`, `sw\`) next to it. Copy the
whole folder to put it elsewhere. (The `vobj\`, `sim\`, `imgui\` ... folders are only the sources it was built from.)
Options: `make win WIN_DIR=/mnt/d/mirage64` builds in `D:\mirage64`; `WIN_MSYS=/mnt/c/path/to/msys64/usr/bin/bash.exe`
if MSYS2 isn't in `C:\msys64`. The layout is saved in `%APPDATA%\mirage64\layout.ini`. `--term` (BASIC in a console)
is Linux only.

## 4. Windows without WSL (planned)

Not supported yet. The pieces exist: MSYS2 has Verilator (`mingw-w64-x86_64-verilator`), Yosys
(`mingw-w64-x86_64-yosys`), `make` and `xxd` (in `vim`); cc65 publishes Windows binaries. What's missing is a build that
runs entirely inside MSYS2 and has been tested there. Until then, use WSL (Section 2).

## 5. The browser version

Needs Emscripten (Section 2.5).

```sh
make web && make serve          # then open http://localhost:8064
make dist                       # build/dist/ + build/mirage64-web.zip: runs on any web server
```

`make serve` sends two HTTP headers that let the simulator run on its own thread in the browser (a Web Worker). Any other
web server works too: the page then falls back to a single-threaded build by itself (about 25% slower).

The browser test (`make test-web`) drives headless Chromium with Playwright:

```sh
/usr/bin/python3 -m pip install --user --break-system-packages playwright
/usr/bin/python3 -m playwright install --with-deps chromium
```

## 6. The real board (optional)

Everything above needs no hardware. To run the Mirage 64 on a real FPGA:

- **Hardware:** a Sipeed **Tang Primer 25K** with its dock; the Sipeed SDRAM module (on the 40-pin header); from Sipeed's
  PMOD kit the DVI/HDMI module and the TF-card module; optionally the Sipeed game module (two PS2-style pads). A USB
  keyboard goes into the dock's USB-A port, the PC into its USB-C port.
- **Gowin EDA** (Windows): the board's bitstream is built by Gowin's own tools. The **Education edition** is free and
  supports the Primer 25K's chip: download it from gowinsemi.com, and ask Gowin for an education license (it arrives by
  email at once; check the spam folder). The build runs it from WSL, headless; it expects it in
  `C:\Gowin\Gowin_V1.9.12.04_x64` (or set `GW_SH=/mnt/c/.../IDE/bin/gw_sh.exe`).
- **openFPGALoader** loads the bitstream: it comes with the OSS CAD Suite (2.3).
- **WSL:** the board's USB port must be handed to WSL with [usbipd-win](https://github.com/dorssel/usbipd-win): once,
  in an administrator terminal, `usbipd bind --busid <id>`; then `usbipd attach --wsl --busid <id> --auto-attach`.

```sh
make board          # build/board/serial.fs (about 5 minutes; reports in build/board/)
make prog           # load it into the FPGA (until power-off)
make flash          # or write it into the board's flash: it starts by itself at every power-up
make term           # a terminal on the board's serial port (~. quits)
```

At the BASIC prompt, `PRINT PEEK(54790);PEEK(54791)` answers `2  250` on the board (built by Gowin's tools, 25.0 MHz)
and `0  252` in the simulator.

## 7. Choices and troubleshooting

| | |
|---|---|
| `verilator not found` / `ca65 not found` | run `source ~/tools/mirage64-env.sh` in this terminal (2.6) |
| `BASIC sources missing`, missing `imgui.h` | the submodules aren't there: `git submodule update --init` |
| slow lab bench window under WSL | the startup message should say `d3d12`; update your Windows graphics driver |
| compiler | `make sim` uses clang + PGO if clang, `lld` and `llvm-profdata` are installed, else gcc + PGO. `make sim COMPILER=gcc` or `PGO=0` to choose; switching rebuilds everything |
| speed | `./build/native/mirage64 --bench` measures the simulator; `make run` then `POKE 54785,3` runs the 6502 at 25 MHz |
| sound | the lab bench plays through your PC's speakers (in WSL: WSLg's audio; `--no-sound` for none). Slower than real time it keeps the pitch and plays slower; *Tools > Sound chip > Record* for the exact sound. In the browser, sound starts after your first click or key (browsers require that) |
| `m64` (Mirage Link) | `make m64`, then with the lab bench running: `build/tools/m64 ls`. It connects to `localhost:6464`; `make run` and `mirage64 --serve` listen there (`--link-port N`, `--no-link`). Another lab bench already on 6464: the second one says "Mirage Link off" |
| the SD card | the lab bench's card is `~/.local/share/mirage64/sdcard.img` (Windows: `%APPDATA%\mirage64`), made on the first run; `--sd FILE` / `--no-sd`; *Tools > SD card*; `make m64` builds the PC tool (`build/tools/m64 img ls card.img`) |
| start over | `make clean` (removes `build/`; your SD card image stays) |

## 8. Tested with

| | Version |
|---|---|
| OS | Ubuntu 24.04 (WSL 2 on Windows 11), Intel Core Ultra 9 185H, NVIDIA RTX 4050 |
| Verilator / Yosys | 5.055 / 0.71 (OSS CAD Suite) |
| Gowin EDA | 1.9.12.04, Education license (the board) |
| cc65 | 2.19 (built from git) |
| Compilers | gcc 13.3, clang 18.1 (Linux); MinGW-w64 gcc 15.2 (Windows, MSYS2) |
| SDL2 | 2.30 (Ubuntu), 2.32 (MSYS2) |
| Emscripten | 7.0.1 |
