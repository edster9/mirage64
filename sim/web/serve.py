#!/usr/bin/env python3
# ============================================================================
# Mirage 64 — a local web server for the browser version (sim/web/serve.py)
# ============================================================================
#   python3 serve.py [PORT] [FOLDER]        (defaults: 8064, this script's folder)
#
# Like `python3 -m http.server`, plus two headers that make the page
# "cross-origin isolated". Only then do browsers allow SharedArrayBuffer —
# memory shared between threads — which the threaded build needs (the
# simulator runs in a Web Worker). Any other server works too: the page then
# falls back to the single-threaded build.
# ============================================================================
import functools
import http.server
import os
import sys


class Handler(http.server.SimpleHTTPRequestHandler):
    def end_headers(self):
        self.send_header("Cross-Origin-Opener-Policy", "same-origin")
        self.send_header("Cross-Origin-Embedder-Policy", "require-corp")
        self.send_header("Cache-Control", "no-cache")
        super().end_headers()

    def log_message(self, *args):
        pass                                    # quiet


port = int(sys.argv[1]) if len(sys.argv) > 1 else 8064
root = sys.argv[2] if len(sys.argv) > 2 else os.path.dirname(os.path.abspath(__file__))
print(f"Mirage 64: open http://localhost:{port} in your browser (Ctrl+C to stop)")
http.server.ThreadingHTTPServer(("", port), functools.partial(Handler, directory=root)).serve_forever()
