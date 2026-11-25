#!/usr/bin/env python3
"""Check one fresh engine trace captured while loading about:interaction."""

import argparse
import re
from pathlib import Path


def check(text):
    steps = (
        ("resolve module", r"resolved resource://ladybird/about-pages/interaction\.js"),
        ("open resource", r"open resource://ladybird/about-pages/interaction\.js"),
        ("read resource", r"read ([1-9]\d*)"),
        ("accept response", r"response status=2\d\d bytes=([1-9]\d*) mime=.+"),
        ("start compilation", r"compile-start"),
        ("finish compilation", r"compile-finish script=true"),
    )
    lines = iter(text.splitlines())
    size = None
    for step, pattern in steps:
        for line in lines:
            if "-error " in line:
                raise ValueError(f"{step}: {line}")
            match = re.fullmatch(pattern, line)
            if match:
                if step == "read resource":
                    size = match[1]
                if step == "accept response" and match[1] != size:
                    raise ValueError(f"response length differs from resource: {line}")
                break
        else:
            raise ValueError(f"missing stage: {step}")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("trace", type=Path)
    args = parser.parse_args()
    try:
        check(args.trace.read_text())
    except (ValueError, OSError) as error:
        parser.exit(1, f"module trace failed: {error}\n")
    print("Packaged module reached the compilation callback.")
