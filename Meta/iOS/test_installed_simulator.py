#!/usr/bin/env python3
"""Run native UI and engine checks against Ladybird already installed in a simulator."""

import argparse
import contextlib
import http.server
import json
import os
from pathlib import Path
import plistlib
import shutil
import subprocess
import sys
import threading
import time

HERE = Path(__file__).resolve().parent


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


def legacy_test_cases(bundle):
    """Read the per-method verdicts recorded by Xcode 14, including failures."""
    def read(*args):
        return json.loads(output("xcrun", "xcresulttool", "get", "--format", "json",
                                 "--path", str(bundle), *args))

    def cases(node):
        if isinstance(node, list):
            for child in node:
                yield from cases(child)
        elif isinstance(node, dict):
            if "testStatus" in node:
                yield node["identifier"]["_value"], node["testStatus"]["_value"]
            else:
                for child in node.values():
                    yield from cases(child)

    results = {}
    for action in read()["actions"]["_values"]:
        reference = action["actionResult"].get("testsRef")
        if reference:
            results.update(cases(read("--id", reference["id"]["_value"])))
    return results


def collect_crashes(udid, bundle, run_dir, since):
    # Monterey writes simulator crashes to the VM user's DiagnosticReports.
    # Restrict copies to this run and this specific installed app or its helpers.
    names = {bundle.stem, *(helper.stem for helper in bundle.glob("*.app"))}
    reports = Path.home() / "Library/Logs/DiagnosticReports"
    for report in reports.glob("*"):
        if report.suffix not in (".crash", ".ips") or not any(
                report.name.startswith((name + "-", name + "_")) for name in names):
            continue
        try:
            if report.stat().st_mtime < since:
                continue
            with report.open("rb") as stream:
                header = stream.read(131072).lower()
            if udid.lower().encode() in header and bundle.name.lower().encode() in header:
                destination = run_dir / "crashes"
                destination.mkdir(exist_ok=True)
                shutil.copyfile(report, destination / report.name)
        except OSError as error:
            print(f"Could not collect {report.name}: {error}", file=sys.stderr)


def run_installed(udid, run_dir, derived_data, *, legacy=False, timeout=180):
    sim = ["xcrun", "simctl"]
    metadata = {"udid": udid, "passed": False}
    bundle = None
    wall_start = time.time()
    started = time.monotonic()
    try:
        bundle = Path(output(*sim, "get_app_container", udid, "org.ladybird.Ladybird", "app"))
        data = Path(output(*sim, "get_app_container", udid, "org.ladybird.Ladybird", "data"))
        info = plistlib.loads((bundle / "Info.plist").read_bytes())
        metadata.update(bundle_version=info["CFBundleVersion"],
                        runtime=output(*sim, "getenv", udid, "SIMULATOR_RUNTIME_VERSION"),
                        xcode=output("xcodebuild", "-version"))
        logs = {data / "tmp/ladybird-module-trace.log": run_dir / "module.log",
                data / "tmp/ladybird-interaction.log": run_dir / "input.log"}
        for path in logs:
            path.unlink(missing_ok=True)
        with redirect_url() as url:
            command = ["xcodebuild", "-project", HERE / "InteractionTests/InteractionTests.xcodeproj",
                       "-scheme", "InteractionTests", "-destination", f"platform=iOS Simulator,id={udid}",
                       "-derivedDataPath", derived_data, "-parallel-testing-enabled", "NO",
                       "-resultBundlePath", run_dir / "Interaction.xcresult"]
            if legacy:
                command[:1] = ["arch", "-x86_64", output("xcrun", "-f", "xcodebuild")]
                command += ["ARCHS=x86_64", "ONLY_ACTIVE_ARCH=NO", "IPHONEOS_DEPLOYMENT_TARGET=12.0"]
            else:
                command += ["IPHONEOS_DEPLOYMENT_TARGET=" + metadata["runtime"]]
            command += ["test"]
            command = [sys.executable, HERE / "run_with_timeout.py", str(timeout), "--", *command]
            env = {**os.environ, "TEST_RUNNER_LADYBIRD_REDIRECT_URL": url}
            with (run_dir / "xcodebuild.log").open("w") as log:
                result = subprocess.run(command, stdout=log, stderr=subprocess.STDOUT, env=env)
            metadata["xcodebuild_exit"] = result.returncode
        for path, dest in logs.items():
            if path.is_file():
                shutil.copyfile(path, dest)
        engine = subprocess.run([sys.executable, HERE / "check_module_trace.py", run_dir / "module.log"],
                                capture_output=True, text=True)
        metadata["module_trace"] = (engine.stdout + engine.stderr).strip()
        passed = result.returncode == engine.returncode == 0
        if legacy and (run_dir / "Interaction.xcresult").exists():
            tests = legacy_test_cases(run_dir / "Interaction.xcresult")
            metadata["tests"] = tests
            passed = passed and bool(tests) and all(status == "Success" for status in tests.values())
        metadata["passed"] = passed
    except (OSError, KeyError, subprocess.SubprocessError) as error:
        metadata["error"] = str(error)
    finally:
        if bundle is not None:
            collect_crashes(udid, bundle, run_dir, wall_start)
        if not metadata["passed"]:
            with contextlib.suppress(OSError, subprocess.TimeoutExpired):
                subprocess.run([*sim, "io", udid, "screenshot", run_dir / "failure.png"], timeout=15)
        metadata["elapsed_seconds"] = round(time.monotonic() - started, 3)
    return metadata


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("udid")
    parser.add_argument("results", type=Path)
    parser.add_argument("--derived-data", type=Path, default=Path.home() / "Library/Caches/Ladybird/InteractionTests")
    parser.add_argument("--timeout", type=int, default=300)
    args = parser.parse_args()
    args.results.mkdir(parents=True, exist_ok=True)
    if any(args.results.iterdir()):
        parser.error("choose an empty result directory for this run")
    result = run_installed(args.udid, args.results.resolve(), args.derived_data.resolve(),
                           legacy=True, timeout=args.timeout)
    (args.results / "result.json").write_text(json.dumps(result, indent=2) + "\n")
    print(json.dumps(result), flush=True)
    return 0 if result["passed"] else 1


if __name__ == "__main__":
    raise SystemExit(main())
