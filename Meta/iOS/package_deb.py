#!/usr/bin/env python3
"""Sign and package a built Ladybird.app for a rootful iOS jailbreak."""

from __future__ import annotations

import argparse
import os
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path
from typing import NoReturn


def fail(message: str) -> NoReturn:
    raise SystemExit(f"package_deb.py: {message}")


def run(*args: str, env: dict[str, str] | None = None) -> None:
    subprocess.run(args, check=True, env=env)


def directory_size_kib(path: Path) -> int:
    size = sum(entry.stat().st_size for entry in path.rglob("*") if entry.is_file() and not entry.is_symlink())
    return max(1, (size + 1023) // 1024)


def write_executable(path: Path, contents: str) -> None:
    path.write_text(contents, encoding="utf-8")
    path.chmod(0o755)


def normalize_mtimes(path: Path, timestamp: int) -> None:
    for entry in sorted(path.rglob("*"), reverse=True):
        if not entry.is_symlink():
            os.utime(entry, (timestamp, timestamp))
    os.utime(path, (timestamp, timestamp))


def release_from_version(version: str) -> tuple[int, int]:
    match = re.search(r"(?:^|[.~_-])ios(10|12)[._-]?(\d+)$", version)
    if not match:
        fail("version must end in an iOS 10 or 12 release number such as ~ios10.1")
    return int(match.group(1)), int(match.group(2))


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--app", type=Path, required=True, help="built Ladybird.app (never modified)")
    parser.add_argument("--output", type=Path, required=True, help="destination .deb")
    parser.add_argument("--version", required=True, help="Debian package version")
    parser.add_argument("--ldid", default="ldid")
    parser.add_argument("--maintainer", default="Ladybird iOS port")
    parser.add_argument("--description", default="Ladybird web browser for jailbroken iOS devices")
    parser.add_argument(
        "--source-date-epoch",
        type=int,
        default=os.environ.get("SOURCE_DATE_EPOCH"),
        help="timestamp for reproducible package metadata (or set SOURCE_DATE_EPOCH)",
    )
    parser.add_argument("--no-sign", action="store_true", help="development only: package without ldid")
    parser.add_argument("--fast", action="store_true", help="development only: use faster, lower-ratio package compression")
    args = parser.parse_args()

    app = args.app.resolve()
    output = args.output.resolve()
    if not app.is_dir() or app.suffix != ".app":
        fail(f"not an app bundle: {app}")
    if output.suffix != ".deb":
        fail("output must end in .deb")
    if output == app or app in output.parents:
        fail("output must be outside the source app")
    if not re.fullmatch(r"[0-9A-Za-z.+:~_-]+", args.version):
        fail("version contains characters unsafe for a Debian control file")
    ios_major, release_number = release_from_version(args.version)
    if args.source_date_epoch is None or args.source_date_epoch < 0:
        fail("--source-date-epoch or SOURCE_DATE_EPOCH is required and must be nonnegative")
    if any("\n" in value or "\r" in value for value in (args.maintainer, args.description)):
        fail("maintainer and description must each be one line")

    info_path = app / "Info.plist"
    try:
        with info_path.open("rb") as stream:
            info = plistlib.load(stream)
        bundle_identifier = info["CFBundleIdentifier"]
    except (OSError, KeyError, plistlib.InvalidFileException) as error:
        fail(f"cannot read CFBundleIdentifier from {info_path}: {error}")
    if not isinstance(bundle_identifier, str) or not re.fullmatch(r"[A-Za-z0-9.-]+", bundle_identifier):
        fail(f"invalid bundle identifier: {bundle_identifier!r}")

    script_dir = Path(__file__).resolve().parent
    output.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="ladybird-ios-package-") as temp_name:
        temp = Path(temp_name)
        package_root = temp / "root"
        staged_app = package_root / "Applications" / "Ladybird.app"
        staged_app.parent.mkdir(parents=True)
        shutil.copytree(app, staged_app, symlinks=True)

        # Make the port's package revision visible under the Home Screen icon
        # and in bundle metadata. The source app remains generic and reusable;
        # only the immutable package staging copy is branded for its release.
        staged_info_path = staged_app / "Info.plist"
        with staged_info_path.open("rb") as stream:
            staged_info = plistlib.load(stream)
        staged_info["CFBundleDisplayName"] = f"Ladybird r{release_number}"
        staged_info["CFBundleVersion"] = str(release_number)
        with staged_info_path.open("wb") as stream:
            plistlib.dump(staged_info, stream, fmt=plistlib.FMT_XML, sort_keys=False)

        if not args.no_sign:
            run(sys.executable, str(script_dir / "sign_app.py"), str(staged_app), "--ldid", args.ldid)
        validation = [sys.executable, str(script_dir / "validate_app.py"), str(staged_app), "--maximum-minimum-os", f"{ios_major}.0"]
        if not args.no_sign:
            validation.append("--require-signatures")
        run(*validation)

        debian = package_root / "DEBIAN"
        debian.mkdir()
        installed_size = directory_size_kib(staged_app)
        control = (
            f"Package: {bundle_identifier.lower()}\n"
            f"Name: Ladybird r{release_number}\n"
            f"Version: {args.version}\n"
            "Architecture: iphoneos-arm\n"
            f"Installed-Size: {installed_size}\n"
            f"Maintainer: {args.maintainer}\n"
            "Section: Applications\n"
            "Priority: optional\n"
            f"Depends: firmware (>= {ios_major}.0), firmware (<< {ios_major + 1}.0)\n"
            f"Description: {args.description}\n"
        )
        (debian / "control").write_text(control, encoding="utf-8")
        write_executable(
            debian / "preinst",
            "#!/bin/sh\nset -u\n"
            "# A renderer stuck in a page loop may not notice that its old UI\n"
            "# process disappeared. Never carry those helpers across upgrades.\n"
            "for process in LadybirdBrowser WebContent Compositor RequestServer Hub AudioServer ImageDecoder MediaServer SystemProbe VideoDecoderServer WebRTCClient; do\n"
            "    /usr/bin/killall -9 \"${process}\" 2>/dev/null || true\n"
            "done\n",
        )
        write_executable(
            debian / "postinst",
            "#!/bin/sh\nset -eu\n"
            f"rm -rf /var/mobile/Library/Caches/Snapshots/{bundle_identifier}\n"
            "if [ -x /usr/bin/uicache ]; then\n"
            "    /usr/bin/uicache -p /Applications/Ladybird.app\n"
            "fi\n",
        )
        write_executable(
            debian / "prerm",
            "#!/bin/sh\nset -eu\n"
            "if [ \"${1:-}\" = remove ] && [ -x /usr/bin/uicache ]; then\n"
            f"    /usr/bin/uicache -u {bundle_identifier}\n"
            "fi\n",
        )

        normalize_mtimes(package_root, args.source_date_epoch)

        temporary_output = temp / output.name
        package_env = os.environ.copy()
        package_env["SOURCE_DATE_EPOCH"] = str(args.source_date_epoch)
        compression_arguments = ["-Zxz"]
        if args.fast:
            compression_arguments.extend(["-z1", "--threads-max=8"])
        run(
            "dpkg-deb",
            "--root-owner-group",
            *compression_arguments,
            "--build",
            str(package_root),
            str(temporary_output),
            env=package_env,
        )
        os.replace(temporary_output, output)

    print(output)
    return 0


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except FileNotFoundError as error:
        fail(f"required tool not found: {error.filename}")
    except subprocess.CalledProcessError as error:
        fail(f"command failed ({error.returncode}): {' '.join(error.cmd)}")
