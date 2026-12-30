#!/usr/bin/env python3
"""Regenerate tests/parity/fixtures/manifest.json after intentional fixture edits."""

from __future__ import annotations

import hashlib
import json
import pathlib

PARITY_DIR = pathlib.Path(__file__).resolve().parent
FIXTURES_DIR = PARITY_DIR / "fixtures"
MANIFEST = FIXTURES_DIR / "manifest.json"


def build_manifest() -> dict:
    files = []
    for path in sorted(p for p in FIXTURES_DIR.rglob("*") if p.is_file()):
        if path == MANIFEST:
            continue
        data = path.read_bytes()
        files.append(
            {
                "path": path.relative_to(FIXTURES_DIR).as_posix(),
                "bytes": len(data),
                "sha256": hashlib.sha256(data).hexdigest(),
            }
        )
    return {
        "schemaVersion": 1,
        "sanitization": [
            "All fixture values are synthetic; no real credentials, tokens, account data or licensed charts are included.",
            "Emails use the reserved example.com domain.",
            "Fixtures are derived from the public upstream jdmtool repository test shapes with Apache-2.0 notices preserved in the repository root.",
        ],
        "files": files,
    }


if __name__ == "__main__":
    MANIFEST.write_text(json.dumps(build_manifest(), indent=2) + "\n", encoding="utf-8")
    print(f"Wrote {MANIFEST.relative_to(PARITY_DIR.parents[1])}")
