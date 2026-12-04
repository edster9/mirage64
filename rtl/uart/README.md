# rtl/uart — serial transmitter and receiver (third-party, unmodified; no longer used)

`UART_TX.v` and `UART_RX.v` are Russell Merrick's UART modules from nandland.com. They're copied unchanged from your earlier
board projects (`../6502_fpga_20261201/projects/*/src/`, all copies identical: md5 `68d40883…` TX, `aa150b0b…` RX).

Like the 6502 core in `rtl/cpu/`, we don't edit them; `rtl/mirage64.vlt` excuses them from `-Wall`.
Our own wrapper `rtl/io/uart.v` adds the CPU registers, FIFOs, an input synchronizer and a clean idle level.

Format: 8 data bits, no parity, 1 stop bit ("8N1"). `CLKS_PER_BIT` = master clock / baud rate.

**Since the speed pass (2026-12-04) the Mirage 64 uses its own `rtl/io/serial_tx.v` / `serial_rx.v`:** the same design,
clock for clock (the serial test's baud tolerance sweep gives identical results), plus a guard that skips the whole
block while the line is idle, because these modules did work on every one of the 25 million clocks a second even with
nothing to send. These two files stay here for reference and credit; nothing instantiates them.
