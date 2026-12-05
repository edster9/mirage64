#!/usr/bin/env python3
# ============================================================================
# Mirage 64 — a terminal for the real board (sw/tools/board_term.py)
# ============================================================================
#   make term      (or: build/pyenv/bin/python sw/tools/board_term.py)
#
# Talks to the Tang Primer 25K dock's USB-serial bridge (an FTDI-style chip,
# channel B) straight over USB with pyftdi: WSL's kernel has no driver for it,
# so there's no /dev/ttyUSB*. 115,200 baud, 8N1, like the lab bench.
#
#   every key goes to the Mirage 64, Ctrl+C too (stops a BASIC program)
#   Enter sends CR (what the Mirage 64's line editor expects)
#   ~ then . at the start of a line quits (like ssh; editors such as VS Code
#   keep some Ctrl keys for themselves, so Ctrl+] may never arrive); Ctrl+] too
# ============================================================================
import os
import sys
import termios
import threading
import tty

from pyftdi import serialext

URL = sys.argv[1] if len(sys.argv) > 1 else 'ftdi://ftdi:2232h/2'


def main():
    port = serialext.serial_for_url(URL, baudrate=115200, timeout=0.05)
    print(f'Connected to the Mirage 64 ({URL}, 115,200 baud).\r')
    print('Quit: type ~ then . at the start of a line (or Ctrl+]). Ctrl+C goes to the Mirage 64.\r')
    stop = threading.Event()

    def reader():                                   # the Mirage 64 -> the screen
        while not stop.is_set():
            data = port.read(256)
            if data:
                os.write(sys.stdout.fileno(), data)

    t = threading.Thread(target=reader, daemon=True)
    t.start()
    fd = sys.stdin.fileno()
    old = termios.tcgetattr(fd)
    try:
        tty.setraw(fd)                              # raw: Ctrl+C is just a byte, no signal
        line_start, tilde = True, False
        while True:
            ch = os.read(fd, 1)
            if not ch or ch == b'\x1d':             # Ctrl+]
                break
            if tilde:                               # "~" at the start of a line: wait for "."
                tilde = False
                if ch == b'.':
                    break
                port.write(b'~')                    # (just a ~: send it after all)
            elif line_start and ch == b'~':
                tilde = True
                continue
            if ch == b'\n':
                ch = b'\r'
            port.write(ch)
            line_start = ch in (b'\r', b'\x03')
    finally:
        termios.tcsetattr(fd, termios.TCSADRAIN, old)
        stop.set()
        t.join(0.5)
        port.close()
        print('\nDisconnected.')


if __name__ == '__main__':
    main()
