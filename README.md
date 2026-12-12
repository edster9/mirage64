# Mirage 64

**Read the story: <https://edster9.github.io/mirage64/>** (the blog, day by day: [blog/](blog/README.md); the
lessons behind each step: [docs/lessons/](docs/lessons/))

**A home-designed 8-bit computer:** a 6502 CPU, 64K of memory, its own video chip, Microsoft BASIC, built entirely as
synthesizable Verilog, then run in a software "lab bench" (natively on Linux/WSL, and in the browser via WebAssembly)
with the tools to look inside it while it runs. The same Verilog runs on a real FPGA board, a Sipeed Tang Primer 25K,
with HDMI, an SD card, a USB keyboard, two gamepads and 2 MB of SDRAM.

![Mirage 64 running BASIC](docs/lessons/img/phase-06-keyboard.png)

The idea behind it: **what if Commodore's 8-bit line had kept going** past the Commodore 64, the 128 and the
cancelled 65? The same soul (a 6502, BASIC at power-on, a SID), a few steps further.

It's also a **teaching project**: every phase comes with a lesson that explains what was built and why
([docs/lessons/](docs/lessons/)), and the [roadmap](ROADMAP.md) keeps the plan and every design decision. The whole
story, day by day, is a blog: [How I Used Claude to Build a Retro 64K Computer](blog/README.md).

## What's inside

| Part | What it is |
| --- | --- |
| **CPU** | NMOS 6502, cycle-exact (Arlet Ottens' Verilog core), 3.15 MHz at power-on, switchable up to 25 MHz |
| **Memory** | 64 KB RAM; 8 KB BASIC ROM at `$A000`, 8 KB kernel ROM at `$E000` (with RAM underneath, C64-style); 2 MB banked RAM through an 8 KB window |
| **Video chip** | VERA-style (like the Commander X16), at `$D000`: its own 128 KB of video memory reached through two data ports, 80×30 or 40×30 text, two layers of tiles or bitmaps (1-8 bits a pixel, 320×240 or 640×480, smooth scrolling), 64 hardware sprites, raster interrupts, 256 colours from 4096; VGA in the simulator, HDMI on the board |
| **Blitter** | at `$D800`: draws into video memory while the CPU works: fills, copies from main RAM (through its second port) or within video memory, stretched, shrunk or mirrored on the way (16.8 fixed-point steps), see-through bytes or 4-bit pixels, Bresenham lines, filled shapes from edge tables. MAZE3DB, SPIN3DB and ARENA run at 60 fps with it |
| **Math unit** | at `$D300`: 16 x 16 multiply (2 clocks, on the FPGA's DSP blocks), 32 / 16 divide, multiply-accumulate |
| **Serial port** | UART at `$D100`: 115200 baud, a 256-byte receive and a 16-byte send buffer, RTS/CTS flow control; a BREAK on the line resets the board |
| **Mirage Link** | the PC drives a running Mirage 64 over the serial cable: `m64 put/get/ls/run/reset` (a ~300-byte server in the kernel) |
| **Keyboard** | controller at `$D200` for a USB keyboard: key-event queue, typematic repeat, "key held" bits for games |
| **Sound chip** | **SID-compatible** (the Commodore 64's) at `$D400`: 3 voices, triangle/saw/pulse/noise, ring mod, sync, ADSR, a resonant filter; on the C64's exact clock, so C64 music plays at the right pitch and tempo. 48 kHz 16-bit out (HDMI audio on the board) |
| **Gamepads** | two PlayStation pads at `$D700` (the real protocol on the wires) |
| **Timers** | the C64 CIA's timers A and B at `$DC00` (the beat for music players, IRQ) and again at `$DD00` on the NMI (sampled sound, speech); ROMs can be switched off (`$D604`), also C64-style through `$01` (the 6510 port, opt-in); Page Up = the C64's RESTORE key |
| **SD card** | SPI controller at `$D500`; the kernel's DOS reads and writes **FAT32** (folders, 8.3 names), so cards move between the Mirage 64 and any PC |
| **Kernel** | screen and keyboard drivers, a **C64-style screen editor**, a machine-language monitor, and a **DOS** (files, folders: a jump-table API for programs) |
| **BASIC** | Microsoft BASIC (from [mist64/msbasic](https://github.com/mist64/msbasic)), 38,655 bytes free, with `LOAD`, `SAVE`, `RUN "X"`, `DIR`, `CD`, `MKDIR`, `DEL`, `REN` |

Memory map: RAM `$0000-$9AFF` + `$C000-$CFFF` · DOS `$9B00-$9FFF` · BASIC `$A000-$BFFF` · I/O `$D000-$DFFF` · kernel `$E000-$FFFF`.

## Demos and games

On the SD card (in the lab bench, the browser and on the board):

| | |
| --- | --- |
| `RUN "GAMES/PATROL"` | **MIRAGE PATROL**: an original side-scrolling shooter: layers, sprites, raster splits, SID music, gamepads |
| `RUN "GBASIC"`, then `RUN "ROCKRAIN"` | **ROCK RAIN**: a 60 fps arcade game written in plain BASIC (about 50 lines), with the graphics BASIC's sprites, collisions, joystick and sound |
| `RUN "GAMES/STARLANE"` | **STARLANE** (milestones 1-2 of our flagship): an Elite-style space game in solid 3D: fly with the analog sticks (or the keyboard), flight assist or Newtonian, a cockpit with a 3D scanner, pirate waves, lasers; dock at a spinning station (by hand or with a docking computer), trade 10 goods, scoop cargo, buy equipment; an original title theme |
| `RUN "GAMES/CHASE"` | **CIRCUIT CHASE**: our own maze chase: BLIP, a spark on a circuit board, against four glitches with their own ways of hunting (arrows/WASD/pad; it talks if `CHASE/READY.SMP` and `CHASE/OVER.SMP` are on the card) |
| `RUN "ZORK"` | **Zork I, II, III** on our own Z-machine |
| `RUN "DEMOS/SPIN3D"` | **SPIN3D**: a 3D benchmark: wireframe and solid cubes, solids and spaceships, measured as they spin (an Elite-style scene at 60 fps) |
| `RUN "DEMOS/MAZE3D"` | **MAZE3D**: a Wolfenstein 3D-style first-person maze with textured walls (a raycaster, ~28 fps) |
| `RUN "DEMOS/MAZE3DB"`, `"DEMOS/SPIN3DB"` | the same, drawn by the blitter: 60 fps |
| `RUN "DEMOS/ARENA"` | **ARENA**: a top-down mini game, everything drawn by the blitter: walk round, collect gems, add creatures (100+ at 60 fps) |
| `RUN "HILLS"`, `RUN "BALLS"`, `RUN "BARS"` | parallax scrolling, 32 sprites, raster bars |
| `RUN "SIDPLAY"` | plays C64 music: a menu of the tunes in `MUSIC/` (up/down, Enter) |

(The lab bench simulates the hardware gate by gate, slower than the real thing: the demos run in slow motion there.)

## The lab bench

The simulator is a workbench for the computer, built with Dear ImGui:

- **VGA monitor:** the Mirage 64's screen. **Click it and your PC keyboard becomes its keyboard.**
- **Serial terminal:** the computer's serial console (paste whole BASIC programs; flow control keeps up).
- **Schematic:** the whole computer drawn from its own Verilog, live. Wires show their logic levels, buses their values,
  chips glow as the CPU uses them; pause and watch the address decoder pick a chip each cycle.
- **6502 CPU:** registers, disassembly, breakpoints, step by cycle / instruction / over / out.
- **Tools:** memory viewer and editor, execution history, a logic analyzer, watchpoints, the video chip's registers,
  palette and font.
- **Mirage 64 board:** LEDs, switches, reset, clock control, simulation speed.
- **Tools > SD card:** the card seen from the PC: browse, add files from the PC, save them to the PC, run, delete, eject.
- **Mirage Link:** the lab bench offers its serial port at `localhost:6464`, so `m64` talks to it exactly as it will to
  the real board's USB-serial adapter.
- **Tools > Sound chip:** each voice's note, waveform, envelope; the filter, the timer; an oscilloscope; **Record**
  the exact sound and play it at true speed or save a WAV. Live, the sound keeps its pitch while the simulation runs
  slower than real time (it plays slower instead).

![The Schematic tab](docs/lessons/img/phase-06b-schematic.png)

Panels dock, stack as tabs or float; the layout, window size and settings are remembered
(`~/.config/mirage64/layout.ini`; in the browser, localStorage). **View > Reset layout** restores the default.

## Quick start

**Full instructions for Linux, Windows (WSL) and a native Windows `.exe`: [docs/GETTING_STARTED.md](docs/GETTING_STARTED.md).**
The short version, on Ubuntu or in WSL 2 on Windows:

```sh
sudo apt install -y build-essential git python3 libsdl2-dev xxd zip   # (+ clang lld llvm: optional, ~5% faster)
git clone --recurse-submodules https://github.com/edster9/mirage64.git
cd mirage64
tools/setup-toolchains.sh   # the OSS CAD Suite (Verilator, Yosys) and cc65, next to the repo (~3 GB)
make doctor                 # checks everything; says what is missing and how to get it
make run
```

| Your system | How | |
| --- | --- | --- |
| Linux | the guide, section 2 | lab bench, tests, browser version |
| Windows 10/11 | **WSL 2** (the guide, section 2): Linux windows appear as Windows windows, drawn by your GPU | recommended: the fastest |
| Windows, double-clickable `.exe` | WSL + MSYS2: `make win` (the guide, section 3) | `C:\temp\mirage64-win\mirage64.exe` |
| Windows without WSL | planned (the guide, section 4) | |
| any browser | `make web && make serve`, or share `make dist`'s folder | |

**Run:**

```sh
make run                               # build + open the lab bench
./build/native/mirage64 --term         # or: BASIC right here in your terminal (Ctrl+C quits)
make web && make serve                 # browser version at http://localhost:8064
make dist                              # the browser version in one folder + zip (build/dist/)
make win                               # a native Windows .exe via MSYS2 MinGW-w64 (C:\temp\mirage64-win)
make m64                               # the PC-side tool: build/tools/m64 (Mirage Link + card images)
./build/native/mirage64 --serve        # no window: a Mirage 64 for m64 / scripts (--sd CARD.img)
./build/native/mirage64 --sd ~/.local/share/mirage64/sdcard.img --wav out.wav --seconds 30 --type 'RUN"SIDPLAY"\n\n'   # record the exact sound (the menu's first tune)
```

**Test and inspect:**

```sh
make test                              # all PASS/FAIL tests below (except test-web)
make test-cpu                          # Klaus Dormann's 6502 functional test
make test-serial                       # BASIC, monitor, serial port: FIFO, flow control, baud tolerance
make test-video                        # the video chip: every pixel vs. a reference renderer
make test-keyboard                     # keyboard controller, kernel driver, screen editor
make test-schematic                    # the Schematic tab matches the hardware
make test-programs                     # loading .bas/.prg files, Save program
make test-sd                           # the SD card + FAT32 DOS, on two kinds of card
make test-link                         # Mirage Link: memory, calls, files, reset by BREAK
make test-sound                        # the sound chip at the audio pins, the timer, ROMs off, SIDPLAY
make test-irq                          # interrupts: raster/VSYNC/timer at the pins, the kernel's handler, BARS
make test-pad                          # the gamepad controller on the wires, every button, unplugging
make test-game                         # MIRAGE PATROL plays itself through the simulated pads
make test-zork                         # Zork I-III on our Z-machine vs. a reference, character for character
make test-sdram16 test-board-sys       # the board's SDRAM controller, and the board's whole computer, on a simulated chip
make test-hdmi                         # HDMI with sound, decoded like a TV's receiver would
make test-hdmi-sound                   # MIRAGE PATROL's real music through HDMI, saved as WAVs
make prof6502 PRG=... AS=...           # where a 6502 program spends its time, routine by routine
make zref && build/tools/zref third_party/zork/zork1.z3   # the reference Z-machine: play in the terminal
make speed                             # simulation speed: BASIC idle, printing, the game (PROFILE=lean too)
make prof WORKLOAD=game                # where the simulation's time goes, by chip and signal
make test-web                          # the browser version in headless Chromium (needs Playwright)
make lint                              # strict Verilog check
make board && make prog / make flash   # the board's build (Gowin's tools), into the FPGA (or its flash: boots at power-on)
make board-run PRG=x.prg [SAVE=DIR/X.PRG]   # a program onto the real board over serial (and onto its card)
make wave                              # record every signal -> build/wave/capture.fst (GTKWave)
make schematic MODULE=sysctl           # draw one module's gates -> build/schematics/*.svg
./build/native/mirage64 --bench        # simulation speed
```

## Using it

**Two views:** the **Computer view** is just the Mirage 64's screen (the browser version opens in it); the **lab bench**
shows the panels. Switch with *View > Computer view* / the *Lab bench* button. F11: full screen.

**Programs in and out:** drop a `.bas` (BASIC listing, typed in for you) or `.prg` (machine code: 2-byte load address +
code) on the window, or use *File > Open* / *Examples* (`sw/examples/`). **Ctrl+V** pastes. *File > Save program* saves
the BASIC program in memory as a `.bas` file. Write your own machine code: `sw/examples/hello_mc.s` -> `make examples` ->
`build/examples/hello_mc.prg` -> drop it -> `SYS 49152`.

**The SD card** (the lab bench's own: `~/.local/share/mirage64/sdcard.img`, made with the examples; `--sd FILE` for
another): `DIR`, `CD "EXAMPLES"`, `RUN "GUESS"`, `SAVE "MINE"`, `LOAD "MINE"`, `SAVE "MINE.BAS"` (a text listing). A
`BOOT.PRG`/`BOOT.BAS` on the card starts at power-on.

**Music:** `RUN "SIDPLAY"` shows a menu of the `.sid` files in `MUSIC/`, with each tune's title and composer: choose
with up/down (or W/S, or the pad), Enter (or CROSS) plays, N/P change the song, Q goes back to the menu, Q again to
BASIC. `MUSIC/DEMO` is an original tune; C64 tunes from the [High Voltage SID Collection](https://www.hvsc.c64.org/)
play too, RSID tunes included: copy them onto the card (`m64 put Commando.sid MUSIC/`, *Tools > SD card*, or on the
board `make board-link` then `m64 --port localhost:6465 put ...`). Grey ones don't fit (below `$0800` or into the I/O
page). Sampled speech plays too (Ghostbusters' "Ghostbusters!", through timer 2's NMI; `MUSIC/DIGI` is an original
test of it). Some tunes never return from INIT (they run the game's own main loop: Ghostbusters, Arkanoid's first
songs): **Page Up** (the C64's RESTORE key) always brings you back to the menu.

**Speech in your own programs** (the way C64 games talked): turn any WAV into 4-bit samples on the PC,
`python3 sw/tools/wav2smp.py me.wav VOICE.SMP`, copy it onto the card, then in the graphics BASIC (`RUN "GBASIC"`):
`SAMPLE "VOICE.SMP",20` loads it into banked RAM (bank 20 on), `SAMPLE 20` plays it while your program runs on,
`SAMPLE 0` stops. `RUN "TALK"` is an example. From assembly: the core engine's BLOAD ($8018) and SAMPLE ($801B).

**Games in BASIC** (the graphics BASIC, version 2): `SPRITE n,x,y[,image[,colors]]` (`SPRITE n` hides it),
`SPRDEF image,row,"..1199AA.."` (16 pixels a row: `.` see-through, 1-9 and A-F colors), `HIT(a,b)` (do two sprites
touch?), `JOY(n)` (1 up, 2 down, 4 left, 8 right, 16 fire: the pad, or the arrows and SPACE), `KEY(code)`, `VSYNC` (wait
for the next picture: 60 a second), `SOUND voice,note,wave[,length]`, `VOLUME v`, `LOCATE row,col`, `PALETTE
n,r,g,b`, plus `GRAPHICS`, `CLS`, `COLOR`, `PLOT`, `LINE`, `BOX`, `FILL`, `CIRCLE`, `PAD(n)`, `SAMPLE`. `RUN "ROCKRAIN"`
is a whole game in about 50 lines; it runs at 60 frames a second.

**From the PC, while it runs** (Mirage Link; start the lab bench, then in another terminal):

```sh
build/tools/m64 ls                      # the card's root directory
build/tools/m64 put game.prg GAMES/     # copy a file onto the card
build/tools/m64 run game.prg            # reset, copy, RUN it
build/tools/m64 get GAMES/HI.BAS        # copy a file off the card
build/tools/m64 reset                   # even if a program has hung
build/tools/m64 peek C000 40            # memory (also poke, sys, type)
```

It boots into Microsoft BASIC on its own screen (40 columns: `POKE 53256,1`). Click the screen and type. The screen
editor works like a C64's: cursor up into a `LIST`, change a line, press Enter.

```
MIRAGE 64 BASIC V1.0
COPYRIGHT 1977 BY MICROSOFT CO.
 38655 BYTES FREE

READY.
10 PRINT "HELLO"
20 GOTO 10
RUN                          (Ctrl+C stops it)
```

**The machine-language monitor:** `SYS 65522` (type `?` for help):

```
*0300: A9 41 20 E3 FF 60     store a program: LDA #'A'  JSR CHROUT  RTS
*0300R                       run it -> prints A
*D600: FF                    memory-mapped I/O: all 8 LEDs on
*A000.A01F                   show a range of memory (here: the start of the BASIC ROM)
*A003R                       back to BASIC, program kept
```

Faster CPU: `POKE 54785,3` (25 MHz). The simulator runs at roughly 40–45% of real hardware speed, so the 3 MHz
default feels like ~1.3 MHz; 25 MHz feels like ~10 MHz. (Under WSL the lab bench draws with the GPU through Mesa's
`d3d12` driver; `GALLIUM_DRIVER=llvmpipe` forces software drawing, which costs the simulation ~40%.)

## Status

| Phase | | |
| --- | --- | --- |
| 0–2b | workbench, virtual VGA monitor, 6502 + memory, debugger | ✔️ |
| 3–4 | serial port + monitor ROM, Microsoft BASIC | ✔️ |
| 5–6 | the video chip, keyboard + screen editor | ✔️ |
| 6b | live Schematic tab | ✔️ |
| 7 | Computer view, programs in and out, the browser on two threads | ✔️ |
| — | performance pass: 7.3 → 11.4 MHz simulated; lab bench window 4 → 10.8 MHz | ✔️ |
| 8 | SD card + FAT32 DOS: `LOAD`/`SAVE`/`DIR`/folders, the SD card panel, the `m64` tool | ✔️ |
| 8b | Mirage Link: `m64 put/get/run/reset` to a running Mirage 64 over the serial cable | ✔️ |
| 9 | SID-compatible sound chip, C64 timer, SIDPLAY: C64 music | ✔️ |
| 10a | interrupts: timer + raster + VSYNC, the kernel's handler, raster bars, interrupt-driven C64 tunes | ✔️ |
| 10b | graphics layers: two layers of text, tiles or bitmaps, smooth scrolling; the HILLS parallax demo | ✔️ |
| 10c | 64 hardware sprites: depth against the layers, collisions; the BALLS demo | ✔️ |
| 10d | two PS2 gamepads ($D700, the real protocol); MIRAGE PATROL, an original shooter | ✔️ |
| — | speed pass 1: profiler (`make speed`, `make prof`), `-fno-split`, idle chips skip their work, build profiles (`make run PROFILE=lean`): +21-28%, lean another +25% | ✔️ |
| 11 | **Zork I, II, III** on our own Z-machine (6502); 2 MB banked RAM at `$A000` (`RAMBANK` `$D605`) | ✔️ |
| 11.5 | ready for the board: it all fits; SDRAM controller (banked RAM and video memory); BENCH; SPIN3D | ✔️ |
| 12 | on the real FPGA: Tang Primer 25K + SDRAM, HDMI, SD card, USB keyboard, gamepads; boots from flash | ✔️ |
| 13 | sound on the board: real HDMI with audio (data islands) | built and simulated; waiting for the hardware check |
| 14 | first publication: license (MIT; the blog CC BY 4.0) | in progress |
| 15 | MAZE3D, a first-person maze | ✔️ (simulator) |
| next | a graphics BASIC, game tools, games | planned |

Details and design decisions: [ROADMAP.md](ROADMAP.md). The lessons: [docs/lessons/](docs/lessons/).

## Repository layout

```text
rtl/              the hardware, in Verilog (system_top.v = the motherboard)
  audio/ cpu/ glue/ io/ mem/ uart/ video/  its chips;  schematic.toml = the Schematic tab's layout
sw/               6502 software: rom/ (kernel, monitor, DOS, link), basic/ (the BASIC port), examples/ (.bas + .s -> .prg),
                  apps/ (SIDPLAY), music/ (.sid tunes), games/ (MIRAGE PATROL), zmachine/ (Zork), link/ (Mirage
                  Link stubs), include/mirage64.inc, tools/
sim/              the lab bench: common/ (machine, sim_host, panels, link), native/ (SDL2 app), web/ (WebAssembly),
                  test/, tools/ (m64, zref: the reference Z-machine)
docs/lessons/     one lesson per phase
third_party/      Dear ImGui, Microsoft BASIC source, 6502 test suite (submodules), the VGA font, Zork I-III (MIT),
                  the USB keyboard host core (Apache-2.0)
```

## Credits

Mirage 64 stands on the work of others:

- **6502 CPU core:** Arlet Ottens, [verilog-6502](https://github.com/Arlet/verilog-6502) (`rtl/cpu/`, unmodified;
  free to use with its copyright notice kept).
- **UART:** Russell Merrick, [nandland](https://nandland.com) (`rtl/uart/`, unmodified, MIT; our `rtl/io/serial_tx.v`/`serial_rx.v` follow it).
- **Microsoft BASIC for 6502:** the reconstructed source by Michael Steil, [mist64/msbasic](https://github.com/mist64/msbasic)
  (submodule; our changes are a patch in `sw/basic/`). Microsoft has since released 6502 BASIC under the MIT license.
- **6502 functional tests:** Klaus Dormann, [6502_65C02_functional_tests](https://github.com/Klaus2m5/6502_65C02_functional_tests)
  (submodule, GPL-3.0, used for testing only).
- **Zork I, II, III:** Infocom's games, released under the MIT license by Microsoft in 2025
  ([historicalsource](https://github.com/historicalsource/zork1)); `third_party/zork/`, the original story files,
  unchanged. Our Z-machine follows *The Z-Machine Standards Document* 1.1.
- **USB keyboard host (board build):** nand2mario, [usb_hid_host](https://github.com/nand2mario/usb_hid_host)
  (`third_party/usb_hid_host/`, unmodified, Apache-2.0).
- **Font:** u_vga16 by Dmitry Bolkhovityanov (`third_party/fonts/`, MIT-style license).
- **GUI:** [Dear ImGui](https://github.com/ocornut/imgui) by Omar Cornut (MIT), [SDL2](https://libsdl.org) (zlib).
- **Tools:** Verilator, Yosys (the live schematic), openFPGALoader, cc65, Emscripten; the board's bitstream: Gowin EDA
  (Education edition). Until Day 8 the board was built with nextpnr and Apicula.
- **HDMI:** our own encoder (`boards/primer25k/hdmi*.v`), written to the HDMI 1.4 specification and checked against
  [hdl-util/hdmi](https://github.com/hdl-util/hdmi) (MIT or Apache-2.0); no code copied.
- **Inspiration:** the Commodore 64, the Commander X16 and its VERA video chip, Ben Eater's 6502 computer.

## Author

The Mirage 64 is built by **Ed Sahakian** ([edster9 on GitHub](https://github.com/edster9),
<ed.sahakian@gmail.com>), together with Claude (Anthropic's AI, through Claude Code): the blog tells how. Its big
sibling, the 32-bit [Mirage 2000](https://github.com/edster9/mirage2000) ([its story](https://edster9.github.io/mirage2000/)),
asks the same "what if" of the Amiga.

Questions, ideas, a game you made for it, a bug you found: write to me, or
[open an issue](https://github.com/edster9/mirage64/issues).

## Licence

The Mirage 64 is free and open: share it, learn from it, build on it.

- **Code, hardware design, tools** (everything we wrote): the **MIT licence** ([`LICENSE`](LICENSE)),
  Copyright (c) 2026 Ed Sahakian (edster9) and the Mirage 64 contributors.
- **The blog** (`blog/`: text and pictures): **CC BY 4.0** ([`blog/LICENSE.md`](blog/LICENSE.md)).
- **Third-party parts** keep their own licences; each one's licence text travels with it:

| Part | Where | Licence | Its licence text |
|---|---|---|---|
| 6502 CPU core, Arlet Ottens | `rtl/cpu/` (unmodified) | free to use, keeping its notice | the header of [`rtl/cpu/cpu.v`](rtl/cpu/cpu.v) |
| UART, nandland (Russell Merrick) | `rtl/uart/` (unmodified) | MIT | [`rtl/uart/LICENSE`](rtl/uart/LICENSE) |
| Microsoft BASIC for 6502, reconstructed by Michael Steil (mist64/msbasic) | `third_party/msbasic` (submodule) + our patch `sw/basic/mirage.patch` | BSD 2-clause (its README); Microsoft's own 6502 BASIC source: MIT (2025) | in the msbasic repository |
| Zork I, II, III story files, Infocom / Microsoft | `third_party/zork/` (unchanged) | MIT (2025) | [`third_party/zork/LICENSE-zork1`](third_party/zork/LICENSE-zork1) (2, 3 the same) |
| usb_hid_host, nand2mario | `third_party/usb_hid_host/` (unmodified) | Apache-2.0 | [`third_party/usb_hid_host/LICENSE`](third_party/usb_hid_host/LICENSE) |
| u_vga16 font, Dmitry Bolkhovityanov | `third_party/fonts/u_vga16/` | MIT-style | [`third_party/fonts/u_vga16/LICENSE.txt`](third_party/fonts/u_vga16/LICENSE.txt) |
| Dear ImGui, Omar Cornut | `third_party/imgui` (submodule) | MIT | in the imgui repository |
| SDL2 | the system's library (not in this repository) | zlib | |
| 6502 functional tests, Klaus Dormann | `third_party/6502_tests` (submodule; for testing only, nothing of it is built into the Mirage 64) | GPL-3.0 | in its repository |

The tunes and games in this repository are our own. Two kinds of files the Mirage 64 can use are not in it, and
never were: the classic C64 tunes SIDPLAY plays (from the High Voltage SID Collection), and the speech samples we
made with a PC's text-to-speech voice. You copy files like those onto the card yourself.
