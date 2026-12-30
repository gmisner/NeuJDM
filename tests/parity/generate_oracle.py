#!/usr/bin/env python3
"""Regenerate tests/parity/expected/reference_oracle.json from sanitized fixtures.

Usage (from repository root, with test dependencies installed):
    PYTHONPATH=src python3 tests/parity/generate_oracle.py
"""

from __future__ import annotations

import pathlib
import sys

PARITY_DIR = pathlib.Path(__file__).resolve().parent
REPO_ROOT = PARITY_DIR.parents[1]
sys.path.insert(0, str(REPO_ROOT / "src"))
sys.path.insert(0, str(PARITY_DIR))

from oracle_support import write_oracle  # noqa: E402

if __name__ == "__main__":
    target = PARITY_DIR / "expected" / "reference_oracle.json"
    write_oracle(target)
    print(f"Wrote {target.relative_to(REPO_ROOT)}")
