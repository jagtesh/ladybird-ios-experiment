#!/usr/bin/env python3
"""Compare visible WebGL canvas updates with rAF callbacks on a booted iPad simulator (requires ffmpeg)."""

import argparse
import json
import os
import shutil
import signal
import subprocess
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

BUNDLE = "org.ladybird.Ladybird"
FIXTURE = Path(__file__).resolve().parent / "WebGLProbe/presentation.html"


def visible_frame_ids(video):
    # Sample the centers of all ten stripes, away from the status bar, toolbar, and screen edges.
    pixels = subprocess.check_output([
        "ffmpeg", "-nostdin", "-v", "error", "-i", str(video), "-an",
        "-vf", "crop=iw:2:0:ih/2,format=rgb24,scale=10:1:flags=neighbor",
        "-fps_mode", "passthrough", "-f", "rawvideo", "pipe:1",
    ], timeout=45)
    frames = []
    for offset in range(0, len(pixels), 30):
        row = pixels[offset:offset + 30]
        if len(row) != 30:
            raise ValueError("Incomplete decoded video frame")
        dark, light = row[2], row[29]
        # Allow modest color-space/YUV conversion differences. Both end stripes must be blue.
        if light - dark < 55 or dark - row[0] < 35 or light - row[27] < 70:
            continue
        bits = [row[x * 3 + 2] for x in range(1, 9)]
        if any(min(abs(value - dark), abs(value - light)) > (light - dark) * 0.3 for value in bits):
            continue
        gray = sum((value > (dark + light) / 2) << bit for bit, value in enumerate(bits))
        value = gray
        while gray:
            gray >>= 1
            value ^= gray
        if not frames or frames[-1] != value:
            frames.append(value)
    return frames


def run(udid, directory):
    if not shutil.which("ffmpeg"):
        raise RuntimeError("ffmpeg is required to decode the simulator recording")
    report_ready = threading.Event()
    report = {}

    class Handler(BaseHTTPRequestHandler):
        def log_message(self, *args):
            pass

        def do_GET(self):
            if self.path != "/":
                self.send_error(404)
                return
            content = FIXTURE.read_bytes()
            self.send_response(200)
            self.send_header("Content-Type", "text/html; charset=utf-8")
            self.send_header("Content-Length", str(len(content)))
            self.end_headers()
            self.wfile.write(content)

        def do_POST(self):
            if self.path != "/result":
                self.send_error(404)
                return
            try:
                size = int(self.headers.get("Content-Length", 0))
                if not 0 < size < 4096:
                    raise ValueError("invalid result size")
                data = json.loads(self.rfile.read(size))
                if not isinstance(data, dict):
                    raise ValueError("invalid result")
            except (TypeError, ValueError):
                self.send_error(400)
                return
            report.update(data)
            self.send_response(204)
            self.end_headers()
            report_ready.set()

    simctl = ["xcrun", "simctl"]
    subprocess.run([*simctl, "get_app_container", udid, BUNDLE, "app"], check=True, timeout=15, stdout=subprocess.DEVNULL)
    subprocess.run([*simctl, "terminate", udid, BUNDLE], timeout=15, capture_output=True)
    video = directory / "presentation.mov"
    with ThreadingHTTPServer(("127.0.0.1", 0), Handler) as server, (directory / "record.log").open("w") as log:
        server.daemon_threads = True
        threading.Thread(target=server.serve_forever, daemon=True).start()
        command = [*simctl, "io", udid, "recordVideo", "--codec=h264", "--force", str(video)]
        recorder = subprocess.Popen(command, stdout=log, stderr=subprocess.STDOUT)
        try:
            env = {**os.environ, "SIMCTL_CHILD_LADYBIRD_INTERACTION_START_URL": f"http://127.0.0.1:{server.server_port}/",
                   "SIMCTL_CHILD_LADYBIRD_INTERACTION_TEST": "0"}
            subprocess.run([*simctl, "launch", udid, BUNDLE], env=env, check=True, timeout=30)
            if not report_ready.wait(35):
                raise RuntimeError("Timed out waiting for the canvas callback count")
        finally:
            try:
                if recorder.poll() is None:
                    recorder.send_signal(signal.SIGINT)
                recorder.wait(timeout=15)
            finally:
                if recorder.poll() is None:
                    recorder.kill()
                    recorder.wait()
                server.shutdown()
    if "error" in report:
        raise ValueError(report["error"])
    frames = visible_frame_ids(video)
    callbacks = report["frames"]
    seconds = report["elapsedMs"] / 1000
    updates = max(len(frames) - 1, 0)
    if callbacks < 2 or seconds <= 0:
        raise ValueError("The animation did not run")
    # Allow recording at 30 Hz on a 120 Hz simulator and occasional skipped captures. Losing almost all
    # frames to stale compositing (the original regression) still fails even on a fast renderer.
    visible_hz = updates / seconds
    callback_hz = (callbacks - 1) / seconds
    passed = report["glError"] == 0 and visible_hz >= 4 and updates >= 0.20 * (callbacks - 1)
    return {**report, "visibleFrameIds": frames, "visibleUpdatesPerSecond": visible_hz,
            "callbacksPerSecond": callback_hz, "pass": passed}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("udid")
    parser.add_argument("results", type=Path)
    args = parser.parse_args()
    args.results.mkdir(parents=True, exist_ok=True)
    try:
        result = run(args.udid, args.results)
    except (OSError, RuntimeError, ValueError, KeyError, subprocess.SubprocessError) as error:
        result = {"error": str(error), "pass": False}
    (args.results / "result.json").write_text(json.dumps(result, indent=2) + "\n")
    print(json.dumps({key: value for key, value in result.items() if key != "visibleFrameIds"}))
    return 0 if result["pass"] else 1


if __name__ == "__main__":
    raise SystemExit(main())
