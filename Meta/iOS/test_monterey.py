#!/usr/bin/env python3
"""Build on the host and run Ladybird's native interaction test in a Tart VM."""
import argparse
import fcntl
import hashlib
import ipaddress
import json
import os
from pathlib import Path
import plistlib
import re
import shlex
import subprocess
import socket
import sys
import tempfile
import time
import uuid

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
RUNTIME = "com.apple.CoreSimulator.SimRuntime.iOS-12-4"
APP_ID = "org.ladybird.Ladybird"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--vm", default="ladybird-monterey")
    parser.add_argument("--user", default="admin")
    parser.add_argument("--udid", help="choose a specific iOS 12.4 simulator")
    parser.add_argument("--app", type=Path, help="deploy an already built x86_64 simulator app")
    args = parser.parse_args()
    if not all(re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9_.-]*", val) for val in (args.user, args.vm)):
        parser.error("invalid VM or user name")
    results = ROOT / "Build/monterey-tests"
    results.mkdir(parents=True, exist_ok=True)
    lock = (results / (args.vm + ".lock")).open("a")
    try:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError:
        parser.exit(1, "Another run in this checkout is using the VM.\n")
    run = Path(tempfile.mkdtemp(prefix=time.strftime("%Y%m%d-%H%M%S-"), dir=results))
    print(f"Results: {run}", flush=True)
    metadata = {"vm": args.vm, "commit": subprocess.check_output(
        ["git", "-C", ROOT, "rev-parse", "HEAD"], text=True).strip(), "passed": False, "seconds": {}}
    checkout = hashlib.sha256(f"{socket.gethostname()}:{ROOT}".encode()).hexdigest()[:16]
    cache = f".ladybird-test/{checkout}"
    remote_dir = f"{cache}/runs/{run.name}"
    log = (run / "host.log").open("w", buffering=1)

    def call(stage, command, timeout, *, capture=False, env=None):
        metadata["stage"] = stage
        print(stage, flush=True)
        print(stage, file=log)
        started = time.monotonic()
        try:
            result = subprocess.run(command, cwd=ROOT, timeout=timeout, text=True, env=env,
                                    stdout=subprocess.PIPE if capture else log, stderr=log)
            result.check_returncode()
        finally:
            metadata["seconds"][stage] = round(time.monotonic() - started, 2)
        return result.stdout.strip() if capture else None

    metadata["stage"] = "select app"
    try:
        app = args.app
        if app is None:
            call("build", [HERE / "build_simulator_x64.sh"], 21600)
            app = ROOT / "Build/ios-simulator-x64/browser/bin/LadybirdBrowser.app"
        app = app.resolve()
        metadata["stage"] = "inspect bundle"
        info = plistlib.loads((app / "Info.plist").read_bytes())
        if info["CFBundleIdentifier"] != APP_ID:
            raise ValueError("expected the Ladybird browser app")
        binary = app / info["CFBundleExecutable"]
        call("check architecture", ["lipo", "-verify_arch", "x86_64", binary], 15)
        platform = call("check simulator platform", ["xcrun", "vtool", "-arch", "x86_64", "-show-build", binary],
                        15, capture=True)
        metadata["mach_o_build"] = platform
        if not re.search(r"^\s*(platform IOSSIMULATOR|cmd LC_VERSION_MIN_IPHONEOS)\s*$", platform, re.M):
            raise ValueError("expected an iOS Simulator executable")
        with binary.open("rb") as stream:
            digest = hashlib.sha256()
            for block in iter(lambda: stream.read(1024 * 1024), b""):
                digest.update(block)
        metadata["executable_sha256"] = digest.hexdigest()
        metadata["bundle_version"] = info["CFBundleVersion"]

        inventory = json.loads(call("locate VM", ["tart", "list", "--source", "local", "--format", "json"],
                                    20, capture=True))
        vm = next((item for item in inventory if item["Name"] == args.vm), None)
        if not vm:
            raise ValueError(f"Tart VM {args.vm} is missing")
        starting = not vm["Running"]
        if starting:
            subprocess.Popen(["tart", "run", args.vm], stdout=log, stderr=log, start_new_session=True)
        ip = ipaddress.ip_address(call("resolve VM", ["tart", "ip", args.vm, "--wait", "60"], 75, capture=True))
        target = f"{args.user}@{ip}"
        ssh = ["ssh", "-o", "ConnectTimeout=8", "-o", "ServerAliveInterval=15", "-o", "ServerAliveCountMax=3",
               "-o", "StrictHostKeyChecking=accept-new", "-o", f"HostKeyAlias={args.vm}",
               "-o", f"UserKnownHostsFile={results / 'known_hosts'}"]
        with tempfile.TemporaryDirectory() as scratch:
            env = os.environ.copy()
            if env.get("LADYBIRD_VM_PASSWORD"):
                ask = Path(scratch) / "askpass"
                ask.write_text('#!/bin/sh\nprintf "%s\\n" "$LADYBIRD_VM_PASSWORD"\n')
                ask.chmod(0o700)
                env.update(SSH_ASKPASS=str(ask), SSH_ASKPASS_REQUIRE="force", DISPLAY="local")
                ssh += ["-o", "PubkeyAuthentication=no", "-o", "NumberOfPasswordPrompts=1"]
            else:
                ssh += ["-o", "BatchMode=yes"]

            def guest(stage, command, timeout=60, capture=False):
                return call(stage, [*ssh, target, command], timeout, capture=capture, env=env)

            def sync(stage, source, dest, *, mirror=False):
                call(stage, ["rsync", "-a", *(["--delete"] if mirror else []), "-e", shlex.join(ssh), source, dest], 900, env=env)

            if starting:
                deadline = time.monotonic() + 90
                while True:
                    try:
                        guest("wait for guest SSH", "true", 15)
                        break
                    except subprocess.SubprocessError:
                        if time.monotonic() >= deadline:
                            raise
                        time.sleep(2)

            # After a guest restart, the Intel runtime can appear unavailable until
            # CoreSimulator is first queried from an x86_64 process under Rosetta.
            simctl = 'arch -x86_64 "$(xcrun -f simctl)"'
            guest("refresh Intel simulator runtimes", f"{simctl} list runtimes")
            devices = json.loads(guest("select simulator", f"{simctl} list devices --json", capture=True))
            candidates = [d for d in devices["devices"].get(RUNTIME, []) if d.get("isAvailable") and
                          (d["udid"] == args.udid if args.udid else d["name"] == "Ladybird iPad 12.4")]
            if len(candidates) != 1:
                raise ValueError("expected one available iOS 12.4 iPad; select it with --udid")
            sim = str(uuid.UUID(candidates[0]["udid"])).upper()
            metadata["udid"] = candidates[0]["udid"]
            guest("boot simulator", f"{simctl} bootstatus {sim} -b", 240)
            guest("prepare guest", f"mkdir -p {cache}/tests {remote_dir}/results")
            try:
                sync("upload app", str(app) + "/", f"{target}:{cache}/LadybirdBrowser.app/", mirror=True)
                sync("upload tests", str(HERE) + "/", f"{target}:{cache}/tests/", mirror=True)
                guest("install", f"{simctl} install {sim} {cache}/LadybirdBrowser.app", 240)
                # CoreSimulator 12.4 copies nested helper executables as ordinary resources.
                guest("restore installed helper modes",
                      f'app=$({simctl} get_app_container {sim} {APP_ID} app) || exit 1; '
                      'for helper in "$app"/*.app; do name=$(basename "$helper" .app); '
                      'chmod u+x "$helper/$name" || exit 1; done')
                guest("launch", f'{simctl} launch --terminate-running-process '
                      f'--stderr="$HOME/{remote_dir}/startup.log" {sim} {APP_ID}', 60)
                guest("test", f"python3 {cache}/tests/test_installed_simulator.py {sim} "
                      f"{remote_dir}/results --derived-data {cache}/DerivedData", 600)
                metadata["passed"] = True
            finally:
                failed_stage = metadata["stage"]
                guest("collect launch log", f'if test -f {remote_dir}/startup.log; then '
                      f'mv {remote_dir}/startup.log {remote_dir}/results/; fi')
                sync("retrieve guest results", f"{target}:{remote_dir}/results/", str(run) + "/")
                guest("remove transferred files", f"rm -rf {remote_dir}")
                metadata["stage"] = failed_stage
        return 0
    except (OSError, KeyError, ValueError, subprocess.SubprocessError) as exc:
        metadata.update(passed=False, error=str(exc))
        print(f"{metadata['stage']}: {exc}. See {run / 'host.log'}", file=sys.stderr)
        return 1
    finally:
        (run / "host-result.json").write_text(json.dumps(metadata, indent=2) + "\n")
        log.close()


if __name__ == "__main__":
    sys.exit(main())
