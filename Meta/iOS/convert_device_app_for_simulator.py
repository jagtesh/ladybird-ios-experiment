#!/usr/bin/env python3
"""Convert an arm64 iOS device bundle into an arm64 Simulator bundle.

Apple Silicon uses the same instruction set for device and Simulator builds.
The kernel and dyld still distinguish the two with Mach-O platform metadata.
This tool makes a cheap APFS clone of a development build, changes that
metadata, removes device signing artifacts, and ad-hoc signs the result.

The approach is based on SimRun's device-build conversion (MIT licensed):
https://github.com/unixzii/SimRun/blob/main/src/host/simrund/apps/devicebuild.m
"""

from __future__ import annotations

import argparse
import hashlib
import os
from pathlib import Path
import plistlib
import re
import shutil
import stat
import subprocess
import sys
import tempfile


MACHO_MAGICS = {
    b"\xcf\xfa\xed\xfe",  # MH_MAGIC_64, little endian
    b"\xca\xfe\xba\xbe",  # FAT_MAGIC, big endian
    b"\xca\xfe\xba\xbf",  # FAT_MAGIC_64, big endian
}
BUNDLE_SUFFIXES = {".app", ".appex", ".framework", ".xpc"}


class ConversionError(RuntimeError):
    pass


def run(*arguments: str, capture_output: bool = False) -> subprocess.CompletedProcess[str]:
    return subprocess.run(
        arguments,
        check=True,
        text=True,
        stdout=subprocess.PIPE if capture_output else None,
        stderr=subprocess.PIPE if capture_output else None,
    )


def is_macho(path: Path) -> bool:
    if not path.is_file() or path.is_symlink():
        return False
    try:
        with path.open("rb") as file:
            return file.read(4) in MACHO_MAGICS
    except OSError:
        return False


def bundle_fingerprint(bundle: Path, simulator_sdk: str) -> str:
    """Identify the exact input bundle and converter (even after an in-place rebuild)."""
    if not (bundle / "Info.plist").is_file():
        raise ConversionError(f"missing app Info.plist: {bundle}")
    digest = hashlib.sha256()
    digest.update(hashlib.sha256(Path(__file__).read_bytes()).digest())
    digest.update(simulator_sdk.encode() + b"\0")
    for path in sorted(bundle.rglob("*")):
        mode = path.lstat().st_mode
        digest.update(os.fsencode(path.relative_to(bundle)) + b"\0")
        digest.update(mode.to_bytes(4, "big"))
        if stat.S_ISREG(mode):
            file_digest = hashlib.sha256()
            with path.open("rb") as stream:
                for chunk in iter(lambda: stream.read(1024 * 1024), b""):
                    file_digest.update(chunk)
            digest.update(file_digest.digest())
        elif stat.S_ISLNK(mode):
            digest.update(os.fsencode(os.readlink(path)) + b"\0")
        elif not stat.S_ISDIR(mode):
            raise ConversionError(f"unsupported bundle entry: {path}")
    return digest.hexdigest()


def convert_info_plist(path: Path, simulator_sdk: str, root_bundle_id: str, fingerprint: str) -> None:
    try:
        with path.open("rb") as file:
            info = plistlib.load(file)
    except (OSError, plistlib.InvalidFileException):
        return

    if not isinstance(info, dict):
        return

    info["CFBundleSupportedPlatforms"] = ["iPhoneSimulator"]
    info["DTPlatformName"] = "iphonesimulator"
    if info.get("CFBundleIdentifier") == root_bundle_id:
        info["LadybirdSimulatorSourceFingerprint"] = fingerprint
        info["UIApplicationSceneManifest"] = {
            "UIApplicationSupportsMultipleScenes": False,
            "UISceneConfigurations": {"UIWindowSceneSessionRoleApplication": [{
                "UISceneConfigurationName": "Browser",
                "UISceneDelegateClassName": "LadybirdSimulatorSceneDelegate",
            }]},
        }
    info["DTSDKName"] = f"iphonesimulator{simulator_sdk}"
    # Ladybird's device package treats helper .apps as executable containers,
    # so their generated plists do not need identities. CoreSimulator's
    # installer does validate nested bundles and otherwise copies their
    # executables as ordinary non-executable resources.
    executable = info.get("CFBundleExecutable")
    if path.parent.suffix == ".app":
        if isinstance(executable, str) and executable and not info.get("CFBundleIdentifier"):
            suffix = re.sub(r"[^a-z0-9.-]", "-", executable.lower())
            info["CFBundleIdentifier"] = f"{root_bundle_id}.helper.{suffix}"
            info["CFBundleName"] = executable
    with path.open("wb") as file:
        plistlib.dump(info, file, fmt=plistlib.FMT_BINARY, sort_keys=False)


def device_build_version(path: Path) -> tuple[str, str] | None:
    result = run("xcrun", "vtool", "-show-build", str(path), capture_output=True)
    output = result.stdout
    is_ios_build_version = re.search(r"^\s*platform IOS\s*$", output, re.MULTILINE)
    is_legacy_ios_version = re.search(
        r"^\s*cmd LC_VERSION_MIN_IPHONEOS\s*$", output, re.MULTILINE
    )
    if not is_ios_build_version and not is_legacy_ios_version:
        return None
    minos = re.search(r"^\s*minos\s+(\S+)\s*$", output, re.MULTILINE)
    if minos is None and is_legacy_ios_version:
        minos = re.search(r"^\s*version\s+(\S+)\s*$", output, re.MULTILINE)
    sdk = re.search(r"^\s*sdk\s+(\S+)\s*$", output, re.MULTILINE)
    if not minos or not sdk:
        raise ConversionError(f"cannot read iOS build version from {path}")
    return minos.group(1), sdk.group(1)


def convert_macho(path: Path) -> bool:
    build_version = device_build_version(path)
    if build_version is None:
        return False
    minos, sdk = build_version
    original_mode = stat.S_IMODE(path.stat().st_mode)
    with tempfile.NamedTemporaryFile(dir=path.parent, delete=False) as temporary:
        output = Path(temporary.name)
    try:
        run(
            "xcrun",
            "vtool",
            "-set-build-version",
            "iossim",
            minos,
            sdk,
            "-replace",
            "-output",
            str(output),
            str(path),
        )
        output.chmod(original_mode)
        os.replace(output, path)
    finally:
        output.unlink(missing_ok=True)
    return True


def executable_for_bundle(bundle: Path) -> Path | None:
    info_path = bundle / "Info.plist"
    if not info_path.exists():
        return None
    try:
        with info_path.open("rb") as file:
            executable = plistlib.load(file).get("CFBundleExecutable")
    except (AttributeError, OSError, plistlib.InvalidFileException):
        return None
    return bundle / executable if isinstance(executable, str) else None


def sign(path: Path) -> None:
    run("codesign", "--force", "--sign", "-", "--timestamp=none", str(path))


def clone_bundle(source: Path, destination: Path) -> None:
    if destination.exists():
        raise ConversionError(f"destination already exists: {destination}")
    destination.parent.mkdir(parents=True, exist_ok=True)
    # -c asks APFS for copy-on-write clones, keeping the 500+ MB Ladybird
    # bundle cheap while still allowing every Mach-O to be modified.
    run("cp", "-cR", str(source), str(destination))


def convert(source: Path, destination: Path) -> tuple[int, int]:
    if not source.is_dir() or source.suffix != ".app":
        raise ConversionError(f"not an app bundle: {source}")
    if source.resolve() == destination.resolve():
        raise ConversionError("destination must differ from the device app")

    try:
        with (source / "Info.plist").open("rb") as file:
            root_bundle_id = plistlib.load(file)["CFBundleIdentifier"]
    except (KeyError, OSError, plistlib.InvalidFileException) as error:
        raise ConversionError(f"cannot read the app bundle identifier: {error}") from error
    if not isinstance(root_bundle_id, str) or not root_bundle_id:
        raise ConversionError("the app has no bundle identifier")

    clone_bundle(source, destination)
    simulator_sdk = run(
        "xcrun", "--sdk", "iphonesimulator", "--show-sdk-version", capture_output=True
    ).stdout.strip()
    fingerprint = bundle_fingerprint(destination, simulator_sdk)
    shutil.rmtree(destination / "Watch", ignore_errors=True)
    bundles = [destination]
    machos: list[Path] = []
    converted = 0
    for path in destination.rglob("*"):
        if path.name == "_CodeSignature" and path.is_dir():
            shutil.rmtree(path)
            continue
        if path.name == "embedded.mobileprovision" and path.is_file():
            path.unlink()
            continue
        if path.is_dir() and path.suffix in BUNDLE_SUFFIXES:
            bundles.append(path)
            continue
        if path.name == "Info.plist" and path.is_file():
            convert_info_plist(path, simulator_sdk, root_bundle_id, fingerprint)
            continue
        if is_macho(path):
            machos.append(path)
            if convert_macho(path):
                converted += 1

    bundle_executables = {
        executable for bundle in bundles if (executable := executable_for_bundle(bundle)) is not None
    }
    for macho in machos:
        if macho not in bundle_executables:
            sign(macho)
    for bundle in sorted(bundles, key=lambda path: len(path.parts), reverse=True):
        sign(bundle)
    return converted, len(machos)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("device_app", type=Path)
    parser.add_argument("simulator_app", type=Path, nargs="?")
    parser.add_argument("--fingerprint", action="store_true", help="print the simulator conversion cache key")
    arguments = parser.parse_args()
    try:
        if arguments.fingerprint:
            if arguments.simulator_app:
                parser.error("--fingerprint takes only the input app")
            sdk = run("xcrun", "--sdk", "iphonesimulator", "--show-sdk-version", capture_output=True)
            print(bundle_fingerprint(arguments.device_app, sdk.stdout.strip()))
            return 0
        if arguments.simulator_app is None:
            parser.error("conversion requires a destination")
        converted, inspected = convert(arguments.device_app, arguments.simulator_app)
    except (ConversionError, subprocess.CalledProcessError) as error:
        print(f"conversion failed: {error}", file=sys.stderr)
        return 1
    print(f"converted {converted} of {inspected} Mach-O files: {arguments.simulator_app}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
