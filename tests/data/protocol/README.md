# Protocol fixtures

Everything here is hand-written and fake. None of it was captured from a server,
and none of it holds a real account, credential, tail number or System ID.

The XML only contains elements that the upstream Python reads (plus `category`
variants). Real responses probably have more elements, and the root element name
of the login response is a guess (upstream never checks it). Don't treat these
as proof of what the provider sends. See `docs/protocol/UPSTREAM.md`.

`requests.json` records the request shape upstream builds. Values in `<angle
brackets>` are placeholders. `tests/test_protocol_fixtures.py` checks all of
this against the upstream code without any network access.
