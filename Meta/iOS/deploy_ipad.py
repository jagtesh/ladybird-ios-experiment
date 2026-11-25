#!/usr/bin/env python3
"""Build, install once, launch, and smoke-test a Ladybird release on a USB iOS 12 iPad."""
import argparse
import fcntl
import hashlib
import json
import os
from pathlib import Path
import re
import shlex
import socket
import subprocess
import sys
import tempfile
import time

from record_test_build import describe
from test_interaction import HELPERS

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
PACKAGE = "org.ladybird.ladybird"
BUNDLE = "org.ladybird.Ladybird"
BROWSER = "/Applications/Ladybird.app/LadybirdBrowser"
TRACE = "/tmp/ladybird-interaction.log"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--udid", required=True, help="USB identifier from idevice_id -l")
    parser.add_argument("--identity", required=True, type=Path, help="existing iPad root SSH identity")
    parser.add_argument("--release", required=True, type=int, help="new downstream release number")
    parser.add_argument("--build-dir", type=Path, default=ROOT / "Build/ios-release")
    args = parser.parse_args()
    if args.release < 1 or not re.fullmatch(r"[a-fA-F0-9-]{16,64}", args.udid):
        parser.error("expected a USB identifier and positive release")
    identity = args.identity.expanduser().resolve()
    if not identity.is_file():
        parser.error("SSH identity file is missing")
    build = args.build_dir.resolve()
    results = ROOT / "Build/ipad-tests"
    results.mkdir(parents=True, exist_ok=True)
    lock = (Path(tempfile.gettempdir()) / f"ladybird-install-{args.udid}.lock").open("a")
    try:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError:
        parser.exit(1, "Another deployment holds this iPad.\n")
    run = Path(tempfile.mkdtemp(prefix=f"r{args.release}-", dir=results))
    version = f"0.1.0~ios12.{args.release}"
    report = {"version": version, "udid": args.udid, "passed": False}
    print(f"Results: {run}", flush=True)
    log = (run / "deploy.log").open("w", buffering=1)
    tunnel = None

    def step(stage, command, seconds, capture=False, stdin=None):
        report["stage"] = stage
        print(stage, flush=True)
        print(stage, file=log)
        outcome = subprocess.run(command, cwd=ROOT, stdin=stdin, timeout=seconds,
                                 stdout=subprocess.PIPE if capture else log, stderr=log, text=True)
        if capture:
            print(outcome.stdout, file=log)
        outcome.check_returncode()
        return outcome.stdout.strip() if capture else None

    try:
        connected = step("identify USB devices", ["idevice_id", "-l"], 10, True).splitlines()
        if args.udid not in connected:
            raise ValueError("selected device is absent from USB")
        for key in ("ProductType", "ProductVersion"):
            report[key] = step(key, ["ideviceinfo", "-u", args.udid, "-k", key], 15, True)
        if not report["ProductType"].startswith("iPad") or not report["ProductVersion"].startswith("12."):
            raise ValueError("expected an iPad on iOS 12")
        with socket.socket() as sock:
            sock.bind(("127.0.0.1", 0))
            port = sock.getsockname()[1]
        tunnel = subprocess.Popen(["iproxy", "-s", "127.0.0.1", "-u", args.udid, f"{port}:22"],
                                  stdout=log, stderr=log)
        deadline = time.monotonic() + 5
        while True:
            if tunnel.poll() is not None:
                raise ValueError("could not start dedicated USB tunnel")
            try:
                with socket.create_connection(("127.0.0.1", port), timeout=1) as client:
                    if not client.recv(4).startswith(b"SSH-"):
                        raise ValueError("device SSH server did not respond")
                break
            except ConnectionRefusedError:
                if time.monotonic() >= deadline:
                    raise
                time.sleep(0.1)
        ssh = ["ssh", "-p", str(port), "-i", str(identity), "-o", "IdentitiesOnly=yes",
               "-o", "BatchMode=yes", "-o", "ConnectTimeout=6", "-o", "ServerAliveInterval=5",
               "-o", "ServerAliveCountMax=3", "-o", "StrictHostKeyChecking=accept-new",
               "-o", f"HostKeyAlias=ipad-{args.udid}", "-o", f"UserKnownHostsFile={results}/known_hosts",
               "root@127.0.0.1"]

        def remote(stage, script, seconds=20, capture=False, stdin=None):
            cmd = f"/usr/bin/timeout -k 5 {seconds} /bin/sh -ec {shlex.quote(script)}"
            return step(stage, [*ssh, cmd], seconds + 15, capture, stdin)

        prior = remote("check installed release",
                       f"command -v uiopen >&2; command -v sha256sum >&2; "
                       f"dpkg-query -W -f='${{Version}}' {PACKAGE} 2>/dev/null || true", capture=True)
        report["previous_version"] = prior
        if prior:
            remote("check release advances", f"dpkg --compare-versions {shlex.quote(prior)} lt {version}")
        parallel = os.getenv("CMAKE_BUILD_PARALLEL_LEVEL", "8")
        for label, targets in (("build helpers", HELPERS), ("build browser", ["ladybird"])):
            step(label, ["cmake", "--build", build, "--parallel", parallel, "--target", *targets], 7200)
        app = build / "bin/LadybirdBrowser.app"
        (run / "build.json").write_text(json.dumps(describe(build, app), indent=2) + "\n")
        archive = run / f"ladybird-r{args.release}.deb"
        epoch = subprocess.check_output(["git", "show", "-s", "--format=%ct", "HEAD"], cwd=ROOT, text=True).strip()
        step("sign, validate and package", [sys.executable, HERE / "package_deb.py", "--app", app,
             "--output", archive, "--version", version, "--source-date-epoch", epoch, "--fast"], 600)
        with archive.open("rb") as stream:
            digest = hashlib.sha256()
            for chunk in iter(lambda: stream.read(1024 * 1024), b""):
                digest.update(chunk)
        report["sha256"] = digest.hexdigest()
        stage = remote("create transfer directory", "mktemp -d /tmp/ladybird-install.XXXXXXXX", capture=True)
        if not re.fullmatch(r"/tmp/ladybird-install\.[A-Za-z0-9]+", stage):
            raise ValueError("unexpected transfer path")
        package = stage + "/release.deb"
        with archive.open("rb") as stream:
            remote("upload", f"cat > {package}", 180, stdin=stream)
        remote("verify transfer", f"echo '{digest.hexdigest()}  {package}' | sha256sum -c -")
        remote("install once", f"dpkg -i {package}", 180)
        installed = remote("verify installed version",
                           f"dpkg-query -W -f='${{Version}}' {PACKAGE}", capture=True)
        if installed != version:
            raise ValueError(f"expected {version}, found {installed}")
        remote("remove transfer copy", f"rm {package} && rmdir {stage}")
        # The app recreates the trace at launch. Moving the old trace aside
        # preserves it while preventing old frames from satisfying this run.
        remote("preserve previous trace", f"if test -f {TRACE}; then mv {TRACE} {TRACE}.before-r{args.release}; fi")
        remote("launch", f"uiopen --bundleid {BUNDLE}")
        remote("wait for new-tab render",
               f"until grep -q '^load finish about:newtab' {TRACE} 2>/dev/null && "
               f"grep -q '^frame accepted count=' {TRACE}; do sleep 1; done", 60)
        processes = remote("verify live processes", "ps -axo pid=,comm= | grep /Applications/Ladybird.app/", capture=True)
        owned = [line.strip() for line in processes.splitlines() if "/Applications/Ladybird.app/" in line]
        if not all(any(line.endswith(path) for line in owned) for path in (BROWSER, "/WebContent.app/WebContent")):
            raise ValueError("browser or renderer exited")
        report["processes"] = owned
        report["passed"] = True
        return 0
    except (ValueError, OSError, subprocess.SubprocessError) as error:
        report["error"] = str(error)
        print(f"{report['stage']} failed. See {log.name}", file=sys.stderr)
        return 1
    finally:
        if report.get("stage") in ("launch", "wait for new-tab render", "verify live processes"):
            saved_stage = report["stage"]
            try:
                trace = remote("collect startup trace", f"tail -120 {TRACE}", capture=True)
                (run / "input.log").write_text(trace + "\n")
            except (OSError, subprocess.SubprocessError) as error:
                report["trace_error"] = str(error)
            report["stage"] = saved_stage
        if tunnel is not None:
            tunnel.terminate()
            try:
                tunnel.wait(timeout=3)
            except subprocess.TimeoutExpired:
                tunnel.kill()
                tunnel.wait()
        (run / "result.json").write_text(json.dumps(report, indent=2) + "\n")
        log.close()


if __name__ == "__main__":
    sys.exit(main())
