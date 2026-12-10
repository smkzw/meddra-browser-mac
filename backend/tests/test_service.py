"""Tests for the local service: pure helpers, the App layer and a real loopback HTTP server.

Run from the repository root::

    PYTHONPATH=backend python3 -B -m unittest tests.test_service -v
"""

from __future__ import annotations

import base64
import http.client
import json
import os
import shutil
import socket
import tempfile
import threading
import time
import unittest
from pathlib import Path
from unittest.mock import patch

from . import fixture
from meddra_browser import coding
from meddra_browser import dictionary as dic
from meddra_browser import engine as eng
from meddra_browser import service

HOST = service.HOST
JSON_HEADERS = {"Content-Type": "application/json"}
SEARCH_LEVELS = ["SOC", "HLGT", "HLT", "PT", "LLT", "SMQ"]
TERM_COUNTS = [{"level": "SOC", "n": 4}, {"level": "HLGT", "n": 5}, {"level": "HLT", "n": 12},
               {"level": "PT", "n": 15}, {"level": "LLT", "n": 53}]
CODED_HEADER = ("术语类型,原文术语,编码状态,词典版本,索引签名,PT代码,PT中文,PT英文,LLT代码,LLT中文,LLT英文,"
                "匹配方式,匹配分,备注,表单编号,受试者编号,来源Sheet,来源列,来源行")
IMPORT_CSV = ("表单编号,受试者编号,不良事件名称(AETERM)\n"
              "F1,S01,头痛\nF1,S01,头痛\nF2,S02,rhabdomyolisys\nF2,S03,zzzqqq\nF3,S04,=SUM(A1)\n").encode("utf-8")
# Confirmed coding decisions for the listing above: two accepted terms, one rejected, one pending.
DECISIONS = {
    "AE|头痛": {"status": "accepted", "llt": {"code": "90000305"}, "pt": {"code": "90000305"}},
    "AE|rhabdomyolisys": {"status": "accepted", "llt": {"code": "90000303"}, "pt": {"code": "90000303"}},
    "AE|zzzqqq": {"status": "rejected"},
    "AE|=SUM(A1)": {"status": "pending"},
}


def serve(app: service.App) -> service.Server:
    """A real server on an ephemeral port; tests must stop() it when done."""
    listener = socket.socket()
    listener.bind((HOST, 0))
    listener.listen()
    server = service.Server(listener, app)
    threading.Thread(target=server.serve_forever, kwargs={"poll_interval": 0.05}, daemon=True, name="test-http").start()
    return server


def stop(server: service.Server) -> None:
    server.shutdown()
    server.server_close()


def call(port: int, method: str, path: str, *, body=None, raw=None, headers=None):
    """One HTTP round trip: (status, headers dict, body bytes)."""
    conn = http.client.HTTPConnection(HOST, port, timeout=10)
    try:
        payload = raw if raw is not None else (json.dumps(body, ensure_ascii=False).encode("utf-8") if body is not None else None)
        conn.request(method, path, body=payload, headers=dict(headers or {}))
        response = conn.getresponse()
        return response.status, dict(response.headers.items()), response.read()
    finally:
        conn.close()


def call_json(port: int, method: str, path: str, **kwargs):
    status, headers, data = call(port, method, path, **kwargs)
    return status, headers, (json.loads(data) if data else None)


def raw_exchange(port: int, payload: bytes, timeout: float = 5.0) -> bytes:
    """Send bytes verbatim and read everything until the server closes the connection."""
    with socket.create_connection((HOST, port), timeout=timeout) as sock:
        sock.sendall(payload)
        sock.shutdown(socket.SHUT_WR)
        out = b""
        while True:
            chunk = sock.recv(65536)
            if not chunk:
                break
            out += chunk
    return out


def wait_until(action, timeout: float = 15.0, interval: float = 0.05):
    """Poll a short action until it returns a truthy result or the deadline passes."""
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        result = action()
        if result:
            return result
        time.sleep(interval)
    raise AssertionError(f"condition not met within {timeout:g}s")


def body_of(payload=None) -> service.Body:
    return service.Body(json.dumps(payload, ensure_ascii=False).encode("utf-8") if payload is not None else b"")


def app_call(app: service.App, method: str, path: str, query: dict | None = None, payload=None):
    """One App.api round trip: the parsed result, or ApiError raised."""
    return app.api(method, path, query or {}, body_of(payload))


def app_raw(app: service.App, method: str, path: str, query: dict | None = None, data: bytes = b"", kind: str = ""):
    return app.api(method, path, query or {}, service.Body(data, kind))


def fixture_root() -> Path:
    return Path(os.environ["MEDDRA_SOURCE_ROOT"])


# ---- module-wide fixtures: one dictionary, one ready index, one shared server ----------------------

_DICTIONARY = None
_APP: service.App | None = None
_SERVER: service.Server | None = None
_DIST: Path | None = None
_REAL_DIST = None


def setUpModule() -> None:
    global _DICTIONARY, _APP, _SERVER, _DIST, _REAL_DIST
    _DICTIONARY = fixture.Dictionary()
    _DICTIONARY.__enter__()
    _REAL_DIST = service.DIST
    _DIST = Path(tempfile.mkdtemp(prefix="meddra-test-dist-"))
    (_DIST / "index.html").write_text('<div id="root"></div>', encoding="utf-8")
    service.DIST = _DIST
    _APP = service.App("portable", "m" * 32)
    release = _APP.library.release()
    eng.build(release, dic.synonym_files(release))  # synchronous, so every later test finds the index ready
    _SERVER = serve(_APP)


def tearDownModule() -> None:
    stop(_SERVER)
    service.DIST = _REAL_DIST
    shutil.rmtree(_DIST, ignore_errors=True)
    _DICTIONARY.__exit__(None, None, None)


class ModuleServerTest(unittest.TestCase):
    """A case that talks HTTP to the module-wide server."""

    @property
    def port(self) -> int:
        return _SERVER.server_port

    def call(self, method: str, path: str, **kwargs):
        return call(self.port, method, path, **kwargs)

    def json_call(self, method: str, path: str, **kwargs):
        return call_json(self.port, method, path, **kwargs)


class OwnServerMixin:
    """Subclasses run one server of their own for the whole class."""

    server: service.Server | None = None

    @property
    def port(self) -> int:
        return type(self).server.server_port

    def call(self, method: str, path: str, **kwargs):
        return call(self.port, method, path, **kwargs)

    def json_call(self, method: str, path: str, **kwargs):
        return call_json(self.port, method, path, **kwargs)


# ---- pure helpers -----------------------------------------------------------------------------------


class PureHelperTests(unittest.TestCase):
    """The argument helpers and header parsers behind the routes."""

    def test_bound_returns_default_on_none_and_empty(self) -> None:
        self.assertEqual(service._bound(None, 60, 1, 500, "n"), 60)
        self.assertEqual(service._bound("", 60, 1, 500, "n"), 60)
        self.assertEqual(service._bound("42", 60, 1, 500, "n"), 42)
        self.assertEqual(service._bound(42, 60, 1, 500, "n"), 42)

    def test_bound_rejects_non_integer_with_400(self) -> None:
        with self.assertRaises(service.ApiError) as caught:
            service._bound("abc", 60, 1, 500, "limit")
        self.assertEqual(caught.exception.status, 400)
        self.assertEqual(caught.exception.detail, "limit 必须是整数")

    def test_bound_rejects_out_of_range_with_400(self) -> None:
        with self.assertRaises(service.ApiError) as caught:
            service._bound(0, 60, 1, 500, "limit")
        self.assertEqual(caught.exception.status, 400)
        self.assertEqual(caught.exception.detail, "limit 必须在 1 到 500 之间")
        with self.assertRaises(service.ApiError) as caught:
            service._bound(501, 60, 1, 500, "limit")
        self.assertIn("1 到 500", caught.exception.detail)

    def test_strings_accepts_none_and_string_lists(self) -> None:
        self.assertEqual(service._strings(None, "levels"), [])
        self.assertEqual(service._strings(["PT", "LLT"], "levels"), ["PT", "LLT"])

    def test_strings_rejects_non_arrays_and_foreign_items(self) -> None:
        for value in ("PT", ["PT", 1], {"PT": 1}):
            with self.assertRaises(service.ApiError) as caught:
                service._strings(value, "levels")
            self.assertEqual(caught.exception.status, 400)
            self.assertEqual(caught.exception.detail, "levels 必须是字符串数组")

    def test_flag_defaults_on_none_and_empty(self) -> None:
        self.assertTrue(service._flag(None, True))
        self.assertTrue(service._flag("", True))  # the default wins, not the truthiness of ""
        self.assertFalse(service._flag("", False))
        self.assertTrue(service._flag(True, False))
        self.assertFalse(service._flag(False, True))

    def test_flag_truthy_strings_case_insensitive(self) -> None:
        for text in ("1", "true", "Yes", "ON"):
            self.assertTrue(service._flag(text), text)
        for text in ("0", "false", "off", "no", "anything"):
            self.assertFalse(service._flag(text), text)

    def test_csv_prepends_bom_and_disposition(self) -> None:
        reply = service._csv("a,b\n1,2\n", "report", "fallback.csv")
        self.assertIsInstance(reply, service.Reply)
        self.assertEqual(reply.status, 200)
        self.assertEqual(reply.body, "\ufeffa,b\n1,2\n".encode("utf-8"))
        self.assertEqual(reply.content_type, "text/csv; charset=utf-8")
        self.assertEqual(reply.headers["Content-Disposition"], 'attachment; filename="report.csv"; filename*=UTF-8\'\'report.csv')

    def test_csv_empty_text_yields_empty_body(self) -> None:
        reply = service._csv("", "", "fallback.csv")
        self.assertEqual(reply.body, b"")
        self.assertEqual(reply.headers["Content-Disposition"], coding.attachment("", "fallback.csv"))

    def test_hostname_strips_port_and_ipv6_brackets(self) -> None:
        self.assertEqual(service._hostname("127.0.0.1:8765"), "127.0.0.1")
        self.assertEqual(service._hostname("[::1]:8765"), "::1")
        self.assertEqual(service._hostname("[::1]"), "::1")
        self.assertEqual(service._hostname("LOCALHOST:80"), "localhost")
        self.assertEqual(service._hostname(""), "")

    def test_authority_parses_scheme_host_port(self) -> None:
        self.assertEqual(service._authority("http://127.0.0.1:8765/x"), ("http", "127.0.0.1", 8765))
        self.assertEqual(service._authority("https://[::1]:8443"), ("https", "::1", 8443))
        self.assertEqual(service._authority("HTTP://EVIL.Example"), ("http", "evil.example", None))

    def test_authority_rejects_null_and_opaque_values(self) -> None:
        self.assertIsNone(service._authority("null"))
        self.assertIsNone(service._authority(""))
        self.assertIsNone(service._authority("file:///tmp/x"))
        self.assertIsNone(service._authority("mailto:a@b"))
        self.assertIsNone(service._authority("http://bad:port/x"))  # unparseable port

    def test_same_authority_compares_scheme_host_and_port(self) -> None:
        self.assertTrue(service._same_authority("127.0.0.1:8765", "http://127.0.0.1:8765"))
        self.assertTrue(service._same_authority("127.0.0.1", "http://127.0.0.1"))  # both default to port 80
        self.assertTrue(service._same_authority("[::1]:8765", "http://[::1]:8765"))
        self.assertFalse(service._same_authority("127.0.0.1:8765", "http://127.0.0.1:9999"))
        self.assertFalse(service._same_authority("127.0.0.1:8765", "https://127.0.0.1:8765"))
        self.assertFalse(service._same_authority("127.0.0.1:8765", "null"))


# ---- the App routing table --------------------------------------------------------------------------


class RoutingLayerTests(unittest.TestCase):
    """How App.api matches paths and methods, checked without a dictionary round trip."""

    def test_unknown_api_path_is_404(self) -> None:
        with self.assertRaises(service.ApiError) as caught:
            app_call(_APP, "GET", "/api/nope")
        self.assertEqual(caught.exception.status, 404)
        self.assertEqual(caught.exception.detail, "API路径不存在")

    def test_wrong_segment_count_is_404(self) -> None:
        with self.assertRaises(service.ApiError) as caught:
            app_call(_APP, "GET", "/api/details/PT")
        self.assertEqual(caught.exception.status, 404)

    def test_wrong_method_is_405_with_allow_header(self) -> None:
        with self.assertRaises(service.ApiError) as caught:
            app_call(_APP, "DELETE", "/api/source-roots")
        self.assertEqual(caught.exception.status, 405)
        self.assertEqual(caught.exception.headers["Allow"], "GET, HEAD, POST")

    def test_post_only_route_allows_only_post(self) -> None:
        with self.assertRaises(service.ApiError) as caught:
            app_call(_APP, "DELETE", "/api/search")
        self.assertEqual(caught.exception.headers["Allow"], "POST")

    def test_head_runs_get_routes(self) -> None:
        result = app_call(_APP, "HEAD", "/api/releases")
        self.assertIn("releases", result)

    def test_literal_route_wins_over_placeholder(self) -> None:
        result = app_call(_APP, "GET", "/api/smq/search", query={"query": ["2000"]})
        self.assertIn("results", result)


# ---- bootstrap, status, releases, source roots ------------------------------------------------------


class ApiMetaTests(unittest.TestCase):
    """The start-up and settings endpoints."""

    def test_bootstrap_has_runtime_levels_roots_index_dictionary(self) -> None:
        boot = app_call(_APP, "GET", "/api/bootstrap")
        self.assertEqual(set(boot), {"runtime", "releases", "search_levels", "roots", "index", "dictionary"})
        self.assertEqual(boot["search_levels"], SEARCH_LEVELS)
        runtime = boot["runtime"]
        self.assertEqual(set(runtime), {"app_name", "version", "distribution_mode", "instance_id", "shutdown_available"})
        self.assertEqual(runtime["app_name"], "MedDRA Browser")
        self.assertEqual(runtime["distribution_mode"], "portable")
        self.assertFalse(runtime["shutdown_available"])
        self.assertEqual(boot["index"]["state"], "ready")
        self.assertEqual(boot["dictionary"]["version"], "9.9")
        self.assertIsInstance(boot["roots"], list)

    def test_bootstrap_answers_about_the_version_it_was_asked_of(self) -> None:
        # While an index builds, the workbench polls the version it shows: the answer must be about that version.
        ready = app_call(_APP, "GET", "/api/bootstrap", {"version": ["9.9"]})
        self.assertEqual((ready["index"]["version"], ready["index"]["state"]), ("9.9", "ready"))
        self.assertEqual(ready["dictionary"]["version"], "9.9")
        missing = app_call(_APP, "GET", "/api/bootstrap", {"version": ["99.0"]})
        self.assertIsNone(missing["dictionary"])  # never another version's dictionary under this name
        self.assertEqual((missing["index"]["version"], missing["index"]["state"]), (None, "pending"))
        self.assertTrue(missing["index"]["message"])

    def test_status_reports_counts_identity_and_versions(self) -> None:
        status = app_call(_APP, "GET", "/api/status")
        self.assertEqual(status["version"], "9.9")
        self.assertEqual(status["available_languages"], ["en", "zh"])
        self.assertEqual(status["term_counts"], TERM_COUNTS)
        self.assertEqual(status["smq_count"], 3)
        self.assertEqual(status["skipped_rows"], 0)
        self.assertEqual(set(status["index_identity"]), {"version", "available_languages", "source_signature", "index_signature_version"})
        self.assertEqual(status["search_levels"], SEARCH_LEVELS)
        versions = [row["version"] for row in status["available_versions"]]
        self.assertIn("9.9", versions)
        row = next(row for row in status["available_versions"] if row["version"] == "9.9")
        self.assertTrue(row["complete"])
        self.assertEqual(row["available_languages"], ["en", "zh"])
        self.assertEqual(row["missing_languages"], [])

    def test_status_of_unknown_version_is_404(self) -> None:
        with self.assertRaises(service.ApiError) as caught:
            app_call(_APP, "GET", "/api/status", query={"version": ["8.8"]})
        self.assertEqual(caught.exception.status, 404)
        self.assertEqual(caught.exception.detail["error"], "version_not_found")

    def test_index_status_of_unknown_version_is_404(self) -> None:
        with self.assertRaises(service.ApiError) as caught:
            app_call(_APP, "GET", "/api/index-status", query={"version": ["8.8"]})
        self.assertEqual(caught.exception.status, 404)
        self.assertEqual(caught.exception.detail["error"], "version_not_found")

    def test_index_status_of_ready_index_is_ready(self) -> None:
        state = app_call(_APP, "GET", "/api/index-status")
        self.assertEqual(state["state"], "ready")
        self.assertEqual(state["version"], "9.9")
        self.assertEqual(state["percent"], 100)
        self.assertIn("processed_rows", state)
        self.assertIn("total_rows", state)

    def test_releases_list_fixture_version(self) -> None:
        data = app_call(_APP, "GET", "/api/releases")
        self.assertEqual(data["search_levels"], SEARCH_LEVELS)
        row = next(row for row in data["releases"] if row["version"] == "9.9")
        self.assertEqual(set(row), {"version", "complete", "usable", "available_languages", "missing_languages"})
        self.assertTrue(row["complete"])

    def test_source_roots_hide_local_paths(self) -> None:
        data = app_call(_APP, "GET", "/api/source-roots")
        self.assertTrue(data["roots"])
        for root in data["roots"]:
            self.assertEqual(set(root), {"id", "label", "exists", "release_count", "releases"})
            self.assertTrue(root["exists"])
        self.assertTrue(any("MedDRA 9.9" in root["label"] for root in data["roots"]))

    def test_add_source_root_returns_added_and_persists_file(self) -> None:
        data = app_call(_APP, "POST", "/api/source-roots", payload={"path": str(fixture_root())})
        self.assertEqual(data["status"], "added")
        self.assertEqual(data["label"], fixture_root().name)
        self.assertTrue(any(row["version"] == "9.9" for row in data["releases"]))
        saved = json.loads(dic.roots_file().read_text(encoding="utf-8"))
        self.assertIn(fixture_root().resolve(), [Path(row["path"]) for row in saved])  # add_source_root resolves links

    def test_add_source_root_rejects_missing_directory(self) -> None:
        with self.assertRaises(service.ApiError) as caught:
            app_call(_APP, "POST", "/api/source-roots", payload={"path": "/definitely/not/here"})
        self.assertEqual(caught.exception.status, 400)
        self.assertEqual(caught.exception.detail, "目录不存在或不可读取")

    def test_add_source_root_rejects_directory_without_dictionary(self) -> None:
        empty = Path(tempfile.mkdtemp(prefix="meddra-no-dict-"))
        try:
            with self.assertRaises(service.ApiError) as caught:
                app_call(_APP, "POST", "/api/source-roots", payload={"path": str(empty)})
            self.assertEqual(caught.exception.status, 400)
            self.assertIn("未在所选文件夹", caught.exception.detail)
        finally:
            shutil.rmtree(empty, ignore_errors=True)


# ---- search and advanced search ---------------------------------------------------------------------


class ApiSearchTests(unittest.TestCase):
    """POST /api/search validation and result shapes."""

    def test_search_exact_pt_headache(self) -> None:
        result = app_call(_APP, "POST", "/api/search", payload={"query": "Headache", "levels": ["PT"], "mode": "en"})
        self.assertEqual(result["count"], 1)
        self.assertEqual(result["total_count"], 1)
        self.assertIsNone(result["next_offset"])
        self.assertEqual(len(result["groups"]), 1)
        group = result["groups"][0]
        self.assertEqual(group["category"], "exact")
        hit = group["results"][0]
        self.assertEqual(hit["code"], "90000305")
        self.assertEqual(hit["level"], "PT")
        self.assertEqual(hit["en_name"], "Headache")
        self.assertEqual(hit["zh_name"], "头痛")
        self.assertEqual(hit["score"], 100.0)

    def test_search_pagination_pages_each_group(self) -> None:
        payload = {"query": "headache", "levels": ["LLT"], "mode": "en", "limit_per_group": 5}
        page1 = app_call(_APP, "POST", "/api/search", payload=payload)
        self.assertEqual(page1["total_count"], 27)  # the exact LLT plus 25 "Headache variant" LLTs and "Old headache"
        self.assertEqual(page1["count"], 6)  # one exact hit and the first page of contains hits
        self.assertEqual(page1["next_offset"], 5)
        page2 = app_call(_APP, "POST", "/api/search", payload={**payload, "offset_per_group": 5})
        codes1 = [hit["code"] for group in page1["groups"] for hit in group["results"]]
        codes2 = [hit["code"] for group in page2["groups"] for hit in group["results"]]
        self.assertEqual(page2["count"], 5)
        self.assertEqual(page2["next_offset"], 10)
        self.assertFalse(set(codes1) & set(codes2))

    def test_search_code_query_hits_pt(self) -> None:
        result = app_call(_APP, "POST", "/api/search", payload={"query": "90000305", "levels": ["PT", "LLT"]})
        self.assertEqual(result["groups"][0]["category"], "code")
        hit = result["groups"][0]["results"][0]
        self.assertEqual(hit["code"], "90000305")
        self.assertEqual(hit["level"], "PT")
        self.assertEqual(hit["reason"], "代码完全匹配")
        self.assertEqual(hit["score"], 100.0)

    def test_search_fuzzy_finds_misspelling(self) -> None:
        result = app_call(_APP, "POST", "/api/search", payload={"query": "rhabdomyolisys", "mode": "en", "levels": ["PT"]})
        group = next(group for group in result["groups"] if group["category"] == "fuzzy")
        self.assertEqual(group["results"][0]["code"], "90000303")
        self.assertIn("拼写或近似文本候选", group["results"][0]["reason"])

    def test_search_soc_filter_narrows_results(self) -> None:
        payload = {"query": "rhabdomyolysis", "mode": "en", "levels": ["PT"], "soc_codes": ["90000003"]}
        result = app_call(_APP, "POST", "/api/search", payload=payload)
        self.assertEqual(result["count"], 1)
        self.assertEqual(result["groups"][0]["results"][0]["code"], "90000303")
        filtered = app_call(_APP, "POST", "/api/search", payload={**payload, "soc_codes": ["90000001"]})
        self.assertEqual(filtered["count"], 0)
        self.assertEqual(filtered["groups"], [])

    def test_search_rejects_non_array_levels(self) -> None:
        with self.assertRaises(service.ApiError) as caught:
            app_call(_APP, "POST", "/api/search", payload={"query": "a", "levels": "PT"})
        self.assertEqual(caught.exception.status, 400)
        self.assertEqual(caught.exception.detail, "levels 必须是字符串数组")

    def test_search_rejects_bad_limit_and_offset(self) -> None:
        cases = [
            ({"query": "a", "limit_per_group": 0}, "limit_per_group 必须在 1 到 500 之间"),
            ({"query": "a", "limit_per_group": "abc"}, "limit_per_group 必须是整数"),
            ({"query": "a", "limit_per_group": 501}, "limit_per_group 必须在 1 到 500 之间"),
            ({"query": "a", "offset_per_group": -1}, "offset_per_group 必须在 0 到 1000000000 之间"),
        ]
        for payload, message in cases:
            with self.assertRaises(service.ApiError) as caught:
                app_call(_APP, "POST", "/api/search", payload=payload)
            self.assertEqual(caught.exception.status, 400)
            self.assertEqual(caught.exception.detail, message)

    def test_search_rejects_invalid_bodies(self) -> None:
        cases = [
            (b"", "请求内容为空"),
            (b"not json", "请求内容不是有效的 JSON"),
            (b"[1,2]", "请求内容必须是 JSON 对象"),
        ]
        for data, message in cases:
            with self.assertRaises(service.ApiError) as caught:
                app_raw(_APP, "POST", "/api/search", data=data)
            self.assertEqual(caught.exception.status, 400)
            self.assertEqual(caught.exception.detail, message)

    def test_advanced_search_begins_operator(self) -> None:
        payload = {"levels": ["LLT"], "conditions": [{"value": "headache", "operator": "begins"}], "limit": 200}
        result = app_call(_APP, "POST", "/api/advanced-search", payload=payload)
        self.assertEqual(result["total_count"], 26)  # the Headache LLT plus the 25 variants
        self.assertEqual(result["count"], 26)
        self.assertIsNone(result["next_offset"])
        hit = result["results"][0]
        self.assertEqual(hit["category"], "advanced")
        self.assertEqual(hit["matched_field"], "高级搜索")

    def test_advanced_search_ends_operator(self) -> None:
        payload = {"levels": ["LLT"], "conditions": [{"value": "ache", "operator": "ends"}], "limit": 200}
        result = app_call(_APP, "POST", "/api/advanced-search", payload=payload)
        self.assertEqual(result["total_count"], 2)  # Headache and Old headache
        self.assertEqual({hit["en_name"] for hit in result["results"]}, {"Headache", "Old headache"})

    def test_advanced_search_blank_conditions_match_nothing(self) -> None:
        result = app_call(_APP, "POST", "/api/advanced-search", payload={"conditions": [{"value": "  "}, {}]})
        self.assertEqual(result, {"results": [], "count": 0, "total_count": 0, "next_offset": None})

    def test_advanced_search_rejects_bad_limit(self) -> None:
        with self.assertRaises(service.ApiError) as caught:
            app_call(_APP, "POST", "/api/advanced-search", payload={"conditions": [{"value": "a"}], "limit": 0})
        self.assertEqual(caught.exception.status, 400)
        self.assertEqual(caught.exception.detail, "limit 必须在 1 到 500 之间")


# ---- code lookup, details, tree, SMQ, synonyms ------------------------------------------------------


class ApiBrowseTests(unittest.TestCase):
    """The browsing endpoints over the synthetic dictionary."""

    def test_code_lookup_prefers_pt_over_shared_llt_code(self) -> None:
        data = app_call(_APP, "GET", "/api/code/90000305")
        self.assertEqual(data["code"], "90000305")
        self.assertEqual(len(data["matches"]), 1)
        self.assertEqual(data["matches"][0]["term"]["level"], "PT")
        self.assertEqual(data["matches"][0]["term"]["en_name"], "Headache")

    def test_code_lookup_non_numeric_code_has_no_matches(self) -> None:
        data = app_call(_APP, "GET", "/api/code/abc")
        self.assertEqual(data, {"code": "abc", "matches": []})

    def test_details_pt_with_hierarchies_parents_children_smq(self) -> None:
        data = app_call(_APP, "GET", "/api/details/PT/90000303")
        self.assertTrue(data["found"])
        self.assertEqual(data["term"]["en_name"], "Rhabdomyolysis")
        self.assertEqual(data["term"]["zh_name"], "横纹肌溶解")
        self.assertEqual([row["primary_soc"] for row in data["hierarchies"]], ["Y", "N"])
        self.assertEqual(data["hierarchies"][0]["soc_code"], "90000003")
        self.assertEqual(data["hierarchies"][0]["soc_abbrev"], "Musc")
        self.assertEqual({row["code"] for row in data["parents"]}, {"90000202", "90000203"})
        self.assertEqual([row["code"] for row in data["children"]], ["90000303"])
        memberships = {row["smq_code"]: row["scope_label"] for row in data["smq_memberships"]}
        self.assertEqual(memberships, {"20000001": "狭义", "20000003": "广义"})

    def test_details_unknown_term_is_404(self) -> None:
        with self.assertRaises(service.ApiError) as caught:
            app_call(_APP, "GET", "/api/details/PT/99999999")
        self.assertEqual(caught.exception.status, 404)
        self.assertEqual(caught.exception.detail, "术语未找到")

    def test_details_accepts_lowercase_level(self) -> None:
        data = app_call(_APP, "GET", "/api/details/pt/90000305")
        self.assertTrue(data["found"])
        self.assertEqual(data["term"]["code"], "90000305")

    def test_tree_soc_roots_follow_official_order(self) -> None:
        nodes = app_call(_APP, "GET", "/api/tree/soc")["nodes"]
        self.assertEqual([node["code"] for node in nodes], ["90000003", "90000001", "90000004", "90000002"])
        self.assertTrue(all(node["level"] == "SOC" for node in nodes))

    def test_tree_children_of_a_soc_node(self) -> None:
        nodes = app_call(_APP, "GET", "/api/tree/soc", query={"level": ["SOC"], "code": ["90000003"]})["nodes"]
        self.assertEqual([node["code"] for node in nodes], ["90000103", "90000105"])
        self.assertTrue(all(node["level"] == "HLGT" for node in nodes))

    def test_tree_unknown_node_is_empty(self) -> None:
        data = app_call(_APP, "GET", "/api/tree/soc", query={"level": ["PT"], "code": ["99999999"]})
        self.assertEqual(data, {"nodes": []})

    def test_tree_smq_roots_and_children(self) -> None:
        roots = app_call(_APP, "GET", "/api/tree/smq")["nodes"]
        self.assertEqual([node["smq_code"] for node in roots], ["20000001", "20000002"])
        children = app_call(_APP, "GET", "/api/tree/smq", query={"code": ["20000001"]})["nodes"]
        self.assertEqual([node["smq_code"] for node in children], ["20000003"])

    def test_tree_unknown_view_falls_back_to_soc_roots(self) -> None:
        nodes = app_call(_APP, "GET", "/api/tree/nonsense")["nodes"]
        self.assertEqual([node["code"] for node in nodes], ["90000003", "90000001", "90000004", "90000002"])

    def test_smq_search_by_name(self) -> None:
        data = app_call(_APP, "GET", "/api/smq/search", query={"query": ["myopathy"]})
        self.assertEqual(data["query"], "myopathy")
        self.assertEqual(data["count"], 2)
        self.assertEqual([row["code"] for row in data["results"]], ["20000001", "20000003"])
        self.assertTrue(all(row["category"] == "smq" for row in data["results"]))

    def test_smq_details_of_sub_smq(self) -> None:
        data = app_call(_APP, "GET", "/api/smq/20000003")
        self.assertTrue(data["found"])
        self.assertEqual([row["smq_code"] for row in data["parents"]], ["20000001"])
        self.assertEqual(data["children"], [])
        self.assertEqual(len(data["content"]), 1)
        row = data["content"][0]
        self.assertEqual(row["term_code"], "90000303")
        self.assertEqual(row["term_level"], "PT")
        self.assertEqual(row["scope_label"], "广义")

    def test_smq_unknown_code_is_404(self) -> None:
        with self.assertRaises(service.ApiError) as caught:
            app_call(_APP, "GET", "/api/smq/99999999")
        self.assertEqual(caught.exception.status, 404)
        self.assertEqual(caught.exception.detail, "SMQ未找到")

    def test_synonyms_defaults_to_english(self) -> None:
        data = app_call(_APP, "GET", "/api/synonyms", query={"limit": ["3"]})
        self.assertEqual(data["lang"], "en")
        self.assertEqual(data["count"], 11)
        self.assertEqual(len(data["results"]), 3)
        self.assertEqual(set(data["results"][0]), {"lang", "phrase", "synonym_group", "weight"})

    def test_synonyms_chinese_sorted_by_group_then_phrase(self) -> None:
        data = app_call(_APP, "GET", "/api/synonyms", query={"lang": ["zh"]})
        self.assertEqual(data["count"], 4)
        self.assertEqual([row["phrase"] for row in data["results"]], ["梗塞", "梗死", "食管", "食道"])

    def test_synonyms_blank_params_fall_back_to_defaults(self) -> None:
        data = app_call(_APP, "GET", "/api/synonyms", query={"lang": [""], "limit": [""]})
        self.assertEqual(data["lang"], "en")
        self.assertEqual(data["count"], 11)  # the full English list, default limit 500

    def test_synonyms_reject_bad_limit(self) -> None:
        with self.assertRaises(service.ApiError) as caught:
            app_call(_APP, "GET", "/api/synonyms", query={"limit": ["abc"]})
        self.assertEqual(caught.exception.detail, "limit 必须是整数")
        with self.assertRaises(service.ApiError) as caught:
            app_call(_APP, "GET", "/api/synonyms", query={"limit": ["5000"]})
        self.assertEqual(caught.exception.status, 400)
        self.assertEqual(caught.exception.detail, "limit 必须在 1 到 2000 之间")


# ---- the generic CSV export -------------------------------------------------------------------------


class ApiExportCsvTests(unittest.TestCase):
    """POST /api/export/csv: an Excel-friendly CSV built from arbitrary rows."""

    def test_export_csv_prepends_bom_and_disposition(self) -> None:
        reply = app_call(_APP, "POST", "/api/export/csv", payload={"rows": [{"a": "=1", "b": "中文"}], "filename": "x"})
        self.assertIsInstance(reply, service.Reply)
        self.assertEqual(reply.content_type, "text/csv; charset=utf-8")
        self.assertTrue(reply.body.startswith(b"\xef\xbb\xbf"))
        self.assertEqual(reply.body.decode("utf-8-sig"), "a,b\r\n'=1,中文\r\n")
        self.assertEqual(reply.headers["Content-Disposition"], 'attachment; filename="x.csv"; filename*=UTF-8\'\'x.csv')

    def test_export_csv_empty_rows_yield_empty_body(self) -> None:
        reply = app_call(_APP, "POST", "/api/export/csv", payload={"rows": [], "filename": "x"})
        self.assertEqual(reply.status, 200)
        self.assertEqual(reply.body, b"")
        self.assertIn("Content-Disposition", reply.headers)

    def test_export_csv_ignores_non_dict_rows(self) -> None:
        reply = app_call(_APP, "POST", "/api/export/csv", payload={"rows": [{"a": 1}, "junk", 5, None]})
        self.assertEqual(reply.body.decode("utf-8-sig"), "a\r\n1\r\n")

    def test_export_csv_neutralizes_formula_cells(self) -> None:
        reply = app_call(_APP, "POST", "/api/export/csv", payload={"rows": [{"cmd": "=SUM(A1)"}]})
        self.assertIn("'=SUM(A1)", reply.body.decode("utf-8-sig"))


# ---- coding import and suggest ----------------------------------------------------------------------


class ApiCodingTests(unittest.TestCase):
    """Listing import and coding suggestions."""

    def test_coding_import_csv_counts_terms_and_occurrences(self) -> None:
        data = app_raw(_APP, "POST", "/api/coding/import", query={"filename": ["ae.csv"]}, data=IMPORT_CSV)
        self.assertEqual(data["stats"], {"sheet_count": 1, "data_rows": 5, "target_count": 1,
                                         "unique_term_count": 4, "occurrence_count": 5})
        self.assertEqual(data["filename"], "ae.csv")
        first = data["unique_terms"][0]
        self.assertEqual((first["term"], first["coding_type"], first["count"]), ("头痛", "AE", 2))
        occurrence = first["occurrences"][0]
        self.assertEqual(occurrence["sheet"], "ae")
        self.assertEqual(occurrence["excel_row"], 2)
        self.assertEqual(occurrence["表单编号"], "F1")
        self.assertEqual(occurrence["受试者编号"], "S01")
        self.assertEqual(data["coding_targets"][0]["coding_type"], "AE")

    def test_coding_import_base64_json_form(self) -> None:
        payload = {"filename": "ae.csv", "content_base64": base64.b64encode(IMPORT_CSV).decode("ascii")}
        data = _APP.api("POST", "/api/coding/import", {},
                        service.Body(json.dumps(payload).encode("utf-8"), "application/json"))
        self.assertEqual(data["stats"]["unique_term_count"], 4)
        self.assertEqual([row["term"] for row in data["unique_terms"]], ["头痛", "=SUM(A1)", "rhabdomyolisys", "zzzqqq"])

    def test_coding_import_empty_file_is_400(self) -> None:
        with self.assertRaises(service.ApiError) as caught:
            app_raw(_APP, "POST", "/api/coding/import", query={"filename": ["x.csv"]}, data=b"")
        self.assertEqual(caught.exception.status, 400)
        self.assertEqual(caught.exception.detail, "文件为空")

    def test_coding_import_json_without_content_is_400(self) -> None:
        with self.assertRaises(service.ApiError) as caught:
            _APP.api("POST", "/api/coding/import", {}, service.Body(b'{"filename": "x.csv"}', "application/json"))
        self.assertEqual(caught.exception.status, 400)
        self.assertEqual(caught.exception.detail, "未收到文件内容")

    def test_coding_import_bad_base64_is_400(self) -> None:
        with self.assertRaises(service.ApiError) as caught:
            _APP.api("POST", "/api/coding/import", {}, service.Body(b'{"content_base64": "!!!"}', "application/json"))
        self.assertEqual(caught.exception.status, 400)
        self.assertEqual(caught.exception.detail, "文件内容不是有效的 base64")

    def test_coding_import_unparseable_workbook_is_400(self) -> None:
        with self.assertRaises(service.ApiError) as caught:
            app_raw(_APP, "POST", "/api/coding/import", query={"filename": ["broken.xlsx"]}, data=b"not a zip")
        self.assertEqual(caught.exception.status, 400)
        self.assertTrue(str(caught.exception.detail).startswith("解析失败："))
        self.assertIn("Excel", caught.exception.detail)

    def test_coding_import_duplicate_headers_are_400(self) -> None:
        with self.assertRaises(service.ApiError) as caught:
            app_raw(_APP, "POST", "/api/coding/import", query={"filename": ["dup.csv"]}, data=b"a,a\n1,2\n")
        self.assertEqual(caught.exception.status, 400)
        self.assertIn("重复表头", caught.exception.detail)

    def test_coding_suggest_empty_terms(self) -> None:
        data = app_call(_APP, "POST", "/api/coding/suggest", payload={"terms": []})
        self.assertEqual(data, {"suggestions": {}, "count": 0, "version": None, "status": "suggested"})

    def test_coding_suggest_returns_candidates_without_auto_accept(self) -> None:
        data = app_call(_APP, "POST", "/api/coding/suggest", payload={"terms": ["头痛", "zzzqqq"]})
        self.assertEqual(data["count"], 2)
        self.assertFalse(data["auto_accept"])
        best = data["suggestions"]["头痛"]["best"]
        self.assertEqual(best["code"], "90000305")
        self.assertEqual(best["level"], "LLT")
        self.assertEqual(best["match_type"], "exact")
        self.assertEqual(data["suggestions"]["头痛"]["pt"]["level"], "PT")
        self.assertEqual(data["suggestions"]["zzzqqq"]["status"], "no_match")
        status = app_call(_APP, "GET", "/api/status")
        self.assertEqual(data["index_identity"], status["index_identity"])
        self.assertEqual(data["source_signature"], status["source_signature"])

    def test_coding_suggest_rejects_oversized_batch(self) -> None:
        with self.assertRaises(service.ApiError) as caught:
            app_call(_APP, "POST", "/api/coding/suggest", payload={"terms": ["x"] * 2001})
        self.assertEqual(caught.exception.status, 400)
        self.assertEqual(caught.exception.detail["error"], "suggest_batch_too_large")
        self.assertEqual(caught.exception.detail["max_terms"], 2000)
        self.assertEqual(caught.exception.detail["received"], 2001)

    def test_coding_suggest_rejects_non_string_terms(self) -> None:
        for terms in ("头痛", ["头痛", 1]):
            with self.assertRaises(service.ApiError) as caught:
                app_call(_APP, "POST", "/api/coding/suggest", payload={"terms": terms})
            self.assertEqual(caught.exception.status, 400)
            self.assertEqual(caught.exception.detail, "terms 必须是字符串数组")

    def test_coding_suggest_rejects_bad_limit_per_term(self) -> None:
        with self.assertRaises(service.ApiError) as caught:
            app_call(_APP, "POST", "/api/coding/suggest", payload={"terms": ["头痛"], "limit_per_term": 0})
        self.assertEqual(caught.exception.detail, "limit_per_term 必须在 1 到 20 之间")


# ---- coding validate and export ---------------------------------------------------------------------


class ApiCodingExportTests(unittest.TestCase):
    """Validation of confirmed decisions and the three export modes."""

    @classmethod
    def setUpClass(cls) -> None:
        cls.identity = app_call(_APP, "GET", "/api/status")["index_identity"]
        cls.imported = app_raw(_APP, "POST", "/api/coding/import", query={"filename": ["ae.csv"]}, data=IMPORT_CSV)
        cls.terms = cls.imported["unique_terms"]

    def test_coding_validate_requires_identity(self) -> None:
        with self.assertRaises(service.ApiError) as caught:
            app_call(_APP, "POST", "/api/coding/validate", payload={"decisions": {}})
        self.assertEqual(caught.exception.status, 400)
        self.assertEqual(caught.exception.detail["error"], "export_identity_required")

    def test_coding_validate_rejects_stale_signature(self) -> None:
        payload = {"version": self.identity["version"], "source_signature": "0" * 40, "decisions": {}}
        with self.assertRaises(service.ApiError) as caught:
            app_call(_APP, "POST", "/api/coding/validate", payload=payload)
        self.assertEqual(caught.exception.status, 409)
        self.assertEqual(caught.exception.detail["error"], "index_identity_mismatch")

    def test_coding_validate_checks_pairs_against_the_index(self) -> None:
        payload = {"version": self.identity["version"], "source_signature": self.identity["source_signature"],
                   "decisions": {**DECISIONS, "AE|bad": {"status": "accepted", "llt_code": "90000413", "pt_code": "90000305"}}}
        data = app_call(_APP, "POST", "/api/coding/validate", payload=payload)
        self.assertEqual(data["version"], "9.9")
        self.assertEqual(data["ok_count"], 2)
        self.assertEqual(data["error_count"], 3)  # rejected, pending and the mismatched pair
        checked = data["results"]["AE|头痛"]
        self.assertTrue(checked["ok"])
        self.assertEqual(checked["codes"]["pt_zh"], "头痛")
        self.assertIn("父级 PT 应为 90000309", data["results"]["AE|bad"]["reason"])

    def test_coding_export_rejects_unknown_mode(self) -> None:
        with self.assertRaises(service.ApiError) as caught:
            app_call(_APP, "POST", "/api/coding/export", payload={"unique_terms": [], "export_mode": "weird"})
        self.assertEqual(caught.exception.status, 400)
        self.assertIn("export_mode", caught.exception.detail)

    def test_coding_export_coded_mode_requires_identity(self) -> None:
        payload = {"unique_terms": self.terms, "decisions": {}}
        with self.assertRaises(service.ApiError) as caught:
            app_call(_APP, "POST", "/api/coding/export", payload=payload)
        self.assertEqual(caught.exception.status, 400)
        self.assertEqual(caught.exception.detail["error"], "export_identity_required")

    def test_coding_export_without_confirmed_codes_is_409(self) -> None:
        payload = {"unique_terms": self.terms, "decisions": {}, "export_mode": "coded",
                   "dictionary_version": self.identity["version"], "source_signature": self.identity["source_signature"]}
        with self.assertRaises(service.ApiError) as caught:
            app_call(_APP, "POST", "/api/coding/export", payload=payload)
        self.assertEqual(caught.exception.status, 409)
        self.assertEqual(caught.exception.detail["error"], "no_confirmed_codes")
        self.assertEqual(caught.exception.detail["stats"]["exception_row_count"], 5)  # 头痛 contributes its 2 occurrences

    def test_coding_export_rejects_signature_mismatch(self) -> None:
        payload = {"unique_terms": self.terms, "decisions": DECISIONS, "export_mode": "coded",
                   "dictionary_version": self.identity["version"], "source_signature": "stale"}
        with self.assertRaises(service.ApiError) as caught:
            app_call(_APP, "POST", "/api/coding/export", payload=payload)
        self.assertEqual(caught.exception.status, 409)
        self.assertEqual(caught.exception.detail["error"], "index_identity_mismatch")

    def test_coding_export_coded_csv(self) -> None:
        payload = {"unique_terms": self.terms, "decisions": DECISIONS, "export_mode": "coded", "filename": "我的 导出",
                   "dictionary_version": self.identity["version"], "source_signature": self.identity["source_signature"]}
        reply = app_call(_APP, "POST", "/api/coding/export", payload=payload)
        self.assertIsInstance(reply, service.Reply)
        self.assertEqual(reply.status, 200)
        self.assertTrue(reply.body.startswith(b"\xef\xbb\xbf"))
        text = reply.body.decode("utf-8-sig")
        lines = text.splitlines()
        self.assertEqual(lines[0], CODED_HEADER)
        self.assertEqual(len(lines), 4)  # header plus two 头痛 rows and one rhabdomyolisys row
        self.assertIn("90000305,头痛,Headache", text)
        self.assertIn(f",{self.identity['version']},{self.identity['source_signature']},", text)
        headers = reply.headers
        self.assertEqual(headers["X-MedDRA-Export-Mode"], "coded")
        self.assertEqual(headers["X-MedDRA-Coded-Rows"], "3")
        self.assertEqual(headers["X-MedDRA-Exception-Rows"], "0")  # the headers count the rows this file holds
        self.assertEqual(headers["X-MedDRA-Version"], self.identity["version"])
        self.assertEqual(headers["X-MedDRA-Source-Signature"], self.identity["source_signature"])
        disposition = headers["Content-Disposition"]
        self.assertTrue(disposition.startswith('attachment; filename="meddra_coded_listing.csv"'))
        self.assertIn("filename*=UTF-8''", disposition)
        self.assertNotIn("我", disposition.split("filename*=", 1)[0])

    def test_coding_export_exceptions_csv(self) -> None:
        payload = {"unique_terms": self.terms, "decisions": DECISIONS, "export_mode": "exceptions"}
        reply = app_call(_APP, "POST", "/api/coding/export", payload=payload)
        text = reply.body.decode("utf-8-sig")
        lines = text.splitlines()
        self.assertEqual(len(lines), 3)  # header plus the rejected and pending terms
        header = lines[0]
        self.assertIn("审阅异常原因", header)
        self.assertNotIn("LLT代码", header)
        self.assertIn("'=SUM(A1)", text)
        self.assertIn("尚未人工确认", text)
        self.assertIn("已拒绝，不得写入正式编码结果", text)
        self.assertEqual(reply.headers["X-MedDRA-Export-Mode"], "exceptions")
        self.assertEqual(reply.headers["X-MedDRA-Exception-Rows"], "2")
        self.assertEqual(reply.headers["X-MedDRA-Coded-Rows"], "0")
        self.assertEqual(reply.headers["X-MedDRA-Version"], "")  # exceptions carry no dictionary identity

    def test_coding_export_both_mode_combines_rows(self) -> None:
        payload = {"unique_terms": self.terms, "decisions": DECISIONS, "export_mode": "both",
                   "dictionary_version": self.identity["version"], "source_signature": self.identity["source_signature"]}
        reply = app_call(_APP, "POST", "/api/coding/export", payload=payload)
        self.assertEqual(reply.headers["X-MedDRA-Export-Mode"], "both")
        self.assertEqual(reply.headers["X-MedDRA-Coded-Rows"], "3")
        self.assertEqual(reply.headers["X-MedDRA-Exception-Rows"], "2")
        self.assertEqual(len(reply.body.decode("utf-8-sig").splitlines()), 6)

    def test_coding_export_both_mode_with_no_rows_is_409(self) -> None:
        payload = {"unique_terms": [], "decisions": {}, "export_mode": "both",
                   "dictionary_version": self.identity["version"], "source_signature": self.identity["source_signature"]}
        with self.assertRaises(service.ApiError) as caught:
            app_call(_APP, "POST", "/api/coding/export", payload=payload)
        self.assertEqual(caught.exception.status, 409)
        self.assertEqual(caught.exception.detail["error"], "empty_export")


# ---- the first load of a fresh state directory ------------------------------------------------------


class FirstLoadTests(OwnServerMixin, unittest.TestCase):
    """A fresh state directory: the first search answers 425 and builds the index in a subprocess."""

    _dictionary = None

    @classmethod
    def setUpClass(cls) -> None:
        cls._dictionary = fixture.Dictionary()
        cls._dictionary.__enter__()
        cls.app = service.App("portable", "f" * 32)
        cls.server = serve(cls.app)

    @classmethod
    def tearDownClass(cls) -> None:
        stop(cls.server)
        cls._dictionary.__exit__(None, None, None)

    def test_first_search_raises_425_with_build_progress(self) -> None:
        with self.assertRaises(service.ApiError) as caught:
            app_call(self.app, "POST", "/api/search", payload={"query": "headache", "levels": ["PT"]})
        error = caught.exception
        self.assertEqual(error.status, 425)
        self.assertEqual(error.detail["error"], "index_not_ready")
        index = error.detail["index"]
        self.assertEqual(index["state"], "running")
        self.assertEqual(index["version"], "9.9")
        for key in ("state", "version", "percent", "processed_rows"):
            self.assertIn(key, index)

    def test_index_status_polls_to_ready_and_snapshot_lands(self) -> None:
        def ready():
            status, _, data = self.call("GET", "/api/index-status?version=9.9&start=1")
            self.assertEqual(status, 200)
            job = json.loads(data)
            return job if job["state"] == "ready" else None

        job = wait_until(ready)
        self.assertEqual(job["percent"], 100)
        snapshot = dic.snapshot_path(dic.discover_releases()[0])
        self.assertTrue(snapshot.is_file())
        status, _, data = self.call("POST", "/api/search", body={"query": "Headache", "levels": ["PT"], "mode": "en"},
                                    headers=JSON_HEADERS)
        self.assertEqual(status, 200)
        self.assertEqual(json.loads(data)["count"], 1)

    def test_new_app_serves_saved_index_without_rebuild(self) -> None:
        fresh = service.App("portable", "f" * 32)  # same state directory, no in-memory engine
        result = app_call(fresh, "POST", "/api/search", payload={"query": "Headache", "levels": ["PT"], "mode": "en"})
        self.assertEqual(result["count"], 1)  # no 425 raised: the saved index was loaded


class PendingStatusTests(unittest.TestCase):
    """progress() without start or force reports pending and starts nothing."""

    _dictionary = None

    @classmethod
    def setUpClass(cls) -> None:
        cls._dictionary = fixture.Dictionary()
        cls._dictionary.__enter__()
        cls.app = service.App("portable", "p" * 32)

    @classmethod
    def tearDownClass(cls) -> None:
        cls._dictionary.__exit__(None, None, None)

    def test_progress_without_start_reports_pending_and_starts_nothing(self) -> None:
        state = app_call(self.app, "GET", "/api/index-status")
        self.assertEqual(state["state"], "pending")
        self.assertEqual(state["version"], "9.9")
        self.assertEqual(state["percent"], 0)
        self.assertIsNone(self.app.library.job)  # no build thread was spawned


class NoDictionaryTests(unittest.TestCase):
    """With MEDDRA_SOURCE_ROOT pointing at an empty folder the service stays answerable."""

    _dictionary = None
    _empty = None

    @classmethod
    def setUpClass(cls) -> None:
        cls._dictionary = fixture.Dictionary()  # a clean state dir; the sources are hidden below
        cls._dictionary.__enter__()
        cls._empty = Path(tempfile.mkdtemp(prefix="meddra-empty-source-"))
        os.environ["MEDDRA_SOURCE_ROOT"] = str(cls._empty)
        cls.app = service.App("portable", "e" * 32)

    @classmethod
    def tearDownClass(cls) -> None:
        shutil.rmtree(cls._empty, ignore_errors=True)
        cls._dictionary.__exit__(None, None, None)  # also restores MEDDRA_SOURCE_ROOT

    def test_bootstrap_reports_pending_without_dictionary(self) -> None:
        boot = app_call(self.app, "GET", "/api/bootstrap")  # must not raise
        self.assertEqual(set(boot), {"runtime", "releases", "search_levels", "roots", "index", "dictionary"})
        self.assertIsNone(boot["dictionary"])
        self.assertEqual(boot["index"]["state"], "pending")
        self.assertIsNone(boot["index"]["version"])
        self.assertEqual(boot["releases"], [])
        self.assertIsInstance(boot["roots"], list)

    def test_search_reports_503_no_dictionary(self) -> None:
        with self.assertRaises(service.ApiError) as caught:
            app_call(self.app, "POST", "/api/search", payload={"query": "headache"})
        self.assertEqual(caught.exception.status, 503)
        self.assertEqual(caught.exception.detail["error"], "no_dictionary")

    def test_index_status_reports_503_no_dictionary(self) -> None:
        with self.assertRaises(service.ApiError) as caught:
            app_call(self.app, "GET", "/api/index-status")
        self.assertEqual(caught.exception.status, 503)
        self.assertEqual(caught.exception.detail["error"], "no_dictionary")


class FreshServerFlowTests(OwnServerMixin, unittest.TestCase):
    """End to end over HTTP only: 425, bootstrap until ready, search, forced rebuild."""

    _dictionary = None

    @classmethod
    def setUpClass(cls) -> None:
        cls._dictionary = fixture.Dictionary()
        cls._dictionary.__enter__()
        cls.app = service.App("portable", "w" * 32)
        cls.server = serve(cls.app)

    @classmethod
    def tearDownClass(cls) -> None:
        stop(cls.server)
        cls._dictionary.__exit__(None, None, None)

    def test_bootstrap_to_ready_then_search_then_reindex(self) -> None:
        status, headers, data = self.call("POST", "/api/search", body={"query": "headache"}, headers=JSON_HEADERS)
        self.assertEqual(status, 425)
        self.assertEqual(headers["Content-Type"], "application/json; charset=utf-8")
        detail = json.loads(data)["detail"]
        self.assertEqual(detail["error"], "index_not_ready")
        self.assertIn("state", detail["index"])

        def ready():
            boot = self.json_call("GET", "/api/bootstrap")[2]
            return boot if boot["index"]["state"] == "ready" else None

        boot = wait_until(ready, timeout=15)
        self.assertEqual(boot["dictionary"]["version"], "9.9")
        status, _, data = self.call("POST", "/api/search", body={"query": "Headache", "levels": ["PT"], "mode": "en"},
                                    headers=JSON_HEADERS)
        self.assertEqual(status, 200)
        self.assertEqual(json.loads(data)["count"], 1)
        first = self.json_call("POST", "/api/reindex")[2]
        self.assertEqual(first["state"], "running")

        def rebuilt():
            job = self.json_call("GET", "/api/index-status")[2]
            return job if job["state"] == "ready" else None

        job = wait_until(rebuilt, timeout=15)
        self.assertEqual(job["percent"], 100)
        self.assertEqual(job["version"], "9.9")


# ---- reindex over HTTP ------------------------------------------------------------------------------


class ReindexTests(ModuleServerTest):
    """POST /api/reindex forces a subprocess rebuild and reports its states."""

    def test_reindex_forces_rebuild_to_ready(self) -> None:
        first = self.json_call("POST", "/api/reindex")[2]
        self.assertEqual(first["state"], "running")
        self.assertEqual(first["version"], "9.9")

        def rebuilt():
            job = self.json_call("GET", "/api/index-status")[2]
            return job if job["state"] == "ready" else None

        job = wait_until(rebuilt, timeout=15)
        self.assertEqual(job["percent"], 100)
        status, _, data = self.call("POST", "/api/search", body={"query": "Headache", "levels": ["PT"], "mode": "en"},
                                    headers=JSON_HEADERS)
        self.assertEqual(status, 200)
        self.assertEqual(json.loads(data)["count"], 1)

    def test_reindex_unknown_version_is_404(self) -> None:
        status, _, data = self.call("POST", "/api/reindex?version=8.8")
        self.assertEqual(status, 404)
        self.assertEqual(json.loads(data)["detail"]["error"], "version_not_found")


# ---- HTTP security headers and origin checks --------------------------------------------------------


class SecurityHeaderTests(ModuleServerTest):
    """Every response carries the security headers; APIs never cache."""

    def test_api_response_carries_security_headers(self) -> None:
        status, headers, _ = self.call("GET", "/api/runtime-info")
        self.assertEqual(status, 200)
        self.assertEqual(headers["X-Content-Type-Options"], "nosniff")
        self.assertIn("default-src 'self'", headers["Content-Security-Policy"])
        self.assertIn("frame-ancestors 'none'", headers["Content-Security-Policy"])
        self.assertEqual(headers["Referrer-Policy"], "no-referrer")
        self.assertEqual(headers["Cache-Control"], "no-store")
        self.assertEqual(headers["Server"], f"MedDRA-Browser/{service.VERSION}")
        self.assertEqual(headers["Content-Type"], "application/json; charset=utf-8")

    def test_error_response_carries_security_headers(self) -> None:
        status, headers, data = self.call("GET", "/api/nope")
        self.assertEqual(status, 404)
        self.assertEqual(headers["X-Content-Type-Options"], "nosniff")
        self.assertEqual(headers["Cache-Control"], "no-store")
        self.assertIn("Content-Security-Policy", headers)
        self.assertIn("API路径不存在", json.loads(data)["detail"])

    def test_forbidden_response_carries_security_headers(self) -> None:
        status, headers, data = self.call("GET", "/api/runtime-info", headers={"Host": "evil.example"})
        self.assertEqual(status, 403)
        self.assertEqual(headers["X-Content-Type-Options"], "nosniff")
        self.assertEqual(json.loads(data)["error"], "host_not_allowed")

    def test_static_response_carries_security_headers(self) -> None:
        status, headers, _ = self.call("GET", "/")
        self.assertEqual(status, 200)
        self.assertEqual(headers["X-Content-Type-Options"], "nosniff")
        self.assertIn("frame-ancestors 'none'", headers["Content-Security-Policy"])
        self.assertEqual(headers["Cache-Control"], "no-cache")


class HostOriginTests(ModuleServerTest):
    """Loopback host allowlist and same-origin checks."""

    def test_foreign_host_is_403(self) -> None:
        status, _, data = self.call("GET", "/api/runtime-info", headers={"Host": "evil.example"})
        self.assertEqual(status, 403)
        body = json.loads(data)
        self.assertEqual(body["error"], "host_not_allowed")
        self.assertIn("detail", body)

    def test_missing_host_is_403(self) -> None:
        conn = http.client.HTTPConnection(HOST, self.port, timeout=5)
        try:
            conn.putrequest("GET", "/api/runtime-info", skip_host=True)
            conn.endheaders()
            response = conn.getresponse()
            data = response.read()
        finally:
            conn.close()
        self.assertEqual(response.status, 403)
        self.assertEqual(json.loads(data)["error"], "host_not_allowed")

    def test_loopback_hosts_are_allowed(self) -> None:
        for host in (f"127.0.0.1:{self.port}", "localhost", f"sub.localhost:{self.port}", f"[::1]:{self.port}"):
            status, _, _ = self.call("GET", "/api/runtime-info", headers={"Host": host})
            self.assertEqual(status, 200, host)

    def test_cross_port_origin_is_403(self) -> None:
        status, _, data = self.call("GET", "/api/bootstrap", headers={"Origin": f"http://127.0.0.1:{self.port + 1}"})
        self.assertEqual(status, 403)
        self.assertEqual(json.loads(data)["error"], "origin_not_allowed")

    def test_same_origin_is_allowed(self) -> None:
        status, _, _ = self.call("GET", "/api/bootstrap", headers={"Origin": f"http://127.0.0.1:{self.port}"})
        self.assertEqual(status, 200)

    def test_null_origin_is_blocked_on_api_but_probes_runtime_info(self) -> None:
        status, _, data = self.call("POST", "/api/search", body={"query": "a"}, headers={**JSON_HEADERS, "Origin": "null"})
        self.assertEqual(status, 403)
        self.assertEqual(json.loads(data)["error"], "origin_not_allowed")
        status, headers, data = self.call("GET", "/api/runtime-info", headers={"Origin": "null"})
        self.assertEqual(status, 200)
        self.assertEqual(headers["Access-Control-Allow-Origin"], "null")
        self.assertEqual(headers["Access-Control-Allow-Private-Network"], "true")
        self.assertEqual(headers["Vary"], "Origin")
        self.assertEqual(json.loads(data)["app_name"], "MedDRA Browser")

    def test_foreign_referer_is_403(self) -> None:
        for referer in ("file:///tmp/page.html", "null", "https://evil.example/x"):
            status, _, _ = self.call("GET", "/api/bootstrap", headers={"Referer": referer})
            self.assertEqual(status, 403, referer)

    def test_same_authority_referer_is_allowed(self) -> None:
        status, _, _ = self.call("GET", "/api/bootstrap", headers={"Referer": f"http://127.0.0.1:{self.port}/"})
        self.assertEqual(status, 200)

    def test_fetch_site_metadata_is_enforced(self) -> None:
        for site in ("cross-site", "same-site"):
            status, _, data = self.call("GET", "/api/bootstrap", headers={"Sec-Fetch-Site": site})
            self.assertEqual(status, 403, site)
            self.assertEqual(json.loads(data)["error"], "origin_not_allowed")
        for site in ("same-origin", "none"):
            status, _, _ = self.call("GET", "/api/bootstrap", headers={"Sec-Fetch-Site": site})
            self.assertEqual(status, 200, site)

    def test_options_preflight_on_runtime_info_with_null_origin(self) -> None:
        status, headers, data = self.call("OPTIONS", "/api/runtime-info",
                                          headers={"Origin": "null", "Access-Control-Request-Headers": "x-custom"})
        self.assertEqual(status, 204)
        self.assertEqual(data, b"")
        self.assertNotIn("Content-Length", headers)
        self.assertEqual(headers["Access-Control-Allow-Origin"], "null")
        self.assertEqual(headers["Access-Control-Allow-Methods"], "GET, OPTIONS")
        self.assertEqual(headers["Access-Control-Allow-Headers"], "x-custom")

    def test_options_without_null_origin_is_403(self) -> None:
        status, _, data = self.call("OPTIONS", "/api/runtime-info")
        self.assertEqual(status, 403)
        self.assertEqual(json.loads(data)["detail"], "禁止跨站访问本地 API")
        status, _, data = self.call("OPTIONS", "/api/search", headers={"Origin": "null"})
        self.assertEqual(status, 403)
        self.assertEqual(json.loads(data)["error"], "origin_not_allowed")


class MethodTests(ModuleServerTest):
    """Arbitrary methods and broken request lines get JSON, never HTML."""

    def test_delete_on_post_route_is_405_with_allow(self) -> None:
        status, headers, data = self.call("DELETE", "/api/search")
        self.assertEqual(status, 405)
        self.assertEqual(headers["Allow"], "POST")
        self.assertEqual(json.loads(data), {"detail": "不支持的请求方法"})

    def test_unknown_method_on_api_route_is_405_with_allow(self) -> None:
        out = raw_exchange(self.port, b"PROPFIND /api/bootstrap HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n")
        self.assertTrue(out.startswith(b"HTTP/1.1 405"))
        self.assertIn(b"Allow: GET, HEAD", out)

    def test_patch_and_trace_on_static_are_405(self) -> None:
        for method in (b"PATCH", b"TRACE"):
            out = raw_exchange(self.port, method + b" / HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n")
            self.assertTrue(out.startswith(b"HTTP/1.1 405"), method)
            self.assertIn(b"Allow: GET, HEAD", out)
            self.assertIn(b'{"detail":"', out)

    def test_head_on_api_get_route_has_no_body(self) -> None:
        status, headers, data = self.call("HEAD", "/api/releases")
        self.assertEqual(status, 200)
        self.assertEqual(data, b"")
        self.assertGreater(int(headers["Content-Length"]), 0)

    def test_garbage_request_line_gets_json_400(self) -> None:
        out = raw_exchange(self.port, b"GARBAGE\r\n\r\n")
        self.assertTrue(out.startswith(b"HTTP/1.1 400"))
        head, _, body = out.partition(b"\r\n\r\n")
        self.assertIn(b"X-Content-Type-Options", head)
        detail = json.loads(body)["detail"]
        self.assertTrue(detail.startswith("Bad request syntax"))

    def test_http2_request_line_gets_json_505(self) -> None:
        out = raw_exchange(self.port, b"GET /api/bootstrap HTTP/2.0\r\nHost: 127.0.0.1\r\n\r\n")
        self.assertTrue(out.startswith(b"HTTP/1.1 505"))
        self.assertIn(b'"detail"', out)


class BodyProtocolTests(ModuleServerTest):
    """Content-Length rules, oversized bodies and unread bodies."""

    def test_chunked_transfer_encoding_is_411(self) -> None:
        payload = (b"POST /api/search HTTP/1.1\r\nHost: 127.0.0.1\r\nTransfer-Encoding: chunked\r\n\r\n"
                   b"2\r\n{}\r\n0\r\n\r\n")
        out = raw_exchange(self.port, payload)
        self.assertTrue(out.startswith(b"HTTP/1.1 411"))
        self.assertEqual(json.loads(out.split(b"\r\n\r\n", 1)[1])["detail"], "请求必须声明 Content-Length")

    def test_non_numeric_content_length_is_400(self) -> None:
        out = raw_exchange(self.port, b"POST /api/search HTTP/1.1\r\nHost: 127.0.0.1\r\nContent-Length: abc\r\n\r\n")
        self.assertTrue(out.startswith(b"HTTP/1.1 400"))
        self.assertEqual(json.loads(out.split(b"\r\n\r\n", 1)[1])["detail"], "Content-Length 无效")

    def test_negative_content_length_is_400(self) -> None:
        out = raw_exchange(self.port, b"POST /api/search HTTP/1.1\r\nHost: 127.0.0.1\r\nContent-Length: -5\r\n\r\n")
        self.assertTrue(out.startswith(b"HTTP/1.1 400"))
        self.assertIn("Content-Length 无效", json.loads(out.split(b"\r\n\r\n", 1)[1])["detail"])

    def test_oversized_api_body_is_413(self) -> None:
        payload = b"POST /api/search HTTP/1.1\r\nHost: 127.0.0.1\r\nContent-Length: 100\r\n\r\n"
        payload += b"x" * 100
        with patch.object(service, "MAX_BODY", 64):
            out = raw_exchange(self.port, payload)
        self.assertTrue(out.startswith(b"HTTP/1.1 413"))
        self.assertEqual(json.loads(out.split(b"\r\n\r\n", 1)[1])["detail"], "请求内容过大")

    def test_oversized_import_body_is_413(self) -> None:
        payload = b"POST /api/coding/import?filename=big.csv HTTP/1.1\r\nHost: 127.0.0.1\r\nContent-Length: 100\r\n\r\n"
        payload += b"x" * 100
        with patch.object(service, "MAX_IMPORT", 64):
            out = raw_exchange(self.port, payload)
        self.assertTrue(out.startswith(b"HTTP/1.1 413"))

    def test_unread_body_closes_the_connection(self) -> None:
        # a 403 answered before the body was read must not leak body bytes into the next request
        payload = (b"POST /api/runtime/shutdown HTTP/1.1\r\nHost: 127.0.0.1\r\nOrigin: null\r\n"
                   b"Content-Length: 9\r\n\r\nGARBAGEBODYGET /api/releases HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n")
        out = raw_exchange(self.port, payload)
        self.assertEqual(out.count(b"HTTP/1.1 "), 1)  # one answer, then the socket was closed
        self.assertTrue(out.startswith(b"HTTP/1.1 403"))

    def test_missing_body_waits_for_promised_bytes(self) -> None:
        sock = socket.create_connection((HOST, self.port), timeout=1.2)
        try:
            sock.sendall(b"POST /api/search HTTP/1.1\r\nHost: 127.0.0.1\r\nContent-Length: 2\r\n\r\n")
            with self.assertRaises(socket.timeout):
                sock.recv(200)  # nothing arrives while the promised body is outstanding
            sock.settimeout(5)
            sock.sendall(b"{}")
            head = b""
            while b"\r\n\r\n" not in head:
                head += sock.recv(4096)
            self.assertTrue(head.startswith(b"HTTP/1.1 200"))  # served once the body lands
        finally:
            sock.close()


# ---- static files -----------------------------------------------------------------------------------


class StaticFileTests(OwnServerMixin, unittest.TestCase):
    """The workbench files: ETag revalidation, immutable assets and path traversal."""

    _previous = None
    _dir = None

    @classmethod
    def setUpClass(cls) -> None:
        cls._dir = Path(tempfile.mkdtemp(prefix="meddra-static-"))
        (cls._dir / "assets").mkdir()
        (cls._dir / "index.html").write_text('<html><div id="root"></div></html>', encoding="utf-8")
        (cls._dir / "assets" / "app.js").write_text("console.log('app');", encoding="utf-8")
        (cls._dir / "assets" / "style.css").write_text("body { color: red }", encoding="utf-8")
        cls._previous = service.DIST
        service.DIST = cls._dir
        cls.app = service.App("portable", "s" * 32)
        cls.server = serve(cls.app)

    @classmethod
    def tearDownClass(cls) -> None:
        stop(cls.server)
        service.DIST = cls._previous
        shutil.rmtree(cls._dir, ignore_errors=True)

    def setUp(self) -> None:
        self.app._files_at = 0.0  # bypass the 5s file cache

    @staticmethod
    def etag_of(path: Path) -> str:
        info = path.stat()
        return f'"{info.st_size:x}-{info.st_mtime_ns:x}"'

    def test_entry_page_served_with_etag_and_no_cache(self) -> None:
        status, headers, data = self.call("GET", "/")
        self.assertEqual(status, 200)
        self.assertEqual(headers["Content-Type"], "text/html; charset=utf-8")
        self.assertEqual(headers["Cache-Control"], "no-cache")
        self.assertEqual(headers["ETag"], self.etag_of(self._dir / "index.html"))
        self.assertEqual(data, b'<html><div id="root"></div></html>')

    def test_conditional_request_revalidates_with_304(self) -> None:
        etag = self.etag_of(self._dir / "index.html")
        status, headers, data = self.call("GET", "/", headers={"If-None-Match": etag})
        self.assertEqual(status, 304)
        self.assertEqual(data, b"")
        self.assertEqual(headers["ETag"], etag)

    def test_assets_are_immutable_javascript(self) -> None:
        status, headers, _ = self.call("GET", "/assets/app.js")
        self.assertEqual(status, 200)
        self.assertEqual(headers["Content-Type"], "text/javascript; charset=utf-8")
        self.assertEqual(headers["Cache-Control"], "public, max-age=31536000, immutable")

    def test_head_entry_page_has_length_but_no_body(self) -> None:
        status, headers, data = self.call("HEAD", "/")
        self.assertEqual(status, 200)
        self.assertEqual(data, b"")
        self.assertGreater(int(headers["Content-Length"]), 0)

    def test_unknown_extension_is_404(self) -> None:
        status, _, data = self.call("GET", "/nope.txt")
        self.assertEqual(status, 404)
        self.assertEqual(json.loads(data)["detail"], "文件不存在")

    def test_extension_less_path_falls_back_to_index(self) -> None:
        status, headers, data = self.call("GET", "/some/workbench/view")
        self.assertEqual(status, 200)
        self.assertEqual(headers["Content-Type"], "text/html; charset=utf-8")
        self.assertEqual(data, b'<html><div id="root"></div></html>')

    def test_dot_and_empty_segments_are_404(self) -> None:
        for path in ("/assets/../index.html", "/%2e%2e/", "/a//b", "/assets/..%2F..%2Fetc%2Fpasswd"):
            status, _, data = self.call("GET", path)
            self.assertEqual(status, 404, path)
            self.assertEqual(json.loads(data)["detail"], "路径不存在")

    def test_percent_encoded_asset_is_served(self) -> None:
        status, headers, _ = self.call("GET", "/assets/%61pp.js")
        self.assertEqual(status, 200)
        self.assertIn("javascript", headers["Content-Type"])

    def test_post_to_static_is_405(self) -> None:
        status, headers, _ = self.call("POST", "/")
        self.assertEqual(status, 405)
        self.assertEqual(headers["Allow"], "GET, HEAD")


class EmptyDistTests(OwnServerMixin, unittest.TestCase):
    """Without a built frontend the shell routes answer a readable 404."""

    _previous = None
    _dir = None

    @classmethod
    def setUpClass(cls) -> None:
        cls._dir = Path(tempfile.mkdtemp(prefix="meddra-empty-dist-"))
        cls._previous = service.DIST
        service.DIST = cls._dir
        cls.app = service.App("portable", "d" * 32)
        cls.server = serve(cls.app)

    @classmethod
    def tearDownClass(cls) -> None:
        stop(cls.server)
        service.DIST = cls._previous
        shutil.rmtree(cls._dir, ignore_errors=True)

    def test_missing_frontend_reports_build_hint(self) -> None:
        for path in ("/", "/some/view"):
            status, _, data = self.call("GET", path)
            self.assertEqual(status, 404, path)
            self.assertEqual(json.loads(data)["detail"], "前端尚未构建，请先运行 npm run build")

    def test_missing_file_with_extension_stays_file_not_found(self) -> None:
        status, _, data = self.call("GET", "/nope.txt")
        self.assertEqual(status, 404)
        self.assertEqual(json.loads(data)["detail"], "文件不存在")


# ---- the shutdown endpoint --------------------------------------------------------------------------


class ShutdownTests(OwnServerMixin, unittest.TestCase):
    """POST /api/runtime/shutdown, handled by the Handler without a route."""

    @classmethod
    def setUpClass(cls) -> None:
        cls.app = service.App("portable", "x" * 32)
        cls.server = serve(cls.app)

    @classmethod
    def tearDownClass(cls) -> None:
        stop(cls.server)

    def setUp(self) -> None:
        self.app.on_shutdown = None

    def tearDown(self) -> None:
        self.app.on_shutdown = None

    def test_runtime_info_reports_callback_availability(self) -> None:
        self.assertFalse(self.json_call("GET", "/api/runtime-info")[2]["shutdown_available"])
        self.app.on_shutdown = lambda: None
        self.assertTrue(self.json_call("GET", "/api/runtime-info")[2]["shutdown_available"])

    def test_shutdown_without_callback_is_409(self) -> None:
        status, _, data = self.call("POST", "/api/runtime/shutdown", body={}, headers=JSON_HEADERS)
        self.assertEqual(status, 409)
        self.assertEqual(json.loads(data), {"detail": "当前运行环境未安装关闭回调"})

    def test_shutdown_with_callback_returns_stopping_and_runs_it(self) -> None:
        called = threading.Event()
        self.app.on_shutdown = called.set
        status, _, data = self.call("POST", "/api/runtime/shutdown", body={}, headers=JSON_HEADERS)
        self.assertEqual(status, 200)
        self.assertEqual(json.loads(data), {"status": "stopping"})
        self.assertTrue(called.wait(5))

    def test_shutdown_get_is_405_with_allow_post(self) -> None:
        status, headers, data = self.call("GET", "/api/runtime/shutdown")
        self.assertEqual(status, 405)
        self.assertEqual(headers["Allow"], "POST")

    def test_shutdown_rejects_foreign_and_null_origins(self) -> None:
        for origin in ("null", f"http://127.0.0.1:{self.port + 1}"):
            status, _, data = self.call("POST", "/api/runtime/shutdown", body={}, headers={**JSON_HEADERS, "Origin": origin})
            self.assertEqual(status, 403, origin)
            self.assertEqual(json.loads(data)["error"], "origin_not_allowed")

    def test_shutdown_rejects_non_json_content_type(self) -> None:
        status, _, data = self.call("POST", "/api/runtime/shutdown", raw=b"stop", headers={"Content-Type": "text/plain"})
        self.assertEqual(status, 415)
        self.assertEqual(json.loads(data)["detail"], "shutdown 仅接受 JSON")

    def test_shutdown_rejects_invalid_json_body(self) -> None:
        status, _, data = self.call("POST", "/api/runtime/shutdown", raw=b"{bad", headers=JSON_HEADERS)
        self.assertEqual(status, 400)
        self.assertEqual(json.loads(data)["detail"], "shutdown 请求体不是有效 JSON")

    def test_shutdown_accepts_null_and_empty_json_literals(self) -> None:
        for raw_body in (b"", b"{}", b"null"):
            status, _, _ = self.call("POST", "/api/runtime/shutdown", raw=raw_body, headers=JSON_HEADERS)
            self.assertEqual(status, 409, raw_body)  # validated, then stopped by the missing callback


# ---- connection handling ----------------------------------------------------------------------------


class KeepaliveConcurrencyTests(ModuleServerTest):
    """Keep-alive reuse and concurrent readers of the shared engine."""

    def test_keep_alive_connection_serves_five_requests(self) -> None:
        conn = http.client.HTTPConnection(HOST, self.port, timeout=5)
        try:
            for _ in range(5):
                conn.request("GET", "/api/runtime-info")
                response = conn.getresponse()
                data = response.read()
                self.assertEqual(response.status, 200)
                self.assertGreater(len(data), 50)
        finally:
            conn.close()

    def test_concurrent_requests_match_serial_results(self) -> None:
        search = {"query": "headache", "levels": ["PT", "LLT"], "mode": "en"}
        suggest = {"terms": ["头痛", "rhabdomyolisys"]}
        baseline = {
            "search": self.json_call("POST", "/api/search", body=search, headers=JSON_HEADERS)[2],
            "details": self.json_call("GET", "/api/details/PT/90000303")[2],
            "suggest": self.json_call("POST", "/api/coding/suggest", body=suggest, headers=JSON_HEADERS)[2],
        }
        failures: list[str] = []

        def worker() -> None:
            try:
                for _ in range(10):
                    checks = {
                        "search": self.json_call("POST", "/api/search", body=search, headers=JSON_HEADERS),
                        "details": self.json_call("GET", "/api/details/PT/90000303"),
                        "suggest": self.json_call("POST", "/api/coding/suggest", body=suggest, headers=JSON_HEADERS),
                    }
                    for name, (status, _, data) in checks.items():
                        if status != 200 or data != baseline[name]:
                            failures.append(f"{name}: {status}")
            except Exception as exc:  # noqa: BLE001 - reported below
                failures.append(repr(exc))

        threads = [threading.Thread(target=worker) for _ in range(8)]
        for thread in threads:
            thread.start()
        for thread in threads:
            thread.join()
        self.assertEqual(failures, [])


# ---- non-current LLT currency -----------------------------------------------------------------------


class NonCurrentTermTests(unittest.TestCase):
    """The fixture marks LLT 90000409 "Old headache" as non-current ("N" in llt.asc).

    An earlier build stored the currency as ``bytes(row[3] or 1 ...)``, or-folding that 0 into 1 so
    every non-current term looked current; the build now stores ``1 if row[3] is None else row[3]``.
    """

    def test_details_report_non_current_llt_as_n(self) -> None:
        data = app_call(_APP, "GET", "/api/details/LLT/90000409")
        self.assertEqual(data["term"]["en_name"], "Old headache")
        self.assertEqual(data["term"]["is_current"], "N")

    def test_search_includes_non_current_llt_by_default(self) -> None:
        result = app_call(_APP, "POST", "/api/search", payload={"query": "old headache", "levels": ["LLT"], "mode": "en"})
        exact = next(group for group in result["groups"] if group["category"] == "exact")
        self.assertEqual(exact["results"][0]["code"], "90000409")
        self.assertEqual(exact["results"][0]["is_current"], "N")

    def test_search_excludes_non_current_llt_when_asked(self) -> None:
        result = app_call(_APP, "POST", "/api/search", payload={"query": "old headache", "levels": ["LLT"],
                                                                "mode": "en", "include_non_current": False})
        codes = [hit["code"] for group in result["groups"] for hit in group["results"]]
        self.assertNotIn("90000409", codes)  # current near matches may stay, the retired term must not
        self.assertFalse(any(group["category"] == "exact" for group in result["groups"]))


if __name__ == "__main__":  # pragma: no cover
    unittest.main()
