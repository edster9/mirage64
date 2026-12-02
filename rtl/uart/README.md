# rtl/uart — serial transmitter and receiver (third-party, unmodified)

`UART_TX.v` and `UART_RX.v` are Russell Merrick's UART modules from nandland.com. They're copied unchanged from your earlier
board projects (`../6502_fpga_20261201/projects/*/src/`, all copies identical: md5 `68d40883…` TX, `aa150b0b…` RX).

Like the 6502 core in `rtl/cpu/`, we don't edit them; `rtl/mirage64.vlt` excuses them from `-Wall`.
Our own wrapper `rtl/io/uart.v` adds the CPU registers, FIFOs, an input synchronizer and a clean idle level.

Format: 8 data bits, no parity, 1 stop bit ("8N1"). `CLKS_PER_BIT` = master clock / baud rate.
