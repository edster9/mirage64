#!/usr/bin/env bash
# ============================================================================
# Mirage 64 — the board build with Gowin's own tools (boards/primer25k/gowin/build.sh)
# ============================================================================
#   make board-gowin          (needs the Gowin EDA installed on Windows, licensed)
#
# The same Verilog as `make board` (the open-source flow: Yosys + nextpnr), built
# by Gowin's synthesis and place-and-route instead, headless through gw_sh (its
# Tcl console), called from WSL. Gowin's tools use parts of the GW5A the
# open-source ones can't yet: shadow SRAM (small memories in the logic cells)
# and the DSP multipliers.
#
# The sources are copied to C:\temp\mirage64-gowin (Windows tools read WSL files
# slowly), with three adjustments made to the copies only:
#   - Arlet's ALU module is renamed cpu6502_alu (ALU is a Gowin primitive's name;
#     the open-source flow renames it too)
#   - `SYNTHESIS is defined where the sources test it (vram.v, mul12.v)
#   - the BUILD register ($D606) says 2: built by Gowin's tools
#   - the ROM, font, palette and USB-host images are copied next to them (same
#     paths)
#   - the palette is laid out the plain way (see below)
# Result: build/board/gowin/serial.fs (load it with `make prog-gowin`).
# ============================================================================
set -euo pipefail
GW_SH=${GW_SH:-/mnt/c/Gowin/Gowin_V1.9.12.04_x64/IDE/bin/gw_sh.exe}
WIN_DIR=${WIN_DIR:-/mnt/c/temp/mirage64-gowin}
FAST_MUL=${FAST_MUL:-0}          # 1: the math unit multiplies on the DSP blocks (Gowin can place them)
# USB_ROM_LOGIC=0: the USB ROM in a block RAM, as in the open-source build (for comparisons)
ROOT=$(cd "$(dirname "$0")/../../.." && pwd)
cd "$ROOT"

test -x "$GW_SH" || { echo "gw_sh not found at $GW_SH (set GW_SH=...)"; exit 1; }
rm -rf "$WIN_DIR/src" "$WIN_DIR/impl"
mkdir -p "$WIN_DIR/src" "$WIN_DIR/build/sw" "$WIN_DIR/build/video"

FILES=(rtl/system_top.v rtl/*/*.v boards/primer25k/clock.v boards/primer25k/hdmi_encode.v boards/primer25k/hdmi.v
       boards/primer25k/usb_keyboard.v third_party/usb_hid_host/usb_hid_host.v boards/primer25k/async_fifo.v
       boards/primer25k/sdram16.v boards/primer25k/serial_top.v)
TCL_FILES=""
for f in "${FILES[@]}"; do
    case "$f" in rtl/uart/*) continue;; esac          # (the old UART: not used)
    n=$(basename "$f")
    sed -e '/default_nettype/d' -e 's/\bmodule ALU\b/module cpu6502_alu/' -e 's/^\(\s*\)ALU \(ALU\|alu\)\b/\1cpu6502_alu \2/' "$f" > "$WIN_DIR/src/$n"
    case "$n" in
        vram.v|mul12.v) sed -i '1i `define SYNTHESIS' "$WIN_DIR/src/$n";;
        mathu.v) sed -i "s/parameter FAST_MUL = 0/parameter FAST_MUL = $FAST_MUL/" "$WIN_DIR/src/$n";;
        usb_keyboard.v) [ "${USB_ROM_LOGIC:-1}" = 1 ] && sed -i 's/^\(\s*\)reg \[3:0\] mem \[0:535\];/\1(* syn_romstyle = "logic" *) reg [3:0] mem [0:535];/' "$WIN_DIR/src/$n"
                        [ "${USB_ROM_LOGIC:-1}" = 0 ] || grep -q syn_romstyle "$WIN_DIR/src/$n" || { echo "the USB ROM attribute wasn't added"; exit 1; };;
                        # (the USB host's tiny ROM, 536 x 4 bits: in logic, not a whole block RAM;
                        #  the open-source placer can't do this one, Gowin's can)
        video.v) sed -i -e 's/reg \[12:0\] pal/reg [15:0] pal/' \
                        -e 's/pal\[op_addr\[8:1\]\]\[12:9\] <= op_wdata\[3:0\]/pal[op_addr[8:1]][15:8] <= {4'"'"'d0, op_wdata[3:0]}/' \
                        -e 's/\[12:9\]/[11:8]/g' "$WIN_DIR/src/$n"     # (the palette's layout: see below)
                 grep -q "reg \[15:0\] pal " "$WIN_DIR/src/$n" && ! grep -q "12:9" "$WIN_DIR/src/$n" \
                     || { echo "the palette layout in video.v wasn't changed"; exit 1; };;
        serial_top.v) sed -i "s/parameter \[7:0\] BUILD = 8'd1/parameter [7:0] BUILD = 8'd2/" "$WIN_DIR/src/$n"
                      grep -q "BUILD = 8'd2" "$WIN_DIR/src/$n" || { echo "the BUILD register wasn't set"; exit 1; };;
                      # (the BUILD register, $D606: 2 = built by Gowin's tools)
    esac
    TCL_FILES+="add_file -type verilog src/$n"$'\n'
done
grep -q "cpu6502_alu" "$WIN_DIR/src/cpu.v" || { echo "the ALU instance in cpu.v wasn't renamed"; exit 1; }
cp boards/primer25k/serial.cst "$WIN_DIR/src/"
cp build/sw/rom.hex build/sw/basic.hex "$WIN_DIR/build/sw/"
cp build/video/font.hex "$WIN_DIR/build/video/"
# The palette's layout. The open-source build packs a color into 13 bits, RRRR 0
# GGGGBBBB: red starts at bit 9 so it gets a block RAM's second 9-bit "byte lane"
# to itself. Gowin maps that layout wrong (the red bits land in different places
# for the write and the read, and the starting colors come out scrambled), so its
# copy uses the plain one Gowin expects: 16 bits, 0000RRRR GGGGBBBB, two 8-bit
# lanes. Same palette, converted.
python3 -c '
import sys
for l in open(sys.argv[1]):
    v = int(l, 16); print("%04x" % (((v >> 9) << 8) | (v & 0xFF)))' build/video/palette.hex > "$WIN_DIR/build/video/palette.hex"
mkdir -p "$WIN_DIR/third_party/usb_hid_host"
cp third_party/usb_hid_host/usb_hid_host_rom.hex "$WIN_DIR/third_party/usb_hid_host/"   # (the USB host's microcode)
cat > "$WIN_DIR/src/serial.sdc" <<'EOF'
create_clock -name clk50 -period 20 [get_ports {clk50}]
create_generated_clock -name clk     -source [get_ports {clk50}] -master_clock clk50 -divide_by 2                  [get_pins {clocks/pll/CLKOUT0}]
create_generated_clock -name clk_5x  -source [get_ports {clk50}] -master_clock clk50 -multiply_by 5 -divide_by 2  [get_pins {clocks/pll/CLKOUT1}]
create_generated_clock -name clk_usb -source [get_ports {clk50}] -master_clock clk50 -multiply_by 25 -divide_by 104 [get_pins {clocks/pll/CLKOUT2}]
create_generated_clock -name clk_2x  -source [get_ports {clk50}] -master_clock clk50 -multiply_by 1                [get_pins {clocks/pll/CLKOUT3}]
set_clock_groups -asynchronous -group [get_clocks {clk_usb}] -group [get_clocks {clk clk_5x clk_2x}]
EOF
# (the USB keyboard's 12 MHz clock is unrelated to the others: its signals cross
#  through synchronizers, so the timing check must not compare the two)

cat > "$WIN_DIR/build.tcl" <<EOF
set_device -name GW5A-25A GW5A-LV25MG121NC1/I0
${TCL_FILES}add_file -type cst src/serial.cst
add_file -type sdc src/serial.sdc
set_option -top_module primer25k_serial
set_option -verilog_std sysv2017
set_option -output_base_name serial
set_option -use_i2c_as_gpio 1
set_option -use_mspi_as_gpio 1
set_option -use_sspi_as_gpio 1
set_option -use_ready_as_gpio 1
set_option -use_done_as_gpio 1
set_option -use_cpu_as_gpio 1
run all
EOF

cd "$WIN_DIR"
"$GW_SH" build.tcl 2>&1 | tee build.log | grep -E -i "error|warning \(|Bitstream|Running|completed|LUT|BSRAM|SSRAM|DSP|Max Freq" | head -60
mkdir -p "$ROOT/build/board/gowin"
if [ -f impl/pnr/serial.fs ]; then
    install -m 644 impl/pnr/serial.fs "$ROOT/build/board/gowin/serial.fs"   # (cp would keep the Windows read-only mode)
    echo "Built: build/board/gowin/serial.fs"
else
    echo "No bitstream: see $WIN_DIR/build.log"; exit 1
fi
