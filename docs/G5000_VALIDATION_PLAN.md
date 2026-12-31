# G5000 validation plan

Issue: JDM-012 (#12). Evidence and sources: [G5000 compatibility research](research/G5000_COMPATIBILITY.md).

> **Current state: every gate is closed. NeuJDM has no approval to write G5000 media or support operational use.**
> Passing one gate only allows work on the next. It never implies aircraft approval.
> The owner has stated which data categories are licensed. That is not evidence of compatibility and opens no gate.

## Ground rules

- Approval covers one exact combination: aircraft type, system software, GDU version, display hardware, database type, coverage, card part number, NeuJDM version and JDM version. Change any of them and the approval lapses.
- G1000, G3000, G5000H or other Citation results don't count as G5000 Latitude evidence.
- Missing evidence is a "no", not a "probably".
- Licensed is not the same as compatible. A license never counts toward the format, baseline, readback or bench columns.
- The person who writes the transfer code can't approve it.
- Official JDM stays the working fallback, and its cards are never touched by testing.

## Gates

| Gate | What must be true | Evidence needed (gap IDs) | Who signs | Status |
|---|---|---|---|---|
| **G0** Identify | Exact configuration recorded. Current Latitude manual and loading procedure in hand | E1, E2 | Owner and maintenance | **Closed** |
| **G1** Entitle | Services listed and matched to policy. Excluded and unknown services blocked. Jeppesen confirms JDM support | E3, E4, E5 | Owner | **Closed.** Categories stated, exact services not listed |
| **G2** Permit | Written answer on the regulatory question, and permission to analyze and reproduce the file formats | E8 (initial view), E9 | Airworthiness authority, counsel | **Closed.** Third-party client use reported as allowed, confirmation not on file |
| **G3** Baseline | Official JDM output captured and shown to be repeatable | E6 | Test lead, independent reviewer | **Closed** |
| **G4** Match offline | NeuJDM output matches the baseline in a disk folder or image. Every difference explained | G3 and test report | Independent reviewer | **Closed** |
| **G5** Test card | Write and full readback pass on spare, labeled, non-operational cards | G4 and test report | Independent reviewer | **Closed** |
| **G6** Bench | Approved non-flight G5000 equipment with the exact configuration accepts good data and rejects bad data | E7 | Bench operator, avionics specialist | **Closed** |
| **G7** Operational | Formal decision with written procedures, rollback and error reporting | E8 (final), E10 | Operator's airworthiness authority and owner | **Closed. Outside this project's authority** |

G0 to G2 need no transfer code. #14 (gated transfer) should not write to any G5000 card before G4 passes.

## Validation matrix

Each cell shows the furthest point the evidence supports today.

- **Documented**: an official source describes it. That isn't validation.
- **Lead**: we have only an excerpt, an inference or upstream behavior.
- **None**: no evidence found.

The "Licensed" column is different. **Owner-stated** means the owner told us the category is licensed. The exact service, coverage and dates are not yet confirmed. See [license scope](research/G5000_COMPATIBILITY.md#license-scope-stated-by-the-owner).

| Database | Format known | Licensed | JDM baseline | Offline match | Card readback | Bench | Transfer allowed? |
|---|---|---|---|---|---|---|---|
| Navigation | Documented (names only) | Owner-stated | None | None | None | None | **No** |
| Terrain | Documented (names only) | Owner-stated | None | None | None | None | **No** |
| Obstacles | Documented (names only) | Owner-stated | None | None | None | None | **No** |
| SafeTaxi | Documented (names only) | Owner-stated | None | None | None | None | **No** |
| Basemap | Documented (names only) | Not mentioned | None | None | None | None | **No** |
| Airport directory | Documented (names only) | Owner-stated as "airport data", product to confirm | None | None | None | None | **No** |
| ChartView | Lead | Owner-stated as "charts", product to confirm | None | None | None | None | **No**, plus unlock check |
| FliteCharts | Documented (folder only) | Unclear, see "charts" | None | None | None | None | **No**, Garmin product |
| IFR/VFR charts | None | Unclear, see "charts" | None | None | None | None | **No**, sectionals excluded by policy |

Repeat the whole matrix for each software configuration:

| Configuration | Security files | Card layout | Can testing start? |
|---|---|---|---|
| Pre-4.8 | None | None | No |
| 4.8 A2 (GDU 20.93.2) | Lead: below the reported SFF threshold | Documented | No, G0 closed |
| 4.8 A3, 4.8 Prime | None | None | No |
| 7.51.X (GDU 32.61) | Lead: above the reported SFF threshold | None | No, G0 closed |

## Non-operational test plan

**None of these tests has been run.** Each phase starts only after the gate named in its heading passes.

### Test setup

- Spare Garmin cards of the exact part number, labeled "TEST, NOT FOR FLIGHT" and stored away from aircraft.
- Use a full set per run: for the 4.8 A2 layout, one navigation card and three supplemental cards. Other layouts follow the current Latitude manual.
- The owner runs the official JDM session. Agents and CI never receive credentials.
- Licensed databases, System IDs, volume IDs, tail numbers and account details stay out of git, issues, logs and CI. Store only redacted file lists, hashes and results. Even hashes need the owner's approval before they are shared.
- Test cards never go into an aircraft. Bench testing uses approved non-flight equipment.

### Phase A: design tests with synthetic data (can start now, no gate)

| ID | Test | Pass |
|---|---|---|
| A1 | Service named "Garmin G5000" with `oem_garmin=1` | Transfer refused before anything is written |
| A2 | Unknown, blank or misspelled avionics, G5000H, or unknown GDU version | Refused |
| A3 | Missing System ID, or SFF files missing, empty or not listed when required | Refused, sends user to Jeppesen |
| A4 | Excluded service, alone, in a bundle, cached or in a bulk action | Refused at download and transfer |
| A5 | Wrong account, or a System ID that doesn't match the aircraft | Refused |
| A6 | File name with a path escape, duplicate name or unexpected file | Refused |
| A7 | Truncated file, or wrong size or checksum | Refused, original kept |

These belong with #14 and #15. They prove that NeuJDM says no. They don't prove compatibility.

### Phase B: official baseline (needs G0 to G2)

| ID | Test | Pass |
|---|---|---|
| B1 | Owner uses JDM to prepare a full test set. Record every file, size, hash, attribute and the card's file system details | Complete record, reviewed |
| B2 | Repeat on the same cards | Differences listed and explained |
| B3 | Repeat on a second set | Shows what depends on the card |
| B4 | Repeat with the next cycle | Shows what depends on the cycle |
| B5 | Compare JDM for Windows and Mac | Same, or differences explained |

If JDM's own output can't be explained, stop. There is nothing reliable to match.

### Phase C: offline match (needs G3)

| ID | Test | Pass |
|---|---|---|
| C1 | NeuJDM builds the same set in a folder or disk image | Same files and database bytes as JDM |
| C2 | Compare integrity and security files | Byte match, or each differing field explained and approved |
| C3 | Two independent comparison tools | Same answer |
| C4 | Corrupt one byte in each file type | Detected every time |

"It is probably just a timestamp" is not an explanation. Unknown bytes fail the test.

### Phase D: test cards (needs G4)

| ID | Test | Pass |
|---|---|---|
| D1 | Write, eject, reinsert, read back and hash every file | All match |
| D2 | Pull the card or force quit during a write | Card marked unusable, never reported as good |
| D3 | Full, locked, wrong-size, wrong-format, counterfeit or unknown card | Refused |
| D4 | Swap two cards midway, or change a card after preview | Detected, stopped |
| D5 | One card in the set fails | Whole set marked failed |
| D6 | Look for hidden files added by macOS | None, or shown harmless at G6 |
| D7 | Official JDM reads the card | Reports the expected services and cycles |
| D8 | Card holds unrelated or official data | Nothing is deleted or overwritten without explicit confirmation |

### Phase E: bench (needs G5)

Run by qualified people using the current approved procedure. NeuJDM's documents don't replace it.

| ID | Test | Pass |
|---|---|---|
| E-1 | Load the official JDM set first | Proves the bench works |
| E-2 | Load the NeuJDM set | Same status, cycles, coverage and messages as E-1 on every display |
| E-3 | Restart, swap standby to active | Same result as E-1 on every display |
| E-4 | Damaged, missing and wrong-System-ID data | Rejected safely, no effect on active data |
| E-5 | Spot-check procedures, terrain, obstacles and charts against the official set | No differences, known exclusions reviewed |
| E-6 | Go back to the official set | Clean recovery |
| E-7 | Repeat for the next cycle | Same results |

## Stop conditions

Stop at once, keep the evidence and tell the project manager if any of these happen:

1. The exact software, GDU version or display hardware is unknown or has changed.
2. The avionics, service, account, System ID, card or coverage is unknown or doesn't match.
3. A signature, SFF, keychain or integrity file is missing, or its contents can't be explained.
4. Moving forward would mean guessing, forging or bypassing an unlock, signature or entitlement.
5. An excluded or unreviewed service appears anywhere in the work.
6. A readback, hash or file list doesn't match, even once, and even if a retry passes.
7. NeuJDM and official JDM differ in a way nobody can explain.
8. The avionics show a missing database, mismatch, signature, sync or display error.
9. Sources disagree on slot, card, format or procedure for this configuration.
10. Garmin, Textron or Jeppesen issues a relevant advisory, or JDM or the avionics software is updated.
11. A test card can't be told apart from an operational card, or may have been near an aircraft.
12. Credentials, licensed data or aircraft identifiers show up in git, logs or an issue.
13. Someone asks to skip a gate, reuse another aircraft's result or try it in the airplane.

After a stop, a reviewer who didn't cause or fix the problem must agree before work restarts. If a card might be bad, quarantine it. Use official JDM and a known good card for the aircraft.

## Requirements for other issues

- **#5, #6:** keep avionics name, service type, coverage and System ID presence. Treat all G5000 services as "unknown, needs review" until G1. Don't hard-code the owner's license categories as an allowlist, and don't match on a broad word like "charts".
- **#7:** downloading an entitled G5000 database is separate from transferring it. Show it as "downloaded, not validated for transfer".
- **#13:** detecting a card is read-only. A Garmin-looking card is not proof of a G5000 card.
- **#14:** use an exact allowlist that ships **empty**. Never route by `oem_garmin` alone. No manual volume ID, no override flag and no formatting.
- **#15:** add Phase A to the test suite.

## Next steps

The owner can move this forward without any code:

1. Photograph or record the avionics status page: system software, GDU version, display part numbers and installed features. Keep the System ID and tail number private.
2. Get the current Latitude database loading instructions from Textron.
3. Ask Jeppesen: "Does JDM support this Latitude configuration, which services and cards, and are SFF files required?"
4. Ask the operator's maintenance or airworthiness authority about media prepared by a third-party tool.
5. Find the third-party client confirmation and check who gave it, when, and whether it covers generating card security files. Keep the original private and record only a summary here.
6. Say exactly which products "charts" and "airport data" mean, and whether basemap is included.

Issue #12 should stay open until G0 to G2 have evidence and an independent reviewer has checked this work.
