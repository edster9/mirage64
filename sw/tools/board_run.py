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
# With --save DIR/NAME.PRG it also SAVES the program on the board's SD card
# (before running it): a few bytes typed in at $C000 call the kernel's K_MKDIR and
# K_SAVE, so afterwards RUN "DIR/NAME" works on the board with no PC attached.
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
        print('usage: board_run.py PROGRAM.prg [--no-run] [--wait SECONDS] [--save DIR/NAME.PRG]')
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
    if '--save' in sys.argv:
        save_to_card(send, sys.argv[sys.argv.index('--save') + 1], start, start + len(body))
    if run:
        send(f'{start:04X}R', b'*', wait)                # run it; it returns to the monitor
    send('A003R', b'READY.', 3)                          # back to BASIC
    port.close()
    print()
    return 0


def save_to_card(send, path, start, end):
    """Type in and run a little program at $C000: K_MKDIR the directory (an error
    if it's there already: ignored), set DOS_ADDR/DOS_END, K_SAVE; it prints 00 if
    the save worked, else the error code."""
    STUB, DOS_ADDR, DOS_END = 0xC000, 0x9BE0, 0x9BE3
    K_SAVE, K_MKDIR, K_PRBYTE = 0xFFCB, 0xFFBF, 0xFFEC
    dir_name = path.rsplit('/', 1)[0] if '/' in path else ''
    code = []
    def lda(v): code.extend([0xA9, v & 255])
    def ldx(v): code.extend([0xA2, v & 255])
    def sta(a): code.extend([0x8D, a & 255, a >> 8])
    def jsr(a): code.extend([0x20, a & 255, a >> 8])
    PATHS = STUB + 0x80                                   # the strings, after the code
    dir_at, file_at = PATHS, PATHS + len(dir_name) + 1
    if dir_name:
        lda(dir_at); ldx(dir_at >> 8); jsr(K_MKDIR)
    lda(start); sta(DOS_ADDR); lda(start >> 8); sta(DOS_ADDR + 1)
    lda(end); sta(DOS_END); lda(end >> 8); sta(DOS_END + 1)
    lda(file_at); ldx(file_at >> 8); jsr(K_SAVE)
    code.extend([0xB0, 0x02])                             # BCS: print the error code
    lda(0)
    jsr(K_PRBYTE)
    code.append(0x60)                                     # RTS
    assert len(code) < 0x80
    data = code + [0] * (0x80 - len(code)) + list(dir_name.encode()) + [0] + list(path.encode()) + [0]
    for off in range(0, len(data), 16):
        chunk = data[off:off + 16]
        send(f'{STUB + off:04X}: ' + ' '.join(f'{b:02X}' for b in chunk), b'*')
    print(f'[saving as {path}]')
    send(f'{STUB:04X}R', b'*', 20)


if __name__ == '__main__':
    sys.exit(main())
