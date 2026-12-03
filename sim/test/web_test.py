#!/usr/bin/env python3
# ============================================================================
# Mirage 64 — the browser version, tested in a real browser (sim/test/web_test.py)
# ============================================================================
#   make test-web          (needs: make web, and Playwright for Python + Chromium)
#
# Serves build/web twice and opens it in headless Chromium:
#   1. with the cross-origin isolation headers (sim/web/serve.py): the threaded build
#   2. from a plain web server: the single-threaded fallback
# In each: the right build loads, the Computer view is up, typing on the keyboard
# reaches BASIC, dropped .bas/.prg files load and run, Ctrl+V pastes, and
# "Save program" downloads the listing. Prints the simulation speed of both.
# ============================================================================
import functools
import http.server
import os
import subprocess
import sys
import threading
import time

from playwright.sync_api import sync_playwright

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), "../.."))
WEB = os.path.join(ROOT, "build/web")
SHOTS = os.path.join(ROOT, "build/shots")
failures = 0


def check(ok, what):
    global failures
    print(f"  {'ok  ' if ok else 'FAIL'}  {what}")
    failures += 0 if ok else 1


class QuietHandler(http.server.SimpleHTTPRequestHandler):
    def log_message(self, *args):
        pass


def plain_server(port):
    handler = functools.partial(QuietHandler, directory=WEB)
    srv = http.server.ThreadingHTTPServer(("", port), handler)
    threading.Thread(target=srv.serve_forever, daemon=True).start()
    return srv


SHIFTED = {"*": "Digit8", '"': "Quote", "(": "Digit9", ")": "Digit0", "$": "Digit4", "!": "Digit1",
           "+": "Equal", ":": "Semicolon", "?": "Slash", "<": "Comma", ">": "Period"}


def type_keys(page, text):
    """Type like a person: real key presses (Shift held for shifted characters)."""
    for ch in text:
        if ch == "\n":
            page.keyboard.press("Enter")
        elif ch in SHIFTED:
            page.keyboard.down("Shift")
            page.keyboard.press(SHIFTED[ch])
            page.keyboard.up("Shift")
        else:
            page.keyboard.press(ch)
        time.sleep(0.03)


def serial_log(page):
    return page.evaluate("Module.ccall('mirage_serial_log', 'string', [], [])")


def wait_for(page, text, seconds, start=0):
    end = time.time() + seconds
    while time.time() < end:
        log = serial_log(page)
        if log.find(text, start) >= 0:
            return log
        time.sleep(0.25)
    return serial_log(page)


def drop_file(page, name, data):
    page.evaluate("([name, bytes]) => openFile(new File([new Uint8Array(bytes)], name))", [name, list(data)])


def session(pw, url, expect_threads, label):
    print(f"{label}:")
    browser = pw.chromium.launch()
    context = browser.new_context(viewport={"width": 1600, "height": 900}, accept_downloads=True)
    context.grant_permissions(["clipboard-read", "clipboard-write"], origin=url.rsplit("/", 1)[0])
    page = context.new_page()
    console = []
    page.on("console", lambda m: console.append(m.text))
    page.goto(url)
    for _ in range(120):
        if any(line.startswith("Mirage 64:") for line in console):
            break
        time.sleep(0.25)
    threads = page.evaluate("Module.ccall('mirage_threads', 'number', [], [])")
    isolated = page.evaluate("self.crossOriginIsolated")
    check(threads == expect_threads and isolated == bool(expect_threads),
          f"{'threaded build (simulator in a Web Worker)' if threads else 'single-threaded build'}"
          f" (crossOriginIsolated = {isolated})")
    check(page.evaluate("Module.ccall('mirage_computer_view', 'number', [], [])") == 1,
          "opens in the Computer view")
    wait_for(page, "READY.", 20)

    # Typing on the keyboard (click the screen first: keys go to the Mirage 64)
    page.mouse.click(800, 450)
    start = len(serial_log(page))
    type_keys(page, "print 6*7\n")
    check(" 42" in wait_for(page, " 42", 15, start)[start:], "typing on the keyboard: PRINT 6*7 -> 42")

    # The SD card (made in the page's memory, with the examples)
    start = len(serial_log(page))
    type_keys(page, "dir\n")
    log = wait_for(page, "KB FREE", 20, start)[start:]
    check("EXAMPLES" in log and "<DIR>" in log, "the SD card: DIR lists /EXAMPLES")

    # Drop a BASIC listing, RUN it
    drop_file(page, "hello.bas", open(os.path.join(ROOT, "sw/examples/hello.bas"), "rb").read())
    wait_for(page, "40 NEXT I", 20, start)
    time.sleep(1)
    start = len(serial_log(page))
    type_keys(page, "run\n")
    log = wait_for(page, "READY.", 30, start)[start:]
    check(log.count("HELLO, MIRAGE 64!") == 12, "dropped hello.bas, RUN: 12 x HELLO, MIRAGE 64!")
    if expect_threads:
        os.makedirs(SHOTS, exist_ok=True)
        page.screenshot(path=os.path.join(SHOTS, "web-computer-view.png"))

    # Save program: the button in the Computer view's bar -> a download
    with page.expect_download(timeout=30000) as dl:
        page.mouse.click(452, 12)
    path = dl.value.path()
    saved = open(path).read() if path else ""
    check(saved == open(os.path.join(ROOT, "sw/examples/hello.bas")).read(),
          f"Save program downloads {dl.value.suggested_filename}, identical to hello.bas")

    # Drop a machine-code program, SYS it
    drop_file(page, "hello_mc.prg", open(os.path.join(ROOT, "build/examples/hello_mc.prg"), "rb").read())
    time.sleep(0.5)
    start = len(serial_log(page))
    type_keys(page, "sys 49152\n")
    log = wait_for(page, "ABCDEFGHIJKLMNOPQRSTUVWXYZ", 20, start)[start:]
    check("HELLO FROM MACHINE CODE" in log, "dropped hello_mc.prg, SYS 49152: it runs")

    # Ctrl+V pastes the clipboard
    page.evaluate("navigator.clipboard.writeText('print \"pasted\"\\n')")
    start = len(serial_log(page))
    page.keyboard.press("Control+V")
    check("pasted" in wait_for(page, "\r\npasted", 15, start)[start:], "Ctrl+V pastes the clipboard into BASIC")

    # Speed (measured by the page, over a few seconds of BASIC idling)
    time.sleep(4)
    mhz = page.evaluate("Module.ccall('mirage_speed_hz', 'number', [], [])") / 1e6
    print(f"        speed: {mhz:.2f} MHz master clock ({mhz / 25.175 * 100:.0f}% of real hardware)")
    errors = [c for c in console if "error" in c.lower() and "favicon" not in c.lower()]
    check(not errors, "no errors in the browser console" + (f": {errors[:2]}" if errors else ""))
    browser.close()
    return mhz


def main():
    if not os.path.exists(os.path.join(WEB, "mirage64-mt.js")):
        print("build/web is empty: run `make web` first")
        sys.exit(1)
    isolated = subprocess.Popen([sys.executable, os.path.join(ROOT, "sim/web/serve.py"), "8097", WEB],
                                stdout=subprocess.DEVNULL)
    plain = plain_server(8098)
    time.sleep(1)
    try:
        with sync_playwright() as pw:
            mt = session(pw, "http://localhost:8097/index.html", 1, "Isolated page (make serve)")
            st = session(pw, "http://localhost:8098/index.html", 0, "Plain web server")
        print(f"Threaded {mt:.2f} MHz vs single-threaded {st:.2f} MHz")
    finally:
        isolated.terminate()
        plain.shutdown()
    print("FAIL (%d)" % failures if failures else "PASS")
    sys.exit(1 if failures else 0)


if __name__ == "__main__":
    main()
