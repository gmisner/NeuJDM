# NeuJDM architecture

Status: owner-approved direction; implementation and avionics compatibility pending.

## Scope
Native macOS utility for entitled Jeppesen database discovery and automatic downloads, initially targeting Citation Latitude G5000. Preserve upstream Python source and Apache-2.0 notices as reference. Garmin-direct subscriptions are not assumed supported. G5000 is not listed as supported upstream; no operational transfer until independently validated.

## Design
Swift 6, SwiftUI, shared Swift package, URLSession, Codable JSON, Keychain, OSLog, ServiceManagement/launchd, Disk Arbitration, UserNotifications. Target macOS 14+ (proposed), Apple Silicon first, Intel where practical. No SQLite, server, Docker or bundled Python in final target. Use Python as development parity oracle. GUI and background agent share core and coordinate writes using cross-process locks and atomic replacement. Account UUID namespaces credentials, sessions, metadata, downloads and history. No credentials in JSON/logs. Handle authentication failures independently.

## Policy
Account-level policies: automatic, manual only, excluded. Unknown services require review. Stable service identity across cycles; ambiguity fails closed. Excluded services blocked at download and transfer boundaries, including cached files and bulk actions. IFR/VFR sectional chart services excluded for owner's account once identified; do not assume all electronic approach charts are excluded. Bundles with mixed policy blocked for review. No per-aircraft overrides in MVP. Explicit account selection for transfer.

## Scheduler
AIRAC-aware based on provider release/effective metadata, not fixed cycle arithmetic. Catch up after sleep/login, bounded retries, deduplicate jobs, isolate failures, notify on verified completion. No automatic media writing. Retention configurable, preserve active/in-use downloads, never delete media automatically.

## Integrity and release gates
Stage downloads, verify provider size/checksum when available, atomic publish, distinguish downloaded from installed. G5000 research must establish supported database types, media and entitlement requirements; compare against official JDM and validate on representative non-operational media and approved hardware with independent review. Fail closed on unknown media, account, policy, integrity or compatibility. Explicit transfer preview and confirmation; verify readback and report failures. Official JDM remains operational fallback. Do not bypass entitlement or licensing controls.

## Milestones
M1: native core, account/auth, discovery and parity fixtures.
M2: download, policies, scheduler and GUI.
M3: gated G5000 research, media and transfer validation.
M4: signed/notarized app, release tests and documentation.
