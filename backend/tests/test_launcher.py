"""Launcher tests: unit coverage of the ``__main__`` helpers, then real subprocess runs of every start mode."""

from __future__ import annotations

import contextlib
import http.client
import importlib.util
import io
import json
import os
from pathlib import Path
import shutil
import socket
import subprocess
import sys
from tempfile import TemporaryDirectory
import threading
import time
from types import SimpleNamespace
import unittest
from unittest.mock import patch

from . import fixture
from meddra_browser import dictionary as dic
from meddra_browser import engine as eng
from meddra_browser import __main__ as launch
from meddra_browser import service

REPO = Path(__file__).resolve().parents[2]
SCRIPT = REPO / "backend" / "meddra_browser" / "__main__.py"
ENTRY = REPO / "portable-index.html"
INSTANCE = "a" * 32


def child_env(**overrides: str) -> dict[str, str]:
    """A child environment without inherited MedDRA settings, so every run configures itself."""
    env = {key: value for key, value in os.environ.items() if not key.startswith("MEDDRA_")}
    env.update(overrides)
    return env


def start_server(mode: str = "portable", instance_id: str = INSTANCE) -> service.Server:
    """A real loopback service on an ephemeral port, with the shutdown button installed."""
    app = service.App(mode, instance_id)
    app.on_shutdown = lambda: None
    server = service.Server(launch.bind_socket(0), app)
    threading.Thread(target=server.serve_forever, kwargs={"poll_interval": 0.05}, daemon=True).start()
    return server


def stop_server(server: service.Server) -> None:
    server.shutdown()
    server.server_close()


def write_port_file(path: Path, hint: dict) -> None:
    path.write_text(launch.PORT_PREFIX + json.dumps(hint, separators=(",", ":")) + ";\n", encoding="utf-8")


def fetch_runtime(port: int, timeout: float = 2.0) -> dict | None:
    """The runtime info of a live service, or None while it is not answering yet."""
    client = http.client.HTTPConnection("127.0.0.1", port, timeout=timeout)
    try:
        client.request("GET", "/api/runtime-info")
        response = client.getresponse()
        if response.status != 200:
            return None
        return json.loads(response.read())
    except (OSError, ValueError, http.client.HTTPException):
        return None
    finally:
        client.close()


def wait_until(action, timeout: float = 20.0, interval: float = 0.05):
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        value = action()
        if value:
            return value
        time.sleep(interval)
    return None


def make_portable_copy(tmp: str) -> Path:
    """The launcher payload in a sandbox folder, with a minimal workbench so startup passes the file check."""
    root = Path(tmp)
    shutil.copytree(REPO / "backend" / "meddra_browser", root / "backend" / "meddra_browser",
                    ignore=shutil.ignore_patterns("__pycache__"))
    (root / "frontend" / "dist").mkdir(parents=True)
    (root / "frontend" / "dist" / "index.html").write_text("<html>portable fixture</html>", encoding="utf-8")
    return root


@contextlib.contextmanager
def launcher_site(root: Path):
    """Point the launcher module at a sandbox copy and give it a quiet environment."""
    with patch.object(launch, "ROOT", root), \
            patch.object(launch, "PORT_FILE", root / "portable-active-port.js"), \
            patch.object(launch, "ADDRESS_FILE", root / "当前服务地址.txt"), \
            patch.object(service, "DIST", root / "frontend" / "dist"), \
            patch.dict(os.environ, {"MEDDRA_BROWSER_STATE_DIR": str(root / "state"), "MEDDRA_BROWSER_PORT": "0",
                                    "MEDDRA_BROWSER_OPEN": "0", "MEDDRA_SOURCE_ROOT": "", "MEDDRA_DISTRIBUTION_MODE": ""}):
        yield


class LauncherPrimitiveTests(unittest.TestCase):
    def test_instance_lock_is_exclusive_and_released_on_exit(self) -> None:
        with TemporaryDirectory() as tmp:
            path = Path(tmp) / ".lock"
            with launch.instance_lock(path) as first:
                self.assertEqual(first, True)
                with launch.instance_lock(path) as second:
                    self.assertEqual(second, False)
            with launch.instance_lock(path) as again:
                self.assertEqual(again, True)

    def test_bind_socket_falls_back_when_the_preferred_port_is_busy(self) -> None:
        occupied = socket.socket()
        occupied.bind((service.HOST, 0))
        occupied.listen(1)
        busy = occupied.getsockname()[1]
        try:
            listener = launch.bind_socket(busy)
            try:
                self.assertNotEqual(listener.getsockname()[1], busy)
                self.assertEqual(listener.getsockname()[0], service.HOST)
                self.assertGreaterEqual(listener.getsockname()[1], 1)
            finally:
                listener.close()
            ephemeral = launch.bind_socket(0)
            try:
                self.assertGreaterEqual(ephemeral.getsockname()[1], 1)
            finally:
                ephemeral.close()
        finally:
            occupied.close()

    def test_write_atomic_replaces_content_without_leftovers(self) -> None:
        with TemporaryDirectory() as tmp:
            target = Path(tmp) / "out.txt"
            launch.write_atomic(target, "first")
            self.assertEqual(target.read_text(encoding="utf-8"), "first")
            launch.write_atomic(target, "second")
            self.assertEqual(target.read_text(encoding="utf-8"), "second")
            self.assertEqual([item.name for item in Path(tmp).iterdir()], ["out.txt"])

    def test_clear_portable_address_removes_both_files_and_tolerates_missing(self) -> None:
        with TemporaryDirectory() as tmp:
            port_file, address_file = Path(tmp) / "port.js", Path(tmp) / "addr.txt"
            port_file.write_text("x", encoding="utf-8")
            address_file.write_text("y", encoding="utf-8")
            with patch.object(launch, "PORT_FILE", port_file), patch.object(launch, "ADDRESS_FILE", address_file):
                launch.clear_portable_address()
                self.assertEqual(list(Path(tmp).iterdir()), [])
                launch.clear_portable_address()  # already gone, still no error


class PortableUrlTests(unittest.TestCase):
    def test_matching_live_instance_yields_its_url(self) -> None:
        server = start_server()
        try:
            with TemporaryDirectory() as tmp:
                path = Path(tmp) / "port.js"
                write_port_file(path, {"port": server.server_port, "instance_id": INSTANCE, "distribution_mode": "portable"})
                with patch.object(launch, "PORT_FILE", path):
                    self.assertEqual(launch.portable_url(), f"http://127.0.0.1:{server.server_port}/")
        finally:
            stop_server(server)

    def test_rejects_mismatched_or_unreachable_instances(self) -> None:
        dead = socket.socket()
        dead.bind((service.HOST, 0))
        dead_port = dead.getsockname()[1]
        dead.close()
        server = start_server()
        plain = start_server(mode="local", instance_id="c" * 32)
        try:
            with TemporaryDirectory() as tmp:
                path = Path(tmp) / "port.js"
                with patch.object(launch, "PORT_FILE", path):
                    cases = [
                        {"port": server.server_port, "instance_id": "b" * 32},  # foreign instance
                        {"port": plain.server_port, "instance_id": "c" * 32},  # live but not a portable service
                        {"port": dead_port, "instance_id": INSTANCE},  # nothing listening
                        {"port": 0, "instance_id": INSTANCE},  # out of range
                        {"port": 70000, "instance_id": INSTANCE},
                    ]
                    for hint in cases:
                        with self.subTest(hint=hint):
                            write_port_file(path, hint)
                            self.assertEqual(launch.portable_url(), None)
        finally:
            stop_server(server)
            stop_server(plain)

    def test_rejects_missing_or_malformed_address_files(self) -> None:
        with TemporaryDirectory() as tmp:
            path = Path(tmp) / "port.js"
            with patch.object(launch, "PORT_FILE", path):
                self.assertEqual(launch.portable_url(), None)  # missing
                path.write_text("var x = 1;\n", encoding="utf-8")  # wrong prefix
                self.assertEqual(launch.portable_url(), None)
                path.write_text(launch.PORT_PREFIX + '{"port": 49123}', encoding="utf-8")  # missing trailing semicolon
                self.assertEqual(launch.portable_url(), None)
                path.write_text(launch.PORT_PREFIX + "{not json};\n", encoding="utf-8")
                self.assertEqual(launch.portable_url(), None)
                write_port_file(path, {"instance_id": INSTANCE})  # no port
                self.assertEqual(launch.portable_url(), None)
                write_port_file(path, {"port": "abc", "instance_id": INSTANCE})
                self.assertEqual(launch.portable_url(), None)


class ReopenPortableTests(unittest.TestCase):
    def test_reuse_announces_the_running_service_and_returns_zero(self) -> None:
        server = start_server()
        try:
            with TemporaryDirectory() as tmp:
                path = Path(tmp) / "port.js"
                write_port_file(path, {"port": server.server_port, "instance_id": INSTANCE})
                ticks = iter([0.0] * 20 + [100.0])  # bounded clock: enough probes, then the wait expires
                fake_time = SimpleNamespace(monotonic=lambda: next(ticks, 100.0), sleep=lambda seconds: None)
                with patch.object(launch, "PORT_FILE", path), \
                        patch.object(launch, "time", fake_time), \
                        patch.dict(os.environ, {"MEDDRA_BROWSER_OPEN": "0"}), \
                        patch.object(launch.webbrowser, "open", return_value=True) as opener, \
                        contextlib.redirect_stdout(io.StringIO()) as captured:
                    self.assertEqual(launch.reopen_portable(), 0)
                self.assertIn("便携版已在运行", captured.getvalue())
                self.assertIn(f"http://127.0.0.1:{server.server_port}/", captured.getvalue())
                opener.assert_not_called()
        finally:
            stop_server(server)

    def test_reuse_gives_up_when_no_service_answers(self) -> None:
        with TemporaryDirectory() as tmp:
            path = Path(tmp) / "port.js"  # never written
            clock = iter([0.0, 5.0, 100.0])
            fake_time = SimpleNamespace(monotonic=lambda: next(clock, 100.0), sleep=lambda seconds: None)
            with patch.object(launch, "PORT_FILE", path), patch.object(launch, "time", fake_time):
                with self.assertRaisesRegex(RuntimeError, "同一个便携文件夹"):
                    launch.reopen_portable()


class ArgumentParsingTests(unittest.TestCase):
    def test_unknown_arguments_are_rejected(self) -> None:
        for argv in (["--bogus"], ["--native"], ["--native", "a.json", "extra"], ["extra"]):
            with self.subTest(argv=argv), self.assertRaisesRegex(RuntimeError, "无法识别的启动参数"):
                launch.main(argv)


class BuildCommandTests(unittest.TestCase):
    def test_build_prints_json_progress_and_writes_a_readable_snapshot(self) -> None:
        with fixture.Dictionary() as root:
            done = subprocess.run([sys.executable, "-I", "-B", "-X", "utf8", str(SCRIPT), "--build", "9.9"],
                                  env=dict(os.environ), capture_output=True, text=True, encoding="utf-8",
                                  errors="replace", timeout=120, cwd=str(REPO))
            self.assertEqual(done.returncode, 0, done.stderr)
            events = [json.loads(line) for line in done.stdout.splitlines() if line.strip()]
            self.assertEqual(events[0]["phase"], "reading")
            self.assertEqual(events[0]["percent"], 0)
            for event in events:
                self.assertEqual({"phase", "percent", "processed_rows"} <= set(event), True, event)
                if event["phase"] != "ready":
                    self.assertIn("message", event)
            self.assertEqual(events[-1]["phase"], "ready")
            self.assertEqual(events[-1]["percent"], 100)
            self.assertGreater(events[-1]["processed_rows"], 0)
            release = dic.select_release(dic.discover_releases(root), "9.9")
            meta = eng.read_meta(dic.snapshot_path(release))
            self.assertEqual(meta["version"], "9.9")

    def test_build_unknown_version_fails_with_a_traceback(self) -> None:
        with fixture.Dictionary(synonyms=False) as root:
            done = subprocess.run([sys.executable, "-I", "-B", "-X", "utf8", str(SCRIPT), "--build", "7.0"],
                                  env=dict(os.environ), capture_output=True, text=True, encoding="utf-8",
                                  errors="replace", timeout=60, cwd=str(REPO))
            self.assertEqual(done.returncode, 1)
            self.assertIn("Traceback", done.stderr)
            self.assertIn("未找到 MedDRA 7.0", done.stderr)


class PortableSessionTests(unittest.TestCase):
    def launch_command(self, root: Path, dict_root: Path) -> tuple[list[str], dict[str, str]]:
        """The portable command with an environment fully configured from the sandbox copy."""
        command = [sys.executable, "-I", "-B", "-X", "utf8", "backend/meddra_browser/__main__.py"]
        env = child_env(MEDDRA_SOURCE_ROOT=str(dict_root), MEDDRA_BROWSER_STATE_DIR=str(root / "state"),
                        MEDDRA_BROWSER_OPEN="0", MEDDRA_BROWSER_PORT="0")
        return command, env

    def test_portable_launch_announces_itself_and_shuts_down_cleanly(self) -> None:
        with TemporaryDirectory(prefix="meddra-e2e-") as tmp:
            root = make_portable_copy(tmp)
            command, env = self.launch_command(root, fixture.make_dictionary(root, synonyms=True))
            port_file = root / "portable-active-port.js"
            address_file = root / "当前服务地址.txt"
            process = subprocess.Popen(command, cwd=str(root), env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
            try:
                text = wait_until(lambda: port_file.read_text(encoding="utf-8").strip() if port_file.exists() else None)
                self.assertEqual(bool(text), True, "portable launcher did not write its port file in time")
                self.assertEqual(text.startswith(launch.PORT_PREFIX) and text.endswith(";"), True, text)
                hint = json.loads(text[len(launch.PORT_PREFIX):-1])
                port, url = hint["port"], f"http://127.0.0.1:{hint['port']}/"
                self.assertEqual(hint["url"], url)
                self.assertEqual(hint["distribution_mode"], "portable")
                self.assertEqual(len(hint["instance_id"]), 32)
                runtime = wait_until(lambda: fetch_runtime(port))
                self.assertNotEqual(runtime, None, "runtime info never answered")
                self.assertEqual(runtime["distribution_mode"], "portable")
                self.assertEqual(runtime["instance_id"], hint["instance_id"])
                self.assertEqual(runtime["shutdown_available"], True)
                self.assertEqual(runtime["app_name"], "MedDRA Browser")
                self.assertEqual(address_file.read_text(encoding="utf-8"), url + "\n")

                client = http.client.HTTPConnection("127.0.0.1", port, timeout=5)
                try:
                    client.request("POST", "/api/runtime/shutdown")  # no Origin header, no body
                    response = client.getresponse()
                    self.assertEqual(response.status, 200)
                    self.assertEqual(json.loads(response.read()), {"status": "stopping"})
                finally:
                    client.close()
                outs, _ = process.communicate(timeout=15)
                self.assertEqual(process.returncode, 0, outs)
                self.assertIn("便携版已启动", outs.decode("utf-8", "replace"))
                self.assertEqual(port_file.exists(), False)
                self.assertEqual(address_file.exists(), False)
            finally:
                if process.poll() is None:
                    process.kill()
                with contextlib.suppress(subprocess.TimeoutExpired, ValueError):
                    process.communicate(timeout=10)

    def test_second_portable_launch_reuses_the_running_service(self) -> None:
        with TemporaryDirectory(prefix="meddra-reuse-") as tmp:
            root = make_portable_copy(tmp)
            command, env = self.launch_command(root, fixture.make_dictionary(root, synonyms=True))
            port_file = root / "portable-active-port.js"
            process = subprocess.Popen(command, cwd=str(root), env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
            try:
                text = wait_until(lambda: port_file.read_text(encoding="utf-8").strip() if port_file.exists() else None)
                self.assertEqual(bool(text), True, "portable launcher did not write its port file in time")
                url = json.loads(text[len(launch.PORT_PREFIX):-1])["url"]
                reused = subprocess.run(command, cwd=str(root), env=env, capture_output=True, text=True,
                                        encoding="utf-8", errors="replace", timeout=30)
                self.assertEqual(reused.returncode, 0, reused.stderr)
                self.assertIn("便携版已在运行", reused.stdout)
                self.assertIn(url, reused.stdout)
                self.assertEqual(port_file.read_text(encoding="utf-8").strip(), text)  # the file stays untouched
            finally:
                if process.poll() is None:
                    process.terminate()
                with contextlib.suppress(subprocess.TimeoutExpired, ValueError):
                    process.communicate(timeout=10)


class NativeSessionTests(unittest.TestCase):
    def test_native_mode_reports_ready_and_exits_when_stdin_closes(self) -> None:
        with TemporaryDirectory(prefix="meddra-native-") as tmp:
            root = make_portable_copy(tmp)
            dict_root = fixture.make_dictionary(root, synonyms=True)
            ready = root / "ready.json"
            command = [sys.executable, "-I", "-B", "-X", "utf8", "backend/meddra_browser/__main__.py",
                       "--native", str(ready)]
            env = child_env(MEDDRA_SOURCE_ROOT=str(dict_root), MEDDRA_BROWSER_STATE_DIR=str(root / "state"),
                            MEDDRA_BROWSER_OPEN="0", MEDDRA_BROWSER_PORT="0")
            process = subprocess.Popen(command, cwd=str(root), env=env, stdin=subprocess.PIPE,
                                       stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
            try:
                text = wait_until(lambda: ready.read_text(encoding="utf-8") if ready.exists() else None)
                self.assertEqual(bool(text), True, "native launcher did not write ready.json in time")
                runtime = json.loads(text)
                self.assertEqual(runtime["distribution_mode"], "free_mac")
                self.assertEqual(len(runtime["instance_id"]), 32)
                self.assertEqual(runtime["url"], f"http://127.0.0.1:{runtime['port']}/")
                info = wait_until(lambda: fetch_runtime(runtime["port"]))
                self.assertNotEqual(info, None, "runtime info never answered")
                self.assertEqual(info["distribution_mode"], "free_mac")
                self.assertEqual(info["instance_id"], runtime["instance_id"])
                self.assertEqual(info["shutdown_available"], False)
                process.stdin.close()
                self.assertEqual(process.wait(timeout=10), 0)
            finally:
                if process.poll() is None:
                    process.kill()
                with contextlib.suppress(subprocess.TimeoutExpired, ValueError):
                    process.communicate(timeout=10)


class MissingFrontendTests(unittest.TestCase):
    def test_missing_workbench_files_abort_with_a_readable_error(self) -> None:
        with TemporaryDirectory(prefix="meddra-nofe-") as tmp:
            root = Path(tmp)
            shutil.copytree(REPO / "backend" / "meddra_browser", root / "backend" / "meddra_browser",
                            ignore=shutil.ignore_patterns("__pycache__"))
            env = child_env(MEDDRA_SOURCE_ROOT="", MEDDRA_BROWSER_STATE_DIR=str(root / "state"),
                            MEDDRA_BROWSER_OPEN="0", MEDDRA_BROWSER_PORT="0")
            done = subprocess.run([sys.executable, "-I", "-B", "-X", "utf8", "backend/meddra_browser/__main__.py"],
                                  cwd=str(root), env=env, capture_output=True, text=True, encoding="utf-8",
                                  errors="replace", timeout=30)
            self.assertEqual(done.returncode, 1)
            self.assertIn("缺少工作台文件", done.stderr)


class LockContentionTests(unittest.TestCase):
    def test_portable_second_launch_reuses_then_times_out(self) -> None:
        with TemporaryDirectory(prefix="meddra-lockp-") as tmp:
            root = Path(tmp)
            (root / "frontend" / "dist").mkdir(parents=True)
            (root / "frontend" / "dist" / "index.html").write_text("fixture", encoding="utf-8")
            with launcher_site(root):
                (root / "state").mkdir(parents=True, exist_ok=True)
                with launch.instance_lock(root / ".meddra-portable.lock") as owned:
                    self.assertEqual(owned, True)
                    clock = iter([0.0, 5.0, 100.0])
                    fake_time = SimpleNamespace(monotonic=lambda: next(clock, 100.0), sleep=lambda seconds: None)
                    with patch.object(launch, "time", fake_time):
                        with self.assertRaisesRegex(RuntimeError, "同一个便携文件夹"):
                            launch.main([])
                names = {item.name for item in root.iterdir()}
                self.assertNotIn("portable-active-port.js", names)
                self.assertNotIn("当前服务地址.txt", names)

    def test_dev_second_launch_reports_a_busy_data_directory(self) -> None:
        with TemporaryDirectory(prefix="meddra-lockd-") as tmp:
            root = Path(tmp)
            (root / "frontend" / "dist").mkdir(parents=True)
            (root / "frontend" / "dist" / "index.html").write_text("fixture", encoding="utf-8")
            with launcher_site(root):
                self.assertEqual(dic.state_dir(), root / "state")
                (root / "state").mkdir(parents=True, exist_ok=True)
                with launch.instance_lock(root / "state" / ".launch.lock") as owned:
                    self.assertEqual(owned, True)
                    with self.assertRaisesRegex(RuntimeError, "当前数据目录已被另一工作台使用"):
                        launch.main(["--dev"])


@unittest.skipUnless(shutil.which("node"), "Node is required to run the entry page JavaScript")
class PortableEntryPageTests(unittest.TestCase):
    """The shipped entry page finds and follows only the matching live portable service."""

    HINT = {"port": 49123, "instance_id": INSTANCE, "distribution_mode": "portable"}

    def exercise(self, hint=None, live=None, blocked=False):
        source = ENTRY.read_text(encoding="utf-8").split("<script>", 1)[1].split("</script>", 1)[0]
        before = """
            const nodes = new Map();
            const actions = { visits: [], probes: [] };
            global.window = { location: { replace(url) { actions.visits.push(url); } } };
            global.document = {
              querySelector(selector) {
                if (!nodes.has(selector)) nodes.set(selector, { addEventListener() {} });
                return nodes.get(selector);
              },
              createElement() { return { remove() {} }; },
              head: { append(script) {
                if (hint) window.__MEDDRA_PORTABLE_RUNTIME = hint;
                queueMicrotask(() => script.onload());
              } }
            };
            global.fetch = async (url) => {
              actions.probes.push(url);
              if (blocked) throw new Error("browser declined local access");
              return { ok: true, async json() { return live; } };
            };
        """
        after = """
            process.stdout.write(JSON.stringify({
              ...actions, status: nodes.get("#status").textContent, manual: !nodes.get("#manual").hidden
            }));
        """
        values = f"const [hint, live, blocked] = {json.dumps([hint, live, blocked])};"
        script = values + before + source.replace("    detect();", "    await detect();") + after
        result = subprocess.run(["node", "--input-type=module", "-e", script],
                                check=True, capture_output=True, text=True, timeout=10)
        return json.loads(result.stdout)

    def test_follows_only_the_matching_live_instance(self):
        result = self.exercise(self.HINT, dict(self.HINT, shutdown_available=True))
        self.assertEqual(result["visits"], ["http://127.0.0.1:49123/"])
        self.assertEqual(result["probes"], ["http://127.0.0.1:49123/api/runtime-info"])

    def test_stale_or_foreign_instance_does_not_navigate(self):
        for live in (
            None,
            dict(self.HINT, instance_id="b" * 32, shutdown_available=True),
            dict(self.HINT, distribution_mode="free_mac", shutdown_available=True),
            dict(self.HINT, shutdown_available=False),
        ):
            result = self.exercise(self.HINT, live)
            self.assertEqual(result["visits"], [])
            self.assertIn("已失效", result["status"])

    def test_missing_address_never_scans_ports(self):
        for hint in (None, dict(self.HINT, port=65536), dict(self.HINT, instance_id="invalid")):
            result = self.exercise(hint)
            self.assertEqual(result["visits"], [])
            self.assertEqual(result["probes"], [])

    def test_manual_recovery_when_browser_blocks_detection(self):
        result = self.exercise(self.HINT, blocked=True)
        self.assertEqual(result["visits"], [])
        self.assertEqual(result["manual"], True)
        self.assertIn("无法确认", result["status"])


def release_texts() -> dict[str, str]:
    """The first-step launchers exactly as the release build writes them into the portable folder."""
    spec = importlib.util.spec_from_file_location("meddra_release_build", REPO / "scripts" / "build_release.py")
    build = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(build)
    return {"mac": build.MAC_COMMAND, "windows": build.WINDOWS_BAT}


class FirstStepLauncherTests(unittest.TestCase):
    """The files a user double-clicks. Finder and Explorer start them in some other folder, so each must find its own package."""

    def test_windows_batch_file_returns_to_its_own_folder_in_ascii_with_dos_line_endings(self) -> None:
        text = release_texts()["windows"]
        self.assertIn('cd /d "%~dp0"', text)
        self.assertEqual(text.isascii(), True)
        self.assertIn("backend\\meddra_browser\\__main__.py", text)

    @unittest.skipUnless(sys.platform == "darwin" and shutil.which("zsh"), "the Mac first step needs macOS and zsh")
    def test_mac_command_started_from_another_folder_runs_its_own_package(self) -> None:
        with TemporaryDirectory(prefix="meddra-first-step-") as tmp, TemporaryDirectory(prefix="meddra-elsewhere-") as away:
            root, elsewhere = Path(tmp), Path(away)
            make_portable_copy(tmp)
            for arch in ("arm64", "x86_64"):  # whichever this Mac makes the script choose, it is this interpreter
                runtime = root / "tools" / "python" / f"macos-{arch}" / "bin" / "python3.13"
                runtime.parent.mkdir(parents=True)
                runtime.symlink_to(sys.executable)
            script = root / "【Mac】第一步：请双击我运行.command"
            script.write_text(release_texts()["mac"], encoding="utf-8")
            script.chmod(0o755)
            port_file, address_file = root / "portable-active-port.js", root / "当前服务地址.txt"
            env = child_env(MEDDRA_SOURCE_ROOT=str(fixture.make_dictionary(root, synonyms=True)), MEDDRA_BROWSER_OPEN="0", MEDDRA_BROWSER_PORT="0")
            process = subprocess.Popen([shutil.which("zsh"), str(script)], cwd=away, env=env, stdin=subprocess.DEVNULL,
                                       stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
            try:
                text = wait_until(lambda: port_file.read_text(encoding="utf-8").strip() if port_file.exists() else None)
                self.assertEqual(bool(text), True, "the first step did not start the package it belongs to")
                hint = json.loads(text[len(launch.PORT_PREFIX):-1])
                self.assertEqual(hint["distribution_mode"], "portable")
                runtime = wait_until(lambda: fetch_runtime(hint["port"]))
                self.assertEqual((runtime or {}).get("instance_id"), hint["instance_id"])
                client = http.client.HTTPConnection("127.0.0.1", hint["port"], timeout=5)
                try:
                    # the entry page lies next to the script, is opened from file:// (a null origin) and asks this one question
                    client.request("GET", "/api/runtime-info", headers={"Origin": "null"})
                    response = client.getresponse()
                    self.assertEqual(response.status, 200)
                    self.assertEqual(response.getheader("Access-Control-Allow-Origin"), "null")
                    self.assertEqual(json.loads(response.read())["shutdown_available"], True)
                    client.close()

                    def releases() -> list:  # the workbench polls the same way while the first dictionary is found
                        probe = http.client.HTTPConnection("127.0.0.1", hint["port"], timeout=5)
                        try:
                            probe.request("GET", "/api/bootstrap")
                            return json.loads(probe.getresponse().read())["releases"]
                        finally:
                            probe.close()

                    found = wait_until(lambda: releases() or None)
                    self.assertEqual(len(found or []), 1)  # the bound dictionary is found
                    client.request("POST", "/api/runtime/shutdown")
                    self.assertEqual(client.getresponse().status, 200)
                finally:
                    client.close()
                outs, _ = process.communicate(timeout=15)
                self.assertEqual(process.returncode, 0, outs)
                self.assertEqual((root / "backend" / "data").is_dir(), True)  # a portable edition keeps its state in its own folder
                self.assertEqual(sorted(path.name for path in elsewhere.iterdir()), [])  # and nothing lands in the starting folder
                self.assertEqual(port_file.exists(), False)
                self.assertEqual(address_file.exists(), False)
            finally:
                if process.poll() is None:
                    process.kill()
                with contextlib.suppress(subprocess.TimeoutExpired, ValueError):
                    process.communicate(timeout=10)


class WarmIndexCase(unittest.TestCase):
    def test_a_missing_index_is_building_and_leaves_no_traceback(self):
        # A first launch has no index yet: loading one answers 425 and starts the build, which is not a failure.
        def refuse():
            raise service.ApiError(425, {"error": "index_not_ready"})

        with contextlib.redirect_stderr(io.StringIO()) as stderr:
            launch.warm_index(SimpleNamespace(library=SimpleNamespace(load=refuse)))
        self.assertEqual(stderr.getvalue(), "")

    def test_any_other_failure_of_the_warm_up_still_surfaces(self):
        def broken():
            raise OSError("disk gone")

        with self.assertRaises(OSError):
            launch.warm_index(SimpleNamespace(library=SimpleNamespace(load=broken)))


if __name__ == "__main__":
    unittest.main()
