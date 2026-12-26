"""Select a fixture agent through the desktop picker and observe its loaded chat."""

import json
import os
from pathlib import Path
import subprocess
import sys
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlsplit


ROOT = Path(__file__).resolve().parents[2]


def run():
    rendered = threading.Event()

    class Chat(BaseHTTPRequestHandler):
        def do_GET(self):
            url = urlsplit(self.path)
            expected = {"gateway": [origin], "session": ["fixture-selected"]}
            if url.path == "/" and parse_qs(url.query) == expected:
                self.send_response(200)
                self.send_header("Content-Type", "text/html")
                self.end_headers()
                self.wfile.write(b"<h1>Fixture chat</h1><script>fetch('/loaded')</script>")
            elif self.path == "/loaded":
                self.send_response(204)
                self.end_headers()
                rendered.set()
            else:
                self.send_error(404)

        def log_message(self, *args):
            pass

    with ThreadingHTTPServer(("127.0.0.1", 0), Chat) as server:
        origin = f"http://127.0.0.1:{server.server_port}"
        threading.Thread(target=server.serve_forever, daemon=True).start()
        config = Path(os.environ["TIGHTBEAM_TUNER_CONFIG"])
        config.write_text(json.dumps({
            "chatBase": origin, "gatewayOrigin": origin,
            "rosterCommand": [sys.executable, str(Path(__file__).with_name("roster.py")),
                              "list", "--as-user", "fixture"],
        }))
        with subprocess.Popen([os.environ.get("QUICKSHELL_BIN", "quickshell"), "-p", str(ROOT)],
                              stdout=sys.stderr) as app:
            try:
                drive_picker(app, rendered)
            finally:
                app.terminate()
                try:
                    app.wait(timeout=5)
                except subprocess.TimeoutExpired:
                    app.kill()

    print(json.dumps({"component": "desktop", "journey": "picker-opens-chat", "status": "passed"}))


def xdo(*args, check=True):
    return subprocess.run(["xdotool", *args], capture_output=True, text=True,
                          check=check, timeout=5).stdout.strip()


def drive_picker(app, rendered):
    deadline = time.monotonic() + 45
    while time.monotonic() < deadline:
        if app.poll() is not None:
            raise RuntimeError(f"Quickshell exited with status {app.returncode}")
        windows = xdo("search", "--onlyvisible", "--name", "^Tightbeam Tuner$", check=False)
        if windows:
            window = windows.splitlines()[0]
            xdo("windowfocus", window)
            xdo("key", "ctrl+space")
            xdo("type", "Selected")
            xdo("key", "Return")
        if rendered.wait(0.5):
            if xdo("search", "--onlyvisible", "--name", "^Tightbeam Tuner — Selected Agent$",
                   check=False):
                return
    raise RuntimeError("Expected the selected agent window and its WebEngine page-load callback")


if __name__ == "__main__":
    run()
