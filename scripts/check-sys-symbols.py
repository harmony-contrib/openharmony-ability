#!/usr/bin/env python3
"""Check that every `sys.symbol.*` referenced in ArkTS sources exists in the minimum
supported SDK (5.0.0(12), the compatibleSdkVersion floor declared in
demo/build-profile.json5).

`$r("sys.symbol.x")` is resolved at build time against the build SDK's sysResource
table; a symbol absent from that table fails the HAP build. The table is
per-SDK-version: a symbol present only in a newer build SDK breaks any app built
against the 5.0.0(12) floor. Every reference under native_ability/, plugins/ and
demo/entry/src must therefore be a subset of the 5.0.0(12) table, checked here
against the frozen baseline scripts/sys-symbols-api12.txt (regenerate with
gen-sys-symbols-baseline.py).

The scan covers every .ets file under those roots (skipping generated trees such as
`oh_modules/`, `build/`, `dist/` and `.preview/`), matching both
`case "sys.symbol.<name>"` whitelist labels and direct `$r("sys.symbol.<name>")`
or `$r('sys.symbol.<name>')` resource references. Any missing symbol is reported
with the file and line that reference it.

Matching is lexical: `sys.symbol.*` strings inside comments or documentation are
checked too. That is intentionally conservative — a stale name in a commented
example would fail CI just like live code — and keeps the scan independent of the
ArkTS grammar; quote the symbol in prose only when the comment survives review.

Usage:
    python3 scripts/check-sys-symbols.py
"""

import os
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
BASELINE = Path(__file__).resolve().parent / "sys-symbols-api12.txt"
SCAN_ROOTS = [ROOT / "native_ability", ROOT / "plugins", ROOT / "demo" / "entry" / "src"]

# Both quote styles are valid in ArkTS resource references (`$r('sys.symbol.x')`
# and `$r("sys.symbol.x")`), and both appear in `case` labels. The backreference
# keeps the closing quote equal to the opening one, so a mixed-quote string is
# not reported as a reference.
SYMBOL_RE = re.compile(r"""(["'])sys\.symbol\.(\w+)\1""")

# Generated / vendor trees are not authored sources.
SKIP_DIRS = {"oh_modules", "node_modules", "build", "dist", ".preview", ".hvigor", ".git"}


def iter_ets_files(scan_root):
    # os.walk with in-place dirnames pruning: generated trees are never entered
    # (rglob would first traverse them and filter afterwards).
    for dirpath, dirnames, filenames in os.walk(scan_root):
        dirnames[:] = sorted(name for name in dirnames if name not in SKIP_DIRS)
        for name in sorted(filenames):
            if not name.endswith(".ets"):
                continue
            path = Path(dirpath) / name
            yield path, path.relative_to(ROOT)


def main():
    if not BASELINE.is_file():
        print(f"ERROR: baseline table {BASELINE} is missing", file=sys.stderr)
        return 1
    baseline = set(BASELINE.read_text(encoding="utf-8").split())
    if not baseline:
        print(f"ERROR: baseline table {BASELINE} is empty", file=sys.stderr)
        return 1
    missing_roots = [root for root in SCAN_ROOTS if not root.is_dir()]
    if missing_roots:
        # A renamed/moved source tree must fail instead of scanning nothing and
        # reporting a vacuous pass.
        for root in missing_roots:
            print(f"ERROR: scan root {root} does not exist", file=sys.stderr)
        return 1
    symbols = set()
    references = {}
    files = 0
    for scan_root in SCAN_ROOTS:
        for path, relative in iter_ets_files(scan_root):
            files += 1
            for line_number, line in enumerate(
                path.read_text(encoding="utf-8").splitlines(), start=1
            ):
                for _quote, symbol in SYMBOL_RE.findall(line):
                    symbols.add(symbol)
                    references.setdefault(symbol, []).append(
                        (relative, line_number)
                    )
    if files == 0:
        print("ERROR: scanned 0 .ets files; refusing a vacuous pass", file=sys.stderr)
        return 1
    missing = sorted(symbols - baseline)
    print(f"baseline symbols (min SDK 5.0.0/12): {len(baseline)}")
    print(f"scanned .ets files:                  {files}")
    print(f"referenced sys.symbol names:         {len(symbols)}")
    if missing:
        print(f"ERROR: {len(missing)} symbol(s) missing from min SDK 5.0.0(12):")
        for symbol in missing:
            for relative, line_number in references[symbol]:
                print(f"  {relative.as_posix()}:{line_number}: sys.symbol.{symbol}")
        print("Fix: pick an equivalent symbol that exists in 5.0.0(12), or drop the case")
        print("(falls through to `default` -> null).")
        return 1
    print("OK: all references are a subset of min SDK 5.0.0(12) sysResource table.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
