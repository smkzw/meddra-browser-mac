"""Start the MedDRA Browser service: ``--native ready.json`` for the Mac app, no arguments for the portable edition."""

from __future__ import annotations

from contextlib import contextmanager
import http.client
import json
import os
import signal
import socket
import sys
import threading
import time
import traceback
from pathlib import Path
from typing import Iterator
import uuid
import webbrowser

if __package__ in (None, ""):  # started as a plain script by the Mac app or a launcher
    sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from meddra_browser import dictionary as dic, engine as eng, service

ROOT = dic.ROOT
PORT_FILE = ROOT / "portable-active-port.js"
ADDRESS_FILE = ROOT / "当前服务地址.txt"
PORT_PREFIX = "window.__MEDDRA_PORTABLE_RUNTIME = "


@contextmanager
def instance_lock(path: Path) -> Iterator[bool]:
    """Hold a lock file for one session. The OS releases it even when a launcher is closed abruptly."""
    with path.open("a+b") as lock:
        try:
            if os.name == "nt":
                import msvcrt

                lock.seek(0)
                msvcrt.locking(lock.fileno(), msvcrt.LK_NBLCK, 1)
            else:
                import fcntl

                fcntl.flock(lock.fileno(), fcntl.LOCK_EX | fcntl.LOCK_NB)
        except OSError as exc:
            if not isinstance(exc, BlockingIOError) and os.name != "nt":
                raise
            yield False
            return
        yield True


def bind_socket(preferred: int) -> socket.socket:
    """Reserve the loopback port before announcing it to the UI; fall back to any free port."""
    listener = socket.socket()
    try:
        if os.name == "nt":
            listener.setsockopt(socket.SOL_SOCKET, socket.SO_EXCLUSIVEADDRUSE, 1)
        else:
            listener.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        try:
            listener.bind((service.HOST, preferred))
        except OSError:
            if not preferred:
                raise
            listener.bind((service.HOST, 0))
    except BaseException:
        listener.close()
        raise
    return listener


def write_atomic(path: Path, text: str) -> None:
    staging = path.with_name(f".{path.name}.{uuid.uuid4().hex}.tmp")
    try:
        staging.write_text(text, encoding="utf-8")
        staging.replace(path)
    finally:
        staging.unlink(missing_ok=True)


def clear_portable_address() -> None:
    for path in (PORT_FILE, ADDRESS_FILE):
        try:
            path.unlink(missing_ok=True)
        except OSError as exc:
            print(f"无法清除便携版地址文件：{exc}", file=sys.stderr, flush=True)


def open_browser(url: str) -> None:
    """Open the workbench in the default browser unless the launcher or a test turned that off."""
    if os.environ.get("MEDDRA_BROWSER_OPEN", "1") != "0" and not webbrowser.open(url):
        print(f"浏览器没有自动打开。请在地址栏输入 {url}", flush=True)


def portable_url() -> str | None:
    """The running service named by this copy of the portable app, or None when there is none."""
    try:
        text = PORT_FILE.read_text(encoding="utf-8").strip()
        if not text.startswith(PORT_PREFIX) or not text.endswith(";"):
            return None
        hint = json.loads(text[len(PORT_PREFIX):-1])
        port = int(hint["port"])
        if not 1 <= port <= 65535:
            return None
        url = f"http://{service.HOST}:{port}/"
        client = http.client.HTTPConnection(service.HOST, port, timeout=0.5)
        try:  # closed by hand: the connection is no context manager on Python 3.14
            client.request("GET", "/api/runtime-info")
            response = client.getresponse()
            if response.status != 200:
                return None
            current = json.loads(response.read(4096))
        finally:
            client.close()
        if (isinstance(current, dict) and current.get("distribution_mode") == "portable"
                and current.get("instance_id") == hint.get("instance_id") and current.get("shutdown_available")):
            return url
    except (OSError, ValueError, TypeError, KeyError, http.client.HTTPException):
        pass
    return None


def reopen_portable() -> int:
    """A second launch of the same portable folder only brings its running window back."""
    deadline = time.monotonic() + 12
    while time.monotonic() < deadline:
        url = portable_url()
        if url:
            print(f"便携版已在运行：{url}", flush=True)
            threading.Thread(target=open_browser, args=(url,), daemon=True).start()
            time.sleep(0.5)
            return 0
        time.sleep(0.25)
    raise RuntimeError("同一个便携文件夹已有一个启动窗口。请查看原窗口，退出后再启动。")


def build(version: str | None) -> int:
    """The child process of an index job: build one release and print its progress as JSON lines."""
    try:
        release = dic.select_release(dic.discover_releases(), version)
        last: list[dict] = []

        def progress(**event: dict) -> None:
            last[:] = [event]
            print(json.dumps(event, ensure_ascii=False), flush=True)

        eng.build(release, dic.synonym_files(release), progress=progress)
        print(json.dumps({"phase": "ready", "percent": 100, "processed_rows": last[0].get("processed_rows", 0) if last else 0}), flush=True)
        return 0
    except Exception:
        traceback.print_exc(file=sys.stderr)
        return 1


def warm_index(app: service.App) -> None:
    """Load the chosen index in the background while the window opens."""
    try:
        app.library.load()
    except service.ApiError:
        pass  # a missing index is building now; the window reads that from the bootstrap, not from a traceback in the log


def run(listener: socket.socket, instance_id: str, mode: str, ready_path: Path | None) -> None:
    """Serve until a signal, the native parent, the exit button or a failure ends the session."""
    app = service.App(mode, instance_id)
    server = service.Server(listener, app)
    url = f"http://{service.HOST}:{server.server_port}/"
    stopped = threading.Event()

    def stop() -> None:
        if not stopped.is_set():
            stopped.set()
            if mode == "portable":
                clear_portable_address()
            server.shutdown()  # from outside serve_forever's own thread

    def leave() -> None:
        time.sleep(0.3)  # let the exit response leave first
        stop()

    app.on_shutdown = leave if mode == "portable" else None  # the exit button belongs to the portable edition
    for name in ("SIGTERM", "SIGINT", "SIGHUP", "SIGBREAK"):
        number = getattr(signal, name, None)
        if number is not None:
            signal.signal(number, lambda *_: threading.Thread(target=stop, daemon=True).start())
    if ready_path is not None:  # the Mac app never writes to our stdin: its end means the app is gone
        threading.Thread(target=lambda: (os.read(0, 1), stop()), daemon=True, name="native-parent").start()
    warm = threading.Thread(target=warm_index, args=(app,), daemon=True, name="warm-index")
    warm.start()

    runtime = {"port": server.server_port, "url": url, "instance_id": instance_id, "distribution_mode": mode}
    if ready_path is not None:
        warm.join(1.5)  # an index that only needs loading is ready before the first window opens
        write_atomic(ready_path, json.dumps(runtime))
        print(f"工作台已就绪：{url}", flush=True)
    elif mode == "portable":
        write_atomic(PORT_FILE, PORT_PREFIX + json.dumps(runtime, separators=(",", ":")) + ";\n")
        write_atomic(ADDRESS_FILE, f"{url}\n")
        print(f"便携版已启动：{url}\n用完可在工作台点击「退出便携版」，或在此按 Ctrl+C。", flush=True)
        threading.Thread(target=open_browser, args=(url,), daemon=True).start()
    else:
        print(f"开发服务已启动：{url}\n按 Ctrl+C 停止。", flush=True)
        threading.Thread(target=open_browser, args=(url,), daemon=True).start()
    try:
        server.serve_forever(poll_interval=0.3)
    finally:
        server.server_close()
        if mode == "portable":
            clear_portable_address()


def main(argv: list[str]) -> int:
    if argv[:1] == ["--build"]:
        return build(argv[1] if len(argv) > 1 else None)
    if len(argv) == 2 and argv[0] == "--native":
        ready_path, mode = Path(argv[1]), "free_mac"
    elif argv in ([], ["--dev"]):
        ready_path, mode = None, "local" if argv else "portable"
    else:
        raise RuntimeError(f"无法识别的启动参数：{' '.join(argv)}")
    os.environ["MEDDRA_DISTRIBUTION_MODE"] = mode
    os.environ["MEDDRA_INSTANCE_ID"] = instance_id = uuid.uuid4().hex
    os.environ.setdefault("MEDDRA_BROWSER_STATE_DIR", str(ROOT / "backend" / "data"))
    state = dic.state_dir()
    state.mkdir(parents=True, exist_ok=True)
    if not (service.DIST / "index.html").is_file():
        raise RuntimeError("缺少工作台文件。请完整解压发布包，或先构建前端。")
    # Portable addresses belong to the package, even when a test overrides the data directory.
    with instance_lock(ROOT / ".meddra-portable.lock" if mode == "portable" else state / ".launch.lock") as owned:
        if not owned:
            if mode == "portable":
                return reopen_portable()
            raise RuntimeError("当前数据目录已被另一工作台使用。请先退出原窗口。")
        if mode == "portable":
            clear_portable_address()
        try:
            with bind_socket(int(os.environ.get("MEDDRA_BROWSER_PORT", "8765"))) as listener:
                run(listener, instance_id, mode, ready_path)
        finally:
            if mode == "portable":
                clear_portable_address()
    return 0


if __name__ == "__main__":
    try:
        raise SystemExit(main(sys.argv[1:]))
    except (RuntimeError, OSError, ValueError, OverflowError) as exc:
        print(f"MedDRA Browser 启动失败：{exc}", file=sys.stderr, flush=True)
        print("请确认已完整解压到可写文件夹。如果文件缺失，请重新下载发布包。", file=sys.stderr, flush=True)
        raise SystemExit(1) from exc
