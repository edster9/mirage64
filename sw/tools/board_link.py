#!/usr/bin/env python3
# ============================================================================
# Mirage 64 — Mirage Link to the real board (sw/tools/board_link.py)
# ============================================================================
#   make board-link            (then, in another terminal:)
#   build/tools/m64 --port localhost:6465 put hvsc/COMMANDO.SID MUSIC/
#
# m64 talks Mirage Link over TCP (the lab bench, localhost:6464) or a tty. Under
# WSL the board's USB-serial bridge has no tty (no ftdi_sio driver: see
# board_term.py), so this passes bytes between a TCP port and the bridge, which
# pyftdi drives straight over USB. One m64 at a time; Ctrl+C stops it.
#
# The TCP side speaks the lab bench's telnet-style serial (sim/common/link_server.h):
# 255 is IAC; IAC IAC = a 255 byte, IAC BRK = a BREAK on the line (it resets the board).
# ============================================================================
import socket
import sys
import threading

from pyftdi import serialext

URL = 'ftdi://ftdi:2232h/2'
PORT = int(sys.argv[1]) if len(sys.argv) > 1 else 6465
IAC, BRK = 255, 243


def main():
    port = serialext.serial_for_url(URL, baudrate=115200, timeout=0.02)
    srv = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    srv.bind(('127.0.0.1', PORT))
    srv.listen(1)
    print(f'Mirage Link to the board: localhost:{PORT} <-> {URL} (115,200 baud). Ctrl+C stops.')
    while True:
        conn, _ = srv.accept()
        conn.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
        port.reset_input_buffer()
        done = threading.Event()

        def board_to_pc():
            while not done.is_set():
                data = port.read(256)
                if data:
                    try:
                        conn.sendall(data.replace(b'\xff', b'\xff\xff'))
                    except OSError:
                        break

        t = threading.Thread(target=board_to_pc, daemon=True)
        t.start()
        iac = False
        try:
            while True:
                data = conn.recv(4096)
                if not data:
                    break
                out = bytearray()
                for b in data:
                    if iac:
                        iac = False
                        if b == IAC:
                            out.append(IAC)
                        elif b == BRK:
                            if out:
                                port.write(bytes(out))
                                out.clear()
                            port.send_break(0.1)
                    elif b == IAC:
                        iac = True
                    else:
                        out.append(b)
                if out:
                    port.write(bytes(out))
        except OSError:
            pass
        done.set()
        t.join()
        conn.close()


if __name__ == '__main__':
    try:
        main()
    except KeyboardInterrupt:
        pass
