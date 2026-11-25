#!/usr/bin/env python3
"""Create a normally provisioned development IPA for an iOS 12 iPad, with optional USB installation."""

import argparse
from datetime import datetime, timezone
from hashlib import sha1
import os
from pathlib import Path
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile

HERE = Path(__file__).resolve().parent


def profile_entitlements(profile, udid, identity, bundle_id):
    expires = profile["ExpirationDate"].replace(tzinfo=timezone.utc)
    if expires <= datetime.now(timezone.utc):
        raise ValueError("provisioning profile has expired")
    if udid.casefold() not in {device.casefold() for device in profile.get("ProvisionedDevices", [])}:
        raise ValueError("provisioning profile does not cover the target iPad")
    if identity not in {sha1(cert).hexdigest().upper() for cert in profile["DeveloperCertificates"]}:
        raise ValueError("signing certificate is not authorized by the provisioning profile")
    allowed = profile["Entitlements"]
    if "iOS" not in profile.get("Platform", []) or allowed.get("get-task-allow") is not True:
        raise ValueError("expected an iOS development provisioning profile")
    app_id_pattern = allowed["application-identifier"]
    app_id = app_id_pattern.split(".", 1)[0] + "." + bundle_id
    if app_id != app_id_pattern and not (app_id_pattern.endswith(".*") and app_id.startswith(app_id_pattern[:-1])):
        raise ValueError("provisioning profile does not cover the requested bundle identifier")
    return {
        "application-identifier": app_id,
        "com.apple.developer.team-identifier": allowed["com.apple.developer.team-identifier"],
        "get-task-allow": True,
    }


def brand_app(info, bundle_id, release):
    info["CFBundleIdentifier"] = bundle_id
    if release is None:
        info["CFBundleDisplayName"] = "Ladybird Dev"
    else:
        info["CFBundleDisplayName"] = f"Ladybird r{release}"
        info["CFBundleVersion"] = str(release)


def package(app, profile_path, udid, identity, bundle_id, output, release):
    profile = plistlib.loads(subprocess.check_output(
        ["/usr/bin/security", "cms", "-D", "-i", profile_path], timeout=30
    ))
    entitlements = profile_entitlements(profile, udid, identity, bundle_id)
    identities = subprocess.check_output(
        ["/usr/bin/security", "find-identity", "-v", "-p", "codesigning"], text=True, timeout=30
    )
    if not re.search(rf"^\s*\d+\) {identity} ", identities, re.MULTILINE):
        raise ValueError("no usable private key for the signing certificate")
    subprocess.run([str(HERE / "validate_app.py"), app], check=True, timeout=600)

    with tempfile.TemporaryDirectory(prefix=".ladybird-sideload-", dir=output.parent) as temp:
        temp = Path(temp)
        payload = temp / "Payload"
        staged = payload / app.name
        shutil.copytree(app, staged, symlinks=True)
        info_path = staged / "Info.plist"
        info = plistlib.loads(info_path.read_bytes())
        brand_app(info, bundle_id, release)
        info_path.write_bytes(plistlib.dumps(info))
        shutil.copyfile(profile_path, staged / "embedded.mobileprovision")
        entitlement_path = temp / "entitlements.plist"
        entitlement_path.write_bytes(plistlib.dumps(entitlements))

        def sign(path, extra=()):
            subprocess.run(
                ["/usr/bin/codesign", "--force", "--sign", identity, "--timestamp=none", *extra, path],
                check=True, timeout=120
            )

        # Sign from the inside out with the same team. No jailbreak or JIT entitlements.
        for embedded_code in sorted(staged.glob("Frameworks/*.dylib")) + sorted(staged.glob("*.app")):
            sign(embedded_code)
        sign(staged, ("--entitlements", entitlement_path))
        subprocess.run(["/usr/bin/codesign", "--verify", "--strict", "--deep", staged], check=True, timeout=120)

        archive = temp / output.name
        subprocess.run(
            ["/usr/bin/zip", "-q", "-r", "-y", archive, payload.name], cwd=temp, check=True, timeout=180
        )
        # Do not silently replace an earlier IPA.
        os.link(archive, output)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--app", type=Path, required=True, help="built arm64 LadybirdBrowser.app")
    parser.add_argument("--profile", type=Path, required=True, help="iOS development .mobileprovision")
    parser.add_argument("--udid", required=True, help="target iPad UDID listed by the profile")
    parser.add_argument("--identity", required=True, help="40-digit signing certificate SHA-1")
    parser.add_argument("--bundle-id", default="org.ladybird.Ladybird.Dev")
    parser.add_argument("--release", type=int, help="positive release number shown on the Home Screen")
    parser.add_argument("--output", type=Path, required=True, help="new destination .ipa")
    parser.add_argument("--install", action="store_true", help="install once over USB using the ordinary installation service")
    args = parser.parse_args()
    if args.release is not None and args.release < 1:
        parser.error("--release must be positive")
    if not re.fullmatch(r"[a-fA-F0-9]{40}", args.identity):
        parser.error("--identity must be the certificate SHA-1 from security find-identity")
    if (not re.fullmatch(r"[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)+", args.bundle_id)
            or args.bundle_id.casefold() == "org.ladybird.ladybird"):
        parser.error("use a separate development bundle ID, not the jailbreak bundle ID")
    app = args.app.resolve()
    output = args.output.resolve()
    if output.suffix != ".ipa" or app in output.parents or output.exists():
        parser.error("--output must be a new .ipa outside the source app")
    if not app.is_dir() or app.suffix != ".app":
        parser.error("--app must be an existing .app bundle")
    try:
        package(app, args.profile.resolve(), args.udid, args.identity.upper(), args.bundle_id, output, args.release)
    except (KeyError, ValueError, OSError, subprocess.SubprocessError) as error:
        parser.exit(1, f"{parser.prog}: {error}\n")
    print(output, flush=True)
    if args.install:
        result = subprocess.run([
            sys.executable, HERE / "run_with_timeout.py", "180", "--",
            "ideviceinstaller", "-u", args.udid, "install", output,
        ])
        return result.returncode
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
