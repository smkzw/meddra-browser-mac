"""The local service: a loopback-only HTTP server over one shared in-memory index."""

from __future__ import annotations

import base64
import binascii
import json
import mimetypes
import os
import subprocess
import sys
import threading
import time
import traceback
from http import HTTPStatus
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from typing import Any, Callable
from urllib.parse import parse_qs, unquote, urlsplit

from . import coding
from . import dictionary as dic
from . import engine as eng

APP_NAME = "MedDRA Browser"
VERSION = "0.3.0"
HOST = "127.0.0.1"
DIST = dic.ROOT / "frontend" / "dist"
CHECK_INTERVAL = 3.0  # seconds between comparisons of the source files with the loaded index
MAX_BODY = 64 * 1024 * 1024
MAX_IMPORT = 80 * 1024 * 1024
MAX_SUGGEST_TERMS = 2000
LOOPBACK_HOSTS = frozenset({"127.0.0.1", "localhost", "::1", "[::1]", "testserver"})
SECURITY_HEADERS = {
    "X-Content-Type-Options": "nosniff",
    "Content-Security-Policy": "default-src 'self'; img-src 'self' data: blob:; style-src 'self' 'unsafe-inline'; "
                               "connect-src 'self'; font-src 'self'; object-src 'none'; base-uri 'none'; form-action 'none'; "
                               "frame-ancestors 'none'",
    "Referrer-Policy": "no-referrer",
}
TYPES = {".js": "text/javascript; charset=utf-8", ".mjs": "text/javascript; charset=utf-8", ".css": "text/css; charset=utf-8",
         ".html": "text/html; charset=utf-8", ".json": "application/json; charset=utf-8", ".svg": "image/svg+xml",
         ".png": "image/png", ".ico": "image/x-icon", ".woff2": "font/woff2", ".txt": "text/plain; charset=utf-8",
         ".webmanifest": "application/manifest+json"}


class ApiError(Exception):
    """A failure with an HTTP status and a readable explanation, sent as ``{"detail": ...}``."""

    def __init__(self, status: int, detail: Any, headers: dict | None = None):
        super().__init__(detail if isinstance(detail, str) else detail.get("message", detail.get("error")))
        self.status, self.detail, self.headers = status, detail, headers or {}


class Reply:
    """A finished HTTP response: bytes with their content type and extra headers."""

    def __init__(self, body: bytes = b"", content_type: str = "application/json; charset=utf-8", status: int = 200, headers: dict | None = None):
        self.status, self.body, self.content_type, self.headers = status, body, content_type, headers or {}


class Body:
    """A request body together with its content type."""

    def __init__(self, data: bytes = b"", kind: str = ""):
        self.data, self.kind = data, kind


def _bound(value: Any, default: int, low: int, high: int, name: str) -> int:
    """An integer argument inside its allowed range; anything else is a bad request."""
    try:
        number = int(default if value is None or value == "" else value)
    except (TypeError, ValueError):
        raise ApiError(400, f"{name} 必须是整数") from None
    if not low <= number <= high:
        raise ApiError(400, f"{name} 必须在 {low} 到 {high} 之间")
    return number


def _strings(value: Any, name: str) -> list[str]:
    if value is None:
        return []
    if not isinstance(value, list) or not all(isinstance(item, str) for item in value):
        raise ApiError(400, f"{name} 必须是字符串数组")
    return value


class Library:
    """The dictionary engines loaded by this service, and the one index build that may be running."""

    KEPT_ENGINES = 2  # the dictionary in use and the one used before it

    def __init__(self):
        self.lock = threading.Lock()
        self.engines: dict[str, eng.Engine] = {}  # least recently used first
        self.releases: list[dic.Release] = []
        self.scans: list[tuple[Path, list[dic.Release]]] = []
        self.scanned = 0.0
        self.job: dict | None = None

    def catalog(self) -> list[dic.Release]:
        """Releases found under the configured source roots, rescanned at most every few seconds."""
        with self.lock:
            if time.monotonic() - self.scanned >= CHECK_INTERVAL:
                self.rescan()
            return list(self.releases)

    def rescan(self) -> None:
        self.scans = dic.scan_sources()
        self.releases = dic.merge_releases(self.scans)
        self.scanned = time.monotonic()

    def release(self, version: str | None = None) -> dic.Release:
        """The release to serve: the newest complete one unless a version is named."""
        releases = self.catalog()
        try:
            return dic.select_release(releases, version)
        except ValueError as exc:
            empty = not any(release.dirs for release in releases)
            raise ApiError(503 if empty else 404, {"error": "no_dictionary" if empty else "version_not_found", "message": str(exc)}) from None

    def load(self, version: str | None = None) -> eng.Engine:
        """The ready index of a release. A missing or outdated index starts building; until then the answer is 425 with its progress."""
        release = self.release(version)
        engine = self._current(release)
        if engine is None:
            raise ApiError(425, {"error": "index_not_ready", "message": "MedDRA词典索引仍在准备，请等待进度条完成后再操作",
                                 "index": self.progress(release.version, start=True)})
        return engine

    def _current(self, release: dic.Release) -> eng.Engine | None:
        """The loaded index of a release when it still matches the files it was built from, compared at most every few seconds."""
        engine = self.engines.get(release.version)
        if engine is not None and time.monotonic() - engine.checked < CHECK_INTERVAL:
            return engine
        signature = dic.source_signature(release, dic.synonym_files(release))
        with self.lock:
            if engine is None or engine.signature != signature:
                engine = self._open(release, signature)
            if engine is not None:
                engine.checked = time.monotonic()
        return engine

    def _open(self, release: dic.Release, signature: str) -> eng.Engine | None:
        """Load the saved index of a release when it exists and still matches the files it was built from."""
        path = dic.snapshot_path(release)
        meta = eng.read_meta(path)
        self.engines.pop(release.version, None)  # whatever was loaded no longer matches the files
        if meta and meta.get("source_signature") == signature and meta.get("index_signature_version") == dic.SIGNATURE_VERSION:
            try:
                engine = eng.Engine.load(path)
            except (OSError, ValueError):
                return None
            kept = list(self.engines.items())[1 - self.KEPT_ENGINES:]  # a request still using a forgotten index keeps its own reference
            self.engines = {**dict(kept), release.version: engine}
            return engine
        return None

    def progress(self, version: str | None = None, start: bool = False, force: bool = False) -> dict:
        """State of one release's index: ready, running, error or pending. ``start`` builds a missing index; ``force`` builds it again."""
        release = self.release(version)
        with self.lock:
            job = self.job
        if job and job["state"] == "running":
            return dict(job)
        if not force and self._current(release) is not None:
            return _ready(release.version)
        if job and not force and job["version"] == release.version and job["state"] == "error":
            return dict(job)  # a failed build waits for an explicit retry instead of failing again on every request
        return self.begin(release, force) if start or force else _pending(release.version)

    def begin(self, release: dic.Release, force: bool = False) -> dict:
        """Start building the index of a release unless a build is already running."""
        with self.lock:
            if self.job and self.job["state"] == "running":
                return dict(self.job)
            if not force and release.version in self.engines:
                return _ready(release.version)
            now = time.time()
            self.job = job = {"version": release.version, "state": "running", "phase": "preparing", "message": "准备创建本地索引",
                              "percent": 0, "processed_rows": 0, "total_rows": 0, "started_at": now, "updated_at": now, "error": ""}
            threading.Thread(target=self._build, args=(release, job), name="meddra-index", daemon=True).start()
            return dict(job)

    def _build(self, release: dic.Release, job: dict) -> None:
        """Build in a separate process, so the service keeps its small footprint however large the dictionary is."""
        def update(**change: Any) -> None:
            with self.lock:
                if self.job is job:
                    self.job.update(change, updated_at=time.time())

        try:
            folder = str(Path(__file__).resolve().parents[1])
            env = {**os.environ, "PYTHONPATH": folder + (os.pathsep + os.environ["PYTHONPATH"] if os.environ.get("PYTHONPATH") else "")}
            with subprocess.Popen([sys.executable, "-B", "-X", "utf8", "-m", "meddra_browser", "--build", release.version],
                                  stdout=subprocess.PIPE, stderr=subprocess.PIPE, env=env, cwd=folder) as process:
                errors: list[str] = []
                reader = threading.Thread(target=lambda: errors.append(process.stderr.read().decode("utf-8", "replace")), daemon=True)
                reader.start()  # drained while it runs, so a long traceback cannot block the child on a full pipe
                for line in process.stdout:
                    try:
                        event = json.loads(line)
                    except ValueError:
                        continue  # not a progress line
                    if event["phase"] != "ready":
                        update(phase=event["phase"], message=event["message"], percent=min(99, int(event["percent"])),
                               processed_rows=int(event["processed_rows"]))
                reader.join()
                errors = ["".join(errors).strip()]
            if process.returncode:
                raise RuntimeError(errors[0].splitlines()[-1] if errors[0] else f"索引进程异常退出（退出码 {process.returncode}）")
            if self._open(release, dic.source_signature(release, dic.synonym_files(release))) is None:
                raise RuntimeError("索引已生成但无法读取，请重新索引")
            update(state="ready", phase="ready", message="索引完成", percent=100)
        except Exception as exc:  # surface any build failure as a readable index status
            if not isinstance(exc, RuntimeError):
                traceback.print_exc(file=sys.stderr)
            update(state="error", phase="error", message="索引失败", error=str(exc)[:600])


def _ready(version: str) -> dict:
    now = time.time()
    return {"version": version, "state": "ready", "phase": "ready", "message": "索引已可用", "percent": 100,
            "processed_rows": 0, "total_rows": 0, "started_at": now, "updated_at": now, "error": ""}


def _pending(version: str | None, message: str = "索引尚未建立") -> dict:
    now = time.time()
    return {"version": version, "state": "pending", "phase": "pending", "message": message, "percent": 0,
            "processed_rows": 0, "total_rows": 0, "started_at": now, "updated_at": now, "error": ""}


def _one(query: dict, key: str) -> str:
    return (query.get(key) or [""])[0]


def _flag(value: Any, default: bool = False) -> bool:
    if value is None or value == "":
        return default
    return value if isinstance(value, bool) else str(value).strip().lower() in {"1", "true", "yes", "on"}


def _csv(text: str, filename: str, default: str, headers: dict | None = None) -> Reply:
    """CSV for Excel: a byte-order mark keeps Chinese readable on systems that default to another code page."""
    return Reply(("\ufeff" + text).encode("utf-8") if text else b"", "text/csv; charset=utf-8", 200,
                 {"Content-Disposition": coding.attachment(str(filename or ""), default), **(headers or {})})


def _hostname(host_header: str) -> str:
    host = (host_header or "").strip().lower()
    return host[1 : host.index("]")] if host.startswith("[") and "]" in host else host.split(":", 1)[0]


def _authority(value: str) -> tuple[str, str, int] | None:
    """(scheme, hostname, port) of an Origin or Referer header, or None when it is absent or opaque."""
    if not value or value == "null":
        return None
    try:
        parts = urlsplit(value)
        port = parts.port
    except ValueError:
        return None
    if parts.scheme not in {"http", "https"} or not parts.hostname:
        return None
    return parts.scheme, parts.hostname.lower(), port


def _same_authority(host_header: str, value: str) -> bool:
    """Whether an Origin or Referer names this very service: same scheme, host and port."""
    own, other = _authority(f"http://{host_header}"), _authority(value)
    return bool(own and other and other[0] == "http" and other[1] == own[1] and (other[2] or 80) == (own[2] or 80))


class App:
    """Everything behind the routes: the dictionary library, the runtime facts and how to stop."""

    def __init__(self, mode: str, instance_id: str):
        self.library = Library()
        self.mode, self.instance_id = mode, instance_id
        self.on_shutdown: Callable[[], None] | None = None
        self._files: dict[str, tuple[Path, str]] = {}
        self._files_at = 0.0

    def runtime_info(self) -> dict:
        """JSON only: the portable entry page (served from file://) may read this one endpoint to find the service."""
        return {"app_name": APP_NAME, "version": VERSION, "distribution_mode": self.mode,
                "instance_id": self.instance_id, "shutdown_available": self.on_shutdown is not None}

    def files(self) -> dict[str, tuple[Path, str, str]]:
        """The built workbench files by relative path with their content type and validator, looked up again every few seconds."""
        if time.monotonic() - self._files_at >= 5:
            found: dict[str, tuple[Path, str, str]] = {}
            for item in DIST.rglob("*"):
                try:
                    info = item.stat()
                except OSError:
                    continue
                found[item.relative_to(DIST).as_posix()] = (
                    item, TYPES.get(item.suffix.lower()) or mimetypes.guess_type(item.name)[0] or "application/octet-stream",
                    f'"{info.st_size:x}-{info.st_mtime_ns:x}"')
            self._files = found
            self._files_at = time.monotonic()
        return self._files

    # ---- routes -----------------------------------------------------------------------------------

    ROUTES = (
        ("GET", "/api/bootstrap", "bootstrap"),
        ("GET", "/api/status", "status"),
        ("GET", "/api/index-status", "index_status"),
        ("GET", "/api/releases", "releases"),
        ("GET", "/api/source-roots", "source_roots"),
        ("POST", "/api/source-roots", "add_source_root"),
        ("POST", "/api/source-roots/pick", "pick_source_root"),
        ("POST", "/api/reindex", "reindex"),
        ("POST", "/api/search", "search"),
        ("POST", "/api/advanced-search", "advanced_search"),
        ("GET", "/api/code/{}", "code"),
        ("GET", "/api/details/{}/{}", "details"),
        ("GET", "/api/tree/{}", "tree"),
        ("GET", "/api/smq/search", "smq_search"),
        ("GET", "/api/smq/{}", "smq"),
        ("GET", "/api/synonyms", "synonyms"),
        ("POST", "/api/export/csv", "export_csv"),
        ("POST", "/api/coding/import", "coding_import"),
        ("POST", "/api/coding/suggest", "coding_suggest"),
        ("POST", "/api/coding/validate", "coding_validate"),
        ("POST", "/api/coding/export", "coding_export"),
    )

    def api(self, method: str, path: str, query: dict, body: Body):
        """Answer one API request: the route whose pattern matches, with each ``{}`` value passed as an argument."""
        wanted, allowed = path.split("/"), set()
        for known, pattern, name in self.ROUTES:
            parts = pattern.split("/")
            if len(parts) != len(wanted) or not all(part == got or part == "{}" for part, got in zip(parts, wanted)):
                continue
            if known == method or (method == "HEAD" and known == "GET"):
                return getattr(self, name)(*[got for part, got in zip(parts, wanted) if part == "{}"], query, body)
            allowed.add(known)
        if allowed:
            allowed |= {"HEAD"} if "GET" in allowed else set()
            raise ApiError(405, "不支持的请求方法", {"Allow": ", ".join(sorted(allowed))})
        raise ApiError(404, "API路径不存在")

    @staticmethod
    def _object(body: Body) -> dict:
        if not body.data.strip():
            raise ApiError(400, "请求内容为空")
        try:
            data = json.loads(body.data)
        except ValueError:
            raise ApiError(400, "请求内容不是有效的 JSON") from None
        if not isinstance(data, dict):
            raise ApiError(400, "请求内容必须是 JSON 对象")
        return data

    def bootstrap(self, query: dict, body: Body) -> dict:
        """Everything the workbench needs at start, in one round trip."""
        engine, index, version = None, None, _one(query, "version")
        try:
            engine = self.library.load(version)
            index = self.library.progress(version)
        except ApiError as exc:  # a dictionary that is still being built or missing altogether is a state, not a failure
            index = exc.detail.get("index") if isinstance(exc.detail, dict) else None
            if index is None:
                index = _pending(None, exc.detail.get("message") if isinstance(exc.detail, dict) else str(exc.detail))
        return {"runtime": self.runtime_info(), "releases": [release.as_dict() for release in self.library.catalog()],
                "search_levels": list(dic.SEARCH_LEVELS), "roots": dic.source_status(self.library.scans),
                "index": index, "dictionary": engine.status() if engine is not None else None}

    def status(self, query: dict, body: Body) -> dict:
        engine = self.library.load(_one(query, "version"))
        return {**engine.status(), "index_identity": engine.identity(), "available_versions": [r.as_dict() for r in self.library.catalog()]}

    def index_status(self, query: dict, body: Body) -> dict:
        return self.library.progress(_one(query, "version"), start=_flag(_one(query, "start")), force=_flag(_one(query, "force")))

    def releases(self, query: dict, body: Body) -> dict:
        return {"releases": [release.as_dict() for release in self.library.catalog()], "search_levels": list(dic.SEARCH_LEVELS)}

    def source_roots(self, query: dict, body: Body) -> dict:
        self.library.catalog()
        return {"roots": dic.source_status(self.library.scans)}

    def _sources(self, state: str, label: str = "") -> dict:
        with self.library.lock:
            self.library.rescan()
        return {"status": state, "label": label or "已选择来源", "releases": [r.as_dict() for r in self.library.releases],
                "roots": dic.source_status(self.library.scans)}

    def add_source_root(self, query: dict, body: Body) -> dict:
        try:
            added = dic.add_source_root(str(self._object(body).get("path") or ""))
        except ValueError as exc:
            raise ApiError(400, str(exc)) from None
        self._start_indexing()
        return self._sources("added", added.name)

    def pick_source_root(self, query: dict, body: Body) -> dict:
        try:
            selected = dic.pick_dictionary_folder()
        except ValueError as exc:
            raise ApiError(501, str(exc)) from None
        if selected is None:
            return self._sources("cancelled", "")
        try:
            added = dic.add_source_root(str(selected))
        except ValueError as exc:
            raise ApiError(400, str(exc)) from None
        self._start_indexing()
        return self._sources("added", added.name)

    def _start_indexing(self) -> None:
        try:
            self.library.progress(start=True)
        except ApiError:
            pass

    def reindex(self, query: dict, body: Body) -> dict:
        return self.library.progress(_one(query, "version"), start=True, force=True)

    def search(self, query: dict, body: Body) -> dict:
        data = self._object(body)
        return self.library.load(data.get("version")).search(
            str(data.get("query") or ""), mode=data.get("mode") or "both", levels=_strings(data.get("levels"), "levels") or ["PT"],
            soc_codes=_strings(data.get("soc_codes"), "soc_codes"), include_synonyms=_flag(data.get("include_synonyms"), True),
            ignore_diacritics=_flag(data.get("ignore_diacritics"), True), include_non_current=_flag(data.get("include_non_current"), True),
            limit=_bound(data.get("limit_per_group"), 60, 1, 500, "limit_per_group"), offset=_bound(data.get("offset_per_group"), 0, 0, 10**9, "offset_per_group"))

    def advanced_search(self, query: dict, body: Body) -> dict:
        data = self._object(body)
        conditions = [{"value": str(item.get("value") or ""), "operator": str(item.get("operator") or "contains")}
                      for item in (data.get("conditions") or []) if isinstance(item, dict)][:5]
        return self.library.load(data.get("version")).advanced_search({
            "mode": data.get("mode") or "both", "levels": _strings(data.get("levels"), "levels") or ["PT"], "boolean": data.get("boolean") or "AND",
            "conditions": conditions, "offset": _bound(data.get("offset"), 0, 0, 10**9, "offset"), "limit": _bound(data.get("limit"), 200, 1, 500, "limit")})

    def code(self, code: str, query: dict, body: Body) -> dict:
        return self.library.load(_one(query, "version")).code_lookup(code)

    def details(self, level: str, code: str, query: dict, body: Body) -> dict:
        data = self.library.load(_one(query, "version")).details(level, code)
        if not data.get("found"):
            raise ApiError(404, "术语未找到")
        return data

    def tree(self, view: str, query: dict, body: Body) -> dict:
        return {"nodes": self.library.load(_one(query, "version")).tree(view, _one(query, "level") or None, _one(query, "code") or None)}

    def smq_search(self, query: dict, body: Body) -> dict:
        results = self.library.load(_one(query, "version")).smq_search(_one(query, "query"), eng._langs(_one(query, "mode") or "both"))
        return {"query": _one(query, "query"), "results": results, "count": len(results)}

    def smq(self, code: str, query: dict, body: Body) -> dict:
        data = self.library.load(_one(query, "version")).smq_details(code)
        if not data.get("found"):
            raise ApiError(404, "SMQ未找到")
        return data

    def synonyms(self, query: dict, body: Body) -> dict:
        return self.library.load(_one(query, "version")).synonyms_list(_one(query, "lang") or "en", _bound(_one(query, "limit"), 500, 1, 2000, "limit"))

    def export_csv(self, query: dict, body: Body) -> Reply:
        data = self._object(body)
        return _csv(coding.to_csv([row for row in data.get("rows") or [] if isinstance(row, dict)]), str(data.get("filename") or ""), "meddra_export.csv")

    def coding_import(self, query: dict, body: Body) -> dict:
        filename, content = _one(query, "filename") or "listing.xlsx", body.data
        if body.kind.split(";", 1)[0].strip() == "application/json" or body.data.lstrip()[:1] == b"{":  # older form: JSON with base64
            data = self._object(body)
            encoded = str(data.get("content_base64") or "")
            if not encoded:
                raise ApiError(400, "未收到文件内容")
            if len(encoded) > 110 * 1024 * 1024:
                raise ApiError(413, "文件过大，请控制在 80MB 以内")
            try:
                content = base64.b64decode(encoded, validate=True)
            except (ValueError, binascii.Error):
                raise ApiError(400, "文件内容不是有效的 base64") from None
            filename = data.get("filename") or filename
        if not content:
            raise ApiError(400, "文件为空")
        if len(content) > MAX_IMPORT:
            raise ApiError(413, "文件过大，请控制在 80MB 以内")
        try:
            return coding.parse(content, str(filename))
        except Exception as exc:  # any parsing problem is a readable bad request
            raise ApiError(400, f"解析失败：{exc}") from exc

    def coding_suggest(self, query: dict, body: Body) -> dict:
        data = self._object(body)
        terms = _strings(data.get("terms"), "terms")
        version = data.get("version")
        if not terms:
            return {"suggestions": {}, "count": 0, "version": version, "status": "suggested"}
        if len(terms) > MAX_SUGGEST_TERMS:
            raise ApiError(400, {"error": "suggest_batch_too_large", "message": "一次最多建议 2000 个唯一术语，请前端分块提交",
                                 "max_terms": MAX_SUGGEST_TERMS, "received": len(terms)})
        engine = self.library.load(version)
        identity = engine.identity()
        suggestions = engine.suggest_batch(terms, mode=data.get("mode") or "both", limit=_bound(data.get("limit_per_term"), 5, 1, 20, "limit_per_term"))
        # Suggestions are candidates only: nothing is confirmed until a person reviews it.
        return {"suggestions": suggestions, "count": len(suggestions), "version": identity["version"], "available_languages": identity["available_languages"],
                "source_signature": identity["source_signature"], "index_identity": identity, "auto_accept": False}

    @staticmethod
    def _bind(identity: dict, version: str, signature: str) -> None:
        if identity["source_signature"] != signature or identity["version"] != version:
            raise ApiError(409, {"error": "index_identity_mismatch", "message": "当前词典版本或索引已变更，请重新建议并复审", "index_identity": identity})

    def coding_validate(self, query: dict, body: Body) -> dict:
        data = self._object(body)
        version, signature = data.get("version"), data.get("source_signature")
        if not version or not signature:
            raise ApiError(400, {"error": "export_identity_required", "message": "编码校验需要词典版本和索引签名"})
        engine = self.library.load(version)
        identity = engine.identity()
        self._bind(identity, version, signature)
        decisions = data.get("decisions") if isinstance(data.get("decisions"), dict) else {}
        results = {key: coding.validate_pair(decision, engine.term_by_code) for key, decision in decisions.items()}
        return {"version": identity["version"], "source_signature": identity["source_signature"], "index_identity": identity,
                "results": results, "ok_count": sum(1 for item in results.values() if item.get("ok")),
                "error_count": sum(1 for item in results.values() if not item.get("ok"))}

    def coding_export(self, query: dict, body: Body) -> Reply:
        data = self._object(body)
        mode = str(data.get("export_mode") or "coded").strip().lower()
        if mode not in {"coded", "exceptions", "both"}:
            raise ApiError(400, "export_mode 仅支持 coded / exceptions / both")
        version, signature = str(data.get("dictionary_version") or ""), str(data.get("source_signature") or "")
        terms = [item for item in data.get("unique_terms") or [] if isinstance(item, dict)]
        if len(terms) > coding.MAX_UNIQUE_TERMS:
            raise ApiError(400, {"error": "too_many_terms", "message": f"一次最多导出 {coding.MAX_UNIQUE_TERMS} 个唯一术语"})
        decisions = data.get("decisions") if isinstance(data.get("decisions"), dict) else {}
        try:
            if mode == "exceptions":
                bundle = coding.export_bundle(terms, decisions)
                version = signature = ""
            else:
                if not version or not signature:
                    raise ApiError(400, {"error": "export_identity_required", "message": "正式导出需要词典版本和索引签名"})
                engine = self.library.load(version)
                self._bind(engine.identity(), version, signature)
                bundle = coding.export_bundle(terms, decisions, version=version, signature=signature, lookup=engine.term_by_code)
        except ValueError as exc:
            raise ApiError(409, str(exc)) from exc
        stats = bundle["stats"]
        if mode == "coded":
            rows, default = bundle["coded_rows"], "meddra_coded_listing.csv"
            if not rows:
                raise ApiError(409, {"error": "no_confirmed_codes", "message": "没有已人工确认的编码行可导出；pending/rejected 请改用 export_mode=exceptions", "stats": stats})
        elif mode == "exceptions":
            rows, default = bundle["exception_rows"], "meddra_coding_exceptions.csv"
        else:
            rows, default = bundle["coded_rows"] + bundle["exception_rows"], "meddra_coding_export.csv"
            if not rows:
                raise ApiError(409, {"error": "empty_export", "stats": stats})
        return _csv(coding.to_csv(rows, coding=mode != "exceptions"), str(data.get("filename") or ""), default,
                    {"X-MedDRA-Export-Mode": mode, "X-MedDRA-Coded-Rows": str(len(bundle["coded_rows"]) if mode != "exceptions" else 0),
                     "X-MedDRA-Exception-Rows": str(len(bundle["exception_rows"]) if mode != "coded" else 0),  # the rows this file holds
                     "X-MedDRA-Version": version, "X-MedDRA-Source-Signature": signature})


class Handler(BaseHTTPRequestHandler):
    """One request: loopback and same-origin checks first, then an API route or a workbench file."""
    protocol_version = "HTTP/1.1"
    server_version = f"MedDRA-Browser/{VERSION}"
    timeout = 300  # as long as a browser keeps an idle connection, so it never meets a closed one

    def __getattr__(self, name: str):
        """Every request method goes through the same checks, including those no route can answer."""
        if name.startswith("do_"):
            return lambda: self._handle(name[3:])
        raise AttributeError(name)

    def version_string(self) -> str:
        return self.server_version

    def send_error(self, code, message=None, explain=None) -> None:
        """A request that cannot even be parsed gets the same JSON shape and security headers."""
        self.close_connection = True
        self._send(int(code), {"detail": message or HTTPStatus(int(code)).phrase})

    def log_message(self, format: str, *args: Any) -> None:
        pass  # successful requests need no log line; failures are printed where they happen

    @property
    def _has_body(self) -> bool:
        return self.headers.get("Content-Length", "0").strip() not in {"", "0"}

    def _handle(self, method: str) -> None:
        self._consumed = False
        try:
            self._respond(method)
        except ApiError as exc:
            self._send(exc.status, {"detail": exc.detail}, headers=exc.headers)
        except (BrokenPipeError, ConnectionResetError, TimeoutError):
            self.close_connection = True  # the client went away
        except Exception:  # a bug must not take the service down or leave the client waiting
            traceback.print_exc(file=sys.stderr)
            self._send(500, {"detail": {"error": "internal_error", "message": "本地服务处理失败，请重试；详情见启动日志"}})
        finally:
            if not self._consumed and self._has_body:
                self.close_connection = True  # an unread body would otherwise be mistaken for the next request

    def _respond(self, method: str) -> None:
        app, url = self.server.app, urlsplit(self.path)
        if self.path.startswith("//"):
            return self._send(404, {"detail": "路径不存在"})  # an authority-form target is not a workbench path
        path = unquote(url.path).rstrip("/") or "/"
        if path != "/" and any(part in ("", ".", "..") for part in path.split("/")[1:]):
            return self._send(404, {"detail": "路径不存在"})
        hostname = _hostname(self.headers.get("Host", ""))
        if hostname not in LOOPBACK_HOSTS and not hostname.endswith(".localhost"):
            return self._send(403, {"error": "host_not_allowed", "detail": "仅允许本机回环访问"})
        probe = path == "/api/runtime-info" and method in {"GET", "HEAD", "OPTIONS"}
        if path.startswith("/api/") and not self._origin_ok(probe):
            return self._send(403, {"error": "origin_not_allowed", "detail": "禁止跨站访问本地 API"})
        cors = {}
        if probe and self.headers.get("origin") == "null":  # the portable entry page comes from file:// and has a null origin
            cors = {"Access-Control-Allow-Origin": "null", "Access-Control-Allow-Methods": "GET, OPTIONS",
                    "Access-Control-Allow-Headers": self.headers.get("access-control-request-headers") or "Content-Type",
                    "Access-Control-Allow-Private-Network": "true", "Vary": "Origin"}
        if method == "OPTIONS":
            return self._send(204, b"", "text/plain", cors) if cors else self._send(403, {"detail": "禁止跨站访问本地 API"})
        if path == "/api/runtime-info":
            return self._send(200, app.runtime_info(), headers=cors)
        if path.startswith("/api/"):
            if path == "/api/runtime/shutdown":
                return self._shutdown(method)
            body = self._read_body(MAX_IMPORT if path == "/api/coding/import" else MAX_BODY)
            result = app.api(method, path, parse_qs(url.query), Body(body, self.headers.get("content-type") or ""))
            return self._send(result.status, result.body, result.content_type, result.headers) if isinstance(result, Reply) else self._send(200, result)
        if method not in {"GET", "HEAD"}:
            return self._send(405, {"detail": "不支持的请求方法"}, headers={"Allow": "GET, HEAD"})
        files = app.files()
        entry = files.get(path[1:])
        if entry is None:  # an unknown path without a file extension is a workbench view: serve the app shell
            if "." in path.rsplit("/", 1)[-1]:
                return self._send(404, {"detail": "文件不存在"})
            entry = files.get("index.html")
            if entry is None:
                return self._send(404, {"detail": "前端尚未构建，请先运行 npm run build"})
        target, kind, etag = entry
        headers = {"Cache-Control": "public, max-age=31536000, immutable" if path.startswith("/assets/") else "no-cache", "ETag": etag}
        if self.headers.get("if-none-match") == etag:
            return self._send(304, b"", kind, headers)
        try:
            content = target.read_bytes()
        except OSError:
            return self._send(404, {"detail": "文件不存在"})
        self._send(200, content, kind, headers)

    def _origin_ok(self, probe: bool) -> bool:
        """Only this service's own pages may call the API; a file:// page may only probe the runtime info."""
        host, origin = self.headers.get("Host", ""), self.headers.get("origin")
        site, referer = (self.headers.get("sec-fetch-site") or "").lower(), self.headers.get("referer")
        if referer and not probe and (referer == "null" or referer.startswith("file:") or not _same_authority(host, referer)):
            return False
        if origin == "null":
            return probe
        if site in {"cross-site", "same-site"} and not probe:
            return False
        return origin is None or _same_authority(host, origin)

    def _read_body(self, limit: int) -> bytes:
        self._consumed = True
        if self.headers.get("Transfer-Encoding"):
            self.close_connection = True
            raise ApiError(411, "请求必须声明 Content-Length")
        try:
            length = int(self.headers.get("Content-Length") or 0)
        except ValueError:
            raise ApiError(400, "Content-Length 无效") from None
        if length < 0:
            raise ApiError(400, "Content-Length 无效")
        if length > limit:
            self.close_connection = True
            raise ApiError(413, "请求内容过大")
        return self.rfile.read(length) if length > 0 else b""

    def _shutdown(self, method: str) -> None:
        if method != "POST":
            return self._send(405, {"detail": "不支持的请求方法"}, headers={"Allow": "POST"})
        host, origin = self.headers.get("Host", ""), self.headers.get("origin")
        if origin == "null":
            return self._send(403, {"detail": "file:// 来源不得请求关闭服务"})
        if origin is not None and not _same_authority(host, origin):
            return self._send(403, {"detail": "跨站来源不得请求关闭服务"})
        kind = (self.headers.get("content-type") or "").split(";", 1)[0].strip().lower()
        if kind not in {"", "application/json"}:
            return self._send(415, {"detail": "shutdown 仅接受 JSON"})
        body = self._read_body(MAX_BODY)
        if kind == "application/json" and body.strip() not in {b"", b"{}", b"null"}:
            try:
                json.loads(body)
            except ValueError:
                return self._send(400, {"detail": "shutdown 请求体不是有效 JSON"})
        if self.server.app.on_shutdown is None:
            return self._send(409, {"detail": "当前运行环境未安装关闭回调"})
        threading.Thread(target=self.server.app.on_shutdown, daemon=True).start()  # the response leaves first
        self._send(200, {"status": "stopping"})

    def _send(self, status: int, body: Any, content_type: str = "application/json; charset=utf-8", headers: dict | None = None) -> None:
        if isinstance(body, (dict, list)):
            body = json.dumps(body, ensure_ascii=False, separators=(",", ":")).encode("utf-8")
        if self.request_version == "HTTP/0.9":  # Python 3.12 and older would answer an unreadable request line without any status line
            self.request_version = "HTTP/1.1"
        try:
            self.send_response(status)
            for key, value in {**SECURITY_HEADERS, "Cache-Control": "no-store", **(headers or {})}.items():
                self.send_header(key, value)
            self.send_header("Content-Type", content_type)
            if status != 204:
                self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            if body and self.command != "HEAD":
                self.wfile.write(body)
        except OSError:
            self.close_connection = True  # the client went away while its answer was on the way


class Server(ThreadingHTTPServer):
    """Serves an already bound loopback socket; every connection gets its own thread."""
    daemon_threads = True
    request_queue_size = 32

    def __init__(self, listener, app: App):
        super().__init__((HOST, 0), Handler, bind_and_activate=False)
        self.socket.close()
        self.socket, self.server_port, self.app = listener, listener.getsockname()[1], app
        self.server_activate()

    def handle_error(self, request, client_address) -> None:
        """A client that vanished mid-request is routine; any other failure is logged and the service goes on."""
        kind = traceback.format_exc().strip().rsplit("\n", 1)[-1]
        if not kind.startswith(("BrokenPipeError", "ConnectionResetError", "ConnectionAbortedError", "TimeoutError")):
            traceback.print_exc(file=sys.stderr)
