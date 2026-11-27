#!/usr/bin/env python3
"""Patch Flutter-ohos OhosAssetTarget to emit OS.ohos instead of OS.linux."""

from pathlib import Path
import sys


def main() -> None:
    flutter_root = Path(sys.argv[1])
    targets = flutter_root / "packages/flutter_tools/lib/src/isolated/native_assets/targets.dart"
    text = targets.read_text(encoding="utf-8")
    old = (
        "        // TODO(ohos): Revert to OS.ohos once hosted package:code_assets\n"
        "        // recognizes OHOS.\n"
        "        targetOS: OS.linux,"
    )
    new = (
        "        // Patched for OHOS native hooks (code_assets recognizes OS.ohos).\n"
        "        targetOS: OS.ohos,"
    )
    if new in text:
        print("OhosAssetTarget already patched.")
        return
    if old not in text:
        raise SystemExit(f"Expected OhosAssetTarget shim not found in {targets}")
    targets.write_text(text.replace(old, new, 1), encoding="utf-8")
    stamp = flutter_root / "bin/cache/flutter_tools.stamp"
    if stamp.exists():
        stamp.unlink()
    print("Patched OhosAssetTarget targetOS -> OS.ohos")


if __name__ == "__main__":
    main()
