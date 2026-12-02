# ============================================================================
# Mirage 64 — top-level Makefile
# ============================================================================
# First, load the shared toolchains into your shell (once per terminal):
#     source ~/projects/electronics/env.sh
#
#   make            build the native simulator   (same as: make sim)
#   make run        build + launch it (window appears via WSLg)
#   make lint       strict Verilog check with Verilator (-Wall)
#   make synth      would this build on an FPGA? Yosys synthesis for Gowin + stats
#   make clean      delete everything generated (the build/ folder)
#
# The pipeline for `make sim`:
#   rtl/*.v ──verilator──▶ C++ class Vsystem_top ──g++──▶ build/native/mirage64
#                                     ▲
#   sim/native/main.cpp + Dear ImGui ─┘  (our lab bench, linked with SDL2)
# ============================================================================

TOP       := system_top
RTL       := $(abspath rtl/system_top.v)
BUILD     := build
NATIVE    := $(BUILD)/native
EXE       := mirage64

# Dear ImGui (git submodule in third_party/imgui) — the GUI widgets,
# with its SDL2 (input/window) + SDL_Renderer (drawing) backends.
IMGUI     := $(abspath third_party/imgui)
IMGUI_SRC := $(IMGUI)/imgui.cpp $(IMGUI)/imgui_draw.cpp \
             $(IMGUI)/imgui_tables.cpp $(IMGUI)/imgui_widgets.cpp \
             $(IMGUI)/backends/imgui_impl_sdl2.cpp \
             $(IMGUI)/backends/imgui_impl_sdlrenderer2.cpp

SIM_SRC   := $(abspath sim/native/main.cpp)

SDL_CFLAGS := $(shell sdl2-config --cflags)
SDL_LIBS   := $(shell sdl2-config --libs)

# Verilator options:
#   --cc --exe --build : translate Verilog to C++, add our main(), and compile it all
#   -j 0               : use all CPU cores to compile
#   -O3                : optimize the generated model hard (speed matters!)
#   --x-assign/--x-initial fast : don't spend effort modelling unknown 'X' values
#   -Wall              : all warnings on — keep the hardware clean
VERILATOR_FLAGS := --cc --exe --build -j 0 -O3 \
                   --x-assign fast --x-initial fast -Wall \
                   --top-module $(TOP) --Mdir $(NATIVE) -o $(EXE) \
                   -CFLAGS "-O2 -std=c++17 -I$(IMGUI) -I$(IMGUI)/backends $(SDL_CFLAGS)" \
                   -LDFLAGS "$(SDL_LIBS)"

.PHONY: all sim run lint synth clean check-env

all: sim

sim: check-env
	@mkdir -p $(NATIVE)
	verilator $(VERILATOR_FLAGS) $(RTL) $(SIM_SRC) $(IMGUI_SRC)
	@echo "Built: $(NATIVE)/$(EXE)"

run: sim
	./$(NATIVE)/$(EXE)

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

# Friendly error if the toolchains aren't loaded in this shell.
check-env:
	@command -v verilator >/dev/null || { \
	  echo "verilator not found — run:  source ~/projects/electronics/env.sh"; exit 1; }
