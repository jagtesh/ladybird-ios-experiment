#!/usr/bin/env python3
"""Describe the device build used by a simulator or hardware comparison."""

import argparse
import hashlib
import json
import plistlib
import re
import shlex
import subprocess
from pathlib import Path


def digest(path):
    sha = hashlib.sha256()
    with path.open("rb") as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b""):
            sha.update(block)
    return sha.hexdigest()


def describe(build, app):
    with (app / "Info.plist").open("rb") as stream:
        info = plistlib.load(stream)
    commands = json.loads((build / "compile_commands.json").read_text())
    roots = set()
    for row in commands:
        if not row["file"].endswith(("/UI/iOS/AppDelegate.mm", "/Services/WebContent/main.cpp")):
            continue
        args = row.get("arguments") or shlex.split(row["command"])
        roots.add(args[args.index("-isysroot") + 1])
    if not roots:
        raise ValueError("no iOS compile sysroot found")
    header = (build / "Libraries/LibWebView/BuildInformation.h").read_text()
    revision = re.search(r'LADYBIRD_COMMIT = "([^"]+)"', header)
    artifacts = [app / info["CFBundleExecutable"], *app.glob("Frameworks/*.dylib")]
    for bundle in app.glob("*.app"):
        with (bundle / "Info.plist").open("rb") as stream:
            artifacts.append(bundle / plistlib.load(stream)["CFBundleExecutable"])
    artifacts.extend((app / "ladybird/about-pages").glob("interaction.*"))
    return {
        "checkout_head": subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=Path(__file__).resolve().parents[2], text=True).strip(),
        "generated_build_revision": revision[1] if revision else None,
        "bundle_version": info["CFBundleVersion"],
        "deployment_target": info["MinimumOSVersion"],
        "compile_sysroots": sorted(roots),
        "source_bundle_sha256": {str(path.relative_to(app)): digest(path) for path in sorted(artifacts)},
    }


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("build_dir", type=Path)
    parser.add_argument("--app", type=Path, help="Staged device bundle, including package release branding")
    args = parser.parse_args()
    print(json.dumps(describe(args.build_dir, args.app or args.build_dir / "bin/LadybirdBrowser.app"), indent=2))
