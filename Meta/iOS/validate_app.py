#!/usr/bin/env python3
"""Validate that a Ladybird app can load on an arm64 iOS 12 device."""

from __future__ import annotations

import argparse
import io
import plistlib
import re
import subprocess
from pathlib import Path
from typing import NoReturn


FORBIDDEN_LINKS = (
    "/AppKit.framework/",
    "/Carbon.framework/",
    "/WebKit.framework/",
    "/Sparkle.framework/",
    "/QtCore.framework/",
    "/QtGui.framework/",
    "/QtWidgets.framework/",
)

LSE_MNEMONIC_PATTERN = (
    r"[[:space:]](cas|casp|swp|ldadd|ldclr|ldeor|ldset|ldsmax|ldsmin|ldumax|ldumin)"
    r"(a|al|l)?(b|h)?[[:space:]]"
)


def fail(message: str) -> NoReturn:
    raise SystemExit(f"validate_app.py: {message}")


def run(*args: str) -> str:
    result = subprocess.run(args, check=True, text=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    return result.stdout


def version_tuple(version: str) -> tuple[int, ...]:
    if not re.fullmatch(r"[0-9]+(?:\.[0-9]+){0,2}", version):
        fail(f"invalid version: {version}")
    return tuple(int(component) for component in version.split("."))


def is_macho(path: Path) -> bool:
    return path.is_file() and not path.is_symlink() and "Mach-O" in run("/usr/bin/file", "-b", str(path))


def validate_no_lse_instructions(binary: Path, app: Path) -> None:
    if binary.relative_to(app).parts[0] == "Frameworks":
        return
    objdump = subprocess.Popen(
        ["xcrun", "llvm-objdump", "--arch=arm64", "--disassemble", str(binary)],
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
    )
    assert objdump.stdout is not None
    search = subprocess.run(
        ["/usr/bin/grep", "-E", LSE_MNEMONIC_PATTERN],
        stdin=objdump.stdout,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
    )
    objdump.stdout.close()
    if search.returncode != 1:
        if search.returncode != 0:
            objdump.terminate()
            objdump.wait()
            fail(f"could not scan {binary.relative_to(app)} for LSE instructions: {search.stderr.strip()}")
    if objdump.wait() != 0:
        detail = objdump.stderr.read().decode(errors="replace").strip() if objdump.stderr else ""
        fail(f"could not disassemble {binary.relative_to(app)}: {detail}")
    if search.returncode == 0:
        matches = search.stdout.splitlines()
        addresses = [line.split(":", maxsplit=1)[0].strip() for line in matches]
        symbols = run("atos", "-arch", "arm64", "-o", str(binary), *addresses).splitlines()
        if len(symbols) != len(matches):
            fail(f"could not symbolize every LSE match in {binary.relative_to(app)}")
        for line, symbol in zip(matches, symbols):
            # Some hand-written assembly keeps lookup tables in __text. LLVM
            # disassembles those arbitrary bytes, but atos leaves them as raw
            # addresses rather than mapping them to an executable symbol.
            if not symbol.startswith("0x"):
                fail(f"{binary.relative_to(app)}: contains A7-incompatible LSE instruction in {symbol}: {line.strip()}")


def validate_symlinks(app: Path) -> None:
    root = app.resolve()
    for path in app.rglob("*"):
        if path.is_symlink():
            try:
                path.resolve(strict=True).relative_to(root)
            except (FileNotFoundError, ValueError):
                fail(f"bundle contains a broken or escaping symlink: {path}")


def deployment_targets(binary: Path) -> list[tuple[str, str]]:
    lines = run("otool", "-l", str(binary)).splitlines()
    targets: list[tuple[str, str]] = []
    for index, line in enumerate(lines):
        stripped = line.strip()
        if stripped == "cmd LC_BUILD_VERSION":
            platform = ""
            minimum = ""
            for detail in lines[index + 1 : index + 12]:
                detail = detail.strip()
                if detail.startswith("Load command"):
                    break
                if detail.startswith("platform "):
                    platform = detail.split(maxsplit=1)[1]
                elif detail.startswith("minos "):
                    minimum = detail.split(maxsplit=1)[1]
            if platform and minimum:
                targets.append((platform, minimum))
        elif stripped == "cmd LC_VERSION_MIN_IPHONEOS":
            for detail in lines[index + 1 : index + 8]:
                detail = detail.strip()
                if detail.startswith("version "):
                    targets.append(("IOS", detail.split(maxsplit=1)[1]))
                    break
    return targets


def runtime_search_paths(binary: Path) -> list[str]:
    lines = run("otool", "-l", str(binary)).splitlines()
    paths: list[str] = []
    for index, line in enumerate(lines):
        if line.strip() != "cmd LC_RPATH":
            continue
        for detail in lines[index + 1 : index + 6]:
            detail = detail.strip()
            if detail.startswith("path "):
                paths.append(detail.split(maxsplit=2)[1])
                break
    return paths


def validate_binary(binary: Path, app: Path, maximum_minimum_os: tuple[int, ...], require_signature: bool, ldid: str) -> None:
    relative = binary.relative_to(app)
    validate_no_lse_instructions(binary, app)
    architectures = set(run("lipo", "-archs", str(binary)).split())
    if architectures != {"arm64"}:
        fail(f"{relative}: expected only arm64, found {sorted(architectures)}")

    targets = deployment_targets(binary)
    if not targets:
        fail(f"{relative}: has no iOS deployment load command")
    for platform, minimum in targets:
        if platform.upper() not in {"IOS", "2"}:
            fail(f"{relative}: targets {platform}, not iOS")
        if version_tuple(minimum) > maximum_minimum_os:
            fail(f"{relative}: minimum iOS {minimum} exceeds the allowed target")

    linked_libraries = run("otool", "-L", str(binary))
    for forbidden in FORBIDDEN_LINKS:
        if forbidden.casefold() in linked_libraries.casefold():
            fail(f"{relative}: links forbidden desktop dependency {forbidden}")

    for line in linked_libraries.splitlines()[1:]:
        dependency = line.strip().split(maxsplit=1)[0]
        if not dependency.startswith("@rpath/"):
            continue
        bundled_dependency = app / "Frameworks" / dependency.removeprefix("@rpath/")
        if not bundled_dependency.is_file():
            fail(f"{relative}: unresolved bundled dependency {dependency}")

    if relative.parts[0] != "Frameworks" and "@rpath/libswift" in linked_libraries:
        local_frameworks = "@executable_path/Frameworks" if len(relative.parts) == 1 else "@executable_path/../Frameworks"
        search_paths = runtime_search_paths(binary)
        try:
            system_index = search_paths.index("/usr/lib/swift")
            local_index = search_paths.index(local_frameworks)
        except ValueError:
            fail(f"{relative}: Swift dependency lacks system and local runtime search paths")
        if system_index > local_index:
            fail(f"{relative}: embedded Swift runtime precedes the iOS shared-cache runtime")

    if require_signature:
        # Apple's codesign verifier does not recognize the ad-hoc signatures
        # used by rootful jailbreak loaders. ldid -e fails on an unsigned
        # Mach-O and extracts the signed entitlement blob when one is present.
        entitlements = run(ldid, "-e", str(binary)).encode()
        try:
            value = plistlib.load(io.BytesIO(entitlements))
        except plistlib.InvalidFileException as error:
            fail(f"{relative}: ldid signature has invalid entitlements: {error}")
        if not isinstance(value, dict) or not value.get("platform-application"):
            fail(f"{relative}: ldid signature lacks platform-application entitlement")


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("app", type=Path)
    parser.add_argument("--maximum-minimum-os", default="12.0")
    parser.add_argument("--require-signatures", action="store_true")
    parser.add_argument("--ldid", default="ldid")
    args = parser.parse_args()

    app = args.app.resolve()
    if not app.is_dir() or app.suffix != ".app":
        fail(f"not an app bundle: {app}")
    validate_symlinks(app)

    info_path = app / "Info.plist"
    try:
        with info_path.open("rb") as stream:
            info = plistlib.load(stream)
    except (OSError, plistlib.InvalidFileException) as error:
        fail(f"cannot read {info_path}: {error}")

    for key in ("CFBundleIdentifier", "CFBundleExecutable", "MinimumOSVersion"):
        if not isinstance(info.get(key), str) or not info[key]:
            fail(f"Info.plist has no valid {key}")
    if Path(info["CFBundleExecutable"]).name != info["CFBundleExecutable"]:
        fail("CFBundleExecutable must be one filename")
    maximum_minimum_os = version_tuple(args.maximum_minimum_os)
    if version_tuple(info["MinimumOSVersion"]) > maximum_minimum_os:
        fail(f"Info.plist minimum iOS {info['MinimumOSVersion']} exceeds {args.maximum_minimum_os}")

    main_executable = app / info["CFBundleExecutable"]
    binaries = sorted(path for path in app.rglob("*") if is_macho(path))
    if main_executable not in binaries:
        fail(f"main executable is absent or is not Mach-O: {main_executable}")
    for binary in binaries:
        validate_binary(binary, app, maximum_minimum_os, args.require_signatures, args.ldid)

    print(f"validated {len(binaries)} arm64 iOS Mach-O files in {app}")
    return 0


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except FileNotFoundError as error:
        fail(f"required tool not found: {error.filename}")
    except subprocess.CalledProcessError as error:
        detail = error.stderr.strip() if error.stderr else ""
        fail(f"command failed ({error.returncode}): {' '.join(error.cmd)}{': ' + detail if detail else ''}")
