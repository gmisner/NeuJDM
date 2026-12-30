"""Parity, isolation, policy and integrity tests for issue #15.

These tests are deterministic, offline, and use only sanitized fixtures. They
exercise the upstream Python reference oracle and validate the native contract
fixtures that future Swift core tests must consume.
"""

from __future__ import annotations

import binascii
import hashlib
import json
import pathlib
import shutil
import sys
import tempfile
import xml.etree.ElementTree as ET

import pytest

PARITY_DIR = pathlib.Path(__file__).resolve().parent
REPO_ROOT = PARITY_DIR.parents[1]
FIXTURES_DIR = PARITY_DIR / "fixtures"
EXPECTED_ORACLE = PARITY_DIR / "expected" / "reference_oracle.json"

if str(PARITY_DIR) not in sys.path:
    sys.path.insert(0, str(PARITY_DIR))

from oracle_support import (  # noqa: E402
    build_oracle,
    isolated_data_dirs,
)

from jdmtool.common import get_data_dir  # noqa: E402
from jdmtool.downloader import Downloader, DownloaderException  # noqa: E402
from jdmtool.service import ChartViewService, ServiceException, SimpleService, load_services  # noqa: E402

FIXTURE_FILES = sorted(
    p.relative_to(FIXTURES_DIR).as_posix()
    for p in FIXTURES_DIR.rglob("*")
    if p.is_file() and p.name != "manifest.json"
)


def _load_json(relative: str) -> dict:
    return json.loads((FIXTURES_DIR / relative).read_text(encoding="utf-8"))


def test_fixture_inventory_is_sanitized_and_manifested():
    manifest = _load_json("manifest.json")
    listed = {entry["path"]: entry for entry in manifest["files"]}
    assert sorted(listed) == FIXTURE_FILES

    for relative, entry in listed.items():
        data = (FIXTURES_DIR / relative).read_bytes()
        assert entry["bytes"] == len(data)
        assert entry["sha256"] == hashlib.sha256(data).hexdigest()

    forbidden_fragments = [
        "jsum.jeppesen.com",
        "@jeppesen.com",
        "@garmin.com",
        "BEGIN PRIVATE KEY",
        "BEGIN RSA PRIVATE KEY",
        "AKIA",
        "auth.json",
    ]
    for relative in FIXTURE_FILES:
        text = (FIXTURES_DIR / relative).read_text(encoding="utf-8")
        for fragment in forbidden_fragments:
            assert fragment not in text, f"{fragment!r} found in {relative}"
        if relative.endswith((".json", ".xml")):
            assert "pwhash" not in text.lower(), f"password hash material in {relative}"

    for relative in FIXTURE_FILES:
        path = FIXTURES_DIR / relative
        if relative.endswith(".json"):
            json.loads(path.read_text(encoding="utf-8"))
        elif relative.endswith(".xml"):
            ET.parse(path)


def test_fixture_source_metadata_and_contracts_are_complete():
    policy = _load_json("contracts/policy_cases.json")
    assert policy["contract"] == "policy-enforcement"
    assert policy["status"] == "draft-for-issue-6"
    assert set(policy["policies"]) == {"automatic", "manual_only", "excluded", "unknown"}
    assert set(policy["boundaries"]) == {
        "scheduled_download",
        "user_download",
        "cached_transfer",
        "bulk_transfer",
        "transfer_commit",
    }
    case_ids = [case["id"] for case in policy["cases"]]
    assert len(case_ids) == len(set(case_ids))
    exercised = {(case["policy"], case["boundary"]) for case in policy["cases"]}
    for boundary in ["scheduled_download", "user_download", "transfer_commit"]:
        for state in ["automatic", "manual_only", "excluded", "unknown"]:
            assert (state, boundary) in exercised, f"missing policy case {state}/{boundary}"
    for case in policy["cases"]:
        if case["policy"] == "excluded":
            assert case["expected"].startswith("block")
        if case["policy"] == "unknown":
            assert case["expected"].startswith("block")
        if case.get("condition") == "no_explicit_account_selection":
            assert case["expected"].startswith("block")
    assert any("Bundles mixing policies" in invariant for invariant in policy["invariants"])
    assert any("No per-aircraft" in invariant for invariant in policy["invariants"])

    isolation = _load_json("contracts/account_isolation_cases.json")
    assert isolation["contract"] == "account-isolation"
    account_ids = [account["id"] for account in isolation["accounts"]]
    assert len(account_ids) == 2
    assert len(set(account_ids)) == 2
    for account in isolation["accounts"]:
        assert (FIXTURES_DIR / account["servicesFixture"]).is_file()
    assert set(isolation["namespaces"]) == {
        "credentials",
        "session",
        "metadata",
        "downloads",
        "history",
        "logs",
    }
    assert any("explicit account" in item for item in isolation["requiredBehaviors"])

    integrity = _load_json("contracts/download_integrity_cases.json")
    assert integrity["contract"] == "download-integrity-and-failure"
    integrity_ids = [case["id"] for case in integrity["cases"]]
    assert len(integrity_ids) == len(set(integrity_ids))
    expected_cases = {
        "success-with-crc-and-size",
        "success-without-optional-crc",
        "size-mismatch",
        "crc-mismatch",
        "truncated-stream",
        "http-error",
        "auth-failure",
        "interrupted-stage-resume-or-restart",
        "duplicate-job-deduplication",
        "excluded-service-download-boundary",
    }
    assert expected_cases.issubset(set(integrity_ids))
    payload = integrity["fixturePayload"]
    payload_bytes = (FIXTURES_DIR / payload["path"]).read_bytes()
    assert payload["size"] == len(payload_bytes) == 42
    assert payload["crc32Hex"] == f"{binascii.crc32(payload_bytes) & 0xFFFFFFFF:08x}"
    assert payload["sha256"] == hashlib.sha256(payload_bytes).hexdigest()


def test_checked_in_reference_oracle_matches_current_python_reference():
    expected = json.loads(EXPECTED_ORACLE.read_text(encoding="utf-8"))
    actual = build_oracle()
    assert actual == expected, (
        "Reference behavior changed. Review the diff, then regenerate with "
        "`PYTHONPATH=src python3 tests/parity/generate_oracle.py`."
    )


def test_reference_services_parity_summary():
    oracle = json.loads(EXPECTED_ORACLE.read_text(encoding="utf-8"))
    services = oracle["services"]
    assert [service["kind"] for service in services] == [
        "SimpleService",
        "SimpleService",
        "ChartViewService",
    ]
    g1000, gns, charts = services

    assert g1000["fingerprint"] == ["123456", "TEST12345", "2401"]
    assert g1000["startDate"] == "2024-01-01T00:00:00"
    assert g1000["endDate"] == "2024-01-31T23:59:59"
    assert [download["path"] for download in g1000["downloads"]] == [
        "downloads/navdata_g1000.zip",
        "downloads/sff/123456_2401/sff_one.bin",
        "downloads/sff/123456_2401/sff_two.bin",
        "downloads/oem/Garmin_2401.zip",
    ]
    assert g1000["downloads"][0]["size"] == 1234
    assert g1000["downloads"][0]["crc32"] == 0x1A2B3C4D
    assert len(g1000["media"]) == 2

    assert gns["fingerprint"] == ["100001", "TESTGNS001", "2402"]
    assert gns["downloads"][0]["crc32"] is None
    assert gns["downloads"][0]["size"] == 2048

    assert charts["fingerprint"] == ["300001", "TESTCHART01", "2401"]
    assert charts["coverage"] == "Americas, Europe"
    assert [download["path"] for download in charts["downloads"]] == [
        "downloads/chart_americas.zip",
        "downloads/chart_europe.zip",
    ]


def test_reference_rejects_filename_traversal_and_missing_fields():
    oracle = json.loads(EXPECTED_ORACLE.read_text(encoding="utf-8"))
    errors = oracle["errorCases"]
    assert errors["empty-filename"].startswith("Bad filename")
    assert errors["slash-filename"].startswith("Bad filename")
    assert errors["backslash-filename"].startswith("Bad filename")
    assert errors["traversal-filename"].startswith("Bad filename")
    assert errors["unsupported-category-fixture"].startswith("Unsupported service category")
    assert errors["missing-file-fixture"].startswith("Missing")
    assert errors["missing-services-xml"] == "Need to refresh the services first"
    assert all(value != "NO_ERROR" for value in errors.values())


def test_reference_checksum_vectors():
    oracle = json.loads(EXPECTED_ORACLE.read_text(encoding="utf-8"))
    checksums = oracle["checksums"]
    assert checksums["hello-world"]["crc32q"] == 0x13AA9356
    assert checksums["hello-world"]["sfx"] == 0xCD5FD321
    assert checksums["hello-world"]["featUnlk"] == 0xF2B5EE7A
    assert checksums["fixture-payload"]["crc32q"] == 3133171736


def test_reference_download_staging_and_failure_behavior():
    oracle = json.loads(EXPECTED_ORACLE.read_text(encoding="utf-8"))
    behavior = oracle["downloadReferenceBehavior"]
    assert behavior["success"] == {
        "outcome": "success",
        "finalExists": True,
        "stageExists": False,
        "finalBytes": 42,
    }
    assert behavior["success-without-crc"] == behavior["success"]
    assert behavior["crc-mismatch"] == {
        "outcome": "error",
        "errorType": "DownloaderException",
        "errorContains": "Invalid checksum",
        "finalExists": False,
        "stageExists": True,
    }
    assert behavior["http-error"] == {
        "outcome": "error",
        "errorType": "DownloaderException",
        "errorContains": "Unexpected response",
        "finalExists": False,
        "stageExists": False,
    }


class _FakeResponse:
    def __init__(self, text: str = "", content: bytes = b"", ok: bool = True, status_code: int = 200):
        self.text = text
        self.content = content
        self.ok = ok
        self.status_code = status_code

    def __enter__(self):
        return self

    def __exit__(self, exc_type, exc, tb):
        return None

    def __str__(self) -> str:
        return f"<FakeResponse status={self.status_code}>"


class _FakeSession:
    def __init__(self, response: _FakeResponse):
        self.response = response
        self.calls: list[dict] = []

    def get(self, url, **kwargs):
        self.calls.append({"url": url, **kwargs})
        return self.response


def test_missing_credentials_fail_before_network(monkeypatch):
    with tempfile.TemporaryDirectory(prefix="neujdm-no-auth-") as tmp:
        with isolated_data_dirs(pathlib.Path(tmp)) as data_dir:
            data_dir.mkdir(parents=True, exist_ok=True)
            downloader = Downloader()
            fake_session = _FakeSession(_FakeResponse())
            downloader.session = fake_session  # type: ignore[assignment]
            with pytest.raises(DownloaderException, match="Not logged in"):
                downloader.download_database(
                    params={},
                    dest_path=data_dir / "downloads" / "payload.bin",
                    expected_crc=None,
                    progress_cb=lambda _: None,
                )
            assert fake_session.calls == []


def test_failed_refresh_does_not_replace_cached_services_xml(monkeypatch):
    with tempfile.TemporaryDirectory(prefix="neujdm-refresh-fail-") as tmp:
        with isolated_data_dirs(pathlib.Path(tmp)) as data_dir:
            data_dir.mkdir(parents=True, exist_ok=True)
            (data_dir / "auth.json").write_text(
                json.dumps({"username": "test@example.com", "pwhash": "FAKEHASH"}),
                encoding="utf-8",
            )
            services_path = data_dir / "services.xml"
            services_path.write_text("<previous>kept</previous>", encoding="utf-8")
            response = _FakeResponse(
                text=(
                    "<getserviceslist>"
                    "<response_code>0x1</response_code>"
                    "<response_text>Synthetic denial</response_text>"
                    "</getserviceslist>"
                )
            )
            downloader = Downloader()
            fake_session = _FakeSession(response)
            downloader.session = fake_session  # type: ignore[assignment]
            with pytest.raises(DownloaderException, match="Synthetic denial"):
                downloader.refresh()
            assert services_path.read_text(encoding="utf-8") == "<previous>kept</previous>"
            assert len(fake_session.calls) == 1
            assert fake_session.calls[0]["url"].startswith("https://jsum.jeppesen.com/")
            assert "pwhash" in fake_session.calls[0]["params"]
            # Ensure test traffic was fully stubbed; only the synthetic URL was passed to the fake session.
            assert downloader.session is fake_session


def test_failed_login_does_not_write_credentials_file():
    with tempfile.TemporaryDirectory(prefix="neujdm-login-fail-") as tmp:
        with isolated_data_dirs(pathlib.Path(tmp)) as data_dir:
            data_dir.mkdir(parents=True, exist_ok=True)
            response = _FakeResponse(
                text=(
                    "<getserviceslist>"
                    "<login_valid>FALSE</login_valid>"
                    "</getserviceslist>"
                )
            )
            downloader = Downloader()
            fake_session = _FakeSession(response)
            downloader.session = fake_session  # type: ignore[assignment]
            with pytest.raises(DownloaderException, match="Invalid login"):
                downloader.login("test@example.com", "not-a-real-password")
            assert not (data_dir / "auth.json").exists()
            assert len(fake_session.calls) == 1
            assert fake_session.calls[0]["params"]["username"] == "test@example.com"


def test_reference_has_no_account_isolation_and_fixtures_share_identity():
    """Document the intentional divergence: native core must namespace by account."""
    oracle = json.loads(EXPECTED_ORACLE.read_text(encoding="utf-8"))
    account_a = oracle["accountFixtures"]["account-a"]
    account_b = oracle["accountFixtures"]["account-b"]
    assert len(account_a) == len(account_b) == 1
    assert account_a[0]["fingerprint"] == account_b[0]["fingerprint"]
    assert account_a[0]["downloads"][0]["path"] == account_b[0]["downloads"][0]["path"]

    isolation = _load_json("contracts/account_isolation_cases.json")
    shared = isolation["sharedServiceIdentity"]
    assert account_a[0]["fingerprint"] == [
        shared["unique_service_id"],
        shared["service_code"],
        shared["version"],
    ]
    assert account_a[0]["downloads"][0]["path"].endswith(shared["filename"])


def test_load_services_uses_isolated_data_dir_fixture():
    with tempfile.TemporaryDirectory(prefix="neujdm-load-") as tmp:
        with isolated_data_dirs(pathlib.Path(tmp)) as data_dir:
            data_dir.mkdir(parents=True, exist_ok=True)
            shutil.copy(FIXTURES_DIR / "services" / "services.xml", data_dir / "services.xml")
            assert data_dir == get_data_dir()
            services = load_services()
            assert [type(service) for service in services] == [
                SimpleService,
                SimpleService,
                ChartViewService,
            ]
