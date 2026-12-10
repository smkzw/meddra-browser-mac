"""Measure the engine on a real, licensed dictionary: build time, index size, load time and request latency.

    python3 scripts/benchmark.py --source "/path/to/MedDRA" [--version 29.1] [--keep-state DIR] [--json out.json]

The dictionary is only read. The index goes to a temporary state folder unless ``--keep-state`` names one, in
which case an index that is already there is reused and the build is not timed.
"""

from __future__ import annotations

import argparse
import gc
import http.client
import json
import os
from pathlib import Path
import socket
import statistics
import sys
import tempfile
import threading
import time

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "backend"))

from meddra_browser import dictionary as dic, engine as eng, service  # noqa: E402

SEARCHES = (  # label, query, extra search arguments
    ("exact en", "Rhabdomyolysis", {"mode": "en"}),
    ("exact zh", "横纹肌溶解", {"mode": "zh"}),
    ("zh fragment, PT+LLT", "横纹肌", {"levels": ["PT", "LLT"]}),
    ("common word, PT+LLT", "pain", {"levels": ["PT", "LLT"], "include_synonyms": False}),
    ("two words", "renal failure", {"levels": ["PT", "LLT"]}),
    ("misspelt", "rhabdomyolisys", {"mode": "en", "include_synonyms": False}),
    ("swapped letters", "haedache", {}),
    ("colloquial zh", "心慌", {}),
    ("code fragment", "100390", {}),
    ("broad stem", "hepatitis", {}),
    ("single letter", "a", {"levels": list(dic.LEVELS)}),
    ("SOC filter", "感染", {"levels": ["PT"], "soc_codes": ["10021881"]}),
)
SUGGESTIONS = ["头痛", "高血压", "皮疹", "发热", "恶心", "头晕", "腹泻", "乏力", "咳嗽", "失眠", "贫血", "肺炎", "肝功能异常", "转氨酶升高",
               "白细胞减少", "血小板减少", "过敏性休克", "上呼吸道感染", "心肌梗死", "糖尿病"]
RUNS = 30


def rss() -> float:
    try:
        import resource

        return resource.getrusage(resource.RUSAGE_SELF).ru_maxrss / (1e6 if sys.platform == "darwin" else 1024)
    except ImportError:
        return 0.0


def timings(call, runs: int = RUNS) -> dict:
    """Cold and warm seconds of one call. The first run on a freshly loaded engine is the cold figure."""
    cold = time.perf_counter()
    result = call()
    cold = time.perf_counter() - cold
    for _ in range(3):
        call()
    samples = []
    for _ in range(runs):
        start = time.perf_counter()
        call()
        samples.append(time.perf_counter() - start)
    size = result.get("total_count", len(result.get("nodes", result.get("matches", result.get("candidates", []))))) if isinstance(result, dict) else len(result)
    return {"cold_ms": cold * 1000, "median_ms": statistics.median(samples) * 1000, "p95_ms": sorted(samples)[int(len(samples) * 0.95) - 1] * 1000,
            "max_ms": max(samples) * 1000, "rows": size}


def http_latency(port: int, path: str, body: dict | None, runs: int = RUNS) -> dict:
    """Round trips through the real HTTP server: every request on a new connection, then all on one kept alive."""
    def once(keep: http.client.HTTPConnection | None) -> tuple[float, http.client.HTTPConnection | None]:
        client = keep or http.client.HTTPConnection(service.HOST, port, timeout=10)
        start = time.perf_counter()
        if body is None:
            client.request("GET", path)
        else:
            payload = json.dumps(body, ensure_ascii=False).encode("utf-8")
            client.request("POST", path, payload, {"Content-Type": "application/json"})
        response = client.getresponse()
        data = response.read()
        elapsed = time.perf_counter() - start
        if keep is None:
            client.close()
        return elapsed, client

    fresh, shared = [], []
    kept = None
    for _ in range(runs):
        elapsed, client = once(None)
        fresh.append(elapsed)
        if kept is not None:
            kept.close()
        elapsed, kept = once(kept)
        shared.append(elapsed)
    if kept is not None:
        kept.close()
    return {"new_connection_ms": statistics.median(fresh) * 1000, "keep_alive_ms": statistics.median(shared) * 1000}


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--source", help="folder holding the MedDRA ASCII releases")
    parser.add_argument("--version", help="one release to measure; the newest complete one by default")
    parser.add_argument("--keep-state", help="state folder to build into (and reuse on a later run)")
    parser.add_argument("--json", help="also write every figure to this file")
    args = parser.parse_args()
    if args.source:
        os.environ["MEDDRA_SOURCE_ROOT"] = str(Path(args.source).expanduser())
    temporary = None if args.keep_state else tempfile.TemporaryDirectory(prefix="meddra-bench-")
    os.environ["MEDDRA_BROWSER_STATE_DIR"] = args.keep_state or temporary.name
    dic.state_dir().mkdir(parents=True, exist_ok=True)

    report: dict = {"python": sys.version.split()[0]}
    start = time.perf_counter()
    from meddra_browser import __main__  # noqa: F401  (the whole package, as a launch imports it)

    report["import_s"] = round(time.perf_counter() - start, 3)
    releases = dic.discover_releases()
    if not any(release.dirs for release in releases):
        parser.error("no MedDRA ASCII release found; pass --source or set MEDDRA_SOURCE_ROOT")
    release = dic.select_release(releases, args.version)
    report["version"], report["languages"] = release.version, list(release.languages)
    path = dic.snapshot_path(release)
    reused = args.keep_state is not None and path.is_file()
    if not reused:
        start = time.perf_counter()
        engine = eng.build(release, dic.synonym_files(release))
        report["build_s"] = round(time.perf_counter() - start, 3)
        del engine
    gc.collect()
    before = rss()
    start = time.perf_counter()
    engine = eng.Engine.load(path)
    report.update(load_s=round(time.perf_counter() - start, 3), index_mb=round(path.stat().st_size / 1e6, 1), loaded_mb=round(rss() - before, 1),
                  reused_index=reused, **{key: engine.meta[key] for key in ("term_count", "skipped_rows")})
    report["smq_count"] = len(engine.smq_codes)

    report["search"] = {label: timings(lambda: engine.search(query, **extra)) for label, query, extra in SEARCHES}
    pt = next(row["code"] for row in engine.search("headache", levels=["PT"], limit=1)["groups"][0]["results"])
    code = engine.code_lookup("10000001")["matches"][0]["term"]["code"]
    lookups = {
        "details PT": lambda: engine.details("PT", pt),
        "details LLT": lambda: engine.details("LLT", code),
        "code lookup": lambda: engine.code_lookup(pt),
        "tree roots": lambda: {"nodes": engine.tree("soc")},
        "tree children": lambda: {"nodes": engine.tree("soc", "HLGT", engine.tree("soc")[0]["code"])},
        "SMQ tree": lambda: {"nodes": engine.tree("smq")},
        "SMQ details": lambda: engine.smq_details(engine.smq_codes[0]),
        "SMQ search": lambda: {"results": engine.smq_search("", ("en", "zh"))},
        "advanced search": lambda: engine.advanced_search({"mode": "en", "levels": ["PT"], "boolean": "AND", "conditions": [
            {"value": "renal", "operator": "contains"}, {"value": "failure", "operator": "contains"}]}),
        "suggest 20 terms": lambda: engine.suggest_batch(SUGGESTIONS, "both", 5),
        "synonyms": lambda: engine.synonyms_list("zh", 2000),
        "status": lambda: engine.status(),
    }
    report["lookups"] = {label: timings(call, 10) for label, call in lookups.items()}

    listener = socket.socket()
    listener.bind((service.HOST, 0))
    listener.listen()
    server = service.Server(listener, service.App("local", "benchmark"))
    threading.Thread(target=server.serve_forever, kwargs={"poll_interval": 0.2}, daemon=True).start()
    port = server.server_port
    report["http"] = {
        "search (POST, new / kept connection)": http_latency(port, "/api/search", {"query": "headache", "levels": ["PT", "LLT"], "limit_per_group": 60}),
        "bootstrap (GET)": http_latency(port, "/api/bootstrap", None),
        "static index.html (GET)": http_latency(port, "/", None),
    }
    report["peak_rss_mb"] = round(rss(), 1)
    server.shutdown()
    server.server_close()

    print(f"MedDRA {report['version']} {'+'.join(report['languages'])}: {report['term_count']:,} terms, {report['smq_count']} SMQs")
    print(f"import {report['import_s']} s | build {report.get('build_s', '-')} s | index {report['index_mb']} MB | load {report['load_s']} s (+{report['loaded_mb']} MB)")
    for title, group in (("search", report["search"]), ("lookups", report["lookups"])):
        print(f"\n{title}")
        for label, row in group.items():
            print(f"  {label:<24} cold {row['cold_ms']:8.2f} ms   median {row['median_ms']:8.3f}   p95 {row['p95_ms']:8.3f}   max {row['max_ms']:8.3f}   rows {row['rows']}")
    print("\nHTTP")
    for label, row in report["http"].items():
        print(f"  {label:<40} new connection {row['new_connection_ms']:.2f} ms   keep-alive {row['keep_alive_ms']:.2f} ms")
    print(f"\npeak RSS {report['peak_rss_mb']} MB")
    if args.json:
        Path(args.json).write_text(json.dumps(report, ensure_ascii=False, indent=2), encoding="utf-8")
    if temporary is not None:
        temporary.cleanup()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
