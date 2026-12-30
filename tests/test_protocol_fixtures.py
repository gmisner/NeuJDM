"""Checks the synthetic protocol fixtures against the upstream code.

Nothing leaves the machine: requests are mocked, or go to a loopback server.
"""

import datetime
import json
import shutil
import threading
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path
from unittest import mock
from urllib.parse import parse_qs, urlsplit

import pytest
import urllib3

from jdmtool.common import get_data_dir
from jdmtool.const import GRM_FEAT_KEY
from jdmtool.downloader import Downloader, DownloaderException
from jdmtool.service import ChartViewService, ServiceException, load_services

DATA = Path(__file__).parent / "data" / "protocol"
REQUESTS = json.loads((DATA / "requests.json").read_text(encoding="utf-8"))


def _response(content: bytes = b""):
    resp = mock.MagicMock(ok=True, content=content, text=content.decode())
    resp.iter_content.return_value = [content]
    resp.__enter__.return_value = resp
    return resp


def _downloader(content: bytes = b"") -> Downloader:
    downloader = Downloader()
    downloader.session = mock.MagicMock()
    downloader.session.get.return_value = _response(content)
    return downloader


def _log_in() -> None:
    xml = (DATA / "verifylogin_ok.xml").read_bytes()
    _downloader(xml).login("<username>", "example-password")


def test_vectors():
    now = datetime.datetime(2026, 1, 2, 3, 4, 5, tzinfo=datetime.timezone.utc)
    with mock.patch("jdmtool.downloader.datetime") as clock:
        clock.datetime.now.return_value = now
        date_and_digest = Downloader.get_cov_check()
    assert date_and_digest == ("Fri Jan 02 03:04:05 2026", "6c7483449035574132ce9123ca4b2e7a")
    vector = REQUESTS["vectors"]["cov_check"]
    assert date_and_digest == (vector["date"], vector["md5_hex"])

    for name, password, pwhash in [
        ("pwhash", "example-password", "zEQ27/FJupdhqqwHs2Ng6g=="),
        ("pwhash_query_encoding", "example-password-38", "cW0JHOn+GV79N/vrzZ5+QQ=="),
    ]:
        vector = REQUESTS["vectors"][name]
        assert (vector["password"], vector["base64_md5"]) == (password, pwhash)
        _downloader((DATA / "verifylogin_ok.xml").read_bytes()).login("<username>", password)
        stored = json.loads((get_data_dir() / "auth.json").read_text(encoding="utf-8"))
        assert stored["pwhash"] == pwhash


@pytest.fixture(name="wire")
def fixture_wire():
    """Point Downloader at a loopback server and record what really gets sent."""
    seen = []
    body = (DATA / "verifylogin_ok.xml").read_bytes()
    services = (DATA / "getserviceslist_mixed.xml").read_bytes()

    class Handler(BaseHTTPRequestHandler):
        def do_GET(self):
            seen.append((self.command, self.path, dict(self.headers)))
            content = services if "getserviceslist" in self.path else body
            self.send_response(200)
            self.send_header("Content-Length", str(len(content)))
            self.end_headers()
            self.wfile.write(content)

        def log_message(self, *args):
            pass

    server = HTTPServer(("127.0.0.1", 0), Handler)
    thread = threading.Thread(target=server.serve_forever, daemon=True)
    thread.start()
    url = f"http://127.0.0.1:{server.server_port}/jsum"
    now = datetime.datetime(2026, 1, 2, 3, 4, 5, tzinfo=datetime.timezone.utc)
    with mock.patch.object(Downloader, "JSUM_URL", url), \
            mock.patch("jdmtool.downloader.datetime") as clock:
        # Patch the module's own reference, so the server's clock stays real.
        clock.datetime.now.return_value = now
        downloader = Downloader()
        downloader.session.trust_env = False  # ignore proxy settings
        yield downloader, seen
    server.shutdown()
    server.server_close()
    thread.join()


COMMON = {
    "jdam_version": "3.16.0.2",
    "client_type": "jdmx_win",
    "cov_check": "6c7483449035574132ce9123ca4b2e7a",
}
LOGIN = {"username": "pilot@example.com", "pwhash": "cW0JHOn+GV79N/vrzZ5+QQ=="}
DATABASE = {"unique_service_id": "900001", "service_code": "FAKE-NAV", "version": "2601"}
SFF = {**DATABASE, "type": "1", "garmin_sec_id": "1", "avionics_id": "0000000F", "filename": "fake_a.sff"}
OEM = {"oem": "FakeOEM", "version": "2601"}


def test_requests_on_the_wire(tmp_path: Path, wire):
    downloader, seen = wire
    downloader.login("pilot@example.com", "example-password-38")
    downloader.refresh()
    downloader.refresh_keychain()
    nav = load_services()[0]
    database, sff, oem = nav.get_databases()[0], nav.get_sffs()[0], nav.get_oems()[0]
    downloader.download_database(database.params, tmp_path / "db", None, lambda _: None)
    downloader.download_sff(sff.params, tmp_path / "sff")
    downloader.download_oem(oem.params, tmp_path / "oem")

    expected = [
        ("login", "verifylogin.php", {**LOGIN, **COMMON}),
        ("services", "getserviceslist.php", {**LOGIN, **COMMON}),
        ("keychain", "downloadgarminkeychainfile", {**LOGIN, **COMMON}),
        ("database", "DownloadJDMService", {**DATABASE, **LOGIN, **COMMON}),
        ("sff", "downloadsff", {**SFF, **LOGIN, **COMMON}),
        ("oem", "DownloadOEMPackage.php", {**OEM, **COMMON}),
    ]
    assert len(seen) == len(expected)
    for (method, target, headers), (name, path, params) in zip(seen, expected):
        url = urlsplit(target)
        assert method == "GET"
        assert url.path == f"/jsum/{path}"
        assert parse_qs(url.query, strict_parsing=True) == {k: [v] for k, v in params.items()}
        assert headers["Date"] == "Fri Jan 02 03:04:05 2026"
        assert headers["User-Agent"] == f"python-urllib3/{urllib3.__version__}"

        # requests.json must describe the same request.
        described = REQUESTS["requests"][name]
        assert (described["method"], described["path"]) == (method, path)
        assert set(described["params"]) == set(params)
        assert described["authenticated"] == ("pwhash" in params)

    # "+" must be escaped; a bare "+" in a query usually decodes as a space.
    encoded = REQUESTS["vectors"]["pwhash_query_encoding"]["query_value"]
    assert f"pwhash={encoded}&" in seen[0][1]


def test_keychain_is_overwritten_in_place():
    """Characterizes upstream: no temp file, and any HTTP 200 body wins."""
    _log_in()
    keychain = get_data_dir() / GRM_FEAT_KEY
    keychain.write_bytes(b"previous keychain")
    inode = keychain.stat().st_ino

    _downloader(b"<error/>").refresh_keychain()

    assert keychain.read_bytes() == b"<error/>"
    assert keychain.stat().st_ino == inode


def test_failures():
    with pytest.raises(DownloaderException, match="Invalid login"):
        _downloader((DATA / "verifylogin_invalid.xml").read_bytes()).login("<username>", "x")

    _log_in()
    with pytest.raises(DownloaderException, match="Synthetic error"):
        _downloader((DATA / "getserviceslist_error.xml").read_bytes()).refresh()
    assert not (get_data_dir() / "services.xml").exists()


def test_discovery():
    shutil.copy(DATA / "getserviceslist_mixed.xml", get_data_dir() / "services.xml")
    nav, card, charts = load_services()

    assert nav.get_fingerprint() == ("900001", "FAKE-NAV", "2601")
    assert nav.get_databases()[0].crc32 == 0x0A1B2C3D
    assert [s.dest_path.name for s in nav.get_sffs()] == ["fake_a.sff", "fake_b.sff"]
    assert nav.get_oems()[0].dest_path.name == "FakeOEM_2601.zip"
    assert card.get_databases()[0].crc32 is None

    # IFR and VFR arrive as two services but upstream merges them into one.
    assert isinstance(charts, ChartViewService)
    assert charts.get_property("coverage_desc") == "Testland IFR, Testland VFR"
    assert charts.get_property("service_type") == "IFR Charts"
    assert [d.params["unique_service_id"] for d in charts.get_databases()] == ["900003", "900004"]


def test_unknown_category_rejects_whole_list():
    (get_data_dir() / "services.xml").write_text(
        "<getserviceslist><service><category>99</category></service></getserviceslist>",
        encoding="utf-8",
    )
    with pytest.raises(ServiceException, match="Unsupported service category"):
        load_services()
