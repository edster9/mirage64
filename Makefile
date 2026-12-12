# ============================================================================
# Mirage 64 — top-level Makefile
# ============================================================================
# First time (docs/GETTING_STARTED.md):
#   tools/setup-toolchains.sh   install the toolchains (OSS CAD Suite, cc65) next to the repository
#   make doctor                 check that everything the project needs is here, and say how to get the rest
#
# The toolchains load themselves: if verilator or ca65 isn't on your PATH, make takes them
# from tools/env.sh, which finds them in $(TOOLCHAINS) (default: the folder this repository
# sits in), for make's own commands only. Tools already on your PATH win.
#
#   make shell        a terminal with the toolchains loaded (exit to leave it)
#   make doctor       what the project needs: found, or how to get it
#
#   make rom          assemble kernel + BASIC (sw/rom, sw/basic -> build/sw/rom.hex, basic.hex)
#   make              build the native simulator   (same as: make sim; builds the ROM too)
#   make run          build + launch it (window appears via WSLg)
#   make bench        native speed test (no window)
#   make screenshots  save a PNG of every test pattern to build/shots/
#
#   make web          build the browser version into build/web/
#   make serve        serve build/web at http://localhost:8064 (open in Windows browser)
#   make web-bench    WebAssembly speed test under Node.js (no browser)
#
#   make test-cpu     run Klaus Dormann's 6502 functional test on the hardware (PASS/FAIL)
#   make wave         record EVERY signal to build/wave/capture.fst (open with gtkwave)
#   make schematic MODULE=sysctl   draw a module's circuit (build/schematics/*.svg)
#   make lint         strict Verilog check with Verilator (-Wall)
#   make board        the real board's bitstream, by Gowin's tools (then make prog / make flash)
#   make site         the website (the blog, the lessons, the project pages) -> build/site
#   make site-serve   ... and look at it on http://localhost:8000/
#   make clean        delete everything generated (the build/ folder)
#
# The pipeline:
#   rtl/**/*.v ──verilator──▶ C++ class Vsystem_top ─┐
#   sim/common/*.cpp  (machine, VGA monitor, panels) ├─ g++ ──▶ build/native/mirage64
#   sim/native/main.cpp + Dear ImGui + SDL2 ─────────┘
#                                                    └─ em++ ─▶ build/web/index.html + .wasm
#   (sim/web/main.cpp instead of sim/native/main.cpp)
# ============================================================================

# ---- Toolchains: loaded automatically -----------------------------------------
# If verilator or ca65 isn't on the PATH, take PATH and the tools' variables from
# tools/env.sh (sourced in bash, for make's own commands only: your terminal is
# unchanged). It looks in $(TOOLCHAINS); any other script that sets the same things
# works too: make ENV_SH=/path/to/env.sh.
TOOLCHAINS ?= $(abspath $(CURDIR)/..)
ENV_SH ?= $(abspath $(CURDIR)/tools/env.sh)
NEED_ENV := $(if $(shell command -v verilator 2>/dev/null),$(if $(shell command -v ca65 2>/dev/null),,yes),yes)
ifneq ($(NEED_ENV),)
ifneq ($(wildcard $(ENV_SH)),)
env_var = $(shell TOOLCHAINS="$(TOOLCHAINS)" bash -c 'source "$(ENV_SH)" >/dev/null 2>&1; printf "%s" "$$$(1)"')
export PATH           := $(call env_var,PATH)
export VERILATOR_ROOT := $(call env_var,VERILATOR_ROOT)
export CC65_HOME      := $(call env_var,CC65_HOME)
export EMSDK          := $(call env_var,EMSDK)
export EMSDK_NODE     := $(call env_var,EMSDK_NODE)
export GHDL_PREFIX    := $(call env_var,GHDL_PREFIX)
endif
endif

TOP       := system_top
RTL       := $(abspath rtl/system_top.v $(wildcard rtl/*/*.v))
VLT       := $(abspath rtl/mirage64.vlt)    # Verilator config: lint waivers + debug probes
BUILD     := build

# ---- Build profiles (simulation speed) ----------------------------------------
# Chips that aren't essential can be left out of a lab bench build: the computer
# still works (BASIC, the DOS, the text screen), the simulation runs faster.
#   make run PROFILE=lean            no sound, sprites, layer 0, gamepads
#   make run NO="sound sprites"      any of: sound sprites layer0 pads
# Each combination builds in its own folder (build/native-no-...), so switching
# is quick after the first time. Tests and the FPGA always use the whole machine.
NO        ?=
PROFILE   ?= full
NO_ALL    := $(sort $(NO) $(if $(filter lean,$(PROFILE)),sound sprites layer0 pads))
FEATURES  := sound sprites layer0 pads
$(foreach f,$(NO_ALL),$(if $(filter $(f),$(FEATURES)),,$(error NO: unknown chip "$(f)" (one of: $(FEATURES)))))
empty     :=
space     := $(empty) $(empty)
PROFILE_TAG := $(if $(NO_ALL),-no-$(subst $(space),-,$(NO_ALL)))
FEATURE_PARAMS := $(if $(filter sound,$(NO_ALL)),-GHAS_SOUND=0) $(if $(filter sprites,$(NO_ALL)),-GHAS_SPRITES=0) \
                  $(if $(filter layer0,$(NO_ALL)),-GHAS_LAYER0=0) $(if $(filter pads,$(NO_ALL)),-GHAS_PADS=0)
FEATURE_DEFS   := $(if $(filter sound,$(NO_ALL)),-DMIRAGE_NO_SOUND) $(if $(filter sprites,$(NO_ALL)),-DMIRAGE_NO_SPRITES) \
                  $(if $(filter layer0,$(NO_ALL)),-DMIRAGE_NO_LAYER0) $(if $(filter pads,$(NO_ALL)),-DMIRAGE_NO_PADS)
NATIVE    := $(BUILD)/native$(PROFILE_TAG)

# The Schematic tab's drawing, generated from the Verilog (Yosys lists the chips,
# pins and nets) + rtl/schematic.toml (where each chip goes). The generator stops
# the build if a chip or port of system_top.v has no place on the schematic.
GEN       := $(abspath $(BUILD)/gen)
SCH_LAYOUT := rtl/schematic.toml
SCH_H     := $(GEN)/schematic_data.h
LINK_BUILD   := $(BUILD)/link
LINK_STUBS_H := $(GEN)/link_stubs.h      # Mirage Link's 6502 stubs, as C arrays (see "rom")
WEB       := $(BUILD)/web
EXE       := mirage64

# ---- 6502 software ----------------------------------------------------------
# ca65 (assembler) -> ld65 (linker, placed by sw/mirage64.cfg) -> two 8 KB ROM
# images (kernel + BASIC) -> hex text ($readmemh wants one hex byte per line:
# `xxd -p -c1` does exactly that).
# -g + -Ln: debug info and a label file (rom.lbl) so the debugger can show names.
SW_BUILD  := $(BUILD)/sw
ROM_SRC   := $(wildcard sw/rom/*.s)
ROM_OBJ   := $(patsubst sw/rom/%.s,$(SW_BUILD)/%.o,$(ROM_SRC))
ROM_HEX   := $(abspath $(SW_BUILD)/rom.hex)
BASIC_HEX := $(abspath $(SW_BUILD)/basic.hex)
# Microsoft BASIC: a copy of third_party/msbasic with sw/basic/mirage.patch applied.
BASIC_SRC := $(BUILD)/basic_src
# The two ROM chips' contents, handed to the hardware as Verilog parameters.
# The video chip's power-on font and palette (generated by sw/tools/make_video_data.py).
VIDEO_BUILD  := $(BUILD)/video
VIDEO_DATA   := $(VIDEO_BUILD)/font.hex
VIDEO_PARAMS = '-GFONT_FILE="$(abspath $(VIDEO_BUILD)/font.hex)"' \
               '-GPAL_FILE="$(abspath $(VIDEO_BUILD)/palette.hex)"'
ROM_PARAMS = '-GROM_FILE="$(ROM_HEX)"' '-GBASIC_FILE="$(BASIC_HEX)"' $(VIDEO_PARAMS)

# Dear ImGui (git submodule in third_party/imgui) — the GUI widgets,
# with its SDL2 (input/window) + SDL_Renderer (drawing) backends.
IMGUI     := $(abspath third_party/imgui)
IMGUI_SRC := $(IMGUI)/imgui.cpp $(IMGUI)/imgui_draw.cpp \
             $(IMGUI)/imgui_tables.cpp $(IMGUI)/imgui_widgets.cpp \
             $(IMGUI)/backends/imgui_impl_sdl2.cpp \
             $(IMGUI)/backends/imgui_impl_sdlrenderer2.cpp

COMMON    := $(abspath sim/common)
COMMON_SRC := $(abspath $(wildcard sim/common/*.cpp))
NATIVE_SRC := $(abspath sim/native/main.cpp sim/native/term_mode.cpp) $(COMMON_SRC)

SDL_CFLAGS := $(shell sdl2-config --cflags)
SDL_LIBS   := $(shell sdl2-config --libs)

# Verilator options:
#   --cc --exe --build : translate Verilog to C++, add our main(), and compile it all
#   -j 0               : use all CPU cores to compile
#   -O3                : optimize the generated model hard (speed matters!)
#   --x-assign/--x-initial fast : don't spend effort modelling unknown 'X' values
#   -Wall              : all warnings on — keep the hardware clean
#   -fno-split         : keep each always block in one piece. Verilator normally splits
#                        blocks into a piece per register, each re-checking its own
#                        conditions on every clock. Measured (speed pass): +13-17%.
VERILATOR_OPTS  := -O3 -fno-split --x-assign fast --x-initial fast -Wall --top-module $(TOP)

# C++ compiler speed flags for the native build (measured: +~10% simulation speed):
#   -march=native : use every instruction THIS computer's CPU supports
#                   (the binary may not run on an older PC — fine for a local build)
#   -flto         : link-time optimization — optimize across files, so Verilator's
#                   runtime (verilated.cpp) and our model can be inlined together.
#                   Must be given to both the compiler and the linker.
NATIVE_OPT := -O3 -march=native -flto=auto

# Profile-guided optimization (PGO), measured: ~18% less time per clock. Two steps:
#   1. build with -fprofile-generate, run a short benchmark (boot BASIC, CPU at both
#      speeds): the compiler records which code paths are hot
#   2. rebuild with -fprofile-use: hot paths laid out straight, rare ones out of the way
# Re-recorded automatically when the hardware or the simulator core changes.
# `make sim PGO=0`: a plain build.
PGO       ?= 1
PGO_DATA  := $(abspath $(BUILD)/pgo$(PROFILE_TAG))
PGO_STAMP := $(PGO_DATA)/profile.stamp

# The lab bench's compiler (measured, both with PGO: clang 18 ~5-7% faster than gcc 13).
# clang if it's installed with its linker and profile tool, else gcc. The tests always
# use gcc. `make sim COMPILER=gcc` to choose; switching compilers rebuilds everything.
CLANG_OK  := $(shell command -v clang++ >/dev/null && command -v ld.lld >/dev/null && \
                     command -v llvm-profdata >/dev/null && echo 1)
COMPILER  ?= $(if $(CLANG_OK),clang,gcc)
ifeq ($(COMPILER),clang)
SIM_OPT   := -O3 -march=native -flto=thin -Wno-unknown-warning-option   # (Verilator adds a gcc-only -W flag)
SIM_LD    := -fuse-ld=lld
SIM_CXX   := CXX=clang++ LINK=clang++
PGO_GEN   := -fprofile-generate=$(PGO_DATA)
PGO_USE   := -fprofile-use=$(PGO_DATA)/merged.profdata -Wno-profile-instr-unprofiled -Wno-profile-instr-out-of-date
PGO_MERGE := llvm-profdata merge -output=$(PGO_DATA)/merged.profdata $(PGO_DATA)/*.profraw
else
SIM_OPT   := $(NATIVE_OPT)
PGO_GEN   := -fprofile-generate=$(PGO_DATA) -fprofile-update=single
PGO_USE   := -fprofile-use=$(PGO_DATA) -fprofile-partial-training -Wno-missing-profile -Wno-coverage-mismatch
PGO_MERGE := true
endif
ifeq ($(PGO),1)
NATIVE_PGO := $(PGO_USE)
endif

# Gotcha: Verilator's generated Makefile appends its own optimization level
# (-Os, "optimize for size") AFTER our flags on our own .cpp files, and with
# g++ the LAST -O wins. Override its OPT_* variables so everything gets -O3.
VERILATOR_FLAGS = --cc --exe --build -j 0 $(VERILATOR_OPTS) $(ROM_PARAMS) $(FEATURE_PARAMS) \
                   -MAKEFLAGS "OPT_FAST=-O3 OPT_SLOW=-O3 OPT_GLOBAL=-O3 $(SIM_CXX)" \
                   --Mdir $(NATIVE) -o $(EXE) \
                   -CFLAGS "$(SIM_OPT) $(NATIVE_PGO) $(FEATURE_DEFS) -std=c++17 -I$(COMMON) -I$(GEN) -I$(IMGUI) -I$(IMGUI)/backends $(SDL_CFLAGS)" \
                   -LDFLAGS "$(SIM_OPT) $(SIM_LD) $(NATIVE_PGO) $(SDL_LIBS) -pthread"
.PHONY: FORCE all rom examples m64 sim run speed prof bench prof6502 screenshots web web-bench serve dist test test-cpu test-serial test-video test-keyboard test-schematic test-programs test-sd test-link test-sound test-irq test-pad test-game test-chase test-starlane test-full test-zork test-zork-full test-zork1 test-zork2 test-zork3 test-serial1 test-serial2 test-serial3 test-serial4 test-serial5 test-video-plain test-video-stress test-sound1 test-sound2 test-sound3 test-sound4 test-blit1 test-blit2 test-blit3 test-blit4 test-blit5 test-sdram test-sdram16 test-board-sys test-hdmi test-hdmi-sound test-engine test-math test-blit zref board prog flash term board-run board-link test-web wave schematic lint clean shell site site-serve check-env check-emcc doctor

all: sim

# ------------------------------------------------------------------ 6502 ----
rom: $(SW_BUILD)/rom.hex $(VIDEO_DATA) $(LINK_STUBS_H)

# Font (VGA-style 8x16, code page 437 order) + default palette for the video chip.
$(VIDEO_DATA): sw/tools/make_video_data.py third_party/fonts/u_vga16/FullGreek-VGA16.psf.gz
	python3 sw/tools/make_video_data.py third_party/fonts/u_vga16/FullGreek-VGA16.psf.gz $(VIDEO_BUILD)

# Each .s file is assembled on its own (with a listing: build/sw/NAME.lst),
# then ld65 links them all, resolving the .import/.export names between them.
$(SW_BUILD)/%.o: sw/rom/%.s $(wildcard sw/include/*.inc)
	@command -v ca65 >/dev/null || { echo "ca65 not found (looked in $(TOOLCHAINS)/cc65). Install it: tools/setup-toolchains.sh cc65 (then make doctor)"; exit 1; }
	@mkdir -p $(SW_BUILD)
	ca65 -g -I sw/include -l $(SW_BUILD)/$*.lst -o $@ $<

# Microsoft BASIC: copy the untouched upstream sources, apply our patch, and
# assemble with that copy FIRST on the include path (then our own files).
$(BASIC_SRC)/.patched: $(wildcard third_party/msbasic/*.s) sw/basic/mirage.patch
	@test -f third_party/msbasic/msbasic.s || { echo "BASIC sources missing — run: git submodule update --init"; exit 1; }
	rm -rf $(BASIC_SRC)
	mkdir -p $(BASIC_SRC)
	cp third_party/msbasic/*.s $(BASIC_SRC)/
	patch -s -d $(BASIC_SRC) -p1 < sw/basic/mirage.patch
	touch $@

$(SW_BUILD)/basic.o: $(BASIC_SRC)/.patched $(wildcard sw/basic/*.s) $(wildcard sw/include/*.inc)
	@mkdir -p $(SW_BUILD)
	ca65 -g -I $(BASIC_SRC) -I sw/basic -I sw/include -l $(SW_BUILD)/basic.lst -o $@ sw/basic/basic.s

# One link, two chips: the kernel ROM (rom.bin, the -o file) and the BASIC ROM
# (basic.bin, named in sw/mirage64.cfg).
$(SW_BUILD)/rom.hex: $(ROM_OBJ) $(SW_BUILD)/basic.o sw/mirage64.cfg
	ld65 -C sw/mirage64.cfg -m $(SW_BUILD)/rom.map -Ln $(SW_BUILD)/rom.lbl -o $(SW_BUILD)/rom.bin \
	     $(ROM_OBJ) $(SW_BUILD)/basic.o
	xxd -p -c1 $(SW_BUILD)/rom.bin > $@
	xxd -p -c1 $(SW_BUILD)/basic.bin > $(SW_BUILD)/basic.hex
	@echo "ROMs: $(SW_BUILD)/rom.bin (kernel, \$$E000) + $(SW_BUILD)/basic.bin (BASIC, \$$A000), map in $(SW_BUILD)/rom.map"
$(SW_BUILD)/basic.hex: $(SW_BUILD)/rom.hex

# Mirage Link stubs: 6502 helpers the PC writes into the Mirage 64's RAM and calls
# (sw/link/*.s). Assembled to raw binaries, then turned into C arrays for the PC side.
$(LINK_STUBS_H): sw/link/put.s sw/link/get.s sw/link/stub.cfg sw/include/mirage64.inc
	@mkdir -p $(LINK_BUILD) $(GEN)
	@for s in put get; do \
	  ca65 -I sw/include -l $(LINK_BUILD)/$$s.lst -o $(LINK_BUILD)/$$s.o sw/link/$$s.s && \
	  ld65 -C sw/link/stub.cfg -o $(LINK_BUILD)/$$s.bin $(LINK_BUILD)/$$s.o || exit 1; done
	@{ echo "// Generated by make from sw/link/*.s: the Mirage Link stubs (6502 code for LINK_BUF)"; \
	   cd $(LINK_BUILD) && xxd -i put.bin && xxd -i get.bin; } | sed 's/^unsigned/static const unsigned/' > $@
	@echo "Link stubs: $(LINK_BUILD)/put.bin ($$(stat -c%s $(LINK_BUILD)/put.bin) bytes), get.bin ($$(stat -c%s $(LINK_BUILD)/get.bin) bytes)"

# ------------------------------------------------------------- examples ----
# Example programs: sw/examples/*.bas are ready to load; *.s are 6502 machine-code
# programs assembled into .prg files (2-byte load address + code) for File > Open.
EX_BUILD  := $(BUILD)/examples
EX_PRGS   := $(patsubst sw/examples/%.s,$(EX_BUILD)/%.prg,$(wildcard sw/examples/*.s))

# Tools (sw/apps: SIDPLAY, at $0320) and music (sw/music: .sid files, PSID format).
APPS_BUILD  := $(BUILD)/apps
APP_PRGS    := $(APPS_BUILD)/sidplay.prg   # (SIDPLAY: the menu at $C000, carrying the player sidcore)
GAMES_BUILD := $(BUILD)/games
GAME_PRGS   := $(patsubst sw/games/%.s,$(GAMES_BUILD)/%.prg,$(wildcard sw/games/*.s))
ENGINE_BUILD := $(BUILD)/engine
ENGINE_PRGS := $(ENGINE_BUILD)/engine.prg $(ENGINE_BUILD)/engine_drive.prg $(ENGINE_BUILD)/gbasic.prg
DEMOS_BUILD := $(BUILD)/demos
DEMO_PRGS   := $(DEMOS_BUILD)/spin3d.prg $(DEMOS_BUILD)/spin3dm.prg $(DEMOS_BUILD)/maze3d.prg $(DEMOS_BUILD)/maze3db.prg $(DEMOS_BUILD)/spin3db.prg $(DEMOS_BUILD)/arena.prg
ZORK_PRG    := $(BUILD)/zmachine/zork.prg
MUSIC_BUILD := $(BUILD)/music
MUSIC_SIDS  := $(patsubst sw/music/%.s,$(MUSIC_BUILD)/%.sid,$(wildcard sw/music/*.s))

examples: $(EX_PRGS) $(APP_PRGS) $(MUSIC_SIDS) $(GAME_PRGS) $(DEMO_PRGS) $(ENGINE_PRGS) $(ZORK_PRG)

# The Z-machine (Phase 11): Infocom's games. A game-style program at $1000; the
# story files (third_party/zork) go on the card as /ZORK/ZORK1.Z3 ...
$(ZORK_PRG): sw/zmachine/zmachine.s sw/games/game.cfg sw/include/mirage64.inc
	@mkdir -p $(dir $@)
	ca65 -g -I sw/include -l $(BUILD)/zmachine/zork.lst -o $(BUILD)/zmachine/zork.o $<
	ld65 -C sw/games/game.cfg -Ln $(BUILD)/zmachine/zork.lbl -o $@ $(BUILD)/zmachine/zork.o

# Games take over the whole machine: loaded at $1000 (sw/games/game.cfg)
# CIRCUIT CHASE (Day 9): its maze, tiles and sprites made by a script
$(GAMES_BUILD)/chase_data.inc: sw/tools/make_chase_data.py
	@mkdir -p $(GAMES_BUILD)
	python3 sw/tools/make_chase_data.py $@
# STARLANE (Day 10): the ships, colors, cockpit characters and sprites made by a script
$(GAMES_BUILD)/starlane_data.inc: sw/tools/make_starlane_data.py sw/tools/make_spin3d_data.py
	@mkdir -p $(GAMES_BUILD)
	python3 sw/tools/make_starlane_data.py $@
$(GAMES_BUILD)/starlane.prg: sw/games/starlane.s sw/games/starlane/station.s sw/games/starlane/galaxy.s sw/games/game.cfg sw/include/mirage64.inc $(GAMES_BUILD)/starlane_data.inc
	ca65 -g -I sw/include -I sw/games -I $(GAMES_BUILD) -l $(GAMES_BUILD)/starlane.lst -o $(GAMES_BUILD)/starlane.o $<
	ld65 -C sw/games/game.cfg -Ln $(GAMES_BUILD)/starlane.lbl -o $@ $(GAMES_BUILD)/starlane.o
$(GAMES_BUILD)/chase.prg: sw/games/chase.s sw/games/game.cfg sw/include/mirage64.inc $(GAMES_BUILD)/chase_data.inc
	ca65 -g -I sw/include -I $(GAMES_BUILD) -l $(GAMES_BUILD)/chase.lst -o $(GAMES_BUILD)/chase.o $<
	ld65 -C sw/games/game.cfg -Ln $(GAMES_BUILD)/chase.lbl -o $@ $(GAMES_BUILD)/chase.o
$(GAMES_BUILD)/%.prg: sw/games/%.s sw/games/game.cfg sw/include/mirage64.inc
	@mkdir -p $(GAMES_BUILD)
	ca65 -g -I sw/include -l $(GAMES_BUILD)/$*.lst -o $(GAMES_BUILD)/$*.o $<
	ld65 -C sw/games/game.cfg -Ln $(GAMES_BUILD)/$*.lbl -o $@ $(GAMES_BUILD)/$*.o

# Demos take over the machine like games (sw/games/game.cfg). SPIN3D, the 3D
# benchmark, looks up shapes and tables made by a Python script.
$(DEMOS_BUILD)/spin3d_data.inc: sw/tools/make_spin3d_data.py
	@mkdir -p $(DEMOS_BUILD)
	python3 $< $@
$(DEMOS_BUILD)/spin3d.prg: sw/demos/spin3d.s $(DEMOS_BUILD)/spin3d_data.inc sw/games/game.cfg sw/include/mirage64.inc
	ca65 -g -I sw/include -I $(DEMOS_BUILD) -l $(DEMOS_BUILD)/spin3d.lst -o $(DEMOS_BUILD)/spin3d.o $<
	ld65 -C sw/games/game.cfg -Ln $(DEMOS_BUILD)/spin3d.lbl -o $@ $(DEMOS_BUILD)/spin3d.o

# The core engine (Phase 16: graphics first) at $8000, and its test driver at $C000
$(ENGINE_BUILD)/engine.prg: sw/engine/engine.s sw/engine/engine.cfg sw/include/mirage64.inc
	@mkdir -p $(ENGINE_BUILD)
	ca65 -g -I sw/include -l $(ENGINE_BUILD)/engine.lst -o $(ENGINE_BUILD)/engine.o $<
	ld65 -C sw/engine/engine.cfg -Ln $(ENGINE_BUILD)/engine.lbl -o $@ $(ENGINE_BUILD)/engine.o
# The graphics BASIC: the engine + the BASIC extension, at $7FFD. Its view of BASIC's
# routines and variables comes from the ROM's label file (always the ROM it runs on).
$(ENGINE_BUILD)/basic_syms.inc: $(SW_BUILD)/rom.hex sw/tools/basic_syms.py
	@mkdir -p $(ENGINE_BUILD)
	python3 sw/tools/basic_syms.py $(SW_BUILD)/rom.lbl $@
$(ENGINE_BUILD)/gbasic.prg: sw/engine/gbasic.s sw/engine/engine.s sw/engine/gbasic.cfg $(ENGINE_BUILD)/basic_syms.inc sw/include/mirage64.inc
	ca65 -g -I sw/include -I sw/engine -I $(ENGINE_BUILD) -l $(ENGINE_BUILD)/gbasic.lst -o $(ENGINE_BUILD)/gbasic.o $<
	ld65 -C sw/engine/gbasic.cfg -Ln $(ENGINE_BUILD)/gbasic.lbl -o $@ $(ENGINE_BUILD)/gbasic.o

$(ENGINE_BUILD)/engine_drive.prg: sw/engine/engine_drive.s sw/examples/prg.cfg
	@mkdir -p $(ENGINE_BUILD)
	ca65 -o $(ENGINE_BUILD)/engine_drive.o $<
	ld65 -C sw/examples/prg.cfg -o $@ $(ENGINE_BUILD)/engine_drive.o

# SPIN3DM: the same, multiplying and dividing on the math unit ($D300): before / after
$(DEMOS_BUILD)/spin3dm.prg: sw/demos/spin3d.s $(DEMOS_BUILD)/spin3d_data.inc sw/games/game.cfg sw/include/mirage64.inc
	ca65 -g -D USE_MATH -I sw/include -I $(DEMOS_BUILD) -l $(DEMOS_BUILD)/spin3dm.lst -o $(DEMOS_BUILD)/spin3dm.o $<
	ld65 -C sw/games/game.cfg -Ln $(DEMOS_BUILD)/spin3dm.lbl -o $@ $(DEMOS_BUILD)/spin3dm.o

# SPIN3DB: the blitter draws (lines, spans, box fills), the math unit multiplies (Phase 17 stage 2)
$(DEMOS_BUILD)/spin3db.prg: sw/demos/spin3d.s $(DEMOS_BUILD)/spin3d_data.inc sw/games/game.cfg sw/include/mirage64.inc
	ca65 -g -D USE_MATH -D USE_BLIT -I sw/include -I $(DEMOS_BUILD) -l $(DEMOS_BUILD)/spin3db.lst -o $(DEMOS_BUILD)/spin3db.o $<
	ld65 -C sw/games/game.cfg -Ln $(DEMOS_BUILD)/spin3db.lbl -o $@ $(DEMOS_BUILD)/spin3db.o

# ARENA: a top-down mini game drawn by the blitter (Phase 17 stage 3: 4-bit BOBs from video memory)
$(DEMOS_BUILD)/arena_data.inc: sw/tools/make_arena_data.py
	@mkdir -p $(DEMOS_BUILD)
	python3 $< $@
$(DEMOS_BUILD)/arena.prg: sw/demos/arena.s $(DEMOS_BUILD)/arena_data.inc sw/games/game.cfg sw/include/mirage64.inc
	ca65 -g -I sw/include -I $(DEMOS_BUILD) -l $(DEMOS_BUILD)/arena.lst -o $(DEMOS_BUILD)/arena.o $<
	ld65 -C sw/games/game.cfg -Ln $(DEMOS_BUILD)/arena.lbl -o $@ $(DEMOS_BUILD)/arena.o

$(DEMOS_BUILD)/maze3d_data.inc: sw/tools/make_maze3d_data.py
	@mkdir -p $(DEMOS_BUILD)
	python3 $< $@
$(DEMOS_BUILD)/maze3d.prg: sw/demos/maze3d.s $(DEMOS_BUILD)/maze3d_data.inc sw/games/game.cfg sw/include/mirage64.inc
	ca65 -g -I sw/include -I $(DEMOS_BUILD) -l $(DEMOS_BUILD)/maze3d.lst -o $(DEMOS_BUILD)/maze3d.o $<
	ld65 -C sw/games/game.cfg -Ln $(DEMOS_BUILD)/maze3d.lbl -o $@ $(DEMOS_BUILD)/maze3d.o
# MAZE3DB: the same, drawn by the blitter (Phase 17)
$(DEMOS_BUILD)/maze3db.prg: sw/demos/maze3d.s $(DEMOS_BUILD)/maze3d_data.inc sw/games/game.cfg sw/include/mirage64.inc
	ca65 -g -D USE_BLIT -I sw/include -I $(DEMOS_BUILD) -l $(DEMOS_BUILD)/maze3db.lst -o $(DEMOS_BUILD)/maze3db.o $<
	ld65 -C sw/games/game.cfg -Ln $(DEMOS_BUILD)/maze3db.lbl -o $@ $(DEMOS_BUILD)/maze3db.o

# the player, at $0320 (sw/apps/apps.cfg) ...
$(APPS_BUILD)/sidcore.prg: sw/apps/sidcore.s sw/apps/apps.cfg sw/include/mirage64.inc
	@mkdir -p $(APPS_BUILD)
	ca65 -g -I sw/include -l $(APPS_BUILD)/sidcore.lst -o $(APPS_BUILD)/sidcore.o $<
	ld65 -C sw/apps/apps.cfg -Ln $(APPS_BUILD)/sidcore.lbl -o $@ $(APPS_BUILD)/sidcore.o
# ... carried by the menu at $C000 (RUN "SIDPLAY")
$(APPS_BUILD)/sidplay.prg: sw/apps/sidplay.s sw/apps/menu.cfg $(APPS_BUILD)/sidcore.prg sw/include/mirage64.inc
	ca65 -g -I sw/include --bin-include-dir $(APPS_BUILD) -l $(APPS_BUILD)/sidplay.lst -o $(APPS_BUILD)/sidplay.o $<
	ld65 -C sw/apps/menu.cfg -Ln $(APPS_BUILD)/sidplay.lbl -o $@ $(APPS_BUILD)/sidplay.o

$(MUSIC_BUILD)/demo_irq.sid: sw/music/demo.s     # (it includes demo.s)
$(MUSIC_BUILD)/%.sid: sw/music/%.s sw/music/psid.cfg
	@mkdir -p $(MUSIC_BUILD)
	ca65 -g -l $(MUSIC_BUILD)/$*.lst -o $(MUSIC_BUILD)/$*.o $<
	ld65 -C sw/music/psid.cfg -Ln $(MUSIC_BUILD)/$*.lbl -o $@ $(MUSIC_BUILD)/$*.o

$(EX_BUILD)/%.prg: sw/examples/%.s sw/examples/prg.cfg sw/include/mirage64.inc
	@mkdir -p $(EX_BUILD)
	ca65 -I sw/include -o $(EX_BUILD)/$*.o $<
	ld65 -C sw/examples/prg.cfg -o $@ $(EX_BUILD)/$*.o

# ------------------------------------------------------------- m64 tool ----
# The PC-side tool: Mirage Link to a running Mirage 64 (m64 ls/put/get/run ...) and
# SD card images (m64 img ...).
TOOLS := $(BUILD)/tools
m64: $(TOOLS)/m64
$(TOOLS)/m64: sim/tools/m64.cpp $(COMMON)/fat32.cpp $(COMMON)/fat32.h $(COMMON)/sd_card.cpp $(COMMON)/sd_card.h \
              $(COMMON)/link_client.cpp $(COMMON)/link_client.h $(LINK_STUBS_H)
	@mkdir -p $(TOOLS)
	g++ -O2 -std=c++17 -Wall -I$(COMMON) -I$(GEN) -o $@ sim/tools/m64.cpp $(COMMON)/fat32.cpp $(COMMON)/sd_card.cpp \
	    $(COMMON)/link_client.cpp

# The reference Z-machine (sim/tools/zref.h): play a story in the terminal,
#   build/tools/zref third_party/zork/zork1.z3
zref: $(TOOLS)/zref
$(TOOLS)/zref: sim/tools/zref.cpp sim/tools/zref.h
	@mkdir -p $(TOOLS)
	g++ -O2 -std=c++17 -Wall -o $@ sim/tools/zref.cpp

# ------------------------------------------------------------ schematic ----
$(SCH_H): $(RTL) $(SCH_LAYOUT) sw/tools/make_schematic.py
	@mkdir -p $(GEN)
	yosys -q -p "read_verilog $(RTL); rename ALU cpu6502_alu; chtype -map ALU cpu6502_alu cpu; \
	             hierarchy -top $(TOP); proc; write_json $(GEN)/netlist.json"
	python3 sw/tools/make_schematic.py $(GEN)/netlist.json $(SCH_LAYOUT) $@

# ---------------------------------------------------------------- native ----
sim: check-env rom examples $(SCH_H) $(NATIVE)/compiler.txt $(if $(filter 1,$(PGO)),$(PGO_STAMP))
	@mkdir -p $(NATIVE)
	verilator $(VERILATOR_FLAGS) $(VLT) $(RTL) $(NATIVE_SRC) $(IMGUI_SRC)
	@echo "Built: $(NATIVE)/$(EXE)   (compiler: $(COMPILER), PGO=$(PGO))"

# Which compiler (and PGO setting) built the objects in build/native/. When that
# changes, the old objects can't be reused (link-time optimization ties them to
# their compiler), so they're deleted and everything is rebuilt.
$(NATIVE)/compiler.txt: FORCE
	@mkdir -p $(NATIVE)
	@if [ "$$(cat $@ 2>/dev/null)" != "$(COMPILER) PGO=$(PGO)" ]; then \
	  echo "Lab bench compiler: $(COMPILER), PGO=$(PGO) (rebuilding everything)"; \
	  find $(NATIVE) -name '*.o' -delete; echo "$(COMPILER) PGO=$(PGO)" > $@; fi
FORCE:

$(PGO_STAMP): NATIVE_PGO = $(PGO_GEN)        # (this step builds with the recording flags)
# PGO step 1: an instrumented build, run once to record the profile. (Same --Mdir as
# the real build: the profile files are named after the object files' paths.)
$(PGO_STAMP): $(NATIVE)/compiler.txt $(RTL) $(VLT) $(COMMON)/machine.cpp $(COMMON)/machine.h $(COMMON)/vga_monitor.cpp \
              $(COMMON)/sd_card.cpp $(COMMON)/sd_card.h \
              $(COMMON)/serial_port.h $(COMMON)/logic_analyzer.h $(SW_BUILD)/rom.hex $(SCH_H) $(TOOLS)/m64 $(GAME_PRGS)
	@echo "PGO: recording a speed profile (instrumented build + a short benchmark)..."
	rm -rf $(PGO_DATA) && mkdir -p $(PGO_DATA) $(NATIVE)
	find $(NATIVE) -name '*.o' -delete
	verilator $(VERILATOR_FLAGS) $(VLT) $(RTL) $(NATIVE_SRC) $(IMGUI_SRC) > $(PGO_DATA)/build.log
	./$(NATIVE)/$(EXE) --bench --short
	# ... and a game: MIRAGE PATROL's title screen (layers, raster splits, a sprite, music)
	$(TOOLS)/m64 img new $(PGO_DATA)/card.img 64 > /dev/null
	$(TOOLS)/m64 img mkdir $(PGO_DATA)/card.img /GAMES > /dev/null
	$(TOOLS)/m64 img put $(PGO_DATA)/card.img $(GAMES_BUILD)/patrol.prg /GAMES/PATROL.PRG > /dev/null
	./$(NATIVE)/$(EXE) --sd $(PGO_DATA)/card.img --no-sound --type 'RUN "GAMES/PATROL"\n' --frames 360 \
	  --screenshot $(PGO_DATA)/game.ppm > /dev/null
	$(PGO_MERGE)
	find $(NATIVE) -name '*.o' -delete     # step 2 (make sim) recompiles everything with the profile
	touch $@

run: sim
	./$(NATIVE)/$(EXE)

# ----------------------------------------------------- speed measurement ----
# `make speed`: the model alone (no window), three workloads: BASIC idle, BASIC
# printing, MIRAGE PATROL playing (sim/test/bench_main.cpp). Same compiler and
# flags as the lab bench, without PGO: for comparing one change with the next.
# `make prof`: the same, built for gprof with Verilator's --prof-cfuncs (one C++
# function per always block / assign, named after its source line): the report
# (build/prof/report.txt) says which parts of the Verilog cost the most.
SPEED := $(BUILD)/speed$(PROFILE_TAG)
speed: check-env rom examples
	@mkdir -p $(SPEED)
	verilator --cc --exe --build -j 0 $(VERILATOR_OPTS) \
	  -MAKEFLAGS "OPT_FAST=-O3 OPT_SLOW=-O3 OPT_GLOBAL=-O3 $(SIM_CXX)" $(ROM_PARAMS) $(FEATURE_PARAMS) \
	  --Mdir $(SPEED) -o speed -CFLAGS "$(SIM_OPT) -std=c++17 -I$(COMMON)" -LDFLAGS "$(SIM_OPT) $(SIM_LD)" \
	  $(VLT) $(RTL) $(abspath sim/test/bench_main.cpp $(COMMON)/machine.cpp $(COMMON)/vga_monitor.cpp \
	                          $(COMMON)/sd_card.cpp $(COMMON)/fat32.cpp) > $(SPEED)/build.log
	./$(SPEED)/speed

#   (gprof's own instrumentation made the model ~100x slower; this samples instead:
#   a timer notes where the program is ~1000 times a second, at almost full speed.)
#   `make prof WORKLOAD=game` profiles one workload (idle, basic, game).
PROF := $(BUILD)/prof
prof: check-env rom examples
	@mkdir -p $(PROF)
	verilator --cc --exe --build -j 0 $(VERILATOR_OPTS) --output-split-cfuncs 60 \
	  -MAKEFLAGS "OPT_FAST=-O2 OPT_SLOW=-O2 OPT_GLOBAL=-O2" $(ROM_PARAMS) \
	  --Mdir $(PROF) -o prof -CFLAGS "-O2 -g -fno-inline-functions -fno-inline-small-functions -DSAMPLE_PROFILE -std=c++17 -I$(COMMON)" \
	  $(VLT) $(RTL) $(abspath sim/test/bench_main.cpp $(COMMON)/machine.cpp $(COMMON)/vga_monitor.cpp \
	                          $(COMMON)/sd_card.cpp $(COMMON)/fat32.cpp) > $(PROF)/build.log
	SPEED_SECONDS=2 PROF_OUT=$(PROF)/samples.txt ./$(PROF)/prof $(WORKLOAD)
	python3 sw/tools/prof_report.py $(PROF)/prof $(PROF)/samples.txt $(PROF) 40 | tee $(PROF)/report.txt

# Where a 6502 program spends its time (sim/test/prof6502.cpp):
#   make prof6502 PRG=build/demos/spin3d.prg AS=/DEMOS/SPIN3D.PRG KEYS="  " MS=3000
prof6502: check-env rom examples
	@mkdir -p $(TEST)/prof6502_obj
	verilator --cc --exe --build -j 0 $(VERILATOR_OPTS) \
	  -MAKEFLAGS "OPT_FAST=-O3 OPT_SLOW=-O3 OPT_GLOBAL=-O3" $(ROM_PARAMS) \
	  --Mdir $(TEST)/prof6502_obj -o prof6502 \
	  -CFLAGS "$(NATIVE_OPT) -std=c++17 -I$(COMMON)" -LDFLAGS "$(NATIVE_OPT)" \
	  $(VLT) $(RTL) $(abspath sim/test/prof6502.cpp $(COMMON)/machine.cpp $(COMMON)/vga_monitor.cpp $(COMMON)/sd_card.cpp \
	                          $(COMMON)/fat32.cpp) > /dev/null
	./$(TEST)/prof6502_obj/prof6502 $(PRG) $(AS) "$(KEYS)" $(or $(MS),3000)

bench: sim
	@for s in 0 1 2 3; do echo "--- switches=$$s"; ./$(NATIVE)/$(EXE) --bench --switches $$s; done

# One PNG per test pattern: run 6 frames headless (a monitor needs ~4 to lock on), save PPM, convert to PNG.
screenshots: sim
	@mkdir -p $(BUILD)/shots
	@for p in 0 1 2 3 4 5 6 7; do \
	  ./$(NATIVE)/$(EXE) --screenshot $(BUILD)/shots/pattern$$p.ppm --frames 6 --pattern $$p >/dev/null && \
	  convert $(BUILD)/shots/pattern$$p.ppm $(BUILD)/shots/pattern$$p.png && \
	  rm $(BUILD)/shots/pattern$$p.ppm && echo "  $(BUILD)/shots/pattern$$p.png"; \
	done

# ------------------------------------------------------------------- web ----
# Step 1: Verilator only translates (no --build); step 2: em++ compiles the
# generated C++ + Verilator's runtime + our sim code + ImGui into WebAssembly.
# A browser has no disk, so the ROM file is packed into the page's virtual
# file system (--embed-file) and the hardware loads it from "/rom.hex".
VL_INC      = $(VERILATOR_ROOT)/include
VL_DEFINES  := -DVERILATOR=1 -DVM_COVERAGE=0 -DVM_SC=0 -DVM_TIMING=0 -DVM_TRACE=0 \
               -DVM_TRACE_FST=0 -DVM_TRACE_VCD=0 -DVM_TRACE_SAIF=0 -DVM_VPI=0
# (-include cstdint: Verilator's svdpi.h uses uint8_t without including <cstdint>;
#  Linux headers happen to pull it in indirectly, Emscripten's don't.)
EM_FLAGS    = -O3 -flto -std=c++17 -include cstdint $(VL_DEFINES) -I$(WEB)/vobj -I$(VL_INC) -I$(VL_INC)/vltstd \
              -I$(COMMON) -I$(GEN) -I$(IMGUI) -I$(IMGUI)/backends -sUSE_SDL=2 -sALLOW_MEMORY_GROWTH=1 \
              '-sDEFAULT_LIBRARY_FUNCS_TO_INCLUDE=$$stringToNewUTF8,$$UTF8ToString' \
              --embed-file $(SW_BUILD)/rom.hex@/rom.hex --embed-file $(SW_BUILD)/basic.hex@/basic.hex \
              --embed-file $(SW_BUILD)/rom.lbl@/rom.lbl --embed-file $(VIDEO_BUILD)/font.hex@/font.hex \
              --embed-file $(VIDEO_BUILD)/palette.hex@/palette.hex \
              --embed-file sw/include/mirage64.inc@/mirage64.inc

$(WEB)/vobj/Vsystem_top.h: $(RTL) $(VLT)
	@mkdir -p $(WEB)/vobj
	verilator --cc $(VERILATOR_OPTS) '-GROM_FILE="/rom.hex"' '-GBASIC_FILE="/basic.hex"' \
	  '-GFONT_FILE="/font.hex"' '-GPAL_FILE="/palette.hex"' --Mdir $(WEB)/vobj $(VLT) $(RTL)

# The program, twice from the same sources (index.html picks one):
#   mirage64-mt.js  simulator on its own thread (a Web Worker): -pthread, shared memory;
#                   needs a cross-origin isolated page (sim/web/serve.py sends the headers)
#   mirage64-st.js  single-threaded fallback for any web server
# The examples are packed in too (File > Examples), and some functions are
# exported for index.html's JavaScript (drag-and-drop, file chooser, clipboard).
WEB_SRC     = $(WEB)/vobj/*.cpp $(VL_INC)/verilated.cpp $(VL_INC)/verilated_threads.cpp sim/web/wasm_stubs.cpp \
              $(COMMON_SRC) sim/web/main.cpp $(IMGUI_SRC)
EM_APP      = $(foreach f,$(wildcard sw/examples/*.bas),--embed-file $(f)@/examples/$(notdir $(f))) \
              $(foreach f,$(EX_PRGS),--embed-file $(f)@/examples/$(notdir $(f))) \
              $(foreach f,$(APP_PRGS),--embed-file $(f)@/apps/$(notdir $(f))) \
              $(foreach f,$(GAME_PRGS),--embed-file $(f)@/games/$(notdir $(f))) \
              $(foreach f,$(DEMO_PRGS),--embed-file $(f)@/demos/$(notdir $(f))) \
              --embed-file $(ENGINE_BUILD)/gbasic.prg@/engine/gbasic.prg \
              --embed-file $(ZORK_PRG)@/zork/zork.prg \
              $(foreach n,1 2 3,--embed-file third_party/zork/zork$(n).z3@/zork/zork$(n).z3) \
              $(foreach f,$(MUSIC_SIDS),--embed-file $(f)@/music/$(notdir $(f))) \
              -sSTACK_SIZE=1MB -sEXPORTED_RUNTIME_METHODS=ccall,HEAPU8 \
              -sEXPORTED_FUNCTIONS=_main,_mirage_open_file,_mirage_paste,_mirage_status,_mirage_threads,_mirage_keyboard_captured,_mirage_serial_log,_mirage_speed_hz,_mirage_computer_view,_mirage_sd_put
EM_THREADS  = -pthread -DMIRAGE_THREADS -sPTHREAD_POOL_SIZE=1 -sDEFAULT_PTHREAD_STACK_SIZE=1MB

web: check-env check-emcc rom examples $(SCH_H) $(WEB)/vobj/Vsystem_top.h
	$(MAKE) --no-print-directory $(WEB)/mirage64-st.js $(WEB)/mirage64-mt.js
	cp sim/web/index.html sim/web/serve.py $(WEB)/
	@echo "Built: $(WEB)/index.html   (run: make serve)"

$(WEB)/mirage64-st.js: $(WEB)/vobj/Vsystem_top.h $(SCH_H) sim/web/main.cpp $(wildcard sim/common/*.cpp sim/common/*.h) $(EX_PRGS) $(APP_PRGS) $(MUSIC_SIDS) $(GAME_PRGS) $(DEMO_PRGS) $(ENGINE_PRGS) $(ZORK_PRG)
	em++ $(EM_FLAGS) $(EM_APP) $(WEB_SRC) -o $@

$(WEB)/mirage64-mt.js: $(WEB)/vobj/Vsystem_top.h $(SCH_H) sim/web/main.cpp $(wildcard sim/common/*.cpp sim/common/*.h) $(EX_PRGS) $(APP_PRGS) $(MUSIC_SIDS) $(GAME_PRGS) $(DEMO_PRGS) $(ENGINE_PRGS) $(ZORK_PRG)
	em++ $(EM_FLAGS) $(EM_THREADS) $(EM_APP) $(WEB_SRC) -o $@

web-bench: check-env check-emcc rom $(WEB)/vobj/Vsystem_top.h
	em++ $(EM_FLAGS) $(WEB)/vobj/*.cpp $(VL_INC)/verilated.cpp $(VL_INC)/verilated_threads.cpp sim/web/wasm_stubs.cpp \
	     $(COMMON)/machine.cpp $(COMMON)/vga_monitor.cpp $(COMMON)/sd_card.cpp sim/web/bench_main.cpp \
	     -o $(WEB)/bench.js
	$(EMSDK_NODE) $(WEB)/bench.js

# A local web server that sends the two "cross-origin isolation" headers, so the
# threaded build can run. Open http://localhost:8064 in your Windows browser.
serve:
	python3 sim/web/serve.py 8064 $(WEB)

# Everything needed to put the browser version anywhere: one folder (and a zip).
DIST := $(BUILD)/dist
dist: web
	rm -rf $(DIST) && mkdir -p $(DIST)
	cp $(WEB)/index.html $(WEB)/serve.py $(WEB)/mirage64-st.js $(WEB)/mirage64-st.wasm \
	   $(WEB)/mirage64-mt.js $(WEB)/mirage64-mt.wasm $(DIST)/
	cp sim/web/dist-README.txt $(DIST)/README.txt
	cd $(DIST) && rm -f ../mirage64-web.zip && zip -q -r ../mirage64-web.zip .
	@echo "Built: $(DIST)/ and $(BUILD)/mirage64-web.zip"

# --------------------------------------------------------------- windows ----
# The lab bench as a native Windows program, built with MSYS2 MinGW-w64 (gcc + SDL2;
# pacman -S mingw-w64-x86_64-gcc mingw-w64-x86_64-SDL2). Verilator only translates
# the Verilog to C++ here in WSL; everything is copied into WIN_DIR (on the Windows
# disk, so the compiler doesn't read across the WSL bridge) and compiled there by
# sim/windows/build.sh. Then: C:\temp\mirage64-win\mirage64.exe (run it from there).
#   make win              plain build      make win WIN_PGO=pgo   profile-guided
WIN_DIR   ?= /mnt/c/temp/mirage64-win
WIN_MSYS  ?= /mnt/c/msys64/usr/bin/bash.exe
WIN_PGO   ?=
win: check-env rom examples $(SCH_H)
	@test -x $(WIN_MSYS) || { echo "MSYS2 not found at $(WIN_MSYS)"; exit 1; }
	@mkdir -p $(BUILD)/win/vobj
	verilator --cc $(VERILATOR_OPTS) --Mdir $(BUILD)/win/vobj $(VLT) $(RTL)
	mkdir -p $(WIN_DIR)/vobj $(WIN_DIR)/verilator $(WIN_DIR)/sim $(WIN_DIR)/imgui/backends $(WIN_DIR)/gen \
	         $(WIN_DIR)/build/sw $(WIN_DIR)/build/video $(WIN_DIR)/build/examples $(WIN_DIR)/sw/include $(WIN_DIR)/sw/examples
	rm -f $(WIN_DIR)/vobj/*
	cp $(BUILD)/win/vobj/*.cpp $(BUILD)/win/vobj/*.h $(WIN_DIR)/vobj/
	cp -r $(VERILATOR_ROOT)/include $(WIN_DIR)/verilator/
	cp -r sim/common sim/native $(WIN_DIR)/sim/
	cp -r sim/windows $(WIN_DIR)/sim/
	cp sim/windows/build.sh $(WIN_DIR)/
	cp $(IMGUI)/*.h $(IMGUI)/*.cpp $(WIN_DIR)/imgui/
	cp $(IMGUI)/backends/imgui_impl_sdl2.* $(IMGUI)/backends/imgui_impl_sdlrenderer2.* $(WIN_DIR)/imgui/backends/
	cp $(SCH_H) $(LINK_STUBS_H) $(WIN_DIR)/gen/
	cp $(SW_BUILD)/rom.hex $(SW_BUILD)/basic.hex $(SW_BUILD)/rom.lbl $(WIN_DIR)/build/sw/
	cp $(VIDEO_BUILD)/*.hex $(WIN_DIR)/build/video/
	cp $(EX_PRGS) $(WIN_DIR)/build/examples/
	mkdir -p $(WIN_DIR)/build/apps $(WIN_DIR)/build/music $(WIN_DIR)/build/games $(WIN_DIR)/build/demos
	cp $(APP_PRGS) $(WIN_DIR)/build/apps/
	cp $(GAME_PRGS) $(WIN_DIR)/build/games/
	cp $(DEMO_PRGS) $(WIN_DIR)/build/demos/
	mkdir -p $(WIN_DIR)/build/zmachine $(WIN_DIR)/third_party/zork
	cp $(ZORK_PRG) $(WIN_DIR)/build/zmachine/
	cp third_party/zork/*.z3 $(WIN_DIR)/third_party/zork/
	cp $(MUSIC_SIDS) $(WIN_DIR)/build/music/
	cp sw/include/mirage64.inc $(WIN_DIR)/sw/include/
	cp sw/examples/*.bas $(WIN_DIR)/sw/examples/
	cd /mnt/c && $(WIN_MSYS) -c 'export MSYSTEM=MINGW64; source /etc/profile >/dev/null 2>&1; \
	  cd $(patsubst /mnt/%,/%,$(WIN_DIR)) && ./build.sh $(WIN_PGO)'

# ----------------------------------------------------------------- tests ----
# Klaus Dormann's 6502 functional test (third_party/6502_tests, GPL-3.0).
# The prebuilt image is a full 64 KB memory snapshot. A "test build" of the
# SAME hardware: RAM preloaded with the image, ROM = its top 8 KB with the reset
# vector ($FFFC) patched to the test's start ($0400), CPU powering up at 25 MHz.
# Passing = the CPU ends up looping at the success address $3469.
TEST         := $(BUILD)/test
BOARD        := boards/primer25k
DORMANN_BIN  := third_party/6502_tests/bin_files/6502_functional_test.bin
DORMANN_PASS := 3469

$(TEST)/dormann_ram.hex: $(DORMANN_BIN)
	@mkdir -p $(TEST)
	xxd -p -c1 $< > $@

$(TEST)/dormann_rom.hex: $(DORMANN_BIN)
	@mkdir -p $(TEST)
	dd if=$< of=$(TEST)/dormann_rom.bin bs=1 skip=$$((0xE000)) count=$$((0x2000)) status=none
	printf '\000\004' | dd of=$(TEST)/dormann_rom.bin bs=1 seek=$$((0x1FFC)) conv=notrunc status=none
	xxd -p -c1 $(TEST)/dormann_rom.bin > $@

# ... and the BASIC ROM chip gets the image's $A000-$BFFF, so the CPU sees the image unchanged there too.
$(TEST)/dormann_basic.hex: $(DORMANN_BIN)
	@mkdir -p $(TEST)
	dd if=$< of=$(TEST)/dormann_basic.bin bs=1 skip=$$((0xA000)) count=$$((0x2000)) status=none
	xxd -p -c1 $(TEST)/dormann_basic.bin > $@

# ---- How the tests are built (Day 8) --------------------------------------------
# Almost every test simulates the same machine. So the machine is turned into C++
# and compiled ONCE, into a library (build/test/model: ~10 s), and the simulator's
# common code once (build/test/common); each test only compiles its own .cpp and
# links. All are files make keeps track of: whatever is up to date is not built
# again (a test run after a Verilog change rebuilds the model once, for all).
# The ROM images are read when a simulation starts, not built in: changing the
# ROM needs no rebuild at all. `make test` runs the tests side by side (TEST_JOBS).
TMODEL     := $(TEST)/model
TMODEL_LIB := $(TMODEL)/libVsystem_top.a
TCOMMON    := $(TEST)/common
TBIN       := $(TEST)/bin
VROOT       = $(or $(VERILATOR_ROOT),$(shell verilator --getenv VERILATOR_ROOT 2>/dev/null))
TEST_CXXFLAGS = -O3 -march=native -std=c++17 -MMD -MP -I$(COMMON) -I$(GEN) -I$(abspath sim/tools) -I$(TMODEL) \
                -I$(VROOT)/include -I$(VROOT)/include/vltstd -DVERILATOR=1 -DVM_COVERAGE=0 -DVM_SC=0 -DVM_TIMING=0 \
                -DVM_DPI=1 -DVM_TRACE=0 -DVM_TRACE_FST=0 -DVM_TRACE_VCD=0 -DVM_TRACE_SAIF=0 -DVM_VPI=0 \
                -DVM_PREFIX=Vsystem_top -DVM_PREFIX_INCLUDE="<Vsystem_top.h>"   # (as Verilator's own makefile)
TEST_LIBS   = $(TCOMMON)/libcommon.a $(TMODEL_LIB) $(TMODEL)/libverilated.a -pthread
TEST_JOBS  ?= $(shell nproc)

$(TMODEL_LIB): $(RTL) $(VLT) Makefile | check-env
	@rm -rf $(TMODEL) && mkdir -p $(TMODEL)
	@echo "Building the machine model for the tests ($(TMODEL))"
	@verilator --cc --build -j 0 $(VERILATOR_OPTS) -MAKEFLAGS "OPT_FAST=-O3 OPT_SLOW=-O3 OPT_GLOBAL=-O3" \
	  -CFLAGS "-O3 -march=native" $(ROM_PARAMS) --Mdir $(TMODEL) $(VLT) $(RTL) > $(TMODEL)/build.log 2>&1 \
	  || { tail -30 $(TMODEL)/build.log; exit 1; }
$(TMODEL)/libverilated.a: $(TMODEL_LIB)

TCOMMON_OBJS := $(patsubst $(COMMON)/%.cpp,$(TCOMMON)/%.o,$(addprefix $(COMMON)/,machine.cpp vga_monitor.cpp sd_card.cpp fat32.cpp programs.cpp link_client.cpp))
$(TCOMMON)/%.o: $(COMMON)/%.cpp $(TMODEL_LIB)
	@mkdir -p $(TCOMMON)
	g++ $(TEST_CXXFLAGS) -c -o $@ $<
$(TCOMMON)/libcommon.a: $(TCOMMON_OBJS)
	@rm -f $@
	ar rcs $@ $^
# a test: its own .cpp, linked with the model and the common code
$(TBIN)/%: sim/test/%.cpp $(TCOMMON)/libcommon.a $(TMODEL_LIB)
	@mkdir -p $(TBIN)
	g++ $(TEST_CXXFLAGS) -o $@ $< $(TEST_LIBS)
$(TBIN)/schematic_test: $(SCH_H)
-include $(wildcard $(TCOMMON)/*.d $(TBIN)/*.d)

# 6502 test drivers (for test-math, test-blit)
$(TEST)/%_drive.prg: sim/test/%_drive.s sw/include/mirage64.inc sw/examples/prg.cfg
	@mkdir -p $(TEST)
	ca65 -I sw/include -o $(TEST)/$*_drive.o $<
	ld65 -C sw/examples/prg.cfg -o $@ $(TEST)/$*_drive.o

# Klaus Dormann's test needs its own build of the machine (another ROM, RAM preloaded, 25 MHz from reset)
$(TEST)/obj/cpu_test: $(RTL) $(VLT) sim/test/cpu_test.cpp $(COMMON)/machine.cpp $(COMMON)/machine.h \
                      $(VIDEO_DATA) $(TEST)/dormann_ram.hex $(TEST)/dormann_rom.hex $(TEST)/dormann_basic.hex | check-env
	@mkdir -p $(TEST)/obj
	verilator --cc --exe --build -j 0 $(VERILATOR_OPTS) \
	  -MAKEFLAGS "OPT_FAST=-O3 OPT_SLOW=-O3 OPT_GLOBAL=-O3" \
	  '-GROM_FILE="$(abspath $(TEST)/dormann_rom.hex)"' '-GRAM_FILE="$(abspath $(TEST)/dormann_ram.hex)"' \
	  '-GBASIC_FILE="$(abspath $(TEST)/dormann_basic.hex)"' $(VIDEO_PARAMS) \
	  "-GRESET_SPEED=2'd3" --Mdir $(TEST)/obj -o cpu_test \
	  -CFLAGS "-O3 -march=native -std=c++17 -I$(COMMON)" \
	  $(VLT) $(RTL) $(abspath sim/test/cpu_test.cpp $(COMMON)/machine.cpp $(COMMON)/vga_monitor.cpp $(COMMON)/sd_card.cpp) > /dev/null
test-cpu: $(TEST)/obj/cpu_test
	./$(TEST)/obj/cpu_test --expect $(DORMANN_PASS)

# Serial port + monitor ROM: a scripted session, FIFO/overrun behaviour, and how
# far off the PC's baud rate may be. The normal hardware and ROM, tested through the pins.
test-serial: $(TBIN)/serial_test rom
	./$(TBIN)/serial_test
# (make test runs its 5 sections side by side)
test-serial1 test-serial2 test-serial3 test-serial4 test-serial5: test-serial%: $(TBIN)/serial_test rom
	./$(TBIN)/serial_test --part $*

# The video chip: every pixel of the picture at the monitor vs. a reference
# renderer, after driving the chip from BASIC (ports, palette, font, scroll, 40 col).
test-video: test-video-plain test-video-stress
test-video-plain: $(TBIN)/video_test rom
	./$(TBIN)/video_test
test-video-stress: $(TBIN)/video_test rom
	./$(TBIN)/video_test --stress

# The keyboard controller + kernel keyboard driver + screen editor, typing
# through the keyboard pins like the lab bench does.
test-keyboard: $(TBIN)/keyboard_test rom
	./$(TBIN)/keyboard_test

# The Schematic tab tells the truth: the generator refuses layouts that don't
# match the Verilog, and the drawn address ranges match the real address decoder.
test-schematic: $(TBIN)/schematic_test rom $(SCH_H)
	python3 sw/tools/test_schematic_check.py $(GEN)/netlist.json $(SCH_LAYOUT)
	./$(TBIN)/schematic_test

# Programs in and out: .bas typed in and RUN, Save program's LIST round trip,
# .prg into memory + SYS, refusals.
test-programs: $(TBIN)/programs_test rom examples
	./$(TBIN)/programs_test

# The browser version in a real (headless) browser: threaded + fallback builds,
# Computer view, keyboard, drag-and-drop, paste, Save program. Needs Playwright
# for Python with Chromium (`pip install playwright && playwright install chromium`).
test-web: web
	/usr/bin/python3 sim/test/web_test.py

# The SD card + the DOS: the real ROM through the SPI pins, on two kinds of card
# image made by the PC-side FAT32 code, each checked by it afterwards.
test-sd: $(TBIN)/sd_test rom examples
	./$(TBIN)/sd_test

# Mirage Link: the PC-side client (m64's) through the serial pins to the real ROM:
# memory, calls, files onto the card (checked by the PC-side FAT32 code), reset by BREAK.
test-link: $(TBIN)/link_test rom examples
	./$(TBIN)/link_test

# Interrupts: raster, vsync, sprite collisions, the timer; IRQ handlers in RAM.
test-irq: $(TBIN)/irq_test rom examples
	./$(TBIN)/irq_test

test-pad: $(TBIN)/pad_test rom
	./$(TBIN)/pad_test

test-chase: $(TBIN)/chase_test rom examples $(BUILD)/samples/tone.smp
	./$(TBIN)/chase_test
test-starlane: $(TBIN)/starlane_test rom examples
	./$(TBIN)/starlane_test
test-game: $(TBIN)/game_test rom examples
	./$(TBIN)/game_test

# Zork I-III: the openings (Zork I with SAVE / RESTORE), each story side by side.
# make test-zork-full: Zork I's long walk (as before Day 8).
test-zork: test-zork1 test-zork2 test-zork3
test-zork1 test-zork2 test-zork3: test-zork%: $(TBIN)/zork_test rom examples
	./$(TBIN)/zork_test --story $* --quick
test-zork-full: $(TBIN)/zork_test rom examples
	./$(TBIN)/zork_test --story 1
	./$(TBIN)/zork_test --story 2
	./$(TBIN)/zork_test --story 3

# The SDRAM controller of the board (boards/primer25k/sdram.v) against a simulated
# Winbond W9825G6KH that checks the datasheet's rules (sim/test/sdram_model.v).
$(TEST)/sdram_obj/sdram_test: sim/test/sdram_tb.v sim/test/sdram_model.v $(BOARD)/sdram.v sim/test/sdram_test.cpp | check-env
	@mkdir -p $(TEST)/sdram_obj
	verilator --cc --exe --build -j 0 -O3 -Wno-fatal --top-module sdram_tb \
	  -MAKEFLAGS "OPT_FAST=-O2" --Mdir $(TEST)/sdram_obj -o sdram_test $(abspath $^) > /dev/null
test-sdram: $(TEST)/sdram_obj/sdram_test
	./$<
# The 16-bit memory module (video memory + banked RAM, 50 MHz) on the simulated chip
$(TEST)/sdram16_obj/sdram16_test: sim/test/sdram16_tb.v sim/test/sdram_model.v $(BOARD)/sdram16.v $(BOARD)/async_fifo.v sim/test/sdram16_test.cpp | check-env
	@mkdir -p $(TEST)/sdram16_obj
	verilator --cc --exe --build -j 0 -O3 -Wno-fatal --top-module sdram16_tb \
	  -MAKEFLAGS "OPT_FAST=-O2" --Mdir $(TEST)/sdram16_obj -o sdram16_test $(abspath $^) > /dev/null
test-sdram16: $(TEST)/sdram16_obj/sdram16_test
	./$<

# The math unit at $D300 against C++ arithmetic (sim/test/math_test.cpp + math_drive.s)
test-math: $(TBIN)/math_test $(TEST)/math_drive.prg rom examples
	./$(TBIN)/math_test

# The blitter at $D800 against a model, byte by byte (sim/test/blit_test.cpp + blit_drive.s)
test-blit: $(TBIN)/blit_test $(TEST)/blit_drive.prg rom examples
	./$(TBIN)/blit_test
# (make test runs its 5 parts side by side)
test-blit1 test-blit2 test-blit3 test-blit4 test-blit5: test-blit%: $(TBIN)/blit_test $(TEST)/blit_drive.prg rom examples
	./$(TBIN)/blit_test --part $*

# The core engine's graphics against a model, pixel by pixel (sim/test/engine_test.cpp)
# Sampled sound (Day 9): a test tone made by sw/tools/wav2smp.py
SAMPLE_BUILD := $(BUILD)/samples
$(SAMPLE_BUILD)/tone.smp: sw/tools/wav2smp.py
	@mkdir -p $(SAMPLE_BUILD)
	python3 sw/tools/wav2smp.py --tone 500 --seconds 1 $@
test-engine: $(TBIN)/engine_test rom examples $(SAMPLE_BUILD)/tone.smp
	./$(TBIN)/engine_test $(if $(SHOT),$(SHOT))

# HDMI with sound (boards/primer25k/hdmi_encode.v), decoded like a receiver would
$(TEST)/hdmi_obj/hdmi_test: boards/primer25k/hdmi_encode.v sim/test/hdmi_test.cpp | check-env
	@mkdir -p $(TEST)/hdmi_obj
	verilator --cc --exe --build -j 0 -O3 -Wno-fatal --top-module hdmi_encode \
	  --Mdir $(TEST)/hdmi_obj -o hdmi_test -CFLAGS "-O2 -std=c++17" $(abspath $^) > /dev/null
test-hdmi: $(TEST)/hdmi_obj/hdmi_test
	./$<

# The real music through HDMI: record MIRAGE PATROL's sound chip in the full simulated
# machine (sim/test/audio_rec.cpp), feed it to the HDMI encoder, decode, compare (WAVs in build/test)
test-hdmi-sound: $(TBIN)/audio_rec $(TEST)/hdmi_obj/hdmi_test rom examples
	./$(TBIN)/audio_rec $(GAMES_BUILD)/patrol.prg /GAMES/PATROL.PRG 3 $(TEST)/patrol_sound.txt
	./$(TEST)/hdmi_obj/hdmi_test $(TEST)/patrol_sound.txt

# The board build's computer (video memory on the memory module) + sdram16 + the
# simulated chip, whole: boots BASIC and types over serial
$(TEST)/board_sys_obj/board_sys_test: $(RTL) $(VLT) sim/test/board_sys_tb.v sim/test/sdram_model.v $(BOARD)/sdram16.v \
                                      $(BOARD)/async_fifo.v sim/test/board_sys_test.cpp | check-env
	@mkdir -p $(TEST)/board_sys_obj
	verilator --cc --exe --build -j 0 $(VERILATOR_OPTS:--top-module $(TOP)=) -Wno-fatal --top-module board_sys_tb \
	  -MAKEFLAGS "OPT_FAST=-O2" --Mdir $(TEST)/board_sys_obj -o board_sys_test \
	  $(VLT) $(RTL) $(abspath sim/test/board_sys_tb.v sim/test/sdram_model.v $(BOARD)/sdram16.v $(BOARD)/async_fifo.v sim/test/board_sys_test.cpp) > /dev/null
test-board-sys: $(TEST)/board_sys_obj/board_sys_test rom
	./$<

# The sound chip (pitch, waveforms, envelopes, filter, volume), the timer, ROMs off:
# BASIC programs them through the serial port; the test listens at the audio pins.
test-sound: $(TBIN)/sound_test rom examples
	./$(TBIN)/sound_test
# (make test runs its 3 machines side by side: the chips, and SIDPLAY with each tune)
test-sound1 test-sound2 test-sound3 test-sound4: test-sound%: $(TBIN)/sound_test rom examples
	./$(TBIN)/sound_test --part $*

# Everything that can say PASS/FAIL: side by side (TEST_JOBS at a time, each test's
# output kept together), every test run even if one fails; the failed ones listed.
TESTS := test-cpu test-serial1 test-serial2 test-serial3 test-serial4 test-serial5 test-video-plain test-video-stress \
         test-keyboard test-schematic test-programs test-sd test-link test-sound1 test-sound2 test-sound3 test-sound4 \
         test-irq test-pad test-game test-chase test-starlane test-zork1 test-zork2 test-zork3 test-sdram test-sdram16 test-board-sys test-hdmi \
         test-hdmi-sound test-engine test-math test-blit1 test-blit2 test-blit3 test-blit4 test-blit5
test:
	@start=$$(date +%s); \
	if $(MAKE) --no-print-directory -k -j$(TEST_JOBS) -O $(TESTS); then \
	  echo "ALL TESTS PASSED ($$(( $$(date +%s) - start )) s)"; \
	else echo "SOME TESTS FAILED (see above; $$(( $$(date +%s) - start )) s)"; exit 1; fi
# The quick versions are the default. make test-full: each test all the way (the big SD
# card, every baud rate, the whole game, longer transfers and tunes, Zork's long walk).
test-full:
	@start=$$(date +%s); \
	if TEST_FULL=1 $(MAKE) --no-print-directory -k -j$(TEST_JOBS) -O $(filter-out test-zork%,$(TESTS)) test-zork-full; then \
	  echo "ALL TESTS PASSED, FULL ($$(( $$(date +%s) - start )) s)"; \
	else echo "SOME TESTS FAILED (see above; $$(( $$(date +%s) - start )) s)"; exit 1; fi

# -------------------------------------------------------- debug tools ----
# Full-design waveform recorder: a separate build WITH Verilator tracing
# (--trace-fst: compressed, needs liblz4-dev), so the normal lab bench doesn't
# pay the ~13% tracing cost.
#   make wave                                   reset + first 20000 clocks
#   make wave WAVE_ARGS="--at-pc E01A --clocks 4000"
WAVE      := $(BUILD)/wave
WAVE_ARGS ?= --from-reset --clocks 20000

$(WAVE)/obj/mirage64-wave: $(RTL) $(VLT) $(COMMON)/machine.cpp $(COMMON)/machine.h sim/tools/wave_main.cpp $(SW_BUILD)/rom.hex
	@mkdir -p $(WAVE)/obj
	verilator --cc --exe --build -j 0 $(VERILATOR_OPTS) --trace-fst --timescale 1ns/1ps \
	  -MAKEFLAGS "OPT_FAST=-O3 OPT_SLOW=-O3 OPT_GLOBAL=-O3" $(ROM_PARAMS) \
	  --Mdir $(WAVE)/obj -o mirage64-wave \
	  -CFLAGS "$(NATIVE_OPT) -std=c++17 -I$(COMMON)" -LDFLAGS "$(NATIVE_OPT) -llz4 -lz" \
	  $(VLT) $(RTL) $(abspath sim/tools/wave_main.cpp $(COMMON)/machine.cpp $(COMMON)/vga_monitor.cpp $(COMMON)/sd_card.cpp)

wave: check-env rom $(WAVE)/obj/mirage64-wave
	./$(WAVE)/obj/mirage64-wave --out $(WAVE)/capture.fst $(WAVE_ARGS)

# Schematic of one module, drawn by Yosys + Graphviz:  make schematic MODULE=sysctl
# (Small modules read best: sysctl, vga_timing, ram, rom, test_pattern.)
MODULE ?= sysctl
schematic: check-env
	@mkdir -p $(BUILD)/schematics
	yosys -q -p "read_verilog $(RTL); rename ALU cpu6502_alu; chtype -map ALU cpu6502_alu cpu; \
	             hierarchy -top $(MODULE); proc; opt -full; clean; \
	             show -format svg -width -stretch -prefix $(BUILD)/schematics/$(MODULE) $(MODULE)"
	@echo "Schematic: $(BUILD)/schematics/$(MODULE).svg  (open it in a browser)"

# ---------------------------------------------------------------- checks ----
lint: check-env
	verilator --lint-only -Wall --top-module $(TOP) $(VLT) $(RTL)
	@echo "Lint clean."

# Name clash: Arlet's 6502 core has a module called `ALU`, and Gowin's FPGA cell
# library has a built-in primitive with the same name. Yosys (the schematic) and
# the board build rename Arlet's module right after reading it, and point the
# `cpu` module's instance at the new name (instead of editing third-party code).

# The real board: the Tang Primer 25K + dock, built by Gowin's own tools (Day 8:
# they fit the design in 59% of the chip's logic, the open-source flow needed 85%
# and can't place the DSP multipliers). Needs Gowin EDA on Windows (the free
# Education edition, licensed): boards/primer25k/gowin/build.sh.
#   make board   -> build/board/serial.fs: the Mirage 64 with its modules (HDMI picture
#                   and sound, SD card, gamepads, USB keyboard, SDRAM video memory and
#                   banked RAM; BASIC also over the USB-C serial port)
#   make prog    -> load it into the FPGA (until power-off)
#   make flash   -> write it into the board's flash: it starts by itself at power-up
#   make term    -> a terminal on the board's serial port (~. quits; sw/tools/board_term.py)
# WSL: attach the board first (Windows terminal, admin once for `usbipd bind`):
#   usbipd attach --wsl --busid <id> --auto-attach
BOARD_BUILD := $(BUILD)/board
board: rom
	boards/primer25k/gowin/build.sh
prog: check-env
	openFPGALoader -b tangprimer25k $(BOARD_BUILD)/serial.fs
# Into the board's flash: the FPGA loads it by itself at every power-up, no PC
# needed (power from any USB-C charger). `make prog` still loads a build into the
# FPGA's RAM for a quick try; the flash copy comes back at the next power-up.
# (A bitstream using the I2C config pins B2/C2 together with HDMI's ODDRs did not
# boot from flash, though it loaded fine into RAM: the board build avoids B2/C2.)
flash: check-env
	openFPGALoader -b tangprimer25k -f $(BOARD_BUILD)/serial.fs
# The serial port without a kernel driver: WSL's kernel has no ftdi_sio module, so
# no /dev/ttyUSB* appears. pyftdi talks to the dock's FTDI-style bridge (channel B)
# straight over USB instead, in a private Python environment (build/pyenv).
PYENV := $(BUILD)/pyenv
$(PYENV)/bin/pyterm.py:
	/usr/bin/python3 -m venv --system-site-packages $(PYENV)
	$(PYENV)/bin/pip install -q pyftdi
term: $(PYENV)/bin/pyterm.py
	@$(PYENV)/bin/python sw/tools/board_term.py
# Mirage Link (m64) to the board: a TCP port passed through to its serial bridge
#   make board-link      then: build/tools/m64 --port localhost:6465 put FILE MUSIC/
board-link: $(PYENV)/bin/pyterm.py
	@$(PYENV)/bin/python sw/tools/board_link.py
# A machine-code program onto the board without an SD card: typed into the monitor
#   make board-run PRG=build/examples/memtest.prg
board-run: $(PYENV)/bin/pyterm.py
	@test -n "$(PRG)" || { echo "usage: make board-run PRG=file.prg"; exit 1; }
	@$(PYENV)/bin/python sw/tools/board_run.py $(PRG) $(if $(WAIT),--wait $(WAIT)) $(if $(SAVE),--save $(SAVE))

clean:
	rm -rf $(BUILD)

# A terminal with the toolchains loaded (the PATH above), in your own shell. exit to leave.
shell: check-env
	@echo "Toolchains loaded (verilator, ca65, em++). Type exit to leave this shell."
	@MIRAGE_ENV=1 exec $${SHELL:-bash} -i

# ------------------------------------------------------------------ the website ----
# The blog, the lessons and the project pages as a static site (site/build.py), the same
# one GitHub Pages publishes on every push to main (.github/workflows/pages.yml).
# (The first Python that has the markdown library: the toolchains' PATH may put another one
# first, and $(shell) and the recipes may see different PATHs: so /usr/bin/python3 is tried first.)
SITE_PY = $(firstword $(foreach p,/usr/bin/python3 python3,$(shell $(p) -c "import markdown" 2>/dev/null && echo $(p))))
site:
	@test -n "$(SITE_PY)" || { \
	  echo "site/build.py needs Python's markdown library: sudo apt-get install -y python3-markdown"; exit 1; }
	$(SITE_PY) site/build.py $(BUILD)/site
site-serve: site
	@echo "The site: http://localhost:8000/ (Ctrl-C to stop)"
	cd $(BUILD)/site && $(SITE_PY) -m http.server 8000

# Everything the project needs: found, or how to get it (tools/doctor.sh).
doctor:
	@bash tools/doctor.sh

# Friendly errors if a toolchain is missing.
check-env:
	@command -v verilator >/dev/null || { \
	  echo "verilator not found (looked in $(TOOLCHAINS)/oss-cad-suite). Install it: tools/setup-toolchains.sh"; \
	  echo "(then make doctor). Or put the OSS CAD Suite on your PATH yourself (docs/GETTING_STARTED.md)."; exit 1; }
check-emcc:
	@command -v em++ >/dev/null || { \
	  echo "em++ not found: the browser version needs Emscripten. Install it: tools/setup-toolchains.sh emsdk"; exit 1; }
