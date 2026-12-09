#!/usr/bin/env bash
# ============================================================================
# Mirage 64 — the board build (boards/primer25k/gowin/build.sh)
# ============================================================================
#   make board        -> build/board/serial.fs  (then `make prog` or `make flash`)
#
# Gowin's own tools build the board: their synthesis and place-and-route, run
# headless through gw_sh (the Tcl console of Gowin EDA), called from WSL.
# Needs Gowin EDA on Windows with a license: the free Education edition works
# (ask Gowin for an education license: it comes at once by email; look in the
# spam folder). The simulator, the tests and everything else need none of this.
#
# Why Gowin's tools (Day 8, 2026-12-09): the same design took 59% of the chip's
# logic with them, 85% with the open-source flow (Yosys + nextpnr), whose placer
# also can't place the DSP multipliers. The open-source board build was retired.
#
# The sources are copied to C:\temp\mirage64-gowin (Windows tools read WSL files
# slowly), with two changes made to the copies only:
#   - the `default_nettype lines are removed
#   - Arlet's ALU module is renamed cpu6502_alu (ALU is also the name of a Gowin
#     primitive; renamed here so the third-party code itself stays untouched)
# The ROM, font, palette and USB-host images are copied next to them (same paths).
# ============================================================================
set -euo pipefail
GW_SH=${GW_SH:-/mnt/c/Gowin/Gowin_V1.9.12.04_x64/IDE/bin/gw_sh.exe}
WIN_DIR=${WIN_DIR:-/mnt/c/temp/mirage64-gowin}
ROOT=$(cd "$(dirname "$0")/../../.." && pwd)
cd "$ROOT"

test -x "$GW_SH" || { echo "gw_sh not found at $GW_SH (install Gowin EDA, or set GW_SH=...)"; exit 1; }
rm -rf "$WIN_DIR/src" "$WIN_DIR/impl"
mkdir -p "$WIN_DIR/src" "$WIN_DIR/build/sw" "$WIN_DIR/build/video" "$WIN_DIR/third_party/usb_hid_host"

FILES=(rtl/system_top.v rtl/*/*.v boards/primer25k/clock.v boards/primer25k/hdmi_encode.v boards/primer25k/hdmi.v
       boards/primer25k/usb_keyboard.v third_party/usb_hid_host/usb_hid_host.v boards/primer25k/async_fifo.v
       boards/primer25k/sdram16.v boards/primer25k/serial_top.v)
TCL_FILES=""
for f in "${FILES[@]}"; do
    case "$f" in rtl/uart/*) continue;; esac          # (the old UART: not used)
    n=$(basename "$f")
    sed -e '/default_nettype/d' -e 's/\bmodule ALU\b/module cpu6502_alu/' -e 's/^\(\s*\)ALU \(ALU\|alu\)\b/\1cpu6502_alu \2/' "$f" > "$WIN_DIR/src/$n"
    TCL_FILES+="add_file -type verilog src/$n"$'\n'
done
grep -q "cpu6502_alu" "$WIN_DIR/src/cpu.v" || { echo "the ALU instance in cpu.v wasn't renamed"; exit 1; }
cp boards/primer25k/serial.cst "$WIN_DIR/src/"
cp build/sw/rom.hex build/sw/basic.hex "$WIN_DIR/build/sw/"
cp build/video/font.hex build/video/palette.hex "$WIN_DIR/build/video/"
cp third_party/usb_hid_host/usb_hid_host_rom.hex "$WIN_DIR/third_party/usb_hid_host/"   # (the USB host's microcode)

# The clocks: the crystal, and the PLL's four outputs (clock.v). The USB keyboard's
# 12 MHz is unrelated to the others: its signals cross through synchronizers, so
# the timing check must not compare the two.
cat > "$WIN_DIR/src/serial.sdc" <<'EOF'
create_clock -name clk50 -period 20 [get_ports {clk50}]
create_generated_clock -name clk     -source [get_ports {clk50}] -master_clock clk50 -divide_by 2                  [get_pins {clocks/pll/CLKOUT0}]
create_generated_clock -name clk_5x  -source [get_ports {clk50}] -master_clock clk50 -multiply_by 5 -divide_by 2  [get_pins {clocks/pll/CLKOUT1}]
create_generated_clock -name clk_usb -source [get_ports {clk50}] -master_clock clk50 -multiply_by 25 -divide_by 104 [get_pins {clocks/pll/CLKOUT2}]
create_generated_clock -name clk_2x  -source [get_ports {clk50}] -master_clock clk50 -multiply_by 1                [get_pins {clocks/pll/CLKOUT3}]
set_clock_groups -asynchronous -group [get_clocks {clk_usb}] -group [get_clocks {clk clk_5x clk_2x}]
EOF

# The project: the chip (version A: Sipeed's Primer 25K), the files, and the
# configuration pins (I2C, MSPI, SSPI, READY, DONE, CPU) used as ordinary pins.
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
"$GW_SH" build.tcl > build.log 2>&1 || true
grep -E "^(ERROR|WARN)" build.log | sort | uniq -c | sort -rn | head -20 || true
mkdir -p "$ROOT/build/board"
if [ -f impl/pnr/serial.fs ]; then
    install -m 644 impl/pnr/serial.fs "$ROOT/build/board/serial.fs"   # (cp would keep the Windows read-only mode)
    cp build.log impl/pnr/serial.rpt.txt impl/pnr/serial.tr "$ROOT/build/board/" 2>/dev/null || true
    # The summary: logic, block RAM, DSP, and each clock's maximum against its target
    grep -E "^\s+(Logic|BSRAM|DSP)  " impl/pnr/serial.rpt.txt | sed 's/  */ /g'
    sed -n '/Max Frequency Summary/,/Total Negative Slack/p' impl/pnr/serial.tr | grep -E "^\s+[0-9]+\s" | awk '{print "  " $2 ": max " $4 " (needs " $3 ")"}'
    echo "Built: build/board/serial.fs  (reports: build/board/build.log, serial.rpt.txt, serial.tr)"
else
    echo "No bitstream: see $WIN_DIR/build.log"; exit 1
fi
