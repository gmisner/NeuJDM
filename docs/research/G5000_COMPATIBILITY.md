# G5000 compatibility research: Citation Latitude

Issue: JDM-012 (#12). Research date: 2026-12-30. License scope added 2026-12-31. Companion: [G5000 validation plan](../G5000_VALIDATION_PLAN.md).

> **Status: not validated and not approved for operational use.**
> This is desk research. Nobody touched an aircraft, a real card, a Jeppesen account or a licensed database.
> Nothing here allows NeuJDM to write G5000 media. Official JDM remains the only supported loading path.

## The short version

1. **"Latitude G5000" is not one configuration.** Garmin documents at least two software families for the Latitude, GDU 20.93.2 (system 4.8 A2) and GDU 32.61 (system 7.51.X). They appear to need different database security files. We don't know which one the owner's aircraft has, and that is the first blocker.
2. **Official Jeppesen support is likely, but not cleanly documented.** Jeppesen names the G5000 in several places, yet its "Supported avionics" list shows only the G5000H. Get this confirmed in writing.
3. **The databases and cards are fairly well documented. The file-level format is not.** No public source gives the exact set of files JDM writes for a Latitude.
4. **The upstream code does not block the G5000.** It isn't listed as supported, but any service flagged `oem_garmin=1` goes through the G1000 code without an avionics check. We confirmed this with synthetic data. NeuJDM must not copy that behavior.
5. **There is an airworthiness question that code can't answer.** Someone with authority has to decide whether media prepared by a third-party tool is acceptable to the operator.

## How to read the evidence

| Grade | Meaning |
|---|---|
| **A** | Official document that we opened and read directly |
| **B** | Official document seen only as a search engine excerpt, because the page redirected, was blocked or no longer resolves. Treat as a lead, not proof |
| **C** | Third-party page |
| **D** | Upstream source code in this repository. Shows what upstream does, not what a G5000 accepts |
| **O** | Stated by the owner and passed on by the project manager. We haven't seen the paperwork |
| **U** | Unknown. No usable public source found |

Bracketed numbers point to the [source list](#sources).

## Aircraft configuration

| Configuration | What is documented | Grade |
|---|---|---|
| Pre-4.8 | Garmin lists Latitudes among aircraft affected by an issue in GDU/GTC 4.01 to 6.57 [4]. Below GDU 6.50, only the older ADB1 navigation format works [1] | A |
| 4.8 A2 | Serials 680A-0001 to -0247, loader 006-B2009-A2, **GDU 20.93.2** [2]. Textron offers it through SB680A-34-16 [5] | A |
| 4.8 A3 | SB680A-34-10 (hardware and software) and SB680A-34-27 (software) [6]. GDU version unknown | C |
| 4.8 Prime B2, B3 | SB680A-34-26 [6]. GDU version and serials unknown | C |
| 7.51.X | Garmin pairs the Latitude G5000 with SysRel 7.51.X and **GDU 32.61** [3] | A |
| 7.51.1.2 C0/C2, 7.51.1.3 C3 | SB680A-42-02 and SB680A-42-03 [6]. Exact GDU version unknown | C |

Do not infer software from the serial number. The table in [2] shows which aircraft that 2021 advisory covers, not what is installed today. Serial cut-in for 7.51.X is unknown.

Hardware matters too. Garmin separates older displays (GDU 1400W family) from "new hardware" (GDU 1250W and 1450W), and IFR/VFR chart databases apply to **new hardware only** [7] (A). Which displays a given Latitude has must be read from the aircraft or its records.

## Databases and formats

Part numbers are from Garmin's list of systems covered by its FAA Type 2 letters of acceptance (LOA), Rev. Q, July 2026 [7], for the G2000/G3000/G5000 family. A row there means the family uses that database. It does **not** mean the owner is subscribed, that every coverage fits, or that a file prepared by NeuJDM is covered.

| Database | Garmin part numbers [7] (A) | Card file names [1] (A) | Cycle | Open question |
|---|---|---|---|---|
| Navigation | 006-D0170, 006-D5159 (006-D2049 and -D5307 are H models only) | `nav_db2.bin` (ADB2, GDU 6.50+), `avtn_db.bin` (ADB1, below 6.50). Update tools write both | 28 days | Which part number goes with which format or supplier |
| Terrain | 006-D2659 | `trn.dat` (TDB2, 4.9 arc-second) | As needed | Whether `terrain.adb` is also used |
| Obstacles | 006-D0123, 006-D4731 | `terrain.odb` | 56 days | Which one, and which file name, for each GDU version |
| SafeTaxi | 006-D0600, 006-D8287 | `safetaxi.bin` | 56 days | When the newer part number applies |
| FliteCharts | 006-D0598 | `fc_tpc` folder | 28 days | Garmin product. Not assumed to be in a Jeppesen subscription |
| IFR/VFR charts | 006-D3497, -D4494, -D4495, -D5752, -D6677, -D7121, -D7380. New hardware only | Not given | Not given | Sectionals must stay excluded for the owner's account |
| Basemap | Not in the LOA list | `bmap.bin` | As needed | LOA status |
| Airport directory | Not in the LOA list | `apt_dir.gca` | 56 days | LOA status |
| ChartView | Not in the LOA list | `Charts` and `Fonts` folders | 14 days [8] | File details, and whether the unlock is installed |

Other documented points:

- **Integrity file.** Garmin says a feature file describes the databases on the card, and that databases are not accessible without it [1] (A). The guide prints its name as `FEAT_UNIK.DAT`, while upstream writes `feat_unlk.dat` (D). Don't settle the spelling by guessing.
- **ChartView needs an unlock.** It takes a Garmin unlock plus a separate Jeppesen subscription, and goes on **all** supplemental cards for a G5000 [1] (A). A subscription alone does not prove the aircraft can use it.
- **Coverage limits.** On GDU 6.49 and earlier, the worldwide navigation database hit a size limit, and regional coverages replaced it [9] (B).
- **Exclusions.** Garmin publishes, each cycle, items removed from the Jeppesen navigation database. Some depend on GDU version [10] (A). A database can load correctly and still be missing a procedure.

## License scope stated by the owner

On 2026-12-31 the owner clarified which data the aircraft is licensed for, and said third-party client use was previously confirmed as allowed (O). The tail number is left out on purpose because this repository is public.

**A license says what the owner may use. It does not show that a file, card or tool works in this G5000.**

| Licensed category (O) | Likely G5000 database | Still unproven |
|---|---|---|
| Navigation data | Navigation | Coverage, format for the installed GDU, JDM output |
| Terrain | Terrain | Same |
| Obstacles | Obstacles | Same, plus which of the two part numbers applies |
| SafeTaxi | SafeTaxi | Same, plus which of the two part numbers applies |
| Airport data | Probably the airport directory | **Which product this means.** "Airport data" is not a Garmin database name |
| Charts | Probably ChartView | **Which product this means.** It could be ChartView, FliteCharts or IFR/VFR charts. ChartView also needs an unlock on the aircraft |

Limits on what this tells us:

- **Basemap was not mentioned**, so treat it as unconfirmed.
- **"Charts" does not lift the sectional exclusion.** IFR/VFR sectional services stay blocked for the owner's account, even if the license covers them.
- **The third-party confirmation isn't on file.** We need to know who gave it, when, in what form, and what it covers. Downloading with another client is one thing. Generating the card's security files is another, and we can't assume permission for one includes the other.
- **It is a licensing answer, not an airworthiness one.** The [regulatory question](#regulatory-context) is still open.

## Entitlement and security

- **System ID.** Jeppesen has required the Garmin System ID to buy G5000 data since 2019 [11] (A).
- **GDU 31.11 and later.** A Jeppesen support article covering the G5000 says the System ID must be applied to each service in JDM. Without it, the extra SFF files don't reach the card, and power-up shows "Digital Signature hash failure" or a missing SFF file [12] (B). The article now redirects to a portal home page, so we could not read it in full.
- **What that suggests.** GDU 32.61 is above that threshold and GDU 20.93.2 is below it. If the article is right, the two Latitude families need different file sets. This is an inference and must be tested.
- **Cards are tied to an aircraft.** Garmin says that once a System ID is on a card, it only works on that aircraft until reformatted [1] (A). JDM 3.11 and later can write up to 200 System IDs from the same account to one card [13] (A). How those two statements fit together on a G5000 is unknown.
- **Upstream ties the integrity file to the card's volume ID and the System ID** (D). If that holds here, one card's file set can't be cloned to the other two.

NeuJDM must never create, guess, patch or work around a System ID, unlock, keychain or signature. If one is missing, it stops and sends the user to Jeppesen or Garmin.

## Media

| Topic | Finding | Grade |
|---|---|---|
| Card source | For the G2000/G3000/G5000, SD cards must be bought from Garmin [1] | A |
| Card size | 010-01431-02 (32 GB) replaces 010-00474-50/-51/-52 and needs software 20.00 or later. 010-01431-01 (8 GB) replaces 010-00474-44 [14] | A |
| Latitude cards | SB680A-34-16 calls for three 010-00474-52 cards and retires 010-00474-44 [15] | B |
| File system | FAT32 [1] | A |
| 4.8 A2 layout | Navigation card in the **top** MFD slot. Other databases on **three** cards, in the bottom slots of the MFD and both PFDs [2] | A |
| 7.51.X layout | Unknown. A related Citation 560XL/XLS G5000 guide (software 3343.02+) uses **one** 32 GB card in the **bottom** MFD slot for everything [16] | U for Latitude |
| Power | Cutting power during loading can corrupt databases or require maintenance [2][16] | A |
| Activation | Data lands in standby, syncs, then swaps to active after a restart. "Database Sync Complete" can appear before the load is really done [2] | A |

The slot difference is a real hazard: a procedure that is right for one G5000 installation may be wrong for another. NeuJDM must not show loading steps until the exact Latitude procedure is in hand.

**Mac-specific risks**

- Cards formatted by macOS may not be recognized by the avionics. For the 560XL/XLS, Garmin recommends the SD Association formatter on a Mac [16] (A).
- Garmin's sources disagree on quick format: [1] says to turn it off on Windows, [16] says to use it in the SD Association tool. NeuJDM should never format cards.
- Garmin says not to format supplemental TSO cards unless told to [1] (A).
- Unlisted files on a card may need removal for proper operation [1] (A). macOS can add hidden files such as `._*`, `.Spotlight-V100` and `.fseventsd`. Their effect on a G5000 is unknown.
- Upstream can't read the volume ID on macOS and asks the user to type it (D). A typo would bind the file to the wrong card.

## Official JDM comparison

| Topic | Official JDM | Upstream `jdmtool` | What NeuJDM should do |
|---|---|---|---|
| G5000 support | Named for data sales [11], raster charts [8] and in a support article [12]. The supported list on [8] has G5000H but **not G5000** | Not in the README, but **not blocked in code** | Block until a gate approves an exact configuration |
| Avionics check | Warns if a System ID looks wrong for the service [13] | None. Checks only `oem_garmin` (`main.py:654`) | Exact allowlist. Unknown means stop |
| SFF files | Delivered once the System ID is applied [12] (B) | Copied if the service lists them. **Silently skipped if not** (`service.py:127`). No size or checksum recorded | Missing or unverifiable means stop |
| System IDs | Up to 200 per card [13] | Writes one, with a count of zero (`featunlk.py`) | Match official output or stop |
| ChartView | Supported, with subsetting [17] | Labeled "very experimental", known to differ from JDM | Keep blocked, on its own gate |
| Three-card sets | Not described in the help pages we read | No concept of a set | Treat the set as one unit, each card checked on its own |
| Checking a card | "Show Service on Device" reports cycles [18] | Not established for G5000 | Full readback and hash |
| Platform | Windows and Mac clients [19] | Mainly tested on Linux | macOS |

The JDM help we read is for version 3.15.1.0 on Windows. We don't know if it is current or if the Mac version behaves the same.

### Upstream probe

We took the repository's G1000 test fixture, changed only the avionics name to `SYNTHETIC Garmin G5000`, and ran upstream's transfer into a temporary folder with network calls blocked. **It completed without objecting** and wrote `feat_unlk.dat`, `.jdm` and both navigation files.

That shows the guard is missing. It says nothing about whether a G5000 would accept the result. We also don't know whether real G5000 services carry `oem_garmin=1`, because that needs an authorized account export.

## Regulatory context

This section flags questions. It is not legal or airworthiness advice.

- Pilots may update databases without it counting as maintenance under 14 CFR 43.3(k), if the upload starts from the flight deck, needs no disassembly, tools or special equipment, and **follows the certificate holder's procedures or the manufacturer's instructions** [20] (A).
- Under AC 20-153B, a Type 2 LOA applies only to the equipment it lists. An operator who formats or alters a Type 2 LOA holder's data must meet the AC's data process requirements and obtain an LOA or equivalent to show DO-200B compliance [21] (A).
- The operator must review the supplier's release statement before each update and have a way to receive error notices [21] (A).

**Open question:** does unpacking a database and generating integrity files count as "formatting" under AC 20-153B 13.2, and does using NeuJDM still follow the manufacturer's instructions? The operator's maintenance or airworthiness authority must answer, ideally with Garmin and Jeppesen input.

## Evidence gaps

| ID | What is missing | Who can supply it | Blocks |
|---|---|---|---|
| E1 | System software, GDU version, display hardware, installed unlocks | Owner or maintenance, from the aircraft status page and records | Everything |
| E2 | Current Latitude Pilot's Guide and Textron database loading instructions for that configuration | Owner's Textron or Garmin access | Media and loading |
| E3 | Written confirmation that JDM supports this aircraft, services and card layout | Jeppesen support | JDM comparison |
| E4 | Full text of the Jeppesen SFF/System ID article | Jeppesen support | Security files |
| E5 | List of entitled services, with secrets and IDs removed. **Partly answered:** categories stated by the owner. Exact products, coverages and dates still needed | Owner, from an authorized session | Entitlement and policy |
| E6 | Official JDM output for each card type, as hashes and a file list | Owner, using JDM on non-operational cards | File comparison |
| E7 | How the avionics react to good, bad and missing files | Approved bench or trainer | Compatibility |
| E8 | Decision on the regulatory question above | Operator's airworthiness authority | Any operational use |
| E9 | Permission to analyze and reproduce the security files. **Partly answered:** the owner reports that third-party client use is allowed. Need the confirmation itself, and whether it covers security files | Owner to supply the confirmation. Jeppesen, Garmin or counsel if it doesn't cover this | Writing any G5000 media |
| E10 | Current versions of the advisories used here, plus Garmin SA 23001 "Database Sync", which we could only see by title | Garmin | Procedure review |

## Assumptions

- The aircraft is a Citation Latitude (680A) with a fixed-wing G5000, not a G5000H.
- Data comes from Jeppesen. Garmin-direct subscriptions are out of scope, per [ARCHITECTURE.md](../ARCHITECTURE.md).
- The architecture's exclusion of IFR/VFR sectional services for the owner's account still stands. Approach charts are not assumed to be excluded.

## Sources

All accessed 2026-12-30. Hashes are the first 12 characters of the SHA-256 of the file we read.

1. Garmin, *SD Data Card Guide*, 190-03103-00 Rev. B, Dec 2024. <https://static.garmin.com/pumac/190-03103-00_b.pdf> (`bdd9eb0789b7`)
2. Garmin, Service Advisory 2186 Rev. A, *Database Update Procedure*, Sep 8, 2021. <https://s23634.pcdn.co/en-US/aviationalerts/wp-content/uploads/2021/09/2186A.pdf> (`abb73a896994`)
3. Garmin, Service Advisory 25016 Rev. A, Apr 21, 2025. Used only for its Latitude software pairing. <https://atlaske-content.garmin.com/filestorage//email/outbound/attachments/25016A_Time1745270269496.pdf> (`f69cc7744753`)
4. Garmin, Service Advisory 1822 Rev. A, Apr 25, 2018. <https://atlaske-content.garmin.com/filestorage//email/outbound/attachments/1822A_Time1636647167804.pdf> (`86c9aa5506d5`)
5. Textron Aviation, *G5000 4.8 Software Update - Latitude*. <https://upgrades.txtav.com/en/avionics/g5000-48-software-update-latitude>
6. Tropical Aviation Distributors, *2026 TXTAV, Citation Jets* bulletin list. Third party, marked "for reference purposes only". <https://tadistributors.com/service-bulletin-26-citation/>
7. Garmin, *RTCA/DO-200A/B List of Applicable Avionics Systems*, 190-01999-00 Rev. Q, Jul 2026. <https://avdb.garmin.com/docs/garmin_200AB_applicable_avionics.pdf> (`81866b5cb3f9`)
8. Jeppesen, *Garmin* avionics page. <https://ww2.jeppesen.com/navigation-solutions/avionics-solutions/garmin/>
9. Garmin, Service Advisory 1846 Rev. B, *Worldwide Navigation Database*, 2019. Excerpt only. <https://support.garmin.com/en-US/aviation/faq/v0f0coFDyT3LasF60La2V9/>
10. Garmin, *Navigation Database by Jeppesen* exclusions, cycle 2613. <https://avdb.garmin.com/docs/garmin_data_exclusions.html>
11. Jeppesen, *Garmin's System ID is Now Required*, Dec 13, 2019. <https://news.jeppesen.com/aviator-articles/garmins-system-id-is-now-required/>
12. Jeppesen support article kA24W000000IGEYSA4. Excerpt only, now redirects. <https://support.jeppesen.com/article?aid=kA24W000000IGEYSA4>
13. Jeppesen, JDM 3.15.1.0 help, *Garmin System ID*. <https://jsumsweb.jeppesen.com/jdmx_distribution/jdmx_win/3.15.1.0/doc/Help/garmin_system_id.htm>
14. Garmin, Service Advisory 1506 Rev. C, *Spare Supplemental Data Cards*, Jan 5, 2026. <https://atlaske-content.garmin.com/filestorage//email/outbound/attachments/1506C_Time1767643437070.pdf> (`f4ddf14eff1f`)
15. Textron Aviation, SB680A-34-16. Excerpt only, host did not resolve. <https://txtav.ebizcdn.com/media/SB680A-34-16.pdf>
16. Garmin, *G5000 Cockpit Reference Guide, Citation 560XL/XLS*, 190-02538-02 Rev. A, pp. 253-256. **Different aircraft.** Used for contrast only. <https://static.garmin.com/pumac/190-02538-02_a.pdf> (`db56902f1be8`)
17. Jeppesen, JDM help, *Subset Terminal Charts*. <https://jsumsweb.jeppesen.com/jdmx_distribution/jdmx_win/3.15.1.0/doc/Help/terminal%20chart%20subsetting.htm>
18. Jeppesen, JDM help, *Show Service on Device*. <https://jsumsweb.jeppesen.com/jdmx_distribution/jdmx_win/3.15.1.0/doc/Help/what_is_on_the_card.htm>
19. Jeppesen, *Jeppesen Distribution Manager* product page. <https://ww2.jeppesen.com/data-solutions/jeppesen-distribution-manager/>
20. 14 CFR 43.3(k), eCFR as of 2026-12-01. <https://www.ecfr.gov/current/title-14/section-43.3>
21. FAA, AC 20-153B, Apr 19, 2016, paragraphs 9.1.2 and 13. <https://www.faa.gov/documentLibrary/media/Advisory_Circular/AC_20-153B.pdf> (`d2a266e60348`)

Unofficial copies of the Latitude Pilot's Guide and a Latitude/JDM instruction sheet turned up on document-sharing sites. We did not rely on them, because their origin and revision can't be checked.
