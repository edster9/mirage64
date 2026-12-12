# Mirage 64 — Roadmap

*Mirage 64*: a 64K machine that, for now, exists only as a mirage on the screen, until we put it on an FPGA one day.

**The story (decided with the user 2026-12-11): what if the Commodore 64 had kept going?** The C64 (1982) became the
C128 (1985); its successor, the C65 (3.54 MHz, 256 colors from 4,096, a blitter), was cancelled in 1991, and Commodore
went bankrupt in 1994. The Mirage 64 is the machine that line could have become: the same soul (a 6502, BASIC at
power-on, the SID, the chips at `$D000`), a few steps further (a faster CPU, 128 KB of video memory of its own, a
blitter, banked memory), still a machine of its time. A guide for choices (e.g. Day 9: the video memory stays at 128
KB), and how the blog tells it (its prologue). The sibling, the Mirage 2000, does the same for the Amiga.

**This is a teaching project.** Every phase is explained step by step: the hardware concept, the Verilog, the simulator side
and the 6502 software. Each phase gets a lesson write-up in `docs/lessons/`. Big design choices are discussed together when we
reach them.

A home-designed 6502 computer with 64K of memory. All of its hardware is written as **synthesizable Verilog** and runs in a
**software simulation** (Verilator) with a virtual VGA monitor, keyboard, SD card and speaker. It runs natively and in the
browser through WebAssembly, and the same Verilog can later go onto a Tang Nano 20K or Tang Primer 25K.

**First goal (reached 2026-12-04, on the real board 2026-12-07):** boot into BASIC on the virtual screen, write our own
applications, then run Zork I, II and III on our own Z-machine interpreter port.

**Day 8 (2026-12-09):** the board is built with Gowin's tools; the blitter (Phase 17, three stages) draws MAZE3DB,
SPIN3DB and ARENA at 60 fps on the board; SIDPLAY has a menu and plays 12 classic C64 tunes.

**Where we are (2026-12-08):** the Mirage 64 runs on a real Tang Primer 25K with HDMI, an SD card, a USB keyboard,
gamepads and 2 MB of SDRAM (which also holds the video memory), and boots from flash. BASIC, Zork, MIRAGE PATROL
and the SPIN3D 3D benchmark run on a real monitor. SPIN3D showed the machine can do Elite-style 3D at 60 frames a
second, far beyond a C64: the next goals are about **games**.

**The plan from here** (rewritten with the user 2026-12-08; details in each phase below):

| Next | What | Why |
|---|---|---|
| Phase 13 | **Sound on the board**: the sound chip back in the board build, HDMI audio (data islands) | the HDMI audio extractor + a speaker are on the way; PATROL with music is the "full game and sound" demo |
| Phase 14 | **First publication**: the license (MIT; blog CC BY 4.0, done 2026-12-08), the blog's first journey (Days 1-8) | to share with everybody |
| Phase 15 | **MAZE3D**: a minimal Wolfenstein-style raycaster (textured walls, walk a simple maze) | prove that a first-person maze is feasible on a 6502 |
| Phase 16 | **Graphics BASIC "cartridge"** + BASIC enhancements; character graphics (a graphics key, LIST quote mode, `FONT`) | games in plain BASIC (25x a C64) |
| Phase 17 | **The blitter** ($D800), in stages, each proven by a mini game: 1 fills/copies/stretched columns (MAZE3DB), 2 lines + spans (SPIN3DB), 3 video-memory sources, 4-bit BOBs, stretched blocks (ARENA): **all three built and on the board** | the last big chip: drawing without the CPU (decided with the user, Day 8) |
| Phase 17b | **Sampled sound and speech, C64-style**: a second timer chip at $DD00 on the CPU's NMI, a RESTORE key (Page Up), the 6510 port, the C64 kernel's interrupt exits; Ghostbusters' "Ghostbusters!" as the test: **built Day 9, all 14 test tunes play in the simulator** | decided Day 8: borrow C64 features that make OUR machine better (speech in games), not a C64 copy |
| **Next (decided Day 9)** | **The road to publishing, in this order:** (A) ✔️ **Graphics BASIC v2** (done Day 9: ROCK RAIN, 60 fps in plain BASIC), the "cartridge": sprites, tile maps, music + sound effects, input, collisions, blitter shapes in BASIC on the core engine, proven by a small arcade game in plain BASIC; (C) the **flagship**: an Elite-style 3D space game of our own (SPIN3DB's tech); (B) the **VS Code extension** v1; (E) **launch prep** (Phase 14: the browser version updated and hosted, docs, the blog) | a launch needs "try it", "wow" and "make your own"; "make your own" was the gap (the user agreed) |
| Phase 18 | **Game tools**: the VS Code extension, asset editors, later a game construction kit | making games easy |
| Then | **Games**: our own takes on the classic arcade genres (maze chase, rock blasting, invaders, ...), then bigger ones: an Elite-style space trading game. **First one done Day 9: CIRCUIT CHASE** (maze chase) | the original goal of the machine |
| Later | mouse + desktop, hardware helpers (a multiplier, if a game needs it), the debug module, Windows build | see "Later" |

---

## Core principle: the pin boundary

```
 ┌───────────────────────── Verilog (synthesizable) ─────────────────────────┐
 │  system_top.v  — "the motherboard"                                        │
 │   6502 CPU · RAM/ROM · address decode · video · keyboard · sound · SPI ·  │
 │   UART · timers                                                           │
 └──────── pins: clk, reset, vga_r/g/b/hs/vs, usb d+/d-, sdram_*, spi_*, uart ┘
           audio_pwm/pcm, leds
                                  │
 ┌──────────────── C++ harness ("the lab bench"), not hardware ─────────────┐
 │  virtual VGA monitor (decodes hs/vs/rgb) · virtual PS/2 keyboard ·        │
 │  virtual SD card (backed by an image file) · virtual speaker ·            │
 │  debugger panels                                                          │
 │  → native: SDL2 + Dear ImGui      → web: Emscripten/WASM + canvas         │
 └───────────────────────────────────────────────────────────────────────────┘
```

Rule: the harness talks to the computer **only through top-level pins**, as real lab equipment would. It never pokes into RAM to
draw the screen, and it never writes into the CPU. (Debug *read* taps for the debugger panel are fine, but they are marked
sim-only.) That keeps every part of the computer real and portable to an FPGA. To move to a board, we add a thin wrapper
(PLL, pin constraints) and nothing else changes.

## Proposed toolchain

| Purpose | Tool |
|---|---|
| Simulation | **Verilator** (Verilog → C++) |
| The board's bitstream | **Gowin EDA** (Education edition), headless from WSL (since Day 8) |
| Native front-end | **SDL2** (already installed) + **Dear ImGui** |
| Browser front-end | **Emscripten** (emsdk) — same C++ harness compiled to WASM |
| Waveforms | GTKWave or **Surfer** (also runs in the browser) |
| 6502 software | **cc65** suite (ca65 assembler, ld65 linker, cc65 C compiler) |
| Schematic, loading the board | **OSS CAD Suite** (yosys for the live schematic, openFPGALoader; also includes Verilator, Icarus and GTKWave) |
| Build | GNU make |

The big toolchains are **shared** and live outside this project, next to it (`oss-cad-suite/`, `cc65/`, `emsdk/`):
`tools/setup-toolchains.sh` installs them at the tested versions, `make doctor` checks them, and make loads them itself
(`tools/env.sh`). To update one, change its pinned version in `tools/setup-toolchains.sh`.

## Draft hardware spec (decided for real in Phase 2)

- **CPU:** Arlet Ottens 6502 core (already used in `../6502_fpga_20261201/projects/6502_computer/src`). It expects synchronous
  memory, which matches FPGA block RAM. We can swap in Arlet's 65C02 core later.
- **Clock:** one master clock of 25.175 MHz (the VGA pixel clock; 25.2 MHz from a PLL on the FPGA). **Decided (Phase 2):**
  the CPU runs on a clock-enable set by the software SPEED register `$D601`: 0 = 3.15 MHz (power-on), 1 = 6.29, 2 = 12.6,
  3 = 25.2 MHz. Power-of-two dividers keep a whole number of CPU cycles per character cell and per scanline.
- **Video:** split into two layers:
  1. **Video generator** (*what* is drawn). **Decided 2026-12-02 (Phase 5 discussion):** a **VERA-style video chip**
     (like the Commander X16's) with its **own 128 KB of video memory behind registers** in the I/O page (ADDRESS +
     auto-incrementing DATA ports), so video costs the 6502 no address space. A 256-entry palette, each entry any of 4,096
     colors (RGB444). Text first: **80×30** with an 8×16 font (power-on), **40×30** switchable. Later (Phase 10): bitmap
     and tile layers, two layers, sprites, smooth scrolling, raster interrupts. On hardware the video memory lives in the
     **SDRAM module**; the video chip fetches each scanline ahead into a line buffer, so it never needs instant memory.
     In simulation the memory behind that interface is idealized; the real SDRAM controller comes with the hardware phase.
  2. **Output encoder** (*how the signal leaves the chip*): **VGA timing first** (640×480@60; retro resolutions such as 320×200
     are pixel-doubled inside it). It is the easiest signal to decode in software, it matches modern monitors, and the same
     timing drives HDMI/DVI on the Tang Nano 20K. A **composite (NTSC) encoder** is an optional later module whose signal the
     simulator decodes into a picture, colour artefacts and all. A CRT look (scanlines, glow) can be added in the viewer at any
     time.
- **Memory map (draft):**

| Range | Size | Contents |
|---|---|---|
| `$0000–$00FF` | 256 B | Zero page |
| `$0100–$01FF` | 256 B | Stack |
| `$0200–$9FFF` | ~39.5K | RAM (BASIC program space) |
| `$A000–$BFFF` | 8K | BASIC ROM, *switchable to RAM underneath* |
| `$C000–$CFFF` | 4K | RAM (video memory is NOT here: it's behind the video chip's ports) |
| `$D000–$DFFF` | 4K | I/O: `$D0xx` video chip · `$D1xx` UART · `$D2xx` keyboard controller · `$D4xx` sound · `$D5xx` SPI/SD · `$D6xx` banking/system · `$D7xx` gamepads · `$DCxx` timer (CIA) |
| `$E000–$FFFF` | 8K | Kernel ROM (I/O routines, screen editor, vectors), *switchable to RAM* |

  There is 64K of physical RAM, and the ROMs overlay it, as on the C64. Beyond it, 2 MB of **banked RAM** shows through
  the `$A000-$BFFF` window, 8 KB at a time (`RAMBANK` `$D605`, Phase 11): that's where Zork's story lives.
- **FPGA budget:** the Primer 25K has 56 block RAMs (~126 KB). After Phase 4, 42 are used (64K RAM, two 8K ROMs, UART
  FIFOs). Video memory (128 KB) and banked RAM therefore live in the **SDRAM module** (decided: the user will buy it);
  block RAM keeps the fonts, line buffers, palette and sprite tables.
  *Measured in Phase 2:* 64K RAM + 8K ROM = 36 of the Nano 20K's 46 block RAMs, so 10 remain for video and fonts.

## Software sources (all freely licensed)

- **BASIC:** Microsoft's official 6502 BASIC 1.1 (MIT, Sept 2025, `github.com/microsoft/BASIC-M6502`). For porting, the
  `mist64/msbasic` reconstruction is easier to configure: it builds with ca65 and has per-machine configs. Fallback: EhBASIC.
- **CPU validation:** Klaus Dormann's 6502 functional test suite.
- **Z-machine:** **Ozmoo** (GPL-2.0, 6502 assembly, already ported to C64, Plus/4, MEGA65, X16 and BBC/Acorn). Alternatives:
  Ziggurat (65C02), Zeugma, or writing our own.
- **Zork I/II/III:** source released under MIT by Microsoft in Nov 2025 (historicalsource repos; written in ZIL, so we build
  `.z3` story files with ZILF if no prebuilt ones are included).

---

## Phases

Each phase ends in something you can **see working**. Don't move on until it does.

### Phase 0 — Workbench setup ✔️ (done 2026-12-01)
- `git init`, folder layout (below), top-level Makefile.
- Install OSS CAD Suite, cc65 and emsdk; fetch Dear ImGui.
- ✅ Done when `make sim` builds an empty `system_top.v` and opens an SDL window.

### Phase 1 — Virtual monitor (redo the color bars) ✔️ (done 2026-12-01: native 20.7 MHz / 82%, WASM 14.4 MHz / 57%)
- Port your VGA sync and test-pattern Verilog into `rtl/video/`.
- Harness: sample hs/vs/RGB every pixel clock, rebuild frames, show them in the window.
- Move the simulation onto its own thread so drawing the GUI doesn't take time away from it.
- **Measure simulation speed (frames per second).** This is the project's main technical risk; see Risks.
- Spike: build the same thing with Emscripten and confirm it runs in a browser tab.
- ✅ Color bars in a native window *and* in a browser tab.

### Phase 2 — CPU on a bus ✔️ (done 2026-12-02: Dormann functional test PASS; debugger with disassembly + breakpoints)
- Arlet 6502 + 64K RAM + ROM loaded with `$readmemh`, address decoder, reset logic.
- cc65 build pipeline: `.s` → ROM image → loaded into the Verilog ROM at startup.
- Run Klaus Dormann's functional test.
- Debugger panel: registers, PC, memory viewer, single-step, breakpoints, VCD/FST trace capture.
- `make synth-check`: yosys synthesizes for Gowin, so we keep hardware-buildable from day one.
- ✅ Dormann test reaches its success trap; the debugger shows the CPU executing.

### Phase 2b — Debugger ✔️ (done 2026-12-02)
- Breakpoints, watchpoints, step cycle/instruction/over/out, execution history, memory editor, I/O view, frame in
  progress with beam position, in-app logic analyzer, `make wave` (every signal → GTKWave), `make schematic`.
- ✅ Lesson: `docs/lessons/phase-02b-debugger.md`.
- **Later ideas** (from the user's wish list):
  - An interactive schematic view inside the app, showing live signal values (e.g. a Yosys netlist → netlistsvg or a
    DigitalJS-style viewer).
  - Hardware debugging through the same panels: an FPGA debug module (halt via RDY, memory read/write, address-compare
    breakpoints, maybe a small on-chip logic analyzer) talking over serial, filling the same `UiSnapshot`.

### Phase 3 — Serial console + monitor ROM ✔️ (done 2026-12-02: `make test-serial` PASS)
- Reuse your UART_TX/UART_RX. The harness acts as a serial terminal (in its own panel or on stdin/stdout).
- Write a small machine-code monitor: examine and deposit memory, run code (similar to Wozmon).
- ✅ Type into the terminal, the 6502 answers.
- *Done:* UART at `$D100` (DATA/STATUS, 256-byte FIFOs both ways, 115200 8N1), virtual USB-serial adapter on the pins,
  terminal tab + `--term` console mode, monitor ROM with Wozmon syntax, kernel jump table at `$FFE0`
  (CHRIN/CHROUT/CHKIN/CRLF/PRBYTE/PUTS/MONITOR). 38 BSRAM after synthesis. The UART cost ~5–10% simulation speed.

### Phase 4 — BASIC boots (first big milestone 🎉) ✔️ (done 2026-12-02: `make test-serial` PASS)
- Port MS BASIC to our memory map; send CHRIN/CHROUT to the UART.
- ✅ `10 PRINT "HELLO" : 20 GOTO 10` then `RUN`, over serial.
- *Done:* mist64/msbasic (`CONFIG_2C`, 9-digit floats) + `sw/basic/mirage.patch` (upstream untouched). BASIC ROM chip
  at `$A000`; its cold-start code spills into the kernel ROM (C64-style; one ld65 link, two chips). Boots to `READY.`,
  39935 bytes free. Kernel line editor `K_RDLINE` ($FFDD). UART: INTR flag for Ctrl-C (write-1-to-clear) and RTS/CTS
  flow control (`uart_rts_n`) so pasted programs survive. `SYS 65522` = monitor, `A003R` = back. Fixed a zero-page
  overlap inherited from the W65C816SXB port (made `FRE()` hang). 42 of 56 BSRAM.

### Phase 5 — Text video ✔️ (done 2026-12-02: `make test-video` PASS, pixel-exact against a reference renderer)
- *Discussion done (2026-12-02):* VERA-style video chip, 128 KB video memory behind ports, 256-color palette from 4,096,
  80×30 text (8×16 font) at power-on, 40×30 switchable. See the overview above.
- Video chip registers at `$D0xx`, text layer (character + color byte per cell), redefinable font, palette, border,
  hardware cursor, hardware scrolling.
- Kernel screen driver: print, scroll, cursor movement, clear screen.
- Send BASIC output to the screen.
- ✅ BASIC banner and `READY.` on the virtual VGA monitor.
- *Done:* `rtl/video/video.v` (4-stage pixel pipeline, line-buffer fetcher, single memory port shared by two CPU ports
  + the fetcher), `video_port.v` (×2: port 0 programs, port 1 kernel), `vram.v` (idealized SDRAM stand-in). VGA font
  u_vga16 (MIT) in CP437 order. Kernel `screen.s` (hardware scroll, deferred wrap, `SCR_COLOR` at $FF); CHROUT = serial +
  screen. Dummy-read protection on the motherboard (side effects of reads committed a cycle later; UART FIFO now
  show-ahead). Fixed BASIC `TAB()` (CONFIG_NULL). Lab bench: Tools > Video chip tab. 53/56 BSRAM with an 8 KB VRAM
  stand-in (49 once VRAM is in SDRAM), ~2,200 LUTs. Sim ~10.8 MHz.

### Phase 6 — Keyboard ✔️ (done 2026-12-02: `make test-keyboard` PASS)
- **Decided 2026-12-02: a USB keyboard** on the Primer 25K dock's USB-A port (USB 1.1 host in the FPGA, using an
  open-source USB HID host core wrapped like the UART and CPU). Frees a PMOD; mouse/gamepad possible later.
- The 6502 sees a **keyboard controller** at `$D2xx` (key-event FIFO + modifier state), independent of USB or PS/2.
- USB needs its own exact 12 MHz clock domain: decide in this phase how to simulate it without slowing the lab bench
  (likely: the USB wire protocol tested in its own test bench).
- Kernel: scan code → ASCII, key buffer, a screen editor like the C64's (move the cursor anywhere and press Enter on a line).
- Optional: an on-screen virtual keyboard in the web version.
- ✅ Type programs directly on the computer; serial is now optional.
- *Done:* `rtl/io/keyboard.v` at $D200 (event FIFO with per-event modifiers, typematic, Ctrl+C flag, 256 key-state bits;
  reads have no side effects), key pins `key_valid/key_code/key_down` driven from SDL scancodes (= USB HID usages);
  kernel `keyboard.s` (US layout), `console.s` (keyboard or serial in, screen + serial out), C64-style screen editor in
  `rdline.s` with a line link table in `screen.s`; cursor control codes $13/$1C-$1F. Lab bench: click the monitor panel
  to type. Kernel RAM now $0200-$02FF ($0300-$03FF free for SYS code). ~3,200 LUTs.
- **Performance pass ✔️ (2026-12-03):** 7.3 → 11.4 MHz headless (45% of real time), lab bench window ~4 → ~10.8 MHz,
  browser 5.5 → 6.65 MHz: profile-guided optimization in `make sim` (clang + PGO when installed, else gcc), the unused
  falling-edge `eval()` skipped, and the lab bench drawn by the GPU under WSL (Mesa `d3d12`) instead of in software.
  Measured with the new `mirage64 --bench`; see `docs/lessons/notes-simulation-speed.md` section 8.

### Phase 6b — Schematic tab ✔️ (done 2026-12-02: `make test-schematic` PASS)
- A live, chip-level schematic in the lab bench (third tab next to *Mirage 64 board* / *6502 CPU*): CPU, buses, memory,
  I/O chips, connectors, planned chips dashed, title block. Wires coloured by logic level, bus values, activity glow,
  gold outline on the selected chip when paused, hover details, click-through to tools, pan/zoom.
- **Generated from the Verilog** (Yosys netlist + `rtl/schematic.toml` layout, `sw/tools/make_schematic.py`); the build
  stops if a chip, pin or port has no place on it.
- Hardware tidy-up: `rtl/glue/` (`clock_gen`, `addr_decoder`, `data_mux`); video memory is its own chip (`vram`).
- Paused, the machine rests on the clock where the CPU's bus cycle completes (`Machine::SettleToCpuEdge`).
- **Rule from now on:** every phase that adds a chip adds it to the schematic (a dashed box turns solid).
- ✅ Lesson: `docs/lessons/phase-06b-schematic.md`.

### Phase 7 — Full web version ✔️ (done 2026-12-03: `make test-programs` + `make test-web` PASS)
- **Computer view** (just the screen, scaled to fit, keyboard always captured; Reset / Paste / Open / Examples / Save
  program / Full screen bar) next to the lab bench; the browser opens in it (`?bench` for the lab bench).
- **Programs in and out:** drop or open `.bas` (typed in over serial) and `.prg` (2-byte load address + code, into RAM);
  Ctrl+V paste; *Save program* catches a LIST over serial (download in the browser). Examples in `sw/examples/`,
  incl. a 6502 machine-code program assembled to `.prg` (`make examples`): the start of the "own apps" milestone.
- **`SimHost`** (`sim/common/sim_host.cpp`): one simulation engine for both front-ends, threaded or pumped. The browser
  gets **two builds**: threaded (simulator in a Web Worker; needs a cross-origin isolated page, `sim/web/serve.py`
  sends the headers) 5.2–5.5 MHz vs single-threaded fallback ~3.9 MHz.
- `make dist` -> `build/dist/` + `build/mirage64-web.zip` (1.4 MB). **Hosting: local only for now** (decided
  2026-12-02); the project will be published (GitHub, itch.io) once further along.
- Fix: Ctrl+C at an `INPUT` prompt now stops the program (a fresh Ctrl+C cancels the line; a leftover from a BREAK is ignored).
- ✅ Lesson: `docs/lessons/phase-07-web.md`.

### Phase 8 — Storage ✔️ (done 2026-12-03: `make test-sd` PASS)
- **SPI controller** `rtl/io/spi.v` at `$D500` (12.6 MHz / ~393 kHz, card-detect pin); the lab bench emulates an **SD card
  at the SPI pin level** (`sim/common/sd_card.cpp`: CMD0/8/55/41/58/9/16/17/24, SDHC), backed by an image file.
- **Kernel DOS** (`sw/rom/sd.s`, `sw/rom/dos.s`, ~4 KB): SD driver, **FAT32** (MBR or superfloppy, 8.3 names, folders,
  both FATs, FSInfo), a stable jump-table API (`K_OPEN/READ/WRITE/CLOSE/LOAD/SAVE/DIROPEN/DIRNEXT/CHDIR/MKDIR/DELETE/
  RENAME/ERRMSG/VLOAD`). DOS RAM `$9B00-$9FFF` (BASIC: 38655 bytes free).
- **BASIC:** `LOAD`/`SAVE` (`.PRG` tokenized, `.BAS` text via input/output redirection, `,ADDR` / `,START,END`), `RUN "X"`,
  `DIR`, `CD`, `MKDIR`, `DEL`, `REN`; `BOOT.PRG`/`BOOT.BAS` autostart; Ctrl+C fix kept.
- **PC side:** `sim/common/fat32.cpp` (create, list, read, write, mkdir, rm, ren, check); the **`m64`** tool
  (`m64 img ...`); **Tools > SD card** panel; the lab bench's card in `~/.local/share/mirage64/sdcard.img`.
- Schematic: the SPI chip + SD card socket (the dashed box became real). Cost: ~7% simulation speed.
- ✅ Lesson: `docs/lessons/phase-08-storage.md`. Kernel ROM: ~530 bytes left.
- On hardware: Sipeed **PMOD_TF-CARD** on PMOD 2 (the Primer 25K dock has no SD slot).

### Phase 8b — Mirage Link ✔️ (done 2026-12-03: `make test-link` PASS)
- Three packets in the kernel (`sw/rom/link.s`, ~300 bytes): **R**ead memory, **W**rite memory, **C**all a routine.
  Everything else is done by the PC (`sim/common/link_client.cpp`) through the kernel's DOS jump table; file transfers
  write a small 6502 **stub** into RAM first (`sw/link/`, the esptool trick). ~8.5 KB/s at 115200 baud.
- Served whenever the kernel asks the serial port for input (`READY.`, `INPUT`, `GET`, the monitor). Byte stuffing
  (DLE) keeps `$03` off the wire, since the UART treats it as Ctrl-C.
- **Reset by BREAK** (decided in this phase, instead of the DTR line): `rtl/glue/reset_ctl.v` holds the board in reset
  while the serial line is 0 for > 5 ms. Works with any two-wire adapter. A ~60 ms **link window** after reset skips
  `BOOT.PRG` if the PC is talking.
- The lab bench offers its virtual adapter at `localhost:6464` (telnet-style serial over TCP, `IAC BRK` = BREAK);
  `mirage64 --serve` runs one without a window. `m64 --tty /dev/ttyUSB0` for the real board.
- `m64 ls/put/get/rm/mkdir/ren/cd/run/type/reset/peek/poke/sys`. The PC can "type" a line (`LINK_TYPE`).
- Not yet: Mirage Link in the browser version (no sockets there), and `m64` as a native Windows program.

### Phase 9 — Sound chip ✔️ (done 2026-12-03: `make test-sound` PASS)
- **Our own SID-compatible chip** (`rtl/audio/`, decided with the user): the C64's registers at `$D400`; 3 voices
  (24-bit oscillators, triangle/saw/pulse/noise, ring mod, hard sync), ADSR with the real chip's rate table and quirks,
  a state-variable filter (6581 curve approximated / 8580 line, `$D41D` picks), the 6581's mixer DC offset (volume-register
  samples), the C64's output stage; 48 kHz 16-bit samples on `audio_sample`/`audio_valid`. Combined waveforms are ANDed
  (the real chip's analog mix: a later refinement).
- **The C64 clock** (985,248 Hz PAL / 1,022,727 NTSC) from `clock_gen`: periods of 25/26 master clocks chosen by an
  accumulated fraction, so pitches match a real C64 exactly.
- **Timer at `$DC00`** (the CIA's timer A, latch/counter/ICR/CRA; IRQ output wired in Phase 10a) and **BANK at `$D604`**
  (BASIC/kernel ROM off, NTSC) pulled forward from Phase 10 so real `.sid` files play.
- **SIDPLAY** (`sw/apps/sidplay.s`, at `$0320`): PSID files from the card, zero-page swap ($E0-$FF), ROMs off during calls,
  50 Hz / CIA speed, songs. An original demo tune (`sw/music/demo.s` -> `MUSIC/DEMO.SID`).
- Lab bench: live sound **time-stretched** (WSOLA: pitch kept, tempo = simulation speed), **Record / Play recording /
  Save WAV**, `--wav` headless recording, **Tools > Sound chip**. Browser: the same through SDL/WebAudio.
- Hardware: HDMI audio (the board wrapper, Phase 12): the monitor's audio jack, an HDMI audio extractor or a TV
  (discussed 2026-12-03); a one-pin sigma-delta analog output too if a spare pin turns up. USB speakers: ruled out.
- Simulation cost measured and cut from 22% to ~12% (lesson 9, section 5).

### Phase 10 — Interrupts, graphics, gamepads ✔️ (done 2026-12-04)
Split in four parts (decided 2026-12-03), each with its own lesson and commit: 10a interrupts, 10b graphics layers,
10c sprites, 10d gamepads + a game. Graphics: VERA-style (decided 2026-12-03). Banked RAM moved to Phase 11.

#### 10a — Interrupts ✔️ (done 2026-12-03: `make test-irq` PASS)
- `irq_line` (a wired OR: the C64's open-collector IRQ line) merges the timer's and the video chip's requests into the
  CPU's IRQ pin.
- Video chip interrupts at the **VIC-II's addresses** (C64 raster code works unchanged): `$D012`/`$D011` bit 7 raster
  line (0..511), `$D019` ISR (write 1s to acknowledge), `$D01A` IEN; RASTER (when line N−1's picture ends: the change
  can happen in the blanking) and VSYNC (line 480). The register page grew to 64 bytes (`$D000-$D03F`).
- Kernel: the C64's `$FF48` entry (A/X/Y saved, B bit → `CBINV` else `CINV`, at `$0314/$0316`), `IRQ_RETURN` at
  `$FFB0` (= the C64's `$EA81`), a power-on handler that acknowledges every chip (no hang without a handler), `CLI`
  after reset. `ZP_SAVE` (`$02E0`, 32 bytes) for programs that park the kernel's zero page.
- `BARS.PRG` (raster bars behind BASIC, `$C000`). SIDPLAY plays PLAY = 0 tunes (it acts as the interrupt; the C64
  kernel's `$EA31/$EA7E/$EA81` ending in the RAM under the kernel ROM). The lab bench keeps the machine's own programs
  on its card up to date.
- Lab bench: CPU panel > Interrupts (line, I flag, vectors), Video chip tab (RASTER/VSYNC), timer's interrupt.

#### 10b — Layers ✔️ (done 2026-12-03: `make test-video` PASS, 7 layer setups pixel-exact)
- Two layers (`rtl/video/layer.v`, VERA-style), each off / text / tiles / bitmap, 1/2/4/8 bits per pixel, 640 or 320
  across, 480 or 240 lines, tiles 8 or 16 square with flips and palette offsets, maps 32-256 tiles square, smooth
  HSCROLL/VSCROLL; color 0 transparent, BACKDROP `$D020` behind. Registers `$D030-$D03F`.
- Each layer draws the next line into its own line buffer (one block RAM): fetch (one request per clock) and emit
  (one pixel per clock) overlap. Budget: ~7 bytes per 8 pixels for both layers together (documented in lesson 10b).
- The text screen is layer 1; MODE/SCROLL/MAPBASE are aliases of its registers (kernel and BASIC unchanged). The font
  stays inside the chip (no room in the kernel ROM to copy it into video memory at power-on).
- `HILLS.PRG`: a parallax landscape generated by the program (tiles from sine-wave outlines), split by raster
  interrupts, BASIC in front. Lab bench: the layers in Tools > Video chip.
- Simulation cost ~15-20% (shadow copies from cross-chip combinational paths; a speed pass after 10c).

#### 10c — Sprites ✔️ (done 2026-12-03: `make test-video` PASS)
- `rtl/video/sprites.v`: 64 sprites, VERA's attribute layout at `$1F800` (inside the chip), 8-64 pixels square, 4 or 8
  bits per pixel, flips, palette offset, Z (behind / between / in front of the layers), collision masks.
- One line ahead into a line buffer ({Z, mask, color}), read-before-write (sprite 0 on top; collisions), cleared by the
  picture just after showing. Budget: 800 clocks per line, shared memory: e.g. 7 sprites 64 wide at 256 colors.
- `$D021` SPRITES (on, 320x240), `$D01E` COLLIDE, ISR/IEN bit 2 SPRCOL (VIC-II's bit). Video memory: three-way turns
  (layer 1, layer 0, sprites) after the CPU.
- `BALLS.PRG` (32 sprites, depth, collisions on the LEDs); Tools > Video chip: the sprite table with images.
- Simulation: ~7.3 MHz (10a) -> ~5.5 MHz: a speed pass before 10d.

#### 10d — Gamepads + a game ✔️ (done 2026-12-04: `make test-pad`, `make test-game` PASS)
- `rtl/io/gamepad.v` at `$D700`: the PS2 protocol (ATT x2, CLK 246 kHz, CMD, DAT; LSB first), both pads polled ~90
  times a second; buttons 1 = pressed (`$D700-$D703`), STATUS `$D704`, IDs `$D705/$D706`. Pins `pad_att_n[1:0]`,
  `pad_clk`, `pad_cmd`, `pad_dat` (no ACK: to confirm the Sipeed Game Module's wiring on arrival).
- Simulated pads on the pins (`sim/common/gamepads.h`); lab bench: F9 = the keyboard plays pad 1, the pads drawn on the
  board panel (mouse holds buttons).
- **MIRAGE PATROL** (`sw/games/patrol.s`, `/GAMES/PATROL.PRG`, chosen by the user 2026-12-04): a side-scrolling shooter
  using everything of Phase 10. Games load at `$1000` (`sw/games/game.cfg`).

### Speed pass 1 ✔️ (done 2026-12-04, asked for by the user before Zork)
- Measuring: `make speed` (three workloads) and `make prof` (a sampling profiler; `sw/tools/prof_lines.py` names the
  chip and signal per sample). Threads (2, 4) and compiler/Verilator flag variants measured: no gain, dropped.
- `-fno-split` (+13-17%); whole-block activity guards in the layers, sprites and our own UART (`rtl/io/serial_tx/rx.v`,
  replacing nandland's, clock-identical); the gamepads count C64 ticks; FIFO, SID pipeline and test pattern idle quietly.
- **Build profiles (user's idea):** `HAS_SOUND/HAS_SPRITES/HAS_LAYER0/HAS_PADS` on `system_top`; `make run PROFILE=lean`
  or `NO="..."`; own build folders; the lab bench shows what's left out. Lean: +23-27% on top.
- PGO trains on MIRAGE PATROL too. Total: +21-28% (model), lean +25% more; lesson `docs/lessons/speed-pass-1.md`.
- Next ideas: two pixels per clock in the emitters, fewer/bigger blocks in the picture path, event-driven pin helpers.

### Phase 11 — Zork ✔️ (done 2026-12-04)
- **Decided with the user (2026-12-04):** write our own Z-machine (not a port of Ozmoo), and keep the story in banked
  RAM (not paged from the SD card).
- **11a, banked RAM** (`rtl/mem/banked_ram.v`): an 8 KB window at `$A000-$BFFF` (under the BASIC ROM) and `RAMBANK`
  (`$D605`). Bank 0 = the ordinary RAM there; banks 1-255 = 2 MB. Reads see the bank when the BASIC ROM is off; writes
  always go to it. On the board: the SDRAM module (with the video memory); `make synth` uses a 1 KB stand-in.
- **11b, the Z-machine** (`sw/zmachine/zmachine.s`, ~5.9 KB at `$1000`, `RUN "ZORK"`, then 1/2/3): version 3. The story
  in banks 1-16, a pristine copy of the dynamic memory in banks 17-18 (RESTART, VERIFY), the Z-stack at `$4000-$7FFF`.
  Word wrap at 79 columns, a status line on the top row (port 0, reversed colors), [MORE] every 28 lines,
  SAVE/RESTORE to the SD card (`ZORKn.SAV`), the CPU at 25 MHz while it runs.
- Kernel: `RL_MODE` (`$9BFC`) bit 7 makes K_RDLINE keep lowercase letters.
- **Testing:** `sim/tools/zref.h`, a reference Z-machine in C++ with the same output rules; `make test-zork` plays the same
  commands on both (all three games) and compares every character. `build/tools/zref` plays in the terminal.
- Story files: `third_party/zork/` (MIT, Microsoft 2025), on the lab bench's card as `/ZORK/ZORKn.Z3` (old cards too).
- ✅ "West of House. You are standing in an open field west of a white house…" on the virtual screen.
- Later: the remaining version 3 games need `split_window`/`set_window` (Seastalker) and sound effects; versions 4/5
  (more memory, more opcodes) would be a Phase 11c.

### Phase 11.5 — Ready for the board (started 2026-12-04)
Everything that can be done before the parts arrive, so the hardware day is mostly wiring.
- **`make pnr`** (done): synthesis for the GW5A (`-family gw5a`), place and route + timing with nextpnr-himbaechel,
  bitstream with gowin_pack. Board wrapper `boards/primer25k/top.v` (PLLA 50 -> 25.2 MHz, VCO 1260 MHz so 126 MHz
  for HDMI comes from the same PLL; power-on reset), `primer25k.cst` (clock on E2; stand-in balls for the rest).
- **First light (2026-12-05, the bare board, no modules):** `make board` + `make prog BIT=serial` + `make term`. The
  Mirage 64 without a monitor (`boards/primer25k/serial_top.v`: no sound/sprites/layer 0/pads; 31% of the chip,
  49 MHz) runs BASIC over the dock's USB-C serial bridge (B3/C3): `PRINT 6*7` -> 42 on real silicon. Our
  open-source flow makes working GW5A bitstreams; PLL and ROM-in-BSRAM proven. Sipeed PMODs in the board wrapper
  (their pmod_digitalTube-2bit pin layout): 8 LEDs <- `$D600`, 2-digit display = `$D600` in hex, switches ->
  `$D602`. WSL has no ftdi_sio module: `make term` (sw/tools/board_term.py) talks to the bridge with pyftdi
  (venv in build/pyenv); `usbipd attach --wsl --busid <id> --auto-attach` once per session.
- **Found:** the open-source tools can't (yet) use two GW5A features: Yosys doesn't map multiplications to its DSP
  blocks, and nextpnr can't place LUT RAM (`-nolutram`: small memories become flip-flops or block RAM).
- **The SID took 48% of the chip** (11,135 LUTs: a dozen wide multiplications in plain logic). Rewritten around ONE
  shared 37x18 multiplier, 18 clocks per SID tick: -4,300 LUTs, bit-exact (old and new side by side, random
  register writes: 192,000 of 192,000 samples identical; `make test-sound` passes).
- **It fits (2026-12-05):** the whole machine in 10,405 LUTs (45%), 55/56 block RAMs, **36.7 MHz** after routing.
  How: the SID's shared multiplier written out as 17 shifted copies in three parallel carry-chain sums (Yosys's
  own `*` cost 4,800 LUTs + 3,400 MUX2s; bit-exact against the original SID); the sprite attributes in two block
  RAMs with one shared read port (the CPU first, the renderer waits a clock) instead of 4,096 flip-flops; one
  palette memory (red in the block RAM's second 9-bit lane); `no_rw_check` on the font and palette (no duplicate
  copy for read-during-write). `make pnr` uses minimal video memory/banked RAM stand-ins (they go to the SDRAM).
  Spare: ~12,600 LUTs for the SDRAM controller, HDMI, USB; block RAM is the tight one (keyboard FIFO and UART
  FIFOs could become flip-flops if needed).
- **Banked RAM on a memory module (2026-12-05):** `rtl/mem/xmem.v`: system_top's `xm_*` pins; the access is
  latched as the CPU cycle ends, the next cycle waits (`hold` -> clock_gen). The lab bench answers at the pins
  (`sim/common/memory_module.h`, 3 clocks); the board has `boards/primer25k/sdram.v` (W9825G6KH, 25.2 MHz, one byte
  per 16-bit word, auto-precharge, CL 2). `make test-sdram`: against a model that checks the datasheet's rules
  (`sim/test/sdram_model.v`). `sw/examples/memtest.s` + `make board-run PRG=...` (typed into the monitor over the
  USB bridge). **On the real module (evening): "2 MB OK"** ✔️, after two fixes: the module DOES have byte masks
  (DQM, header pins 29/30 = balls L8/L7: floating high, they switched the chip's outputs off, so every read was
  $FF; now driven low, and the model checks them), and some header balls are the chip's I2C config pins
  (`--vopt i2c_as_gpio` for nextpnr + `--i2c_as_gpio` for gowin_pack). The full build (`top.v`) still needs balls
  for DQM: L8/L7 are the pads' stand-ins there. Next: the video memory into the SDRAM, which needs the
  video chip's fetches to accept variable latency (the layers and sprites assume "the byte comes one clock later"),
  16-bit words, open rows, 126 MHz.
- **SD card + gamepad on the real board (2026-12-07):** `serial_top.v` now has the TF card module on PMOD j5
  (Digilent PmodMicroSD layout, as printed on the module; card detect on L11) and the Game Module (PMOD-2xDS2) on j6
  (each pad has its own 4 wires: the board top sends our shared CLK/CMD to both, ANDs the two DATs). The LED and
  2-digit display modules are gone (their balls are the HDMI and TF modules now). On the board: DIR/CD/LOAD/SAVE on a
  32 GB FAT32 partition of a 128 GB card, **Zork I playing over serial** (story from the SD card into the SDRAM),
  and every pad button on the bit its register says. The pad bit clock went from 246 kHz to 62 kHz: a real pad's DAT
  (only ever pulled low) couldn't rise in a 4 us bit (the first ID read $01, not $41). `$D707` = the raw ID byte of
  the last exchange, for checking wiring.
- **HDMI on the real board (2026-12-07):** `boards/primer25k/hdmi.v`: TMDS encoders (DVI 1.0 algorithm; checked by
  decoding 200,000 random pixels in a testbench), the PLL's second output at 126 MHz (5 x 25.2), and per pin an ODDR
  (two bits per tick) fed by 10-bit shift registers in the 126 MHz domain; each pair is "emulated LVDS": two 3.3 V
  pins, the negative one sending the inverted bits. The video chip got a DE pin (`vga_de`, timed with the colors).
  Picture on two monitors (640x480 @ 60 Hz). What didn't work with the open-source tools on GW5A: OSER10 (takes both
  pins of a pair) + ELVDS_OBUF (refused: the database marks these pins true-LVDS only, and the top-side "B" pins as
  not differential), TLVDS_OBUF (same gap on G10; no signal even with the check patched). The gamepad's poll wait
  shortened to keep ~90 polls/s at the slower bit clock.
- **USB keyboard on the real board (2026-12-07):** the dock's USB-A port goes straight to FPGA pins (D+ L6, D- K6;
  L6 had been our "heartbeat LED", which never visibly blinked). nand2mario's `usb_hid_host` (third_party, Apache-2.0,
  low-speed USB, 12 MHz = the PLL's third output, VCO / 105) + `boards/primer25k/usb_keyboard.v`: each report (8
  modifier bits + up to 4 keys) is compared with the last, and the differences go to the keyboard chip as key events
  (modifiers = keys 224-231), which already does the FIFO, auto-repeat and Ctrl+C. An Amazon Basics keyboard types
  into BASIC on the HDMI screen. `PEEK(54786)` shows the USB port (bits 0-1 device type, bit 2 flips per report).
  Block RAM is now 56/56 in the board build (the USB core's ROM); the video memory's move to SDRAM frees it.
- **Booting from flash (2026-12-07):** `make flash` writes the board build into the SPI flash, and the Mirage 64 starts
  by itself at power-up: HDMI, keyboard, SD card, pad, SDRAM, no PC. Found by bisecting with the board's DONE light
  (one power cycle per test): blink, a PLL, initialized block RAM, one ODDR, the whole HDMI block, `i2c_as_gpio`, the
  computer without HDMI and the computer without SDRAM all booted; only HDMI's ODDRs TOGETHER with the SDRAM's
  I2C-shared pins (B2/C2 = DQ12/13, which needed `i2c_as_gpio`) didn't, though they loaded fine into RAM over JTAG.
  Fix: the boards wire only SDRAM DQ0-7 (`sdram.v` DQ_BITS = 8; one byte per word needs no more), no `i2c_as_gpio`.
  (The video memory move may want 16 bits again: then this needs a real answer.)
- **The video memory on the SDRAM (2026-12-08; the user chose 16 bits at 50.4 MHz):**
  - **The video chip waits for its memory.** The video memory bus is "ask (when ready), answer later, in order"
    (`vram.v`). `layer.v`: a map fetcher running ahead + a data fetcher with up to 4 groups on their way, every
    request tagged; `sprites.v`: an 8-byte queue; `video.v`: a queue of who asked (it survives a reset). The CPU's
    data ports: a 2-write queue, and the CPU waits (`vhold`, like the banked RAM's hold) for a DATA read's byte.
    The simulation's memory has a STRESS mode (random "not now", answers 1-16 clocks late); `make test-video` runs
    pixel-exact both ways.
  - **Doubled lines** (VSCALE, 240 lines): when nothing changed, the second line isn't made again, the picture shows
    the first one's buffer once more: half the traffic in 320x240 modes (PATROL, HILLS).
  - **LATE `$D022`**: lines a layer hadn't finished in time (a write clears it; a reset doesn't).
  - **Doubled sprites** (SPRITES bit 1, 320x240): each sprite line is drawn ONCE per pair of screen lines, with two
    lines' time (pair k+1 while pair k is shown; its buffer cleared on the pair's second line). Found on the board in
    PATROL: drawn per screen line, the enemies came out on every other line only (the first line of a pair shared the
    SDRAM with the layers, the second didn't). The user: "It looks great now.
  - `system_top` VRAM_EXTERNAL: the video memory on the memory module (`vm_*`).
  - **The board:** `boards/primer25k/sdram16.v`: video memory + banked RAM in the SDRAM at 50.4 MHz (PLL CLKOUT3),
    16 bits, rows kept open, DQM byte writes, one remembered word per bank, dual-clock queues (`async_fifo.v`).
    Read timing found on the board: sdram_clk inverted, data taken on the 3rd clock after READ (4 and 5: garbage;
    not inverted + 3 worked only by a race). Board build: layer 0 + sprites again, 47% LUTs, 55/56 BSRAM. On the
    board: MEMTEST 2 MB OK, VRAMTEST (new) 120 KB OK, HILLS / BALLS / BASIC: 0 late lines (a few while a program
    fills video memory: the CPU goes first).
  - Tests: `test-sdram16` (both memories on the simulated chip), `test-board-sys` (the board's computer + sdram16 +
    the chip: boots BASIC, PRINT 6*7). Measured: ~0.5 video bytes per clock when asked every clock (random-ish
    traffic of three streams).
  - Flash boot with all 16 data pins (B2/C2 + i2c_as_gpio + HDMI): **boots** (first power cycle, 2026-12-08).
  - **BENCH** (`sw/examples/bench.s`) on the board at 25.2 MHz: CPU 25.3 MHz; writing video memory 6.0 MB/s (4.2
    cycles a byte, the CPU's limit); reading 2.3 MB/s (SDRAM waits); plotting 143,000 pixels/s (176 cycles), lines
    128,000 pixels/s (197 cycles). In the simulator (instant memory) only reading is faster (2.7x); plot/line change
    2%: drawing speed is the software's, not the memory's. Comparison with the C64 and the X16: blog chapter 15.
  - **SPIN3D** (`sw/demos/spin3d.s`, data from `sw/tools/make_spin3d_data.py`; `RUN "DEMOS/SPIN3D"`): nine 3D
    tests (wireframe and solid: cubes, five regular solids, an original ship), double-buffered 8-bit 320x176 in
    video memory, a text-layer dashboard measuring fps, "could do" and erase/math/draw shares every second; averages
    to the serial port. Lines walk with the port's step (1 or 320): 14 cycles a pixel. On the board (= simulator):
    four wireframe ships (176 edges, hidden lines) 60 fps, could do 76; sixteen wireframe cubes 30 (45); four solid
    ships 30 (46). In busy scenes the 3D math is the biggest share (38-65%): a hardware multiplier is the first
    helper worth having, if ever. New tools: `make prof6502` (which routine the 6502 spends its clocks in),
    `--min-seconds` for scripted `--term` runs, `make board-run SAVE=DIR/NAME.PRG` (the board saves the program to
    its own card). Blog chapter 16.
- (Before, 2026-12-04:) the whole machine needed ~21,600 LUTs (93%) and 60 of 56 block RAMs; the placer gave up.
  Without the sprites and layer 0 it fits (72%, 54 block RAMs) and **meets timing: 46.3 MHz after routing**
  (needs 25.2). The SID is still the biggest chip (7,640 LUTs with its voices: the shared multiplier, its operand
  choice, the filter's adders; the first target). Next: make it all fit (the SID smaller still, sprite attributes into a block RAM, one palette RAM, the video memory and
  banked RAM stand-ins leave for the SDRAM, the test pattern optional on the board), then an SDRAM controller
  against a simulated W9825G6KH, the HDMI encoder, a hardware debug module.

### Phase 12 — Back to real hardware
- **Target board (decided 2026-12-02): Tang Primer 25K** (GW5A-25: 23,040 LUT4, 56 block RAMs, 3 PMOD ports, 2×20 header,
  2 buttons, 50 MHz oscillator).
- **First hardware version priority:** a real monitor + a real keyboard. Sound, USB, storage can follow. (We may well finish
  everything in software first and move to hardware afterwards.)
- Plug-in connectors, no breadboard:

  | Function | Module | Connector on the dock | `system_top` pins |
  |---|---|---|---|
  | **Video (primary)** | Sipeed **PMOD_DVI** (HDMI socket, driven by TMDS) | **PMOD 1** | `vga_r/g/b`, `vga_hsync`, `vga_vsync` → TMDS encoder in the wrapper |
  | Video (option) | Digilent **PmodVGA** (RGB444 resistor DAC + VGA socket) | PMOD 1 + 2 (two ports; would displace the SD card) | the same pins, wired straight through |
  | Video memory + banked RAM | Sipeed **SDRAM module** (2 × 32 MB, 16-bit) | **2×20 header** | `sdram_*` (decided 2026-12-02) |
  | Keyboard | **USB keyboard** | dock **USB-A** port (to verify: wired to FPGA pins) | `usb_dp`, `usb_dn` (Phase 6) |
  | SD card | Sipeed **PMOD_TF-CARD** | **PMOD 2** | `sd_*` (Phase 8) |
  | Sound | over **HDMI** (PMOD_DVI) — PMOD 3 now goes to the gamepads | PMOD 1 | (Phase 9) |
  | Serial console | the board's USB-C port, if its debugger chip bridges a UART to FPGA pins (*to verify*); else a 3.3 V USB-serial adapter **with RTS/CTS** on PMOD 3 (needed for pasting programs) | — / PMOD 3 | `uart_rx`, `uart_tx` (Phase 3), `uart_rts_n` (Phase 4) |
  | **Gamepads** (decided 2026-12-02) | the user's Sipeed dual-gamepad PMOD + 2 retro gamepads (from the Tang Nano kit) | **PMOD 3** | `pad_att_n[1:0]`, `pad_cmd`, `pad_clk`, `pad_dat` (Phase 10d) |
  | Reset, switches, LEDs | dock buttons / onboard LEDs | — | `reset`, `sw`, `leds` (mapped as available) |

- **Parts ordered (2026-12-03):** Sipeed SDRAM V1.3 (2x W9825G6KH, 64 MB) for the header; Sipeed "Game Module"
  (PS2 gamepad PMOD + 2 wired controllers) for PMOD 3; Sipeed PMOD Kit (contains PMOD_DVI/HDMI and PMOD_TF-CARD, plus
  7-segment, LED and button modules handy for bring-up). Keyboard: any plain USB keyboard on the dock's USB-A port.
  When they arrive: confirm the kit really contains the DVI and TF-card modules.
- **Keep the design open for both video options:** `system_top` always produces board-neutral VGA-style signals (pixel
  clock + RGB444 + syncs). The board wrapper decides what happens to them:
  - `boards/primer25k/top_hdmi.v`: PLL (50 → 25.2 MHz pixel clock + 126 MHz serializer clock), TMDS/DVI encoder, LVDS
    outputs to PMOD_DVI.
  - `boards/primer25k/top_vga.v`: PLL, pins straight to PmodVGA.
  - Each has its own `.cst` pin file. `system_top.v` never changes.
  - To verify when we get there: open-source toolchain (nextpnr-himbaechel/gowin_pack) support for the GW5A's
    serializer (OSER10) and LVDS output buffers needed by DVI.
- Check before buying/plugging: the SDRAM module's pinout against the dock (Sipeed notes it is not MiSTer-SDRAM
  compatible); a plain "boot protocol" USB keyboard (some gaming keyboards / built-in hubs are fussy); PmodVGA pin order
  if used (Digilent revisions differ).
- Other FPGA boards maybe later. Each would just be another wrapper in `boards/`.
- ✅ The same computer runs Zork on a real monitor with a real keyboard.

**Before then (no hardware needed):** Phase 11.5 above (`make pnr` exists since 2026-12-04).

---

Phase 12 status (2026-12-08): ✅ reached in Phase 11.5's work: Zork, BASIC, PATROL and SPIN3D run on a real monitor
with a real keyboard and gamepad; flash boot works. Loose ends: the full build (`top.v`) still has DQM on stand-in
pins; serial BREAK reset doesn't pass the dock's USB bridge; the hardware debug module.

### Phase 13 — Sound on the board (built and simulated 2026-12-08; board check waiting for the extractor)
- The board build has `HAS_SOUND(0)` (no sound output existed). Put the SID back and check it fits (46% LUTs,
  55/56 block RAM without it; the SID alone was ~7,600 LUTs).
- HDMI audio: our HDMI output is picture-only (DVI). Sound needs real HDMI: **data islands** in the blanking (TERC4
  coding, guard bands, preambles, BCH error correction), packets: Audio Clock Regeneration (N = 6144, CTS = 25200 for
  48 kHz at 25.2 MHz), Audio Sample (2-channel L-PCM), AVI InfoFrame, Audio InfoFrame; video guard bands.
- Built and tested in simulation first (a decoder in the test bench checks every packet and the samples), so that
  the day the HDMI audio extractor arrives only the board check is left.
- ✅ MIRAGE PATROL with its music and sound effects from a speaker on the extractor.
- **Done 2026-12-08 (simulated, board check waiting for the extractor):** `boards/primer25k/hdmi_encode.v` (picture
  delayed 12 pixels to see DE early; an island with 2 packets every line from hsync; audio packets of 4 samples,
  channel status 48 kHz/16-bit; ACR every 4th line with **CTS 25175**: the sound chip's rate is clock x 48000 /
  25,175,000, so this matches on any clock; AVI + Audio InfoFrames once a frame), layouts checked against
  hdl-util/hdmi. `make test-hdmi` decodes it like a receiver: all checks pass. Board build with the SID: 66% LUTs,
  55/56 BSRAM, clk 36.7 MHz. To do on the board: flash, picture still fine on both monitors, sound out of the
  extractor; if a TV refuses the audio, suspects: channel 0 bit 3 (we send 1 always, like hdl-util), ACR rate, CTS.

### Phase 16a — The math unit ✔️ (2026-12-08, on the board)
- `rtl/io/mathu.v` at `$D300`: 16x16 multiply, 32/16 divide (failure flag), signed or not, multiply-accumulate
  (MODE bit 2; writing MODE clears RESULT). 17 clocks, one bit a clock, ~440-500 LUTs; reading RESULT early holds
  the CPU (registered rdwait). `make test-math`: exact against C++ at 25 and 3 MHz.
- Hardware multipliers (`FAST_MUL`, `rtl/io/mul12.v`, 4 x GW5A MULT12X12): nextpnr can't place them yet (and its SA
  placer crashes); a one-clock multiply in LUTs would cost ~2,000 LUTs. Off for now.
- Measured with SPIN3DM (SPIN3D with umul8/div16_8 on the unit, rotation as multiply-accumulate), board = simulator:
  "could do" +5 to +11% (sixteen cubes 45 -> 50, math share 65% -> 53%; four solid ships 46 -> 51). The rotation
  is twice as fast, but it was a third of the math, and the 6502 still feeds the unit 8 writes a product. Bigger
  gains would need a unit that does more per access (a point in, the turned point out: a geometry engine, as in
  the PlayStation): for the next-generation machine. Kept: divides ~300 -> ~40 cycles; for CIRCLE, game math.
- Board build with the SID, HDMI audio packets and the math unit: 70% LUTs, 55/56 BSRAM, 35.3 MHz; flashed, boots.

### Phase 16b — The graphics BASIC on the board, and Gowin's own tools (2026-12-08)
- **Graphics BASIC v1 on the real board:** BASIC's hooks in the flashed build; `RUN "GBASIC"` (on the card);
  GRAPHICS/CLS/COLOR/PLOT/LINE/BOX/FILL/CIRCLE/PAD() work; the user's pad is on P2: `PAD(2)` (Circle 8192,
  Triangle 4096). Install no longer calls BASIC's CLR (it resets the CPU stack: from the monitor it looped).
- **Gowin EDA, headless** (`make board-gowin`, `boards/primer25k/gowin/build.sh`: gw_sh.exe from WSL, sources
  copied to C:\temp\mirage64-gowin; the user's education license). Needed: `use_cpu_as_gpio` etc.; memories
  without read-before-write (ram.v, the font, the palette keep their output on a write: same behavior here);
  Arlet's ALU renamed (as in the open-source flow). Result: logic **12,323 LUTs (54%)** vs 15,904 (69%), the
  SID's multiplier in DSP blocks automatically, CPU clock 36.5 MHz.
- **The Gowin build on the board** (loaded, not flashed; 25.0 MHz, measured: 1,800 pictures in 30.29 s = 59.4 Hz):
  boots, keyboard, SD card, SPIN3D, SPIN3DM, MAZE3D all fine (the user). Two fixes in the copies first: the USB
  host's ROM image wasn't copied (Gowin only warns, then sweeps the empty ROM: no keyboard; now built in logic,
  else it was BSRAM #57), and Gowin mis-maps the palette's 13-bit RRRR-0-GGGGBBBB lane layout (scrambled colors,
  red bits in different places for write and read): its copy uses 16 bits, 0000RRRR GGGGBBBB (two 8-bit lanes).
  Logic 13,846 LUTs (61%), **BSRAM 54/56**, fmax 37.2 MHz.
- **No shadow SRAM on the GW5A-25**: Gowin: "Not support distributed RAM in current device" (my earlier memory
  inventory was wrong). A memory marked `distributed_ram` becomes flip-flops: the sprite attributes (2 x 64 x 32
  bits) freed 4 BSRAM but cost 2,900 LUTs (CLS 98%): rejected. Real savings must come from block RAM layouts:
  the sprite attributes (4 BSRAM for 4 Kbit: 32-bit reads), the palette (2 copies, one per read port), the
  serial FIFOs (1 each).
- **Chip version:** Gowin knows two GW5A-25 versions; built as **25B** it maps those memories to shadow SRAM (142
  RAM16SDP, no warning); Sipeed says the Primer 25K is a **25A** (same chip ID, 0x1281b), where Gowin refuses it.
- **Decision (the user, 2026-12-08): the open-source flow stays the main one**; `make board-gowin` is kept as a
  second opinion (timing, resources, and finds like the PLL). Gowin's gains (about 10% fewer LUTs, DSP multipliers)
  don't outweigh a licensed Windows tool for a project anyone should be able to build.
- **Next (Day 8):** the in-spec 25.0 MHz clock for the open-source build (UART divisor, C64 clock, CTS from a
  clock parameter), then the block RAM rework: sprite attributes in one 16-bit memory (4 -> 1 under Gowin),
  the palette as one true dual-port memory (2 -> 1), both serial FIFOs in one block (2 -> 1); measured on the
  open-source build. Aim: free block RAMs for a blitter (textures).
- **Found by Gowin's checks: our PLL runs out of spec**: 50 MHz / IDIV 5 = a 10 MHz comparison frequency, the
  GW5A's minimum is 19 MHz (it works, but out of spec). Exactly 25.2 MHz with the x5 (HDMI), x2 (SDRAM) and 12 MHz
  (USB) ratios is impossible in spec from a 50 MHz crystal. In-spec choice: **25.0 MHz** (VCO 1250: 25.0 / 125 /
  12.02 / 50.0; the CPU 0.8% slower, 59.5 Hz refresh; the C64 clock, the UART divisor and CTS recomputed from a
  clock parameter). **Decision pending (the user).** The Gowin build runs at 25.0 (below).
- The dock's USB bridge (BL616) once stopped sending board -> PC (input still worked); only unplugging it fixed it.

### Phase 16c — Day 8: an in-spec clock, a build marker, block RAMs back, Gowin vs open source (2026-12-09)
- **25.0 MHz** on the board (PLL IDIV 1, MDIV 25: VCO 1250; 25.0 / 125 / 12.02 / 50.0 MHz): in spec. One
  parameter, `CLK_HZ`, now times everything: the UART divisor (217), the C64 clock (clock_gen: exact, 985,248 /
  1,022,727 ticks a second at 25.0 and at 25.175, checked), key repeat, HDMI audio CTS (= clock / 1000). The
  simulator keeps 25.175. `PLL_25_2 = 1` in serial_top.v brings back 25.2 MHz if a monitor refuses 59.5 Hz.
- **Build marker:** sysctl `BUILD` $D606 (0 simulator, 1 board/open-source, 2 board/Gowin) and `CLOCK` $D607
  (100 kHz units: 252 simulator, 250 board). make test-serial checks them.
- **Block RAM 55 -> 51 (open-source build):** sprite attributes in ONE 128 x 32 memory (word 2n+1 first: Y, Z,
  size decide; word 2n only for sprites on the line: +1 clock per drawn sprite); the keyboard's event queue and
  the UART's TX FIFO (now 16 bytes; RX stays 256) in flip-flops (`syn_ramstyle = "registers"`: Yosys and Gowin
  both read it). The USB host ROM in logic made nextpnr fail placement (wide muxes): it stays a block RAM there
  (Gowin builds it in logic). Also fixed: the math unit's 4 DSP multipliers were instantiated even with
  FAST_MUL = 0 (their outputs unused, still kept: nextpnr can't place them): now only with FAST_MUL.
- **Gowin vs open source, the same design** (Gowin also gets clock constraints: generated PLL clocks, USB clock
  asynchronous): logic slots (LUT + ALU share them) **19,475 (85%) vs 13,514 (59%)**; nextpnr adds ~3,200
  pass-through LUTs in front of flip-flops, Gowin's synthesis is ~2,200 LUTs smaller (it maps the SID's multiply to
  3 DSP blocks itself); fmax 34.6 vs 36.9 MHz; BSRAM 51 vs 52. Gowin full (USB ROM in logic, FAST_MUL=1, 7 DSP):
  14,028 (61%), 51 BSRAM, 36.8 MHz, no negative slack. Feeding Yosys' netlist to Gowin's placer failed (its
  netlist reader rejects Yosys' DPX9B pins): only whole flows compared.
- **Blitter room:** ~1,500-2,500 logic cells + 1-3 BSRAM. Open source: ~3,600 slots free (would reach 92-96%:
  likely unplaceable). Gowin: ~9,000 free.
- **Decision (the user, Day 8): Gowin's tools build the board, permanently; the open-source board flow is retired**
  (no double maintenance; the simulator, tests, web version stay fully open source; Gowin's Education edition is
  free). `make board` = Gowin -> build/board/serial.fs; `make prog` / `make flash`. The script's patches moved into
  the sources: DSP guard `ifdef VERILATOR / elsif YOSYS` (Yosys still draws the live schematic), FAST_MUL = 1 (math
  multiply in 2 clocks), the palette as 0000RRRR GGGGBBBB, the USB ROM in logic, BUILD = 2. Removed: make pnr,
  make synth, blink.v, top.v, primer25k.cst, dock.cst. Board build: 61% logic, 51/56 BSRAM, 7 DSP, 36.8 MHz.
  docs/GETTING_STARTED.md section 6: the real board. make test: all suites pass. NOT yet on the board.

### Phase 17 — The blitter, stage 1 ✔️ in the simulator (2026-12-09, Day 8)
- Design and plan: `docs/proposals/phase-17-blitter.md` (the user: "we want all of it, in stages, each with a mini game":
  MAZE3D first, then SPIN3D's ships, then a top-down game).
- `rtl/video/blitter.v` at `$D800`: WIDTH x HEIGHT bytes; destination DSTEP/DROW (signed), source SSTEP/SROW in 16.8 fixed
  point; FILL, COPY from main RAM, TRANS (skip VALUE). The source is main RAM through the block RAMs' second port
  (`ram.v` `b_*`: the CPU never waits, no extra block RAM); writes to video memory asked LAST (after the CPU, layers,
  sprites: `video.v`); a 4-byte queue; registers copied at the start; a GO while busy holds the CPU (`clock_gen` bhold).
- `make test-blit`: 900 random jobs vs a C++ model, byte-exact, instant and STRESS memory; registers read back.
- **MAZE3DB** (`maze3d.s` with USE_BLIT): 2 fill jobs (ceiling, floor) + one copy job per wall column, handed over right
  after its ray (drawing overlaps the casting). First picture identical to MAZE3D's; **12.0 ms vs 27.1 ms (2.2x)**: 60
  pictures a second possible (the rays are now the work).
- Board build: +700 logic cells (64%), BSRAM 51/56 unchanged (main RAM SP -> DPB), 36.7 MHz. **On the board: MAZE3DB
  60 fps (could do 86-88) vs MAZE3D ~30** (the user: "way faster"); flashed.

### Phase 17 — The blitter, stage 2: lines and spans ✔️ on the board (2026-12-09, Day 8)
- MODE bits 3-2: RECT / LINE / SPANS. LINE: Bresenham exactly as SPIN3D's 6502 lines (e -= EMIN; below 0: e += EMAJ and
  a step DROW; DSTEP along); new registers ERR, EMIN, EMAJ. SPANS: a filled shape, each row's left/right ends read from
  four tables in main RAM (one page apart: SPIN3D's own XLL/XLH/XRL/XRH), DST = the first row's start, DROW apart.
- **SPIN3DB** (spin3d.s with USE_MATH + USE_BLIT): lines (also the erase in black) = LINE jobs; solid faces: the CPU
  still computes the edges, into two table sets used in turn (the blitter reads one face's while the next one's are
  made: a GO returns only when the previous job is fully handed out), one SPANS job a face; wiped boxes = FILL jobs.
- make test-blit: random lines and spans in the model batches; SPIN3DM vs SPIN3DB first pictures identical (a wireframe
  and a solid test): 7.35 -> 5.48 ms, 15.22 -> 9.57 ms in the simulator.
- **On the board: every SPIN3D test at 60 fps.** 16 wire cubes 60 (could do 77; SPIN3D: 30/45), 4 wire ships could do
  118 (76), **4 solid ships 60 (could do 75; SPIN3D: 30/46)**, 5 solids 98. Logic 65% (+200 cells), 37.4 MHz.
- Bugs found on the way: SPANS stepped its table row by SSTEP for every byte (the random test always had SSTEP 0: now
  random); SPIN3DB's first table pointers sat on the dashboard's zero page. And the "open issue" from the test rework:
  vram.v dropped the reads it owed when a test switched STRESS off (simulation only).


### Phase 17 — The blitter, stage 3: from video memory, 4-bit BOBs, stretched blocks ✔️ on the board (2026-12-09, Day 8)
- **SRCV** (MODE bit 4): the source in video memory (bit 16: SRCB $D81D). **TRANS4** (bit 5): a 4-bit pixel equal to
  VALUE's low nibble is see-through: the blitter reads the destination byte and merges (read-modify-write).
  **SWAP4** (bit 6): the two pixels of a byte change places (mirrored 4-bit images, with a negative SSTEP).
  **SRFRAC / SRSTRIDE** ($D81E-$D81F): a row accumulator, so a source of R rows stretches exactly onto any height
  (a 16.8 address alone can only step whole bytes: a fraction of a row landed mid-row: the first stretched gem
  came out as stripes).
- A new pipeline in blitter.v: per byte an entry (8 deep), the reads it needs queued (8) and their answers matched
  in order (the video chip's owner queue has a new owner, the blitter), finished bytes into the write queue (4);
  writes before reads (no deadlock). A job that reads video memory starts only when every earlier write is done.
- make test-blit: the random batches add video-memory sources, TRANS4, SWAP4, row accumulators (330 jobs, model
  byte-exact, instant and STRESS memory); plus an ARENA check (it keeps drawing; the player and creatures on screen).
- **ARENA** (`sw/demos/arena.s`, data `sw/tools/make_arena_data.py`): a top-down mini game, 4-bit 320 x 176, double
  buffered + a clean background, everything drawn by the blitter: the arena from 16 x 16 tiles (copies inside video
  memory), each frame the objects' old boxes restored from the background and the objects drawn as BOBs
  (see-through, mirrored when facing left, gems stretched as they are taken and come back). Pad/arrows move, SPACE
  adds 8 creatures, B removes 8.
- **On the board: 23 objects 60 fps, 7% busy; 103 objects 60 fps, 40% busy** (~250 BOBs at 60 fps: four times the 64
  hardware sprites). Logic 69% (+830 cells), BSRAM 51/56, 34.0 MHz.

### SIDPLAY: a menu, and most C64 tunes ✔️ on the board (2026-12-09, Day 8)
- `RUN "SIDPLAY"` is now a **menu** (`sw/apps/sidplay.s`, $C000) of `MUSIC/`: titles and composers from the files'
  headers, up/down or the pad, Enter plays, Q back to the menu on the same tune. It carries the **player**
  (`sw/apps/sidcore.s`, copied to $0320, 21 bytes free) and is loaded again when a tune ends (tunes may use its memory).
  Grey = doesn't fit (below $0800 or into I/O, worked out from the header and the file size).
- **RSID tunes**: the player sets up the C64 as its kernel leaves it ($01 = $37, the CIA timer), calls INIT, then
  plays at what INIT chose (the raster interrupt: once a frame; or the timer) through $0314 or $FFFE.
- **Tunes in the DOS's memory** ($9B00-$9FFF): parked in banked RAM while loading, swapped in around every call (2.5 KB
  a beat, so the CPU runs at 25 MHz while parked); between calls the DOS finds its memory as it left it.
- 14 tunes from the High Voltage SID Collection, kept out of git (`hvsc/`, copyrighted), on the board's card through
  the new **`make board-link`** (a TCP port passed to the board's serial bridge, so `m64 --port localhost:6465 put`
  works with the real board). 12 play; **Ghostbusters** waits for its speech (NMI samples through the C64's second CIA)
  and **Arkanoid**'s first songs never return from INIT (the game's own main loop): both hang (the reset button gets
  out). Phase 17b.
- HDMI: the AVI InfoFrame now says the picture is **4:3** (VIC 1): wide monitors that respect it show black bars
  instead of stretching circles into ovals. The user's small LCD ignores it; its own 4:3 setting fixed the picture.

### Phase 17b — Sampled sound and speech ✔️ in the simulator (decided Day 8, built Day 9: 2026-12-10)
- Asked "could it run C64 games?": only as a C64 copy (6510 port, cycle-exact timing, a real VIC-II reading main
  memory, two CIAs, 1541 fast loaders), in practice a second bitstream: **not our goal** (the user). What we take:
  C64 features that make the Mirage 64 better, without giving anything up.
- A second timer chip at **$DD00** (timers A and B) on the CPU's **NMI**; the kernel passes NMIs on through a RAM
  vector ($0318, as on the C64); a **RESTORE-style key** (NMI) as the escape from a program that hangs.
- The sound chip: the 6581's **volume click** (a change of $D418 is heard), how the C64 plays 4-bit samples and speech.
- The test: Ghostbusters' speech in SIDPLAY. Then Arkanoid: a "real interrupts" mode in the player for tunes whose
  INIT never returns (needs room: the player has 21 bytes).
- **Built (Day 9):**
  - `rtl/io/timer.v` has timer B (counting the clock or timer A's run-outs, ICR bit 1); a second copy at **$DD00**
    drives the CPU's NMI pin. The kernel's NMI goes through **NMINV $0318**, as on the C64.
  - The sound chip needed nothing: it already had the 6581's DC offset, so volume writes are heard.
  - **The 6510 port** (BANK bit 6, opt-in, so BASIC's own use of $00/$01 is safe): a write to $0001 switches our
    ROMs as the C64's $01 does (HIRAM: kernel; LORAM and HIRAM: BASIC). Ghostbusters keeps its player in the RAM
    under the kernel ROM and flips $01 between $35 and $37: without the port it crashed.
  - **The C64 corner** of the kernel ROM ($EA31-$EA86, `sw/mirage64.cfg`): our interrupt code at the C64 kernel's
    addresses, so handlers ending in JMP $EA31 / $EA7E / $EA81 land on the real thing (the ROM split in three).
  - **RESTORE = Page Up** (as in VICE): the ROMs switched on, an NMI that comes even with timer 2's line stuck
    (the line is pulled low for a clock first), the kernel through **RESTOREV $031A** (power-on: sound and
    interrupts off, BASIC's READY. with the program kept).
  - **SIDPLAY rebuilt**: the menu loads the tune into banked RAM and saves the DOS's memory and itself in bank 9;
    the player copies the tune into place and plays with the 6510 port on, our kernel out of the way (it reads the
    keys and prints straight to the chips), sets $01 as a C64 player would ($37 RSID; PSID $35/$36/$37 by where
    the tune lies), and copies everything back on Q or Page Up. No more swapping around every call.
  - Tests: make test-irq (timer 2's NMIs, timer B, RESTORE out of a hang with the ROMs off and the NMI line
    stuck), make test-sound part 4 (`MUSIC/DIGI`, "Sampled Sound": a 4-bit sine through the NMI, 500 Hz measured).
  - In the simulator: **all 14 test tunes play**; Ghostbusters says "Ghostbusters!" then plays its music.
    Still to do: Arkanoid's raster interrupt comes from our 60 Hz screen (it plays ~20% fast).
  - Fixed after the user listened on the board (speech fine, music garbled): C64 handlers acknowledge with
    **INC $D019**; a real 6502 writes the old value first (clearing the flag), our CPU core writes once, so the
    music played 27 times too fast. The decoder now marks read-modify-write writes (`rmw_write`) and the video
    chip clears what was read. SIDPLAY also sets the C64 kernel's PAL/NTSC flag ($02A6).
  - **Samples for our own programs** (the user's pick while away): `sw/tools/wav2smp.py` (WAV -> .SMP: "SMP", 1,
    the timer's latch, one 4-bit sample a byte, $FF; glides from and to full volume, no clicks); the core engine,
    version 2: **BLOAD** ($8018, a file into banked RAM) and **SAMPLE** ($801B, play from a bank through timer 2's
    NMI, no zero page: it plays on under BASIC); the graphics BASIC's `SAMPLE "F.SMP",b` / `SAMPLE b` / `SAMPLE 0`
    (keyword 10: after PAD, so saved programs keep their numbers); `TALK.BAS`. make test-engine: a 500 Hz test tone
    loaded and played from BASIC, measured at the audio pins; BASIC works on meanwhile. On the board: it runs.
  - The user's ears on the board: TALK "sounds pretty good"; Ghostbusters' tune "very perfect" but a hiccup every
    ~3 s: the handler plays only when the raster flag ($D019 bit 7) is up; SIDPLAY's beat (an NTSC frame, 59.83/s)
    outran the board's screen (59.52/s at 25.0 MHz) once every 1 / 0.31 = 3.2 s. New **$D02F ISRSET** (Mirage only:
    1s set flags): the player raises the raster flag on its own beat. (TALK's Q: the USB keyboard gives "q".)

### Games, the first: CIRCUIT CHASE ✔️ in the simulator (2026-12-10, Day 9)
- The user's pick for "one more major item" on Day 9: a first arcade game, in the maze-chase genre, all our own
  (name, theme, maze, characters, sounds). `sw/games/chase.s`, data by `sw/tools/make_chase_data.py`.
- BLIP, a spark, eats the energy dots of a circuit board (the maze designed for it: checked by the script, every
  dot reachable, no dead ends, a wrap-round tunnel); four GLITCHES hunt it, each its own way: CRASH straight at it,
  LAG 4 cells ahead of it, LOOP from afar but shy close up, STUCK at BLIP's mirror image; scatter/chase phases;
  DEBUG CHIPS turn them green (catch them: 200, 400, 800, 1600), their eyes run home along a precomputed path
  (the greedy rule alone circled under the home box forever: a breadth-first search in the script fixes it).
- Layer 0 tiles (a green board with copper traces, each wall drawn from its neighbours), 16 x 16 sprites in
  palette variants, text for the score; SID effects and a start jingle in the VSYNC interrupt; speech (Day 9's
  SAMPLE) if CHASE/READY.SMP and CHASE/OVER.SMP are on the card. Messages punch a hole in the board (the text layer
  has no opaque background here).
- make test-chase: steering eats dots, the glitches leave home, a chip, a catch, the eyes back, a death, a cleared
  board, ESC to BASIC.

### Graphics BASIC v2: games in BASIC ✔️ (2026-12-10, Day 9)
- The engine, version 3 (its entry table now full, $8000-$802F): SPRITE ($801E), SPRDEF, HIT, JOY, SOUND, VSYNC.
  Sprites 16 x 16, 16 colors (the standard ones, or another 16 by a palette offset), 320 x 240 coordinates, between the
  layers (PRINTed text stays in front); 64 images at video address $16000. SOUND ends its notes with the SID's own
  envelope (no interrupt handler left behind in RAM for the next program to trip over).
- The graphics BASIC, version 2: SPRITE, SPRDEF, HIT(), JOY(), KEY(), VSYNC, SOUND, VOLUME, LOCATE, PALETTE (keywords
  11-20: version 1's keep their numbers). Its BASIC side moved below the engine ($7800-$7FFF, the engine still at
  $8000 by its rules; `gbasic.cfg` places both): BASIC programs get ~29 KB. `RUN "GBASIC"` or SYS 30720.
- ROCK RAIN (`sw/examples/rockrain.bas`, ~50 lines): a ship, rocks raining, shots, a gem, score and ships:
  **60 frames a second in plain BASIC** with 9 sprites and 13 collision tests a frame.
- make test-engine checks every new command (attributes and pixels in video memory, HIT, JOY/KEY with keys held,
  SOUND's frequency and waveform in the sound chip, LOCATE, PALETTE, VSYNC's 30 pictures).
- Lessons: a CMP leaves the carry as it found the comparison (a missing SEC sent every new statement to its
  neighbour's code); `GO` is no name for a variable in Microsoft BASIC (it starts GOTO); BASIC lines over ~70
  characters are cut off.

### STARLANE, the flagship: designed (Day 9); milestones 1 (flight + combat) and 2 (docking, the station, the market) ✔️ on the board (Day 10, 11); 3 (the galaxy) ✔️ in the simulator (Day 11)
- Agreed with the user: our own space trading and combat game in the genre (trade, upgrade, dogfights, pirates,
  docking), named STARLANE (the name confirmed by the user on Day 10). Ours: solid shaded 3D (SPIN3DB) and textured planets (landing: maybe later), a
  docking tube with a guide beam (an auto-dock computer to buy), talking stations and ship computer (SAMPLE), a
  story thread with an end goal (find the MIRAGE, a ghost station that moves between systems), SID music. Two flight
  modes: assisted (like a plane in space, the default) and Newtonian (assist off: drift, turn, thrust).
- Files: its own folder on the card; everything loaded into banked RAM at the start (no waiting for the card while
  playing); rarely used screens as overlays copied in from banked RAM; the galaxy generated from a seed; saved
  games on the card.
- Milestones: (1) flight + combat, (2) docking + the station + a market, (3) the galaxy, jumps, the map, (4) AI,
  police, legal status, cargo, missiles, (5) the outfitter, ranks, saving, (6) the story, speech, music, polish.
- **Milestone 1, flight and combat: built Day 10 (2026-12-11), on the board** (`sw/games/starlane.s`, data
  `sw/tools/make_starlane_data.py`, `make test-starlane`). Decided with the user: the name STARLANE; the cockpit
  layout (the view 320 x 176 above, a panel with gauges and a scanner below); the left stick pushed forward = nose
  down. How it works: you stay at the middle and the universe turns and moves round you (each object: a 24-bit place
  and three 16-bit direction arrows, turned by p += q x angle, q -= p x angle on the math unit; one object's arrows
  straightened a frame); faces lit by a light that turns with the universe and filled by SPANS jobs, CLIPPED (each
  edge walked in 16.16 fixed point only over the rows inside the picture, each row's ends held inside it: ships slide
  off the edges); the cockpit is the text layer with our own characters (gauge bars, the scanner's ellipse); the
  scanner's dots and stalks and the crosshair are sprites. Ships (our designs, convex hulls): JACKAL (pirate fighter),
  MANTA (heavier, from wave 3), the station (a hexagonal drum with its docking slot as a decal). Pirates steer towards
  you (roll and pitch in proportion), fire when lined up within ~3.6 degrees, break away when close; waves of 2..6.
  Lasers heat up; shields recharge from energy. Flight assist (the default) vs Newtonian (TRIANGLE / N). 60 pictures
  a second with the station and two pirates (simulated time). An original title theme (A minor, three voices).
- **The user on the board (Day 10):** "pretty good frame rate". Fixed from the feedback: the pad was in the second
  port (STARLANE read only pad 1; now whichever answers, pad 1 first); reverse thrust (to a quarter of top speed
  backwards: backing away from the station); engines with inertia in assist mode (the speed follows the throttle
  at 1/8 unit a frame a frame: about 4 seconds to full speed and back; sideways drift fades at 1/32 a frame).
- Not yet: a ship nearer than its own size (a corner behind the eye) is left out rather than cut at the near plane;
  touching the station bounces you off (docking: milestone 2, below).
- **Milestone 2, docking and the station: built Day 10 (2026-12-11), in the simulator** (`sw/games/starlane/station.s`).
  Decided with the user: docking by skill with help (a guide beam; tolerances fair; a docking computer to buy);
  scoopable cargo canisters (a fuel scoop to buy); the station's screens as text menus over live 3D (your ship, the
  KESTREL, turning in the hangar). Docking: where you are in the station's own frame (the drawing's "eye"); inside
  the drum you came through the slot (|s| < 64, |r| < 24, wings within ~33 degrees of the slot, facing it within
  ~37, slower than 12) or you hit the hull (damage, bounced back). The tube: rectangles rushing past (LINE jobs).
  HAVEN STATION: MARKET (10 goods of our own, prices in BCD tenths of a credit, 4 price sets, random stock), EQUIPMENT
  (fuel scoop 200.0, docking computer 500.0), STATUS, LAUNCH; credits 100.0 to start; bounties 25.0 / 50.0; half of
  the pirates leave a canister. The docking computer: three phases (to a point 1200 out on the axis; stop and turn
  to face the slot, rolling to match the spin; straight in at 6), the velocity following its throttle exactly.
- **A bug found by the docking computer:** turning crept everything nearer. Each small rotation step (p += q x a)
  kept whole units only; turning slowly moves a point 1-2 units a frame, so the cut-off fraction added up (a station
  2.5% nearer after 5 s of turning; in its own frame, the axis seemed to swing 2 degrees a second). Places now keep a
  fraction byte (1/256 of a unit) per coordinate (the work area 27 -> 30 bytes) that the turning steps carry.
- **The user on the board (Day 11, 2026-12-12):** docking by hand works, trading and the menus are good. Asked for:
  turns with ease-in and ease-out ("a little bit of ramp up and ramp down", like the throttle, "but not too much").
  Done: the stick sets the turn rate wanted; the rate flown follows it by 3 a 60th (roll, pitch; yaw 2): full rate
  in about a third of a second, the same to stop (the docking computer's rates pass straight through).
- **Milestone 3, the galaxy: built Day 11 (2026-12-12), in the simulator** (`sw/games/starlane/galaxy.s`). The user
  left the choices to me ("you might as well do the milestone 3"); decided: **64 systems**, made when the game is
  built (make_starlane_data.py, a fixed seed, checked that every system can be reached on a full tank), each with a
  name of our own syllables, a place on a 256 x 128 chart (a unit = 0.2 light years), one of **8 economies** of our
  own (FARMING, MINING, INDUSTRIAL, HIGH TECH, OCEAN WORLD, CAPITAL, FRONTIER, REFINERY: each makes some goods cheaply
  and pays well for others, so there are trade routes), a **security** level (LAWLESS .. SECURE: how often pirates
  come and how many) and a **planet** (6 new colour ramps; plain or banded; its size and place). The start: HAVEN,
  in the middle, industrial, unsettled. **Fuel**: 7.0 light years a tank, 0.2 credits a tenth at any station
  (the EQUIP page). The distance: isqrt(4 x (dx^2 + dy^2)) tenths (the math unit adds the squares, a 12-step root).
  **The CHART page** at the station: a dot a system in its planet's colour, the fuel's reach as a circle, the course
  as a line, a cursor (the crosshair sprite); UP/DOWN goes through the systems nearest first, FIRE sets the course.
  **The jump**: L1 (or H) in flight, if a course is set, the fuel is there and nothing big is within 2048 units
  (the station or a pirate); 3 seconds' countdown (L1 again stops it); the tube in violet and cyan; the new system:
  its station ahead, its planet beyond, its own prices (the economy's, moved by -8..+7 sixty-fourths at each docking)
  and stock. **The planet**: one object drawn, not turned (a ball looks the same from everywhere): projected like a
  far object (its place / 256), then two SPANS jobs (or one a band): the disc dark, then the lit part over it: the
  disc cut by a second disc moved towards the light by r x (1 + light.z) (light behind you: full; behind the planet:
  a sliver). A row's half width from a table made per frame (x^2 + d^2 <= r^2, walked down: no square roots).
  Flying into it (nearer than 1.5 radii) is the end. The cockpit shows FUEL where WAVE was.
- **Bugs found on the way:** the far-to-near sort (milestone 1) put an object that belonged first at O_ORD+255
  instead of O_ORD+0 (a 6502 index of $FF is +255, not -1): it wasn't drawn that frame and a particle's byte was
  overwritten; rare before (a pirate farther than the station), every frame with a planet. And the program outgrew
  its space: 25 KB now, past $7000 where the face tables were; they moved to $9000 and an `.assert` stops the build
  if the program reaches its RAM tables again.
- **The analog sticks (done Day 9, the board still to try):** `rtl/io/gamepad.v` now asks 9 bytes an exchange and
  switches DualShock pads to analog mode by itself (config mode, analog + lock, back: the PlayStation's own
  commands), again about once a second while a pad answers as digital. $D708-$D70F: both pads' sticks (right X/Y,
  left X/Y, 0-255, 128 the middle). The simulated pads (`sim/common/gamepads.h`) speak the same commands; make
  test-pad checks the switch, the sticks, a digital pad, a DualShock plugged in later. (A bug found: the first bit
  of each command byte was sent as "is it $01?", right only for $01 and $42: $43 went out as $42.)
- **On the board (Day 9, with the user):** the real pad entered config mode but never left it (ID $F3): the exit
  command's third byte went out as $5A instead of $00, and the simulated pad didn't check it. Fixed; the simulated
  pad now ignores a command whose third byte isn't $00, as a real one does; the chip also repeats the exit while a
  pad answers $F3. Then: ID $73, every button, both sticks over 0..255 (resting at 123) on the user's DualShock.

### Phase 14 — First publication
- License chosen 2026-12-08 (the user left it to me: "to be shared with everybody"): **MIT** for code and hardware,
  **CC BY 4.0** for the blog; third-party licenses checked (all compatible; README "License").
- The blog's first journey: Days 1-8, ending with sound. Where to post, and making the GitHub repo public: the user's call.
- **2026-12-12 (the user's decisions): public on GitHub, the blog as a website.** The author is named (Ed Sahakian,
  edster9, with an email to write to) in the README, the LICENSE, the blog's byline and the site's footer; commits
  stay on the GitHub no-reply address. The site: `site/build.py` (Markdown -> HTML: the README, the roadmap, the
  blog, docs/; links between pages rewritten, links to code sent to GitHub, GitHub-style heading anchors, a lessons
  index, a footer), `site/style.css` (the C64's start-up screen colours), published by GitHub Actions
  (`.github/workflows/pages.yml`) on every push to main; `make site` / `make site-serve` locally. Not Jekyll: its
  templates read `{{` and `{%` as commands, and Verilog and 6502 code would be garbled. Reviewed before going public:
  no personal details or secrets in the files or the history, the HVSC tunes and the text-to-speech samples never
  committed, every third-party part's licence travelling with it (README, "Licence").

### Phase 15 — MAZE3D, a first-person maze ✔️ in the simulator (2026-12-08)
- A minimal Wolfenstein 3D-style raycaster: a small grid maze, textured walls drawn as vertical columns (the data
  port's step 320 walks down a column), flat floor and ceiling, walking and turning with the pad. Not a game: proof
  that it's feasible. Textures in RAM (the video memory is full with two pictures). Measured with SPIN3D's dashboard.
- **Done 2026-12-08 in the simulator** (`sw/demos/maze3d.s`, data `sw/tools/make_maze3d_data.py`): 4-bit picture
  so a 2-pixel column is one byte a row (port step 160), 160 rays, DDA with a 1/|cos| table, fisheye correction,
  64x64 brick and stone textures (lit/shaded), ceiling/floor as STA runs, collisions, a tour along shortest paths.
  26-29 fps (could do 32-36); the wall loop (23 cycles a pixel) is 37% of the time, the rays ~24%. Faster if
  needed: 4-pixel columns through both data ports at once, texel runs for close walls. Board run: next session.

### Later — ideas discussed with the user (2026-12-07, not scheduled yet)

**To fix (the user, end of Day 8): the live schematic's layout.** It has grown cramped as chips were added (the
blitter, the math unit): zoomed in, chip labels and pin names run into each other, and the title block (the
project name, author and so on) sits on top of chips. Respace the chips in `rtl/schematic.toml` (and the generator,
`sw/tools/make_schematic.py`, if labels need room of their own), move the title block clear of the drawing, and make
`make test-schematic` catch overlapping labels and boxes so it stays fixed.

**Decided Day 8 (2026-12-09):**
- **Frame rate**: a per-game setting in the engine (60, 30 or 20 pictures a second, fixed; game logic in 1/60 s
  steps). At 30 each picture gets twice the CPU and blitter time (flight simulators, crowded scenes); the screen
  itself always refreshes 60 times a second.
- **Wide monitors: solved, and the Mirage 64 stays 4:3.** The 4:3 InfoFrame didn't make the user's small LCD
  switch by itself, but its own aspect setting (wide -> 4:3) did: black bars, round circles. The user's decision:
  4:3 is what the 80s machines put out (C64, Apple), so no wider picture and no 720p mode ("that would be going the
  wrong direction"). The InfoFrame stays: monitors that read it switch on their own.

Talked through at the end of Day 6; each gets its own day (and its own blog chapter when built). Suggested order:
the video memory in SDRAM first (it unlocks most of this), then the graphics BASIC, the VS Code extension alongside,
the mouse and a desktop later.

**1. Mouse, GEOS-style desktop.**
- The USB core we use (nand2mario's `usb_hid_host`) already reads low-speed mice (buttons + X/Y); missing is only a
  mouse register for the 6502. A mouse pointer = one hardware sprite (as on the C64); a small windowed desktop with
  icons is realistic at 25 MHz (needs the video memory in SDRAM first).
- **Keyboard + mouse together**, options:
  - a **USB hub**: NOT with the current core (low-speed only; a hub is full-speed and low-speed devices behind it need
    extra protocol). Needs a full-speed core with hub support: a project of its own.
  - a **second USB port**: a second copy of the same core on two more pins + a USB-A breakout. Problem: free pins (the 3
    PMODs are HDMI, SD card, gamepad).
  - a **wireless keyboard+mouse combo with ONE receiver** (the user's idea; very common: Logitech MK/Unifying/Bolt,
    Microsoft, cheap 2.4 GHz sets). The receiver is one USB device with two HID interfaces (keyboard + mouse). Our core
    reads only the first interface it understands: teach it to poll both (modest change, no hub protocol). Catch: many
    receivers are **full-speed** (12 Mbit/s; the Unifying receiver, as far as we know), which the core can't do; some
    cheap ones are low-speed. **Check the receiver first**: plug it into the PC, attach to WSL (usbipd), read its speed
    and interfaces (`lsusb -t`, `lsusb -v`). Full-speed support would also be the first half of hub support.
  - Bluetooth: no (a whole radio protocol stack).

**2. More ROM: a graphics BASIC as a "cartridge".**
- The limit is the 6502's 64 KB address space (RAM, BASIC $A000, I/O $D000, kernel $E000 all taken), not the FPGA
  (whose block RAM frees up once the video memory moves out). So: bank switching, as C64 cartridges did.
- Proposal: **ROM banks as files** — extension code in the SDRAM, loaded from the SD card or flash at power-up, shown in
  the $A000 window (the banked-RAM mechanism exists: RAMBANK/BANK). Updating = copying a file, no FPGA rebuild.
- BASIC gets a hook: an unknown command/function -> ask the extension bank (like the C64's vectors at $0300).
- Model: **Simons' BASIC** (C64 cartridge; Final Cartridge III also added commands): `CIRCLE`, `LINE`, `BOX`, `PAINT`,
  `PLOT`, plus Mirage ones: `SPRITE n,x,y`, `LAYER`, `TILE`, `SCROLL`, `PAD(1)`, collisions, `PLAY` (SID).
- BASIC at 25 MHz is ~25x a C64's 1 MHz: with hardware sprites and scrolling, simple arcade games in pure BASIC become
  practical. High value.

**3. Game development tools: a VS Code extension** (kept apart from the lab bench, which stays the hardware-level tool).
- Already there: Mirage Link + `m64` push files into a running machine (lab bench over TCP, real board over serial);
  the whole machine runs in a browser (WebAssembly), so it can run inside a VS Code panel; we control the simulator,
  so VS Code's debugger protocol (DAP: breakpoints, stepping, memory) can work against it (the real board later, with
  the planned debug module).
- Order: (1) syntax + build for ca65 and BASIC, errors linked to lines; (2) one-key "run on the Mirage" (simulated or
  real); (3) asset editors: sprites, tiles/maps, palette, later a SID tracker, saving files the build turns into data;
  (4) the debugger; (5) a game construction kit (in the spirit of *Shoot-'Em-Up Construction Kit*), once sprites,
  maps and the graphics BASIC exist. The graphics BASIC could be one of its first languages.

**4. A new way to make games (the user's long-term vision, 2026-12-08: "make game development easy for people to
harness pure assembly power, but yet be able to code in a visual way").** BASIC goes a long way but isn't the final
answer; assembly is the real power. Wanted: something descriptive enough to build games of the size of the C64's
big RPGs, tested in the simulator and pushed to the board instantly. My feedback and the agreed direction, in layers:
- The 1980s answer to "too little code space": a small fast ENGINE in assembly + the game as DATA and SCRIPTS
  (bytecode is several times denser than 6502 code): Infocom's ZIL + Z-machine (we run it), SCUMM, Sierra's AGI,
  construction kits (Shoot-'Em-Up Construction Kit). The Mirage 64 suits it: 2 MB banked RAM + SD card hold the whole
  game; 25 MHz affords an interpreter.
- Existing work to build on, not reinvent: Prog8 (a language for the C64 and Commander X16), llvm-mos (C/C++ for the
  6502), Oscar64; NESmaker (visual NES games); 8bitworkshop (browser IDE + emulators).
- Layers: (1) the graphics BASIC's routines written as an engine library with a jump table, callable from assembly;
  (2) a real compiler (llvm-mos or Prog8) + the VS Code extension (build, simulate, push to the board); (3) a game VM
  + descriptive language for ONE genre first (top-down tile adventure/RPG), with visual editors for maps, characters,
  dialogue, events; (4) AI on top ("describe it, get the script", checked in the simulator). Genre kits succeeded
  historically; "one visual language for every game" mostly didn't.
- **Confirmed with the user (2026-12-08), the architecture:** like Python and its C libraries. A **Mirage core
  engine** of hand-tuned 6502 routines (line, circle, fill, sprites, scroll, tiles, sound, pads, math, banked memory)
  behind ONE fixed entry table with fixed calling rules (registers or a parameter block), resident on the board.
  Clients: the graphics BASIC first, then assembly programs, C/Prog8, the game VMs/script languages. Hot loops live
  in the core, decisions in the client. Layers: a shared core + swappable genre modules (RPG tiles and line of sight,
  shoot-'em-up scrolling and bullets ...); maybe one unified engine one day. Hardware helpers, if ever added, change
  only the core: every client gets faster.

---

## Folder layout (planned)

```
virtual_computer/
  rtl/              synthesizable Verilog: the computer itself
    cpu/            Arlet 6502 (cpu.v, ALU.v)
    mem/ video/ io/ sound/
    system_top.v    the motherboard (top-level pins only)
  sim/              C++ lab bench (never synthesized)
    common/         VGA decoder, PS/2 keyboard, SD card, audio, debugger
    native/         SDL2 + ImGui main
    web/            Emscripten main + HTML shell
  sw/               6502 software (cc65)
    kernel/ monitor/ basic/ tests/ apps/ zmachine/
  boards/           FPGA wrappers + constraints (Phase 12)
  docs/             memory map, register reference, design notes
  third_party/      msbasic, Dormann tests, fonts, ImGui
  Makefile
```

## Risks & open questions

1. **Simulation speed.** True VGA timing needs ~25 million clock ticks per simulated second. Verilator on a small design
   *may* reach real time natively. The Raybox VGA design reached 10–45%, and WASM will be slower. Fallbacks, in order:
   accept slower-than-real-time (BASIC and Zork are fine with that), only render visible pixels, use a sim-only reduced-clock
   video mode, or a sim-only shortcut for the video path (least preferred). We measure in Phase 1 before building on top.
2. **Arlet core details.** RDY and clock-enable behavior, and the synchronous-memory timing, need care when slowing the CPU
   relative to the system clock.
3. **Zork memory.** v3 story files are ~80–100 KB, but they are paged in from storage, as on a C64 with a floppy drive. Only
   the dynamic memory must stay in RAM. Ozmoo handles up to ~35 KB of dynamic memory on the C64, and Zork's is well under that.
