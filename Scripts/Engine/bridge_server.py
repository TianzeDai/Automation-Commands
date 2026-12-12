#!/usr/bin/env python3
"""Local bridge between the Safari control panel and the AppleScript app.

Only listens on 127.0.0.1. The panel sends a 1x1 image request; the server
writes a small command file that the app reads on its next idle tick.
"""
from __future__ import annotations

import sys
import urllib.parse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

PORT = int(sys.argv[1])
COMMAND_FILE = Path(sys.argv[2])
STATUS_FILE = COMMAND_FILE.with_name("status.txt")

GIF = (
    b"GIF89a\x01\x00\x01\x00\x80\x00\x00\x00\x00\x00\xff\xff\xff!"
    b"\xf9\x04\x01\x00\x00\x00\x00,\x00\x00\x00\x00\x01\x00\x01\x00"
    b"\x00\x02\x02D\x01\x00;"
)


class Handler(BaseHTTPRequestHandler):
    def _write(self, text: str) -> None:
        COMMAND_FILE.parent.mkdir(parents=True, exist_ok=True)
        tmp = COMMAND_FILE.with_suffix(".tmp")
        tmp.write_text(text, encoding="utf-8")
        tmp.replace(COMMAND_FILE)

    def do_GET(self) -> None:  # noqa: N802
        parsed = urllib.parse.urlparse(self.path)
        query = urllib.parse.parse_qs(parsed.query)
        path = parsed.path

        if path == "/status":
            try:
                body = STATUS_FILE.read_text(encoding="utf-8")
            except OSError:
                body = "updated=0\nrunning=0\nstate=engine-down\ndetail={}\n"
            self.send_response(200)
            self.send_header("Content-Type", "text/plain; charset=utf-8")
            self.send_header("Cache-Control", "no-store, max-age=0")
            self.send_header("Access-Control-Allow-Origin", "*")
            self.end_headers()
            self.wfile.write(body.encode("utf-8"))
            return

        if path == "/stop":
            self._write("stop\n")
        elif path == "/pause":
            self._write("pause\n")
        elif path == "/discuss":
            def field(key, default=""):
                value = (query.get(key, [default])[0] or default).strip()
                return value.replace("|", "").replace("\n", " ").replace("\r", " ")
            course = field("course")
            name = field("courseName")
            my_name = field("myName")
            scope = field("scope", "teacher")
            if scope not in ("teacher", "all"):
                scope = "teacher"
            self._write(f"discuss|{course}|{name}|{scope}|{my_name}\n")
        elif path == "/start":
            site = (query.get("site", ["mooc"])[0] or "mooc").strip()
            if site not in ("mooc", "yuketang"):
                site = "mooc"
            video = "1" if query.get("video", ["1"])[0] == "1" else "0"
            doc = "1" if query.get("doc", ["1"])[0] == "1" else "0"
            speed = query.get("speed", ["1.5"])[0]
            if speed not in ("1", "1.25", "1.5", "1.75", "2"):
                speed = "1.5"
            if site == "yuketang" and speed == "1.75":
                speed = "1.5"
            course = query.get("course", [""])[0].strip().replace("|", "")
            suffix = f"|{course}" if course else ""
            self._write(f"start|{site}|{video}|{doc}|{speed}{suffix}\n")

        self.send_response(200)
        self.send_header("Content-Type", "image/gif")
        self.send_header("Cache-Control", "no-store, max-age=0")
        self.send_header("Access-Control-Allow-Origin", "*")
        self.end_headers()
        self.wfile.write(GIF)

    def log_message(self, fmt: str, *args) -> None:  # noqa: A003
        return


def main() -> None:
    server = ThreadingHTTPServer(("127.0.0.1", PORT), Handler)
    server.daemon_threads = True
    server.serve_forever()


if __name__ == "__main__":
    main()
