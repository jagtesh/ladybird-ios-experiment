#!/usr/bin/env python3
"""Run one command with a wall-clock timeout and a bounded kill grace period."""

from __future__ import annotations

import argparse
import os
import signal
import subprocess
import sys


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("timeout", type=float, help="seconds before SIGTERM")
    parser.add_argument("--kill-after", type=float, default=5.0, help="SIGKILL grace period")
    parser.add_argument("command", nargs=argparse.REMAINDER)
    args = parser.parse_args()
    if args.command[:1] == ["--"]:
        args.command = args.command[1:]
    if args.timeout <= 0 or args.kill_after < 0 or not args.command:
        parser.error("timeout must be positive and a command is required")

    process = subprocess.Popen(args.command, start_new_session=True)
    try:
        return process.wait(timeout=args.timeout)
    except subprocess.TimeoutExpired:
        os.killpg(process.pid, signal.SIGTERM)
        try:
            process.wait(timeout=args.kill_after)
        except subprocess.TimeoutExpired:
            os.killpg(process.pid, signal.SIGKILL)
            process.wait()
        print(f"timed out after {args.timeout:g}s: {' '.join(args.command)}", file=sys.stderr)
        return 124


if __name__ == "__main__":
    raise SystemExit(main())
