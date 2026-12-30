"""Deterministic Python-reference oracle for NeuJDM parity fixtures.

This module deliberately exercises only the upstream Python reference in
``src/jdmtool``. Native Swift implementations should compare against the
checked-in JSON produced by this oracle rather than reimplementing the oracle.
"""

from __future__ import annotations

import contextlib
import json
import pathlib
import shutil
import tempfile
import xml.etree.ElementTree as ET
from typing import Any, Iterator
from unittest import mock

from jdmtool.checksum import crc32q_checksum, feat_unlk_checksum, sfx_checksum
from jdmtool.common import get_config_dir, get_data_dir
from jdmtool.downloader import Downloader, DownloaderException
from jdmtool.service import (
    ChartViewService,
    ServiceException,
    SimpleService,
    load_services,
)

PARITY_DIR = pathlib.Path(__file__).resolve().parent
FIXTURES_DIR = PARITY_DIR / "fixtures"
SERVICES_FIXTURE = FIXTURES_DIR / "services" / "services.xml"


@contextlib.contextmanager
def isolated_data_dirs(base: pathlib.Path) -> Iterator[pathlib.Path]:
    """Redirect the Python reference's platform data/config dirs to ``base``."""
    data_dir = base / "data"
    config_dir = base / "config"
    with (
        mock.patch("platformdirs.user_data_dir", return_value=data_dir),
        mock.patch("platformdirs.user_config_dir", return_value=config_dir),
    ):
        get_data_dir.cache_clear()
        get_config_dir.cache_clear()
        try:
            yield data_dir
        finally:
            get_data_dir.cache_clear()
            get_config_dir.cache_clear()


def _relative_download_path(path: pathlib.Path, data_dir: pathlib.Path) -> str:
    return path.relative_to(data_dir).as_posix()


def _media_summary(media: list[ET.Element]) -> list[dict[str, str]]:
    summary = []
    for element in media:
        summary.append(
            {
                child.tag: (child.text or "")
                for child in sorted(element, key=lambda item: item.tag)
            }
        )
    return summary


def summarize_services_from_xml(path: pathlib.Path) -> list[dict[str, Any]]:
    """Copy a services fixture into isolated data dirs and summarize parsed services."""
    with tempfile.TemporaryDirectory(prefix="neujdm-oracle-") as tmp:
        base = pathlib.Path(tmp)
        with isolated_data_dirs(base) as data_dir:
            data_dir.mkdir(parents=True, exist_ok=True)
            shutil.copy(path, data_dir / "services.xml")
            services = load_services()
            summaries: list[dict[str, Any]] = []
            for service in services:
                downloads = []
                for cfg in service.get_databases() + service.get_sffs() + service.get_oems():
                    downloads.append(
                        {
                            "path": _relative_download_path(cfg.dest_path, data_dir),
                            "size": cfg.size,
                            "crc32": cfg.crc32,
                            "params": cfg.params,
                        }
                    )
                summaries.append(
                    {
                        "kind": type(service).__name__,
                        "fingerprint": list(service.get_fingerprint()),
                        "startDate": service.get_start_date().isoformat(),
                        "endDate": service.get_end_date().isoformat(),
                        "coverage": service.get_optional_property("coverage_desc"),
                        "media": _media_summary(service.get_media()),
                        "downloads": downloads,
                    }
                )
            return summaries


def checksum_vectors() -> dict[str, dict[str, Any]]:
    vectors: dict[str, dict[str, Any]] = {}
    for name, data in [
        ("empty", b""),
        ("hello-world", b"hello world"),
        ("fixture-payload", (FIXTURES_DIR / "downloads" / "sample.bin").read_bytes()),
    ]:
        vectors[name] = {
            "length": len(data),
            "crc32q": crc32q_checksum(data),
            "sfx": sfx_checksum(data),
            "featUnlk": feat_unlk_checksum(data),
        }
    return vectors


def reference_error_cases() -> dict[str, str]:
    """Pin reference error behavior on sanitized negative fixtures."""
    cases: dict[str, str] = {}
    with tempfile.TemporaryDirectory(prefix="neujdm-oracle-errors-") as tmp:
        base = pathlib.Path(tmp)
        with isolated_data_dirs(base) as data_dir:
            data_dir.mkdir(parents=True, exist_ok=True)

            root = ET.parse(SERVICES_FIXTURE).getroot()
            simple = SimpleService(root.findall("./service")[0])

            for label, filename in [
                ("empty-filename", ""),
                ("slash-filename", "dir/file.zip"),
                ("backslash-filename", "dir\\file.zip"),
                ("traversal-filename", "../escape.zip"),
            ]:
                service = SimpleService(ET.fromstring(ET.tostring(root.findall("./service")[1])))
                service._xml.find("./filename").text = filename
                try:
                    service.get_database()
                except ServiceException as exc:
                    cases[label] = str(exc)
                else:
                    cases[label] = "NO_ERROR"

            for fixture_name, label in [
                ("invalid-filename.xml", "invalid-filename-fixture"),
                ("unsupported-category.xml", "unsupported-category-fixture"),
                ("missing-file.xml", "missing-file-fixture"),
            ]:
                shutil.copy(FIXTURES_DIR / "services" / fixture_name, data_dir / "services.xml")
                try:
                    for service in load_services():
                        # Parsing succeeds for some fixtures; force download config resolution.
                        service.get_database()
                except ServiceException as exc:
                    cases[label] = str(exc)
                else:
                    cases[label] = "NO_ERROR"

            try:
                (data_dir / "services.xml").unlink()
                load_services()
            except ServiceException as exc:
                cases["missing-services-xml"] = str(exc)
            else:
                cases["missing-services-xml"] = "NO_ERROR"
    return cases


def download_reference_behavior() -> dict[str, dict[str, Any]]:
    """Pin upstream Downloader staging behavior using in-memory fake responses."""
    payload = (FIXTURES_DIR / "downloads" / "sample.bin").read_bytes()
    import binascii

    good_crc = binascii.crc32(payload) & 0xFFFFFFFF
    behavior: dict[str, dict[str, Any]] = {}

    class FakeResponse:
        def __init__(self, chunks: list[bytes], ok: bool = True, status_code: int = 200):
            self._chunks = chunks
            self.ok = ok
            self.status_code = status_code

        def __enter__(self) -> "FakeResponse":
            return self

        def __exit__(self, exc_type, exc, tb) -> None:
            return None

        def iter_content(self, chunk_size: int):
            for chunk in self._chunks:
                yield chunk

        def __str__(self) -> str:
            return f"<FakeResponse status={self.status_code}>"

    class FakeSession:
        def __init__(self, response: FakeResponse):
            self.response = response

        def get(self, *args, **kwargs):
            return self.response

    def run_case(
        name: str,
        response: FakeResponse,
        expected_crc: int | None,
    ) -> dict[str, Any]:
        with tempfile.TemporaryDirectory(prefix="neujdm-oracle-download-") as tmp:
            base = pathlib.Path(tmp)
            with isolated_data_dirs(base) as data_dir:
                data_dir.mkdir(parents=True, exist_ok=True)
                (data_dir / "auth.json").write_text(
                    json.dumps({"username": "test@example.com", "pwhash": "FAKEHASH"}),
                    encoding="utf-8",
                )
                downloads_dir = data_dir / "downloads"
                downloads_dir.mkdir()
                dest = downloads_dir / "payload.bin"
                downloader = Downloader()
                downloader.session = FakeSession(response)  # type: ignore[assignment]
                result: dict[str, Any] = {}
                try:
                    downloader.download_database(
                        params={
                            "unique_service_id": "200001",
                            "service_code": "TESTSHARED",
                            "version": "2501",
                        },
                        dest_path=dest,
                        expected_crc=expected_crc,
                        progress_cb=lambda _: None,
                    )
                except DownloaderException as exc:
                    result["outcome"] = "error"
                    result["errorType"] = "DownloaderException"
                    result["errorContains"] = str(exc).split(":")[0]
                else:
                    result["outcome"] = "success"
                result["finalExists"] = dest.exists()
                result["stageExists"] = (downloads_dir / "payload.bin.download").exists()
                if dest.exists():
                    result["finalBytes"] = len(dest.read_bytes())
                behavior[name] = result

    run_case("success", FakeResponse([payload[:10], payload[10:]]), good_crc)
    run_case("success-without-crc", FakeResponse([payload]), None)
    run_case("crc-mismatch", FakeResponse([payload]), good_crc ^ 0xFFFFFFFF)
    run_case("http-error", FakeResponse([], ok=False, status_code=503), good_crc)
    return behavior


def build_oracle() -> dict[str, Any]:
    account_a = summarize_services_from_xml(
        FIXTURES_DIR / "accounts" / "account-a" / "services.xml"
    )
    account_b = summarize_services_from_xml(
        FIXTURES_DIR / "accounts" / "account-b" / "services.xml"
    )
    return {
        "schemaVersion": 1,
        "generatedBy": "tests/parity/generate_oracle.py",
        "notes": [
            "Expected values produced by the upstream Python reference in src/jdmtool.",
            "Paths are relative to the reference data directory and omit account namespaces.",
            "Native Swift code must preserve these reference semantics where docs/ARCHITECTURE.md does not require stricter behavior.",
        ],
        "services": summarize_services_from_xml(SERVICES_FIXTURE),
        "accountFixtures": {"account-a": account_a, "account-b": account_b},
        "checksums": checksum_vectors(),
        "errorCases": reference_error_cases(),
        "downloadReferenceBehavior": download_reference_behavior(),
    }


def write_oracle(path: pathlib.Path) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(
        json.dumps(build_oracle(), indent=2, sort_keys=False) + "\n",
        encoding="utf-8",
    )
