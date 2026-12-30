# Issue #13 research: macOS SD card detection, identity, and safe validation

Status: research only. No implementation, no media-write path, and no operational
validation. Implementation is gated on the contract in "Contract for issue #14"
and on G5000 media findings from issue #12.

## Question

How should NeuJDM discover removable data media on macOS, establish a stable
identity for a selected volume, reject ambiguous media, and prove those rules
without operational navigation data or real flight media?

## What the upstream tool actually does (reference only)

Upstream `jdmtool` does **not** detect SD cards through Disk Arbitration,
`/Volumes`, or filesystem UUIDs. It discovers vendor-specific USB programming
devices by USB VID/PID, optionally stages firmware, and then talks to the card
through vendor bulk endpoints:

- `src/jdmtool/data_card/detect.py`: matches Skybound `(0x0E39, 0x1250)`,
  uninitialized Garmin programmers (`0x091E/0x0500`, `0x091E/0x0300`,
  `0x04B4/0x8613`), and initialized Garmin `(0x091E, 0x1300)`.
- `src/jdmtool/data_card/garmin.py` and `skybound.py`: identify a card from the
  programmer/chip response and raw block reads, not from a mounted filesystem.
- `udev/50-garmin.rules` and `udev/50-skybound.rules`: Linux-only device
  permissions; no macOS equivalent exists in the repository.

Consequence: a macOS asset-volume representation is not automatically equivalent
to the device the upstream programmer writes. Issue #12 must establish whether
the G5000 path is a mounted mass-storage volume, a vendor card programmer, or
both. The detector must not assume a mounted filesystem is writable or even
present for a Garmin/Skybound programmer.

## Current macOS API facts

Sources consulted with the repository-mandated Context7 CLI:

- Context7 library `/websites/developer_apple_diskarbitration` (Apple Developer
  Documentation mirror for Disk Arbitration; 329 snippets, High reputation).
- Context7 library `/apple-oss-distributions/diskarbitration` (Apple open-source
  `diskarbitrationd` implementation).

Relevant Apple documentation:

- `DADiskCopyDescription(_:)` returns the current disk description; inside a
  registered callback the description is current as of that event:
  <https://developer.apple.com/documentation/diskarbitration/dadiskcopydescription(_:)>
- `DADiskCopyWholeDisk(_:)` returns the whole-disk object:
  <https://developer.apple.com/documentation/diskarbitration/dadisk-h>
- Disk description keys (`kDADiskDescriptionVolumeUUIDKey`,
  `kDADiskDescriptionMediaUUIDKey`, `kDADiskDescriptionMediaBSDNameKey`,
  `kDADiskDescriptionVolumePathKey`, `kDADiskDescriptionDevicePathKey`,
  `kDADiskDescriptionMediaWholeKey`):
  <https://developer.apple.com/documentation/diskarbitration/diskarbitration-constants>
  and <https://developer.apple.com/documentation/diskarbitration/kdadiskdescriptionmediauuidkey>
- Appearance callback `DARegisterDiskAppearedCallback(_:_:_:_:)`:
  <https://developer.apple.com/documentation/diskarbitration/daregisterdiskappearedcallback(_:_:_:_:)>
- Mount/unmount approval callbacks `DARegisterDiskMountApprovalCallback` and
  `DARegisterDiskUnmountApprovalCallback`:
  <https://developer.apple.com/documentation/diskarbitration/daregisterdiskmountapprovalcallback(_:_:_:_:)>
  and
  <https://developer.apple.com/documentation/diskarbitration/diskarbitration-h>

Implementation facts from Apple's open-source daemon:

- `kDADiskDescriptionMediaUUIDKey` is populated from the IOKit
  `kIOMediaUUIDKey` property when present (`DADiskCreateFromIOMedia` in
  `diskarbitrationd/DADisk.c`); it is updated on media property changes
  (`diskarbitrationd/DAServer.c`). The property is optional, so a valid disk may
  have no MediaUUID.
- `kDADiskDescriptionVolumeUUIDKey` is a filesystem/volume UUID, not a
  hardware serial. It is distinct from the media UUID and may be absent or
  change across reformat/resize operations.
- Eject/unmount requests are blocked while approval callbacks are outstanding;
  eject is only supported for whole, ejectable media (`diskarbitrationd/DARequest.c`).
  Approval callbacks are a policy hook, not a transfer lock or integrity check.
- Disk Arbitration reports block devices and their descriptions; it does not
  identify an aviation card's Garmin/Skybound chip type or validate JDM content.

## Stable volume identity

No single field is sufficient as a durable identity.

| Field | Meaning | Stability / risk |
| --- | --- | --- |
| `kDADiskDescriptionMediaUUIDKey` | Media/hardware UUID from IOKit, when present | Best hardware-level anchor, but optional; cheap cards may omit it; cloned/restored cards may duplicate it; card reader vs card identity can differ |
| `kDADiskDescriptionVolumeUUIDKey` | Filesystem volume UUID | Changes on reformat/restore; absent on unmounted/unrecognized filesystems; not unique enough alone |
| BSD name (`diskN` / `diskN sM`) | Kernel device name | Reassigned across boots/replugs; never persist as identity |
| Mount path (`/Volumes/...`) | User-visible path | Label collisions, renaming, auto-mount, Unicode/case normalization, stale after eject; never identity or a safe transfer authority |
| Whole-disk + partition topology, media size, block size, ejectable/removable flags, device path | Structural attributes | Useful corroboration; device path can change on port/reader swap and can be shared by a card reader whose card was exchanged |
| Vendor/product/serial from IOKit | Reader identity | Identifies the reader, not necessarily the card inside it |

Recommended identity model for NeuJDM: capture an immutable record containing the
whole-disk and volume/partition MediaUUID when present, VolumeUUID when present,
BSD name, whole-disk flag, ejectable/removable flags, media size/block size,
device path, and any reader serial. Require a consistent match on all captured
fields at authorization and immediately before any future transfer. If a field
needed for uniqueness is missing, duplicated among candidates, or changes
between enumeration and use, the candidate is **ambiguous → fail closed**.
Re-enumeration must never silently re-associate a previously selected volume by
BSD name, label, mount path, or size alone.

Because the upstream programmer path may expose no Disk Arbitration volume UUID,
issue #14 must accept identity from the validated device/programmer discovery
path too, and must not fabricate a filesystem identity for it.

## Failure modes to reject (fail closed)

1. **No MediaUUID / no VolumeUUID**: valid descriptions exist without these
   keys; do not treat missing as wildcard or derive identity from label.
2. **Duplicate UUIDs**: two visible candidates share MediaUUID or VolumeUUID
   (cloned cards, disk images, restored cards). Present both; reject selection
   until uniquely resolved or require explicit disambiguation that still cannot
   define a stable transfer target.
3. **Card swap in a reader**: reader serial/device path remains constant while
   the card changes; refresh media UUID/VolumeUUID/size and invalidate stale
   selection.
4. **Reformat or partition change**: VolumeUUID changes; whole-disk MediaUUID
   may persist. Treat as a different volume and require explicit reselection.
5. **Auto-mounted or user-modified volume**: mount state, owners, open handles,
   Spotlight indexing, or write-protect state can change; discovery must be
   read-only and must not unmount, mount, eject, or write during enumeration.
6. **Label/path spoofing**: duplicate or crafted volume labels, symlinks, or
   path normalization differences must never select a target.
7. **Unmounted, encrypted, unreadable, or non-filesystem media**: absent volume
   path is normal, not an error to auto-fix. Unknown filesystem/content is
   rejected for transfer.
8. **Non-removable/internal/virtual disks**: internal disks, APFS synthesized
   volumes, disk images, and network volumes must be excluded unless a future
   approved contract explicitly includes them. Whole-disk flag and ejectable/
   removable attributes are necessary but not sufficient classification.
9. **Multiple candidates**: two removable volumes, two programmers, or a
   programmer plus a mounted volume must surface ambiguity rather than pick the
   first/last.
10. **Stale or raced descriptions**: callback data is current only for that
    callback; later use requires fresh `DADiskCopyDescription` and re-validation.
    Disk Arbitration can disappear or change between preview and transfer.
11. **Disk Arbitration unavailable/restricted**: daemon or session failure is a
    hard error, not an empty success; no fallback to shell parsing of `diskutil`
    output as authority.
12. **Policy/exclusion boundary**: discovery must not expose excluded chart
    services as transferable even if cached on media; exclusion is enforced again
    at download and transfer boundaries (#14).

## Safe non-operational test approach

No real navigation databases, credentials, or operational flight media are
required for issue #13 research/tests.

- **Unit-level fixture tests**: encode synthetic `DADisk` description
  dictionaries and callback sequences in Swift tests; inject a protocol-backed
  `DiskObserving`/enumerator so production code never needs a real `DASession`
  in unit tests. Cover each failure mode above, including missing UUID keys,
  duplicate IDs, card swap, disappeared disk, and ambiguous candidate sets.
- **Read-only smoke checks**: on a Mac, if hardware is used at all, use a
  disposable blank non-navigation SD card or a synthetic disk image and perform
  enumeration only. Never mount/write/eject automatically; no transfer code is
  part of #13.
- **Explicitly labeled non-operational media**: if a representative card reader
  or card is needed to observe real Disk Arbitration descriptions, label it
  "NON-OPERATIONAL — TEST ONLY", record only description fields and pass/fail
  outcomes, and do not place Jeppesen data or real credentials on it.
- **No operational validation claim**: passing fixture tests proves enumeration
  and fail-closed behavior only. G5000 media/filesystem compatibility and any
  transfer/readback validation remain gated under #12/#14 with independent review.

## Contract for issue #14 (gated transfer and verification)

Issue #13 should deliver discovery/observation types only; issue #14 must consume
a narrow, explicit contract and fail closed:

1. **Identity value type** (e.g. `VolumeIdentity`) containing the complete
   captured field set above plus source (`diskArbitration` vs validated
   programmer), with equality requiring every captured field to match. No
   string path or BSD name as an identity key.
2. **Candidate state**: unique, ambiguous, unsupported, or unavailable, with
   structured reason codes and the list of conflicting candidates. No "best
   match" or auto-selection.
3. **Read-only enumeration API**: async observation/refresh that never mounts,
   unmounts, ejects, opens for write, or modifies metadata. No shelling out to
   `diskutil` as the authority.
4. **Selection + authorization**: user explicitly selects a currently visible
   candidate; #14 re-resolves it, verifies identity and policy/exclusion status
   immediately before preview and again immediately before transfer, and aborts
   on any mismatch or disappearance.
5. **Preview/confirmation requirement**: #14 must present target identity,
   operation, and verification plan; no automatic media writing. Readback
   verification and failure reporting are #14's responsibility.
6. **Programmer path adapter**: if #12 confirms Garmin/Skybound vendor endpoints,
   the contract must represent that device identity separately from Disk
   Arbitration volumes and keep enumeration read-only until #14's approved
   transfer path.
7. **Gating evidence**: #14 cannot be considered complete without #12's G5000
   media requirements, representative non-operational media validation, and
   independent safety review.

## Open items / dependencies

- #12: determine whether G5000 databases are delivered on mounted SD/media
  filesystems or via Garmin/Skybound programming devices, required filesystem
  layout, and whether any stable hardware UUID is actually available on
  representative cards.
- #15: decide Swift test scaffolding location and ownership of fixture/schema
  tests; this doc proposes protocol injection and synthetic descriptions.
- #14: implement the contract above only after the above are resolved and
  independently reviewed.
