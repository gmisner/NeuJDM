# Upstream protocol map (issue #2)

This describes what the Python code in this repository does (`jdmtool` 0.6, at
commit `48ef8d4`). It is not a provider spec. No request was sent to Jeppesen
while writing it, so anything about server behavior is an inference and is
marked **unverified**.

Line numbers refer to `src/jdmtool/` unless a path says otherwise. Synthetic
fixtures are in `tests/data/protocol/`.

## Read this first: entitlement and terms

Upstream talks to the service by identifying itself as the official Windows
client: it sends a fixed `client_type` and `jdam_version`, a `cov_check` digest
built from a constant taken from `jdm.exe` (`downloader.py:26-54`). It does not
copy the official client's `User-Agent`, but it does send one (see Endpoints).
A valid subscription login is still required for the account endpoints.

Whether Jeppesen allows a third-party client to do this is **unknown**.

- The [terms of use](https://www.jeppesenforeflight.com/legal/terms-of-use)
  (section 5) restrict reverse engineering and "data mining, robots or similar
  data gathering or extraction methods", and defer to a Product Agreement.
- The [terms of purchase](https://www.jeppesenforeflight.com/legal/terms-and-conditions-of-purchase)
  say software and data are licensed under separate License Agreements.
- We have not seen the License Agreement that covers JDM or the data.

**Owner decision needed before any live request from NeuJDM** (#3): read the
license that applies to the account, or ask Jeppesen. This is not a legal
opinion. Fixture and offline work can continue.

## Endpoints

Base URL `https://jsum.jeppesen.com/jsum` (`downloader.py:27`). Everything is
HTTPS `GET` with parameters in the query string.

Common to all requests (`downloader.py:36-54`):

| Item | Value |
| --- | --- |
| `Date` header | UTC, `%a %b %d %H:%M:%S %Y` (not the usual HTTP date format) |
| `jdam_version` | `3.16.0.2` |
| `client_type` | `jdmx_win` |
| `cov_check` | hex MD5 of the same date string plus a constant (`downloader.py:30`) |

### What actually goes on the wire

Observed against a loopback server with fake values, using `requests` 2.34.2 and
`urllib3` 2.8.1. `pyproject.toml` does not pin either tightly.

- `User-Agent: python-urllib3/2.8.1`. `downloader.py:34` sets the session value
  to `None`, which drops the `requests` default, and `urllib3` then adds its own.
- `Accept: */*`, `Accept-Encoding: gzip, deflate`, `Connection: keep-alive`,
  `Host`, and the `Date` header above.
- Query values are form encoded: `+` is sent as `%2B`, `/` as `%2F`, `=` as
  `%3D`, `@` as `%40`, and a space as `+`.

A base64 `pwhash` can contain `+`. Swift 6.4.4 on macOS 27.2.1 builds
`?pwhash=a+b/c%3D%3D` from a `URLComponents.queryItems` value of `a+b/c==`, so
`+` is left bare. Apple's
[`queryItems` note](https://developer.apple.com/documentation/foundation/nsurlcomponents/queryitems)
says you may need to percent-encode it yourself. #3 should send `%2B` to match
upstream (`pwhash_query_encoding` in `requests.json`). How the server treats a
bare `+`, or which `User-Agent` it accepts, is **unverified**.

| Purpose | Path | Sends login | Other parameters | Upstream checks | Lines |
| --- | --- | --- | --- | --- | --- |
| Login | `verifylogin.php` | yes | none | HTTP ok, `login_valid == TRUE` | `:65-93` |
| Services | `getserviceslist.php` | yes | none | HTTP ok, `response_code == 0x0` | `:95-118` |
| Garmin keychain | `downloadgarminkeychainfile` | yes | none | HTTP ok only | `:120-136` |
| Database | `DownloadJDMService` | yes | `unique_service_id`, `service_code`, `version` | HTTP ok, CRC32 if given | `:138-173` |
| SFF | `downloadsff` | yes | above plus `type`, `garmin_sec_id`, `avionics_id`, `filename` | HTTP ok only | `:175-194` |
| OEM package | `DownloadOEMPackage.php` | **no** | `oem`, `version` | HTTP ok only | `:196-213` |

## Authentication

- `pwhash` = base64 of the raw MD5 of the password (`downloader.py:66`). There
  is no salt, token or expiry. **The hash works as the password**, so protect it
  the same way.
- After a successful login, upstream writes `username` and `pwhash` in plain
  text to `auth.json` (`downloader.py:88-93`) and resends both on every
  authenticated request (`:56-63`). There is one account only.
- Upstream keeps no session state of its own. `requests.Session` would hold
  cookies for the life of one process. Whether the server sets any is
  **unverified**.
- Because credentials are in the URL, they can end up in logs, caches, proxy
  records and error messages. `requests` exceptions can include the full URL.
- Server error codes, lockout, rate limits and clock-skew tolerance for `Date`
  are all **unverified**.

## Discovery

`refresh` saves the services XML as received, then fetches the keychain
(`main.py:175-206`). Parsing is in `service.py:206-234`. Each direct child
`<service>` of the root is handled by `category`:

| `category` | Upstream handling |
| --- | --- |
| `1`, `10` | one service per element |
| `8` | ChartView; elements with the same `(serial_number, version)` are merged |
| `2` | update to JDM itself, skipped |
| anything else | raises, so the **whole list** fails to load |

A merged chart service takes every property except `coverage_desc` from its
**first** element, including `service_type`, `media`, SFFs and OEM packages
(`service.py:181-203`). The list order is services in XML order, then chart
groups. Upstream's numeric IDs are just positions in that list
(`main.py:135-144`), so they are not stable.

### Elements upstream reads

| Group | Elements | Where |
| --- | --- | --- |
| Identity | `unique_service_id`, `service_code`, `version`, `serial_number`, `category` | `service.py:71-76`, `:218-224` |
| Dates | `version_start_date`, `version_end_date` (`YYYY-MM-DD HH:MM:SS`, no time zone), `next_version_avail_date`, `next_version_start_date`, `service_renewal_date` | `service.py:78-82`, `main.py:46-68` |
| Display | `avionics`, `service_type`, `coverage_desc`, `display_version`, `next_display_version`, `oracle_aircraft_manufacturer`, `oracle_aircraft_model`, `oracle_aircraft_tail_number` | `main.py:46-68`, `:209-233` |
| Database file | `filename`, `file_size`, `file_crc` | `service.py:103-122` |
| SFF | `oem_garmin_sff_filenames` (comma separated), `oem_garmin_sff_db_type`, `garmin_sec_id`, `avionics_id` | `service.py:127-160` |
| OEM package | `oem_package_filesize`, `oem_package_name` (default `Garmin`) | `service.py:162-178` |
| Media and transfer | `media/card_type` (`2` SD, `7` data card), `media/card_size_min`, `media/card_size_max`, `oem_garmin`, `oem_avidyne`, `oem_avidyne_e2`, `oem_avidyne_taildrm_enabled`, `fleet_ids`, `garmin_system_ids` | `main.py:36-38`, `:456-502`, `:645-668`, `:742-743`, `:793` |
| `.jdm` metadata | `customer_number`, `product_item`, `date_label_override` | `main.py:363-388` |

The response also carries personal data (the test fixtures model `email`,
`customer_name` and customer numbers, and services have tail numbers and System
IDs). Treat the saved XML as private.

## Downloads and formats

| Artifact | Cache path under `downloads/` | Size | Checksum | Format |
| --- | --- | --- | --- | --- |
| Database | `<filename>` | given, **not checked** | `file_crc`, CRC32 hex, only if non-empty | zip for SD services (`main.py:476`, `:512`, `:533`); raw binary for data cards (`:772-776`) |
| SFF | `sff/<unique_service_id>_<version>/<name>` | none | none | opaque, copied to media root |
| OEM package | `oem/<oem_package_name>_<version>.zip` | given, **not checked** | none | zip, extracted into `Charts/` |
| Keychain | `../grm_feat_key.zip` | none | none | zip, copied to `ldr_sys/` when SFFs exist (`main.py:724-729`) |

Behavior to know about (`downloader.py:138-213`, `main.py:264-301`):

- Database, SFF and OEM downloads write to `<name>.download`, then rename. No
  timeout, retry, resume or lock.
- The keychain does **not** do this. `write_bytes` truncates and rewrites
  `grm_feat_key.zip` in place on every `refresh` (`downloader.py:136`). Any HTTP
  200 body replaces the previous copy, and an interrupted write can leave a
  partial file. `services.xml` is also written in place (`downloader.py:118`),
  though only after `response_code` is checked.
- A database, SFF or OEM file that already exists is skipped and never checked
  again (`main.py:269-297`).
- A CRC mismatch leaves the `.download` file behind.
- Only the services call reads `response_code`. An error page returned with
  HTTP 200 would be saved as an SFF, OEM package or keychain (and as a database
  that has no `file_crc`).
- `file_crc` of `0` is a real expected value of zero, not "missing".

Chart zips hold `<CODE>_Charts.bin` (IFR) or `<CODE>_VFRCharts.bin` (VFR) plus
DBF tables (`chartview.py:196-232`, [ElectronicCharts.md](../../ElectronicCharts.md)).
Upstream calls its chart support experimental and not byte-identical to JDM.

## Parity boundaries

| Area | NeuJDM |
| --- | --- |
| Method, paths, parameter names and encoding, `pwhash`, `cov_check`, date format | Match upstream (subject to the owner decision above). Use a POSIX locale for the date. |
| Parsing of the elements above, chart grouping key | Match, using the fixtures and Python as the oracle. |
| Credential storage | **Differ**: Keychain per account UUID, never JSON. Don't keep the password. |
| Unknown category | **Differ**: keep the rest of the list, mark that service "needs review" and don't download it. |
| Merged chart group | **Differ**: keep each member's identity and type so policy can see them; a mixed group is blocked for review. |
| Keychain | **Differ**: stage to a temp file, check it opens as a zip, then atomically replace. Keep the last good copy on failure. |
| Integrity | **Differ**: check size and CRC where given, reject obvious error bodies, never publish a partial file. Record "unverified by provider" where there is no checksum. |
| Cache | **Differ**: namespace by account, and validate every server string used in a path. |
| OEM download | **Differ**: although the endpoint takes no login, only request packages listed by an entitled account's current service list. Never guess names or versions. |
| Transfer, `feat_unlk.dat`, `.jdm`, data cards | Out of scope here (#12, #13, #14). |

Do not treat any of this as G5000 support. The upstream [README](../../README.md)
lists G1000 family and other units, not G5000, and says Garmin subscriptions
(as opposed to Jeppesen) are not supported. Jeppesen's
[Garmin page](https://ww2.jeppesen.com/navigation-solutions/avionics/garmin/)
mentions G5000 variants, and a
[2019 notice](https://news.jeppesen.com/aviator-articles/garmins-system-id-is-now-required/)
says a Garmin System ID is required to buy data for units including G5000.
Neither page mentions the Citation Latitude. That is #12's job.

## What later issues need

Contracts only; names are suggestions.

**#3 authentication**

- `CredentialStore`: get, put and delete `(username, pwhash)` by account UUID.
- `ProtocolClient.verifyLogin(credential)` with distinct results for rejected
  login, transport error, bad HTTP status and unreadable body.
- A request builder with an injectable clock (test vectors are in
  `requests.json`) and an injectable transport so tests never touch the network.
- One ephemeral `URLSession` per account: no URL cache, no shared cookies, no
  cross-host redirects. Strip query strings from every log and error, including
  `URLError`'s failing URL.

**#5 discovery**

- `fetchServices(account) -> (rawXML, [Service])`, saved atomically per account
  only after `response_code == 0x0`, keeping the last good copy on failure.
- XML parsing with external entities off.
- `Service`: identity, cycle (version, effective dates, next dates), category,
  review state, member list (for chart groups), and its artifacts.
- Policy identity (#6) must leave out `version`. Start from
  `(account, unique_service_id, service_code, serial_number)` and treat any
  change as a new service needing review.

**#7 downloads**

- `Artifact`: kind, request parameters, safe relative path, optional size,
  optional CRC32, whether it needs credentials.
- `download(artifact, account)`: policy check first (every member of a bundle),
  stage, verify, atomic rename, progress, cancel, bounded retry, dedupe by
  account and artifact.
- The keychain is an artifact too, but sits outside the service list.

## Open risks

| Risk | Why it matters | Needed from |
| --- | --- | --- |
| Third-party client may not be permitted | Could put the account at risk | Owner, before #3 goes live |
| Provider changes `cov_check` or client version | Already happened once: [CHANGELOG](../../CHANGELOG.md) 0.0.3 | #3: clear error, fall back to official JDM |
| `unique_service_id` / `service_code` stability across cycles unverified | Exclusions could silently stop applying | #5/#6: compare two real cycles, fail closed until then |
| IFR/VFR may only be certain after download (zip member names) | The owner's sectional exclusion must apply before download | #5/#6: review real metadata, redacted |
| Date time zone unverified; upstream compares with local time (`main.py:148-155`) | Off-by-hours at cycle change | #5/#9 |
| SFF, OEM and keychain have no checksum | Corruption can't be detected from provider data | #7, #14 |
| `unique_service_id`, `version`, `oem_package_name` go into paths without validation (only filenames are checked, `service.py:98-101`) | Bad server data could escape the cache folder | #7 |
| Zip member names are used as paths without checking in G1000 transfer (`main.py:534-550`) | A crafted zip could write outside the card | #14 must not port this |
| Real response fields, error codes, redirects, limits unverified | Fixtures may miss cases | #5/#15: capture and hand-redact only after the owner decision |

## Sources

Repository code and docs as cited. Public pages read on 2026-12-30: the Jeppesen
terms of use, terms of purchase, Garmin avionics page and System ID notice
linked above. Jeppesen's "Chart and Data Services" PDF linked from the Garmin
page is a brochure, not the license.
