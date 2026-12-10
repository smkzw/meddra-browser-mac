"""Build what is published: the universal Mac app and the portable folder, each as a ZIP with a checksum.

    python3 scripts/build_release.py [--skip-frontend] [--only app|portable] [--sign IDENTITY]

Needs Node.js for the frontend and, for the Mac app, Xcode's command line tools (swiftc, lipo, codesign, iconutil,
sips, ditto), plus network access to fetch each pinned CPython runtime once. Artifacts and the runtime cache live in
``build/``. The backend is standard library only, so nothing is installed into the runtimes.
"""

from __future__ import annotations

import argparse
import getpass
import hashlib
import json
import os
from pathlib import Path
import platform
import plistlib
import shutil
import subprocess
import sys
import tarfile
import tempfile
import zipfile

ROOT = Path(__file__).resolve().parents[1]
BUILD, CACHE = ROOT / "build", ROOT / "build" / "runtime"
APP_NAME, BUNDLE_ID = "MedDRA Browser Mac", "local.meddra.browser.mac"
RUNTIME_RELEASE, PYTHON = "20261110", "3.13.18"
MAC, WINDOWS = ("macos-arm64", "macos-x86_64"), "windows-x86_64"
RUNTIMES = {  # target: (platform triple, SHA-256 of the install_only_stripped archive)
    "macos-arm64": ("aarch64-apple-darwin", "7a2384641584ab9984221fcb0fc9265df465922af71be71410529e2a9c3f0540"),
    "macos-x86_64": ("x86_64-apple-darwin", "d27d59a722db9f69926eb6d9564071247221f45a04da920ea7f3001c97e32f9b"),
    "windows-x86_64": ("x86_64-pc-windows-msvc", "2e0fed09d48989f64c9305da9ff2d37a41c0d13ab2aa6283405b2b620dfbf805"),
}
WINDOWS_EXTRA = "ntpath.py,winreg.py,encodings/cp1252.py,encodings/cp936.py,encodings/cp437.py"  # what only Windows loads
MAC_COMMAND = """#!/bin/zsh
set -eu
root="$(cd "$(dirname "$0")" && pwd)"
arch="$(/usr/bin/uname -m)"
# A translated terminal reports x86_64 even on Apple silicon.
if [[ "$(/usr/sbin/sysctl -n hw.optional.arm64 2>/dev/null || true)" == 1 ||
      "$(/usr/sbin/sysctl -n sysctl.proc_translated 2>/dev/null || true)" == 1 ]]; then
  arch=arm64
fi
case "$arch" in
  arm64|x86_64) ;;
  *) echo "当前 Mac 处理器架构不受支持。" >&2; exit 1 ;;
esac
cd "$root"  # Terminal starts a double-clicked .command in the home folder, not next to the package
runtime="$root/tools/python/macos-$arch/bin/python3.13"
if [[ ! -x "$runtime" ]]; then
  echo "包内 Mac 运行时缺失。请完整解压便携 ZIP 后，再运行 Mac 启动文件。" >&2
  exit 1
fi
exec "$runtime" -I -B -X utf8 backend/meddra_browser/__main__.py
"""
# cmd.exe reads a batch file before Python can select UTF-8: ASCII only, DOS line endings.
WINDOWS_BAT = """@echo off
setlocal EnableExtensions DisableDelayedExpansion
chcp 65001 >nul
cd /d "%~dp0" || goto :failed

set "RUNTIME=tools\\python\\windows-x86_64\\python.exe"
if not exist "%RUNTIME%" (
  echo Bundled Windows x64 runtime is missing. Extract the entire portable ZIP and retry.
  goto :failed
)

"%RUNTIME%" -I -B -X utf8 backend\\meddra_browser\\__main__.py
if errorlevel 1 goto :failed
exit /b 0

:failed
echo Startup failed. Check the message above and make sure this folder is writable.
pause
exit /b 1
"""
GUIDE = """MedDRA Browser 便携版

1. 完整解压 ZIP 到可写文件夹。
2. 双击与你电脑对应的第一步启动文件。Mac 需要 macOS 12 或更新版本，Windows 需要 64 位 Windows 10/11。
3. 启动后会自动打开浏览器。如果页面没有打开，用第二步 HTML 或复制启动窗口中的地址。
4. 在「设置」里选择你已获授权的 MedDRA 词典文件夹。首次建索引可以在界面中查看进度。
5. 导出需要保留的审阅结果，再点「退出便携版」，或在启动窗口按 Ctrl+C。

完整解压后的包自带 Python，首次使用也可离线。包内不含词典。
换电脑或移动文件夹时，原来配置的外部词典路径可能要重选。Windows 上应先解压到本地磁盘。
Mac 首次打开 .command 文件如被系统拦截，请右键该文件并选择「打开」。
"""
# Run inside a payload by its own interpreter: exercise the backend, then store compiled bytecode next to the
# sources it loaded, so a launch never compiles them again. Paths stay relative: no build-machine path is written.
WARM = """\
import os, py_compile, sys
sys.path.insert(0, os.path.join(os.getcwd(), "backend"))
from meddra_browser import __main__, coding, service  # noqa: F401
app = service.App("local", "build")
for method, path, query, body in (("POST", "/api/export/csv", {}, b'{"rows": [{"a": 1}]}'),
                                  ("POST", "/api/coding/import", {"filename": ["a.csv"]}, b"term\\nheadache\\n"),
                                  ("GET", "/api/bootstrap", {}, b"")):
    try:
        app.api(method, path, query, service.Body(body))
    except Exception:
        pass
loaded = sorted({os.path.relpath(module.__file__) for module in list(sys.modules.values()) if getattr(module, "__file__", None)})
ours = [path for path in loaded if path.startswith(os.path.join("backend", "meddra_browser")) and path.endswith(".py")]
# Bytecode is the same on every platform, so what this interpreter loaded is precompiled for each bundled runtime.
names = []
for home in sys.argv[1::2]:
    names += [path[len(home) + 1:] for path in loaded if path.startswith(home + os.sep)]
done = 0
for path in ours:
    py_compile.compile(path, doraise=True, invalidation_mode=py_compile.PycInvalidationMode.UNCHECKED_HASH)
    done += 1
for home, extras in zip(sys.argv[1::2], sys.argv[2::2]):  # library folder, and what only that platform loads
    sources = [os.path.join(home, name) for name in dict.fromkeys(names + [extra for extra in extras.split(",") if extra])]
    for source in sources:
        if source.endswith(".py") and os.path.isfile(source):
            py_compile.compile(source, doraise=True, invalidation_mode=py_compile.PycInvalidationMode.UNCHECKED_HASH)
            done += 1
print(done)
"""


def run(*command: object, cwd: Path | None = None, env: dict | None = None) -> str:
    result = subprocess.run([str(item) for item in command], capture_output=True, text=True, cwd=cwd, env=env)
    if result.returncode:  # a compiler or packaging tool explains itself on stderr: show it instead of a bare exit code
        raise SystemExit(f"命令失败（退出码 {result.returncode}）：{' '.join(str(item) for item in command[:4])}\n{result.stderr.strip()[-4000:]}")
    return result.stdout


def digest(path: Path) -> str:
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def archive(target: str) -> Path:
    """The verified CPython archive of one target, downloaded once."""
    triple, expected = RUNTIMES[target]
    name = f"cpython-{PYTHON}+{RUNTIME_RELEASE}-{triple}-install_only_stripped.tar.gz"
    path = CACHE / name
    if not path.exists() or digest(path) != expected:
        part = path.with_suffix(".part")
        run("curl", "--fail", "--location", "--retry", "3", "--retry-all-errors", "--connect-timeout", "15", "--silent", "--show-error",
            "--output", part, f"https://github.com/astral-sh/python-build-standalone/releases/download/{RUNTIME_RELEASE}/{name}")
        if digest(part) != expected:
            part.unlink(missing_ok=True)
            raise RuntimeError(f"CPython 归档校验失败：{name}")
        part.replace(path)
    return path


def slim(runtime: Path, windows: bool) -> None:
    """Drop what the service never loads: package tools, Tk, headers, documentation and old bytecode."""
    library, binaries = runtime / ("Lib" if windows else "lib/python3.13"), runtime / ("Scripts" if windows else "bin")
    doomed = [library / name for name in ("site-packages", "ensurepip", "idlelib", "tkinter", "turtledemo", "pydoc_data", "test", "tests", "config-3.13-darwin")]
    doomed += [runtime / name for name in ("include", "libs", "share/doc", "share/man", "lib/pkgconfig")]
    doomed += [path for path in binaries.iterdir() if windows or path.name != "python3.13"]
    doomed += [path for folder in (runtime, runtime / "lib", runtime / "DLLs") if folder.is_dir() for path in folder.iterdir()
               if path.name.startswith(("tcl", "tk", "itcl", "thread", "libtcl", "_tkinter"))]
    for path in doomed:
        shutil.rmtree(path) if path.is_dir() and not path.is_symlink() else path.unlink(missing_ok=True)
    if not windows:  # regular files extract cleanly with Windows Explorer, which does not recreate symlinks
        for path in sorted(runtime.rglob("*")):
            if path.is_symlink():
                source = path.resolve(strict=True)
                path.unlink()
                shutil.copy2(source, path)


def runtime(target: str) -> Path:
    """A slimmed CPython for one target, assembled once per version of this file."""
    tag = hashlib.sha256(f"{Path(__file__).read_bytes()}{target}{PYTHON}".encode()).hexdigest()[:12]
    cached = CACHE / f"{target}-{tag}"
    if not cached.exists():
        staging = Path(tempfile.mkdtemp(prefix="assemble-", dir=CACHE))
        with tarfile.open(archive(target)) as bundle:
            bundle.extractall(staging, filter="data")
        slim(staging / "python", target == WINDOWS)
        try:
            (staging / "python").rename(cached)
        except OSError:  # another build published the same cache first
            if not cached.is_dir():
                raise
        shutil.rmtree(staging, ignore_errors=True)
    return cached


def assemble(folder: Path, targets: list[str]) -> None:
    """Everything the editions share: the backend, the built frontend, notices and the requested runtimes."""
    for name in ("backend/meddra_browser", "frontend/dist"):
        shutil.copytree(ROOT / name, folder / name, ignore=shutil.ignore_patterns("__pycache__", "*.pyc"))
    shutil.copy2(ROOT / "LICENSE.md", folder / "LICENSE.md")
    (folder / "notices").mkdir()
    for library in ("react", "react-dom", "scheduler"):
        shutil.copy2(ROOT / "frontend/node_modules" / library / "LICENSE", folder / f"notices/{library}.txt")
    for target in targets:  # the cache is shared with ad hoc measurements, so it never lends its bytecode to a release
        shutil.copytree(runtime(target), folder / "tools/python" / target, symlinks=True, ignore=shutil.ignore_patterns("__pycache__", "*.pyc"))


def precompile(payload: Path, host: str) -> None:
    groups = []
    for target in sorted(folder.name for folder in (payload / "tools/python").iterdir()):
        windows = target == WINDOWS
        groups += [f"tools/python/{target}/{'Lib' if windows else 'lib/python3.13'}", WINDOWS_EXTRA if windows else ""]
    script = payload / "warm.py"
    script.write_text(WARM, encoding="utf-8")
    scratch = tempfile.mkdtemp(prefix="meddra-warm-")
    try:  # nothing may find a dictionary or write a state file on the build machine
        count = run(payload / f"tools/python/{host}/bin/python3.13", "-I", "-B", "-X", "utf8", script, *groups, cwd=payload,
                    env={**os.environ, "MEDDRA_BROWSER_STATE_DIR": scratch, "MEDDRA_SOURCE_ROOT": scratch})
    finally:
        script.unlink()
        shutil.rmtree(scratch, ignore_errors=True)
    print(f"已预编译 {count.strip()} 个模块")


def mac_app(payload: Path, destination: Path, identity: str | None, version: str, build: str) -> None:
    contents = destination / "Contents"
    (contents / "MacOS").mkdir(parents=True)
    shutil.copytree(payload, contents / "Resources/app", symlinks=True)
    parts = [contents / f"MacOS/{arch}" for arch in ("arm64", "x86_64")]
    for arch, part in zip(("arm64", "x86_64"), parts):
        run("xcrun", "swiftc", "-swift-version", "5", "-O", "-target", f"{arch}-apple-macosx12.0", ROOT / "mac/MedDRAApp.swift", "-o", part)
    run("xcrun", "lipo", "-create", *parts, "-output", contents / "MacOS/MedDRA")
    for part in parts:
        part.unlink()
    (contents / "Info.plist").write_bytes(plistlib.dumps({
        "CFBundleName": APP_NAME, "CFBundleDisplayName": APP_NAME, "CFBundleExecutable": "MedDRA", "CFBundleIdentifier": BUNDLE_ID,
        "CFBundleIconFile": "AppIcon", "CFBundlePackageType": "APPL", "CFBundleShortVersionString": version, "CFBundleVersion": build,
        "CFBundleDevelopmentRegion": "zh_CN", "LSApplicationCategoryType": "public.app-category.medical", "LSMinimumSystemVersion": "12.0",
        "LSArchitecturePriority": ["arm64", "x86_64"], "NSHighResolutionCapable": True,
        "NSDocumentsFolderUsageDescription": "读取你选择的 MedDRA 词典和待编码文件。",
        "NSDownloadsFolderUsageDescription": "读取你选择的词典或保存导出的文件。",
    }))
    iconset = destination.parent / "AppIcon.iconset"
    iconset.mkdir()
    for size in (16, 32, 128, 256, 512):
        for scale in (1, 2):
            pixels = size * scale
            run("sips", "-z", pixels, pixels, ROOT / "frontend/public/brand/app-icon-1024.png", "--out", iconset / f"icon_{size}x{size}{'@2x' if scale == 2 else ''}.png")
    run("iconutil", "-c", "icns", iconset, "-o", contents / "Resources/AppIcon.icns")
    sign = ["codesign", "--force", "--sign", identity or "-"]  # ad hoc by default; Developer ID signing and notarization are separate steps
    magic = {b"\xcf\xfa\xed\xfe", b"\xce\xfa\xed\xfe", b"\xca\xfe\xba\xbe"}
    for path in sorted((contents / "Resources/app/tools").rglob("*")):
        if path.is_file() and not path.is_symlink():
            with path.open("rb") as stream:
                macho = stream.read(4) in magic
            if macho:
                run(*sign, path)
    run(*sign, destination)
    run("codesign", "--verify", "--deep", "--strict", destination)


def portable(payload: Path, destination: Path) -> None:
    shutil.copytree(payload, destination, symlinks=True)
    for name, text in (("【Mac】第一步：请双击我运行.command", MAC_COMMAND), ("请先看我.txt", GUIDE)):
        (destination / name).write_text(text, encoding="utf-8")
    (destination / "【Mac】第一步：请双击我运行.command").chmod(0o755)
    (destination / "【Windows】第一步：请双击我运行.bat").write_bytes(WINDOWS_BAT.replace("\n", "\r\n").encode("ascii"))
    shutil.copy2(ROOT / "portable-index.html", destination / "第二步：双击我开始MedDRA浏览.html")


def zip_folder(folder: Path, target: Path, keep_parent: bool = False) -> None:
    if keep_parent:  # an app bundle keeps its launcher bits with ditto; its attributes stay out, or another unarchiver turns them into files inside the bundle
        run("ditto", "-c", "-k", "--keepParent", "--norsrc", "--noextattr", "--noacl", "--noqtn", folder, target)
        return
    with zipfile.ZipFile(target, "w", compression=zipfile.ZIP_DEFLATED, compresslevel=6) as bundle:
        for path in sorted(folder.rglob("*")):
            if path.is_file():
                bundle.write(path, path.relative_to(folder.parent).as_posix())  # the permission bits travel with the entry


def hygiene(*targets: Path) -> None:
    """No dictionary file, cache, development folder or build-machine path may leave in a published package."""
    forbidden = {"node_modules", ".git", ".env", "dist-info", "direct_url.json"}
    suffixes = (".asc", ".mdx", ".sqlite", ".sqlite-shm", ".sqlite-wal")
    markers = {str(Path.home()).encode(), f"\\Users\\{getpass.getuser()}".encode()}
    problems = []
    for target in targets:
        if target.suffix == ".zip":
            with zipfile.ZipFile(target) as bundle:
                entries = [(info.filename, bundle.read(info)) for info in bundle.infolist()]
        else:
            entries = [(path.relative_to(target).as_posix(), path.read_bytes()) for path in target.rglob("*") if path.is_file()]
        for name, data in entries:
            parts = Path(name).parts
            if set(parts) & forbidden or name.endswith(suffixes) or any(marker in data for marker in markers) \
                    or "__MACOSX" in parts or parts[-1].startswith("._"):  # stored attributes would break the app's seal under another unarchiver
                problems.append(f"{target.name}: {name}")
    if problems:
        raise SystemExit("发布包卫生检查未通过：\n  " + "\n  ".join(problems[:20]))


def publish(source: Path, final: Path) -> None:
    """Move an artifact into build/, keeping the previous one until the new one is in place."""
    previous = final.with_name(f".{final.name}.previous")
    if final.exists():
        final.rename(previous)
    try:
        source.rename(final)
    except OSError:
        if previous.exists():
            previous.rename(final)
        raise
    shutil.rmtree(previous) if previous.is_dir() else previous.unlink(missing_ok=True)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--skip-frontend", action="store_true", help="reuse frontend/dist as it is")
    parser.add_argument("--only", choices=("app", "portable"), help="build just one edition")
    parser.add_argument("--sign", help="codesign 身份；缺省为本地 ad hoc 签名")
    args = parser.parse_args()
    if sys.version_info < (3, 12):
        raise SystemExit("打包需要 Python 3.12+")
    version = json.loads((ROOT / "frontend/package.json").read_text(encoding="utf-8"))["version"]
    build = os.environ.get("MEDDRA_BUILD_NUMBER") or run("git", "rev-list", "--count", "HEAD").strip()
    host = "macos-arm64" if platform.machine() == "arm64" else "macos-x86_64"
    CACHE.mkdir(parents=True, exist_ok=True)
    if not args.skip_frontend:
        run("npm", "run", "build", cwd=ROOT / "frontend")
    made: list[tuple[Path, Path]] = []
    with tempfile.TemporaryDirectory(prefix=".release-", dir=BUILD) as name:
        stage = Path(name)
        if args.only != "portable":
            app = assemble_and_build_app(stage, host, args, version, build)
            made += app
        if args.only != "app":
            made.append(portable_edition(stage, host))
        hygiene(*[source for source, _final in made])
        for source, final in made:
            publish(source, final)
    zips = sorted(BUILD.glob("meddra-browser-*.zip"))
    (BUILD / "SHA256SUMS.txt").write_text("".join(f"{digest(path)}  {path.name}\n" for path in zips), encoding="utf-8")
    for _source, final in made:
        print(final)
    print("Mac App 为本地签名，未经过 Developer ID 签名和公证。")
    return 0


def assemble_and_build_app(stage, host, args, version, build) -> list[tuple[Path, Path]]:
    payload = stage / "payload-app"
    assemble(payload, list(MAC))
    precompile(payload, host)
    app = stage / f"{APP_NAME}.app"
    mac_app(payload, app, args.sign, version, build)
    zipped = stage / "meddra-browser-mac-app.zip"
    zip_folder(app, zipped, keep_parent=True)
    return [(app, BUILD / app.name), (zipped, BUILD / zipped.name)]


def portable_edition(stage, host) -> tuple[Path, Path]:
    payload = stage / "payload-portable"
    assemble(payload, [*MAC, WINDOWS])
    precompile(payload, host)
    folder = stage / "meddra-browser-portable"
    portable(payload, folder)
    zipped = stage / "meddra-browser-portable.zip"
    zip_folder(folder, zipped)
    return zipped, BUILD / zipped.name


if __name__ == "__main__":
    raise SystemExit(main())
