#!/usr/bin/env python3
"""Fix Mesa MR !46551 VPC cache size typos for a8xx_vpc_cache_lg and a8xx_vpc_cache_med.

Safe no-op if already merged upstream.
"""

import pathlib
import re
import sys


def main() -> int:
    if len(sys.argv) != 2:
        print(f"Usage: {sys.argv[0]} <mesa-src-dir>", file=sys.stderr)
        return 1

    target = pathlib.Path(sys.argv[1]).resolve() / "src" / "freedreno" / "common" / "freedreno_devices.py"
    if not target.exists():
        print("[skip] freedreno_devices.py not found")
        return 0

    text = target.read_text(encoding="utf-8")
    orig = text

    # Fix a8xx_vpc_cache_lg: 65 * 1024 -> 64 * 1024
    text, n_lg = re.subn(
        r"(a8xx_vpc_cache_lg\s*=\s*GPUProps\([^)]*?)\b65(\s*\*\s*1024)",
        r"\g<1>64\2",
        text,
        flags=re.DOTALL,
    )

    # Fix a8xx_vpc_cache_med: 48 * 102 -> 48 * 1024 (word boundary avoids touching 48 * 1024)
    text, n_med = re.subn(
        r"(a8xx_vpc_cache_med\s*=\s*GPUProps\([^)]*?48\s*\*\s*)102(?!\d)",
        r"\g<1>1024",
        text,
        flags=re.DOTALL,
    )

    if text != orig:
        target.write_text(text, encoding="utf-8")
        print(f"[ok] patched MR46551 VPC typos (lg={n_lg}, med={n_med})")
    else:
        print("[skip] MR46551 VPC typos already fixed upstream (no-op)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
