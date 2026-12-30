# Native macOS scaffold

This repository keeps the upstream Python `jdmtool` source and Apache-2.0
license as the reference implementation and parity oracle. The native targets
are a minimal Swift 6 scaffold for the architecture in
[docs/ARCHITECTURE.md](docs/ARCHITECTURE.md).

## Targets

- `NeuJDMCore` — shared Swift package library (macOS 14+).
- `NeuJDMApp` — SwiftUI application target.
- `NeuJDMBackgroundAgent` — background-agent executable target.

The app and agent do not bundle Python, access credentials, perform network
requests, or write media. The core library has Keychain and login code that
neither calls yet; see [docs/protocol/AUTH.md](docs/protocol/AUTH.md).

## Build and test on macOS

```sh
swift build --build-tests
swift test
```

The background agent supports `--check` and `--version` for deterministic
smoke checks:

```sh
swift run NeuJDMBackgroundAgent --check
```

GitHub Actions runs the same build and test commands on `macos-15` in
`.github/workflows/macos.yml`, and checks that neither native executable links
against Python or bundles Python source.
