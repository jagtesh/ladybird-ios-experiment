#!/usr/bin/env python3
"""Serve the iOS WebGL 1 probe and write each accepted result to stdout as JSONL."""

import argparse
import json
import re
import sys
import time
from datetime import datetime, timezone
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import urlsplit

ASSETS = Path(__file__).resolve().with_name("WebGLProbe")
RUN = re.compile(r"[A-Za-z0-9][A-Za-z0-9_.-]{0,63}")


class Handler(BaseHTTPRequestHandler):
    def setup(self):
        self.request.settimeout(5)
        super().setup()

    def do_GET(self):
        files = {"/": ("index.html", "text/html"), "/probe.js": ("probe.js", "text/javascript")}
        path = urlsplit(self.path).path
        if path not in files:
            self.send_error(404)
            return
        name, mime = files[path]
        content = (ASSETS / name).read_bytes()
        self.send_response(200)
        self.send_header("Content-Type", f"{mime}; charset=utf-8")
        self.send_header("Content-Length", str(len(content)))
        self.end_headers()
        self.wfile.write(content)

    def do_POST(self):
        if self.path != "/result":
            self.send_error(404)
            return
        try:
            length = int(self.headers.get("Content-Length", "-1"))
            if not 0 < length <= 16_384 or self.headers.get_content_type() != "application/json":
                raise ValueError()
            body = self.rfile.read(length)
            if len(body) != length:
                raise ValueError()
            result = json.loads(body)
            if (not isinstance(result, dict) or result.get("fixture") != "webgl1-v1" or
                not isinstance(result.get("run"), str) or not RUN.fullmatch(result["run"]) or
                type(result.get("pass")) is not bool or not isinstance(result.get("stage"), str) or
                result["pass"] != (result["stage"] == "complete")):
                raise ValueError()
            event = json.dumps({
                "received_at": datetime.now(timezone.utc).isoformat(),
                "result": result,
            }, allow_nan=False)
        except (ValueError, OSError, RecursionError):
            self.send_error(400)
            return
        print(event, flush=True)
        self.send_response(204)
        self.end_headers()

    def end_headers(self):
        self.send_header("Cache-Control", "no-store")
        super().end_headers()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--bind", default="127.0.0.1", help="IPv4 address to listen on")
    parser.add_argument("--port", type=int, default=8320, help="TCP port (0 for ephemeral)")
    parser.add_argument("--duration", type=int, default=300, help="Server lifetime in seconds")
    args = parser.parse_args()
    if not 1 <= args.duration <= 3600:
        parser.error("--duration must be 1–3600 seconds")
    if not 0 <= args.port <= 65535:
        parser.error("--port must be 0–65535")

    with ThreadingHTTPServer((args.bind, args.port), Handler) as server:
        host, port = server.server_address
        print(f"Probe URL http://{host}:{port}/?run=example ({args.duration}s)", file=sys.stderr, flush=True)
        deadline = time.monotonic() + args.duration
        try:
            while (remaining := deadline - time.monotonic()) > 0:
                server.timeout = remaining
                server.handle_request()
        except KeyboardInterrupt:
            pass


if __name__ == "__main__":
    main()
