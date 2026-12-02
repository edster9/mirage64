# ============================================================================
# Mirage 64 — top-level Makefile
# ============================================================================
# First, load the shared toolchains into your shell (once per terminal):
#     source ~/projects/electronics/env.sh
#
#   make              build the native simulator   (same as: make sim)
#   make run          build + launch it (window appears via WSLg)
#   make bench        native speed test (no window)
#   make screenshots  save a PNG of every test pattern to build/shots/
#
#   make web          build the browser version into build/web/
#   make serve        serve build/web at http://localhost:8064 (open in Windows browser)
#   make web-bench    WebAssembly speed test under Node.js (no browser)
#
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
BUILD     := build
NATIVE    := $(BUILD)/native
WEB       := $(BUILD)/web
EXE       := mirage64

# Dear ImGui (git submodule in third_party/imgui) — the GUI widgets,
# with its SDL2 (input/window) + SDL_Renderer (drawing) backends.
IMGUI     := $(abspath third_party/imgui)
IMGUI_SRC := $(IMGUI)/imgui.cpp $(IMGUI)/imgui_draw.cpp \
             $(IMGUI)/imgui_tables.cpp $(IMGUI)/imgui_widgets.cpp \
             $(IMGUI)/backends/imgui_impl_sdl2.cpp \
             $(IMGUI)/backends/imgui_impl_sdlrenderer2.cpp

COMMON    := $(abspath sim/common)
COMMON_SRC := $(abspath $(wildcard sim/common/*.cpp))
NATIVE_SRC := $(abspath sim/native/main.cpp) $(COMMON_SRC)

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
VERILATOR_FLAGS := --cc --exe --build -j 0 $(VERILATOR_OPTS) \
                   -MAKEFLAGS "OPT_FAST=-O3 OPT_SLOW=-O3 OPT_GLOBAL=-O3" \
                   --Mdir $(NATIVE) -o $(EXE) \
                   -CFLAGS "$(NATIVE_OPT) -std=c++17 -I$(COMMON) -I$(IMGUI) -I$(IMGUI)/backends $(SDL_CFLAGS)" \
                   -LDFLAGS "$(NATIVE_OPT) $(SDL_LIBS) -pthread"

.PHONY: all sim run bench screenshots web web-bench serve lint synth clean check-env check-emcc

all: sim

# ---------------------------------------------------------------- native ----
sim: check-env
	@mkdir -p $(NATIVE)
	verilator $(VERILATOR_FLAGS) $(RTL) $(NATIVE_SRC) $(IMGUI_SRC)
	@echo "Built: $(NATIVE)/$(EXE)"

run: sim
	./$(NATIVE)/$(EXE)

bench: sim
	./$(NATIVE)/$(EXE) --bench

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
VL_INC      = $(VERILATOR_ROOT)/include
VL_DEFINES  := -DVERILATOR=1 -DVM_COVERAGE=0 -DVM_SC=0 -DVM_TIMING=0 -DVM_TRACE=0 \
               -DVM_TRACE_FST=0 -DVM_TRACE_VCD=0 -DVM_TRACE_SAIF=0 -DVM_VPI=0
EM_FLAGS    = -O3 -flto -std=c++17 $(VL_DEFINES) -I$(WEB)/vobj -I$(VL_INC) -I$(VL_INC)/vltstd \
              -I$(COMMON) -I$(IMGUI) -I$(IMGUI)/backends -sUSE_SDL=2 -sALLOW_MEMORY_GROWTH=1

$(WEB)/vobj/Vsystem_top.h: $(RTL)
	@mkdir -p $(WEB)/vobj
	verilator --cc $(VERILATOR_OPTS) --Mdir $(WEB)/vobj $(RTL)

web: check-env check-emcc $(WEB)/vobj/Vsystem_top.h
	em++ $(EM_FLAGS) $(WEB)/vobj/*.cpp $(VL_INC)/verilated.cpp $(VL_INC)/verilated_threads.cpp sim/web/wasm_stubs.cpp \
	     $(COMMON_SRC) sim/web/main.cpp $(IMGUI_SRC) \
	     --shell-file sim/web/shell.html -o $(WEB)/index.html
	@echo "Built: $(WEB)/index.html   (run: make serve)"

web-bench: check-env check-emcc $(WEB)/vobj/Vsystem_top.h
	em++ $(EM_FLAGS) $(WEB)/vobj/*.cpp $(VL_INC)/verilated.cpp $(VL_INC)/verilated_threads.cpp sim/web/wasm_stubs.cpp \
	     $(COMMON)/machine.cpp $(COMMON)/vga_monitor.cpp sim/web/bench_main.cpp \
	     -o $(WEB)/bench.js
	$(EMSDK_NODE) $(WEB)/bench.js

serve:
	@echo "Open http://localhost:8064 in your Windows browser (Ctrl+C to stop)"
	python3 -m http.server 8064 --directory $(WEB)

# ---------------------------------------------------------------- checks ----
lint: check-env
	verilator --lint-only -Wall --top-module $(TOP) $(RTL)
	@echo "Lint clean."

synth: check-env
	@mkdir -p $(BUILD)/synth
	yosys -q -l $(BUILD)/synth/yosys.log \
	      -p "read_verilog $(RTL); synth_gowin -top $(TOP); tee -o $(BUILD)/synth/stat.txt stat"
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
