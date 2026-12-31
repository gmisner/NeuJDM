# Subscription discovery (issue #5)

`SubscriptionCatalog` parses a `getserviceslist.php` response for one account.
It does not fetch or save anything. The protocol map is `UPSTREAM.md` in this
folder (PR #20), and every fixture here is synthetic.

## Contract for later issues

- `ServiceOffering` is the unit to review and download. Don't act on a member on
  its own. If `requiresReview` is true, don't download or transfer it (#6, #7).
- `ServiceIdentity` is account, `unique_service_id`, `service_code` and
  `serial_number`. It leaves out the version. #6 stores each reviewed identity
  with its `ServiceClassification` and passes them back as `known`. With nothing
  stored, everything needs review.
- A changed identity reads as a new service. A changed category, type, avionics
  or coverage under the same identity needs review again.
- `ProviderDate` has no time zone, because the provider's is unverified. #9 has
  to decide how to compare it with the clock.

## Fails closed on

Unknown category, missing or invalid fields, repeated fields, duplicate
identities, one `unique_service_id` on different services, chart bundles with
mixed service types or dates, and entity declarations. One bad service does not
drop the rest. A malformed response or a `response_code` other than `0x0` throws.

Every mixed bundle stays blocked, as `UPSTREAM.md` asks. The architecture says
"mixed policy", so #6 may want to revisit that once policies exist.

## Not done

- Fetching and keeping the last good copy. The fetch has to respect
  `AuthService`'s rejected state, which needs a change to the auth code.
- Live access. It stays gated, and all work so far uses synthetic fixtures.

## License scope (for #6)

As reported by the owner on 2026-12-31: the subscription for the owner's
aircraft is licensed for ChartView, terrain, SafeTaxi, airport data, navigation
data and obstacles, and third-party client use is allowed.

A license says nothing about G5000 compatibility, which still needs its own
validation (see the architecture).

Being licensed does not approve a service. The real `service_type` values for
these are unverified, so nothing maps them automatically, and the owner's
sectional chart exclusion in the architecture still applies.
- Download artifacts (filename, size, CRC, SFF, OEM, media). That's #7, which
  also has to validate any server string used in a path.
- Stability of identifiers, field values and bundle shape against real
  responses is unverified.
