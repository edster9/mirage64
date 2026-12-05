#!/usr/bin/env python3
# ============================================================================
# Mirage 64 — run a machine-code program on the real board (sw/tools/board_run.py)
# ============================================================================
#   make board-run PRG=build/examples/memtest.prg
#
# No SD card module yet, so no LOAD: the program goes in over the serial line,
# TYPED into the machine-language monitor (sw/rom/monitor.s), as you could by hand:
#   SYS 65522                 BASIC -> the monitor
#   C000: A2 04 B5 02 ...     the program's bytes, 16 to a line
#   C000R                     run it (it returns with RTS)
#   A003R                     back to BASIC (READY.)
# and prints what the Mirage 64 says. Through the dock's USB-serial bridge with
# pyftdi (see board_term.py). Lines are sent one at a time, waiting for the
# echo: the bridge has no flow control.
# ============================================================================
import sys
import time

from pyftdi import serialext

URL = 'ftdi://ftdi:2232h/2'


def main():
    if len(sys.argv) < 2:
        print('usage: board_run.py PROGRAM.prg [--no-run] [--wait SECONDS]')
        return 2
    data = open(sys.argv[1], 'rb').read()
    run = '--no-run' not in sys.argv
    wait = float(sys.argv[sys.argv.index('--wait') + 1]) if '--wait' in sys.argv else 30.0
    start = data[0] | data[1] << 8
    body = data[2:]
    port = serialext.serial_for_url(URL, baudrate=115200, timeout=0.05)
    seen = bytearray()

    def read_for(seconds, until=None):
        end = time.time() + seconds
        while time.time() < end:
            chunk = port.read(512)
            if chunk:
                seen.extend(chunk)
                sys.stdout.write(chunk.decode('ascii', 'replace').replace('\r', ''))
                sys.stdout.flush()
                if until and seen.rstrip().endswith(until):
                    return True
        return False

    def send(line, wait_for=None, seconds=2.0):
        seen.clear()
        port.write(line.encode('ascii') + b'\r')
        return read_for(seconds, wait_for)

    port.read(4096)
    send('')                                             # (a fresh line)
    send('SYS 65522', b'*', 3)                           # the monitor's prompt
    for off in range(0, len(body), 16):
        chunk = body[off:off + 16]
        send(f'{start + off:04X}: ' + ' '.join(f'{b:02X}' for b in chunk), b'*')
    print(f'\n[{len(body)} bytes at ${start:04X}]')
    if run:
        send(f'{start:04X}R', b'*', wait)                # run it; it returns to the monitor
    send('A003R', b'READY.', 3)                          # back to BASIC
    port.close()
    print()
    return 0


if __name__ == '__main__':
    sys.exit(main())
