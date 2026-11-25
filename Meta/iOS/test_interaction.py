#!/usr/bin/env python3
"""Build, install, and exercise Ladybird with native simulator input."""

import argparse
import json
import os
from pathlib import Path
import plistlib
import subprocess
import tempfile
import time

from test_installed_simulator import run_installed

HERE = Path(__file__).resolve().parent
REPO = HERE.parent.parent
HELPERS = ("AudioServer", "Compositor", "Hub", "ImageDecoder", "MediaServer",
           "RequestServer", "SystemProbe", "VideoDecoderServer", "WebContent", "WebRTCClient")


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
        info = plistlib.loads((bundle / "Info.plist").read_bytes())
        metadata.update(fingerprint=info["LadybirdSimulatorSourceFingerprint"],
                        sdk=output("xcrun", "vtool", "-show-build", app / "LadybirdBrowser"))
        result = run_installed(args.udid, run_dir, REPO / "Build/InteractionTests")
        metadata["seconds"]["test"] = result["elapsed_seconds"]
        metadata.update(result)
        (run_dir / "result.json").write_text(json.dumps(metadata, indent=2) + "\n")
        all_passed = all_passed and result["passed"]
    return 0 if all_passed else 1


if __name__ == "__main__":
    raise SystemExit(main())
