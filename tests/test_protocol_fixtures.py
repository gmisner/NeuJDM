"""Checks the synthetic protocol fixtures against the upstream code. No network."""

import datetime
import json
import shutil
from pathlib import Path
from unittest import mock

import pytest

from jdmtool.common import get_data_dir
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


def _assert_shape(downloader: Downloader, name: str, params: dict) -> None:
    expected = REQUESTS["requests"][name]
    call = downloader.session.get.call_args
    assert call.args[0] == f"{REQUESTS['base_url']}/{expected['path']}"
    assert list(call.kwargs["headers"]) == expected["headers"]
    assert set(call.kwargs["params"]) == set(expected["params"])
    for key, value in params.items():
        assert call.kwargs["params"][key] == value


def test_vectors():
    vector = REQUESTS["vectors"]["cov_check"]
    now = datetime.datetime.fromisoformat(vector["utc"].replace("Z", "+00:00"))
    with mock.patch("jdmtool.downloader.datetime.datetime") as fake:
        fake.now.return_value = now
        assert Downloader.get_cov_check() == (vector["date"], vector["md5_hex"])

    _log_in()
    stored = json.loads((get_data_dir() / "auth.json").read_text(encoding="utf-8"))
    assert stored["pwhash"] == REQUESTS["vectors"]["pwhash"]["base64_md5"]


def test_request_shapes(tmp_path: Path):
    xml = (DATA / "verifylogin_ok.xml").read_bytes()
    downloader = _downloader(xml)
    downloader.login("<username>", "example-password")
    _assert_shape(downloader, "login", {"username": "<username>"})

    shutil.copy(DATA / "getserviceslist_mixed.xml", get_data_dir() / "services.xml")
    nav = load_services()[0]

    downloader = _downloader((DATA / "getserviceslist_mixed.xml").read_bytes())
    downloader.refresh()
    _assert_shape(downloader, "services", {})

    downloader = _downloader(b"x")
    downloader.refresh_keychain()
    _assert_shape(downloader, "keychain", {})

    database = nav.get_databases()[0]
    downloader.download_database(database.params, tmp_path / "db", None, lambda _: None)
    _assert_shape(downloader, "database", database.params)

    sff = nav.get_sffs()[0]
    downloader.download_sff(sff.params, tmp_path / "sff")
    _assert_shape(downloader, "sff", sff.params)

    oem = nav.get_oems()[0]
    downloader.download_oem(oem.params, tmp_path / "oem")
    _assert_shape(downloader, "oem", oem.params)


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
