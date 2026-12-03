# ============================================================================
# Mirage 64 — top-level Makefile
# ============================================================================
# First, load the shared toolchains into your shell (once per terminal):
#     source ~/projects/electronics/env.sh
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
#   make synth        would this build on an FPGA? Yosys synthesis for Gowin + stats
#   make clean        delete everything generated (the build/ folder)
#
# The pipeline:
#   rtl/**/*.v ──verilator──▶ C++ class Vsystem_top ─┐
#   sim/common/*.cpp  (machine, VGA monitor, panels) ├─ g++ ──▶ build/native/mirage64
#   sim/native/main.cpp + Dear ImGui + SDL2 ─────────┘
#                                                    └─ em++ ─▶ build/web/index.html + .wasm
#   (sim/web/main.cpp instead of sim/native/main.cpp)
# ============================================================================

TOP       := system_top
RTL       := $(abspath rtl/system_top.v $(wildcard rtl/*/*.v))
VLT       := $(abspath rtl/mirage64.vlt)    # Verilator config: lint waivers + debug probes
BUILD     := build
NATIVE    := $(BUILD)/native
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
ROM_PARAMS = '-GROM_FILE="$(ROM_HEX)"' '-GBASIC_FILE="$(BASIC_HEX)"'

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
VERILATOR_OPTS  := -O3 --x-assign fast --x-initial fast -Wall --top-module $(TOP)

# C++ compiler speed flags for the native build (measured: +~10% simulation speed):
#   -march=native : use every instruction THIS computer's CPU supports
#                   (the binary may not run on an older PC — fine for a local build)
#   -flto         : link-time optimization — optimize across files, so Verilator's
#                   runtime (verilated.cpp) and our model can be inlined together.
#                   Must be given to both the compiler and the linker.
NATIVE_OPT := -O3 -march=native -flto=auto

# Gotcha: Verilator's generated Makefile appends its own optimization level
# (-Os, "optimize for size") AFTER our flags on our own .cpp files, and with
# g++ the LAST -O wins. Override its OPT_* variables so everything gets -O3.
VERILATOR_FLAGS := --cc --exe --build -j 0 $(VERILATOR_OPTS) $(ROM_PARAMS) \
                   -MAKEFLAGS "OPT_FAST=-O3 OPT_SLOW=-O3 OPT_GLOBAL=-O3" \
                   --Mdir $(NATIVE) -o $(EXE) \
                   -CFLAGS "$(NATIVE_OPT) -std=c++17 -I$(COMMON) -I$(IMGUI) -I$(IMGUI)/backends $(SDL_CFLAGS)" \
                   -LDFLAGS "$(NATIVE_OPT) $(SDL_LIBS) -pthread"

.PHONY: all rom sim run bench screenshots web web-bench serve test test-cpu test-serial wave schematic lint synth clean check-env check-emcc

all: sim

# ------------------------------------------------------------------ 6502 ----
rom: $(SW_BUILD)/rom.hex

# Each .s file is assembled on its own (with a listing: build/sw/NAME.lst),
# then ld65 links them all, resolving the .import/.export names between them.
$(SW_BUILD)/%.o: sw/rom/%.s $(wildcard sw/include/*.inc)
	@command -v ca65 >/dev/null || { echo "ca65 not found — run: source ~/projects/electronics/env.sh"; exit 1; }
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

# ---------------------------------------------------------------- native ----
sim: check-env rom
	@mkdir -p $(NATIVE)
	verilator $(VERILATOR_FLAGS) $(VLT) $(RTL) $(NATIVE_SRC) $(IMGUI_SRC)
	@echo "Built: $(NATIVE)/$(EXE)"

run: sim
	./$(NATIVE)/$(EXE)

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
              -I$(COMMON) -I$(IMGUI) -I$(IMGUI)/backends -sUSE_SDL=2 -sALLOW_MEMORY_GROWTH=1 \
              '-sDEFAULT_LIBRARY_FUNCS_TO_INCLUDE=$$stringToNewUTF8,$$UTF8ToString' \
              --embed-file $(SW_BUILD)/rom.hex@/rom.hex --embed-file $(SW_BUILD)/basic.hex@/basic.hex \
              --embed-file $(SW_BUILD)/rom.lbl@/rom.lbl \
              --embed-file sw/include/mirage64.inc@/mirage64.inc

$(WEB)/vobj/Vsystem_top.h: $(RTL) $(VLT)
	@mkdir -p $(WEB)/vobj
	verilator --cc $(VERILATOR_OPTS) '-GROM_FILE="/rom.hex"' '-GBASIC_FILE="/basic.hex"' --Mdir $(WEB)/vobj $(VLT) $(RTL)

web: check-env check-emcc rom $(WEB)/vobj/Vsystem_top.h
	em++ $(EM_FLAGS) $(WEB)/vobj/*.cpp $(VL_INC)/verilated.cpp $(VL_INC)/verilated_threads.cpp sim/web/wasm_stubs.cpp \
	     $(COMMON_SRC) sim/web/main.cpp $(IMGUI_SRC) \
	     --shell-file sim/web/shell.html -o $(WEB)/index.html
	@echo "Built: $(WEB)/index.html   (run: make serve)"

web-bench: check-env check-emcc rom $(WEB)/vobj/Vsystem_top.h
	em++ $(EM_FLAGS) $(WEB)/vobj/*.cpp $(VL_INC)/verilated.cpp $(VL_INC)/verilated_threads.cpp sim/web/wasm_stubs.cpp \
	     $(COMMON)/machine.cpp $(COMMON)/vga_monitor.cpp sim/web/bench_main.cpp \
	     -o $(WEB)/bench.js
	$(EMSDK_NODE) $(WEB)/bench.js

serve:
	@echo "Open http://localhost:8064 in your Windows browser (Ctrl+C to stop)"
	python3 -m http.server 8064 --directory $(WEB)

# ----------------------------------------------------------------- tests ----
# Klaus Dormann's 6502 functional test (third_party/6502_tests, GPL-3.0).
# The prebuilt image is a full 64 KB memory snapshot. A "test build" of the
# SAME hardware: RAM preloaded with the image, ROM = its top 8 KB with the reset
# vector ($FFFC) patched to the test's start ($0400), CPU powering up at 25 MHz.
# Passing = the CPU ends up looping at the success address $3469.
TEST         := $(BUILD)/test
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

test-cpu: check-env $(TEST)/dormann_ram.hex $(TEST)/dormann_rom.hex $(TEST)/dormann_basic.hex
	@mkdir -p $(TEST)/obj
	verilator --cc --exe --build -j 0 $(VERILATOR_OPTS) \
	  -MAKEFLAGS "OPT_FAST=-O3 OPT_SLOW=-O3 OPT_GLOBAL=-O3" \
	  '-GROM_FILE="$(abspath $(TEST)/dormann_rom.hex)"' '-GRAM_FILE="$(abspath $(TEST)/dormann_ram.hex)"' \
	  '-GBASIC_FILE="$(abspath $(TEST)/dormann_basic.hex)"' \
	  "-GRESET_SPEED=2'd3" --Mdir $(TEST)/obj -o cpu_test \
	  -CFLAGS "$(NATIVE_OPT) -std=c++17 -I$(COMMON)" -LDFLAGS "$(NATIVE_OPT)" \
	  $(VLT) $(RTL) $(abspath sim/test/cpu_test.cpp $(COMMON)/machine.cpp $(COMMON)/vga_monitor.cpp)
	./$(TEST)/obj/cpu_test --expect $(DORMANN_PASS)

# Serial port + monitor ROM: a scripted session, FIFO/overrun behaviour, and how
# far off the PC's baud rate may be. The normal hardware and ROM, tested through the pins.
test-serial: check-env rom
	@mkdir -p $(TEST)/serial_obj
	verilator --cc --exe --build -j 0 $(VERILATOR_OPTS) \
	  -MAKEFLAGS "OPT_FAST=-O3 OPT_SLOW=-O3 OPT_GLOBAL=-O3" $(ROM_PARAMS) \
	  --Mdir $(TEST)/serial_obj -o serial_test \
	  -CFLAGS "$(NATIVE_OPT) -std=c++17 -I$(COMMON)" -LDFLAGS "$(NATIVE_OPT)" \
	  $(VLT) $(RTL) $(abspath sim/test/serial_test.cpp $(COMMON)/machine.cpp $(COMMON)/vga_monitor.cpp)
	./$(TEST)/serial_obj/serial_test

# Everything that can say PASS/FAIL.
test: test-cpu test-serial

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
	  $(VLT) $(RTL) $(abspath sim/tools/wave_main.cpp $(COMMON)/machine.cpp $(COMMON)/vga_monitor.cpp)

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
# library has a built-in primitive with the same name. We rename Arlet's module
# right after reading it, and point the `cpu` module's instance at the new name
# (instead of editing third-party code).
synth: check-env rom
	@mkdir -p $(BUILD)/synth
	yosys -q -l $(BUILD)/synth/yosys.log \
	      -p "read_verilog $(RTL); rename ALU cpu6502_alu; chtype -map ALU cpu6502_alu cpu; synth_gowin -top $(TOP); tee -o $(BUILD)/synth/stat.txt stat"
	@cat $(BUILD)/synth/stat.txt

clean:
	rm -rf $(BUILD)

# Friendly errors if the toolchains aren't loaded in this shell.
check-env:
	@command -v verilator >/dev/null || { \
	  echo "verilator not found — run:  source ~/projects/electronics/env.sh"; exit 1; }
check-emcc:
	@command -v em++ >/dev/null || { \
	  echo "em++ not found — run:  source ~/projects/electronics/env.sh"; exit 1; }
