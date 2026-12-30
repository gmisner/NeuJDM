# Parity fixtures and reference oracle

Issue #15 test scaffolding. See [docs/TEST_STRATEGY.md](../../docs/TEST_STRATEGY.md)
for the full strategy, matrices, macOS CI evidence and independent review
expectations.

- `fixtures/`: sanitized synthetic fixtures plus `manifest.json` (sizes/SHA-256).
- `expected/reference_oracle.json`: deterministic output from the upstream Python
  reference for the fixtures; native Swift tests should compare against this.
- `generate_manifest.py` / `generate_oracle.py`: regenerate after intentional
  fixture or parity changes and review the diff.

Run from the repository root:

```sh
PYTHONPATH=src python3 -m pytest -q tests/parity
```

Tests are offline and use only fake sessions; no real credentials or media
writes are involved.
