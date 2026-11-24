#!/usr/bin/env python3
"""Ad-hoc sign a jailbreak Ladybird app without modifying the source bundle."""

from __future__ import annotations

import argparse
import plistlib
import subprocess
import sys
from pathlib import Path
from typing import NoReturn


def fail(message: str) -> NoReturn:
    raise SystemExit(f"sign_app.py: {message}")


def run(*args: str, capture: bool = False) -> subprocess.CompletedProcess[str]:
    return subprocess.run(
        args,
        check=True,
        text=True,
        stdout=subprocess.PIPE if capture else None,
        stderr=subprocess.PIPE if capture else None,
    )


def require_file(path: Path, description: str) -> Path:
    if not path.is_file():
        fail(f"{description} does not exist: {path}")
    return path.resolve()


def check_bundle_symlinks(app: Path) -> None:
    root = app.resolve()
    for path in app.rglob("*"):
        if not path.is_symlink():
            continue
        try:
            path.resolve(strict=True).relative_to(root)
        except (FileNotFoundError, ValueError):
            fail(f"bundle contains a broken or escaping symlink: {path}")


def is_macho(path: Path) -> bool:
    if not path.is_file() or path.is_symlink():
        return False
    result = run("/usr/bin/file", "-b", str(path), capture=True)
    return "Mach-O" in result.stdout


def load_bundle_executable(app: Path) -> Path:
    info_path = require_file(app / "Info.plist", "Info.plist")
    try:
        with info_path.open("rb") as stream:
            executable_name = plistlib.load(stream)["CFBundleExecutable"]
    except (KeyError, plistlib.InvalidFileException) as error:
        fail(f"cannot read CFBundleExecutable from {info_path}: {error}")
    if not isinstance(executable_name, str) or Path(executable_name).name != executable_name:
        fail("CFBundleExecutable must be one filename")
    return require_file(app / executable_name, "main executable")


def validate_entitlements(path: Path, description: str) -> Path:
    path = require_file(path, description)
    try:
        with path.open("rb") as stream:
            value = plistlib.load(stream)
    except plistlib.InvalidFileException as error:
        fail(f"invalid {description}: {error}")
    if not isinstance(value, dict):
        fail(f"{description} must contain a plist dictionary")
    return path


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("app", type=Path, help="staged Ladybird.app to sign in place")
    script_dir = Path(__file__).resolve().parent
    parser.add_argument("--ldid", default="ldid", help="ldid executable (default: ldid on PATH)")
    parser.add_argument(
        "--main-entitlements",
        type=Path,
        default=script_dir / "main.entitlements.plist",
    )
    parser.add_argument(
        "--helper-entitlements",
        type=Path,
        default=script_dir / "helper.entitlements.plist",
    )
    parser.add_argument(
        "--jit-helper-entitlements",
        type=Path,
        default=script_dir / "jit-helper.entitlements.plist",
    )
    args = parser.parse_args()

    app = args.app.resolve()
    if not app.is_dir() or app.suffix != ".app":
        fail(f"not an app bundle: {app}")
    check_bundle_symlinks(app)
    main_executable = load_bundle_executable(app)
    main_entitlements = validate_entitlements(args.main_entitlements, "main entitlements")
    helper_entitlements = validate_entitlements(args.helper_entitlements, "helper entitlements")
    jit_helper_entitlements = validate_entitlements(args.jit_helper_entitlements, "JIT helper entitlements")

    binaries = sorted(path for path in app.rglob("*") if is_macho(path))
    if main_executable not in binaries:
        fail(f"CFBundleExecutable is not Mach-O: {main_executable}")

    # Sign nested code before the bundle's main executable. Only executables that
    # host JavaScript or Wasm get permission to create executable memory.
    jit_helpers = {"webcontent", "webworker", "wasmcompiler"}
    for binary in binaries:
        if binary == main_executable:
            continue
        entitlements = jit_helper_entitlements if binary.name.casefold() in jit_helpers else helper_entitlements
        run(args.ldid, f"-S{entitlements}", str(binary))
        print(f"signed helper: {binary.relative_to(app)}")

    run(args.ldid, f"-S{main_entitlements}", str(main_executable))
    print(f"signed app: {main_executable.relative_to(app)}")
    return 0


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except FileNotFoundError as error:
        fail(f"required tool not found: {error.filename}")
    except subprocess.CalledProcessError as error:
        fail(f"command failed ({error.returncode}): {' '.join(error.cmd)}")
