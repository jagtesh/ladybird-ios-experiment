#!/usr/bin/env python3
"""Build, install, and exercise Ladybird with native simulator input."""

import argparse
import contextlib
import http.server
import json
import os
from pathlib import Path
import plistlib
import shutil
import subprocess
import tempfile
import threading
import time

HERE = Path(__file__).resolve().parent
REPO = HERE.parent.parent
HELPERS = ("AudioServer", "Compositor", "Hub", "ImageDecoder", "MediaServer",
           "RequestServer", "SystemProbe", "VideoDecoderServer", "WebContent", "WebRTCClient")


class RedirectFixture(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        if self.path == "/start":
            self.send_response(302)
            self.send_header("Location", "/end")
            self.end_headers()
        elif self.path == "/end":
            self.send_response(200)
            self.send_header("Content-Type", "text/html; charset=utf-8")
            self.end_headers()
            self.wfile.write(b"<!doctype html><title>Ladybird redirect arrived</title>Arrived")
        else:
            self.send_error(404)

    def log_message(self, format, *args):
        pass


@contextlib.contextmanager
def redirect_url():
    with http.server.HTTPServer(("127.0.0.1", 0), RedirectFixture) as server:
        thread = threading.Thread(target=server.serve_forever, daemon=True)
        thread.start()
        try:
            yield f"http://127.0.0.1:{server.server_port}/start"
        finally:
            server.shutdown()
            thread.join()


def output(*args):
    return subprocess.check_output(args, text=True).strip()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("udid", help="local iPad simulator identifier")
    parser.add_argument("--build-dir", type=Path, default=REPO / "Build/ios-release")
    parser.add_argument("--runs", type=int, default=1, help="independent incremental runs")
    args = parser.parse_args()
    if args.runs < 1:
        parser.error("--runs must be positive")
    build = args.build_dir.resolve()
    app = build / "bin/LadybirdBrowser.app"
    sim = ["xcrun", "simctl"]
    results = build / "interaction-results"
    results.mkdir(exist_ok=True)
    all_passed = True
    for index in range(args.runs):
        run_dir = Path(tempfile.mkdtemp(prefix="run-", dir=results))
        print(f"Run {index + 1}/{args.runs} — {run_dir}", flush=True)
        metadata = {"commit": output("git", "-C", REPO, "rev-parse", "HEAD"), "udid": args.udid,
                    "tracked_changes": output("git", "-C", REPO, "status", "--short", "--untracked-files=no"),
                    "seconds": {}}
        def run(stage, command, *, env=None, check=True):
            started = time.monotonic()
            try:
                return subprocess.run(command, check=check, env=env)
            finally:
                metadata["seconds"][stage] = round(time.monotonic() - started, 3)
                (run_dir / "result.json").write_text(json.dumps(metadata, indent=2) + "\n")
                print(f"{stage} {metadata['seconds'][stage]:.3f}s", flush=True)

        parallel = os.getenv("CMAKE_BUILD_PARALLEL_LEVEL", "8")
        run("helpers_build", ["cmake", "--build", build, "--target", *HELPERS, "--parallel", parallel])
        run("browser_build", ["cmake", "--build", build, "--target", "ladybird", "--parallel", parallel])
        (run_dir / "build.json").write_text(output("python3", HERE / "record_test_build.py", build) + "\n")
        run("install", [HERE / "run_simulator.sh", args.udid, app],
            env={**os.environ, "LADYBIRD_SIM_INSTALL_ONLY": "1"})
        bundle = Path(output(*sim, "get_app_container", args.udid, "org.ladybird.Ladybird", "app"))
        data = Path(output(*sim, "get_app_container", args.udid, "org.ladybird.Ladybird", "data"))
        info = plistlib.loads((bundle / "Info.plist").read_bytes())
        metadata.update(bundle_version=info["CFBundleVersion"],
                        fingerprint=info["LadybirdSimulatorSourceFingerprint"],
                        sdk=output("xcrun", "vtool", "-show-build", app / "LadybirdBrowser"),
                        runtime=output(*sim, "getenv", args.udid, "SIMULATOR_RUNTIME_VERSION"))
        trace = data / "tmp/ladybird-module-trace.log"
        trace.unlink(missing_ok=True)
        ui_trace = data / "tmp/ladybird-interaction.log"
        ui_trace.unlink(missing_ok=True)
        with redirect_url() as url:
            command = ["xcodebuild", "-project", HERE / "InteractionTests/InteractionTests.xcodeproj",
                       "-scheme", "InteractionTests", "-destination", f"platform=iOS Simulator,id={args.udid}",
                       "-derivedDataPath", REPO / "Build/InteractionTests", "-parallel-testing-enabled", "NO",
                       "-resultBundlePath", run_dir / "Interaction.xcresult", "test"]
            result = run("test", ["python3", HERE / "run_with_timeout.py", "180", "--", *command],
                         env={**os.environ, "TEST_RUNNER_LADYBIRD_REDIRECT_URL": url}, check=False)
        captured = run_dir / "module.log"
        if trace.exists():
            shutil.copyfile(trace, captured)
        if ui_trace.exists():
            shutil.copyfile(ui_trace, run_dir / "input.log")
        engine = subprocess.run(["python3", HERE / "check_module_trace.py", captured])
        passed = result.returncode == engine.returncode == 0
        metadata["passed"] = passed
        (run_dir / "result.json").write_text(json.dumps(metadata, indent=2) + "\n")
        if not passed:
            all_passed = False
            subprocess.run([*sim, "io", args.udid, "screenshot", run_dir / "failure.png"])
    return 0 if all_passed else 1


if __name__ == "__main__":
    raise SystemExit(main())
