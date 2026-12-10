"""Find MedDRA ASCII releases on this machine and remember where the user pointed."""

from __future__ import annotations

from collections import deque
from dataclasses import dataclass
from hashlib import sha1
import json
import os
from pathlib import Path
import re
import subprocess
import sys
from typing import Iterator

LEVELS = ("SOC", "HLGT", "HLT", "PT", "LLT")
LEVEL_LABELS = {
    "SOC": "系统器官分类",
    "HLGT": "高位组语",
    "HLT": "高位语",
    "PT": "首选语",
    "LLT": "低位语",
    "SMQ": "标准MedDRA查询",
}
SEARCH_LEVELS = (*LEVELS, "SMQ")
SOURCE_FILES = ("soc", "hlgt", "hlt", "pt", "llt", "mdhier", "hlt_pt", "hlgt_hlt", "soc_hlgt", "smq_list", "smq_content")
OPTIONAL_FILES = ("intl_ord",)
SIGNATURE_VERSION = "3.0"
SKIP_DIRS = {"node_modules", "__pycache__", "wheelhouse", "qa-worktrees"}
MAX_WALK_DIRS = 4000
MAX_WALK_DEPTH = 6

ROOT = Path(__file__).resolve().parents[2]  # the repository, or the payload folder inside an app bundle


def state_dir() -> Path:
    return Path(os.environ.get("MEDDRA_BROWSER_STATE_DIR") or ROOT / "backend" / "data").expanduser()


def fallback_dictionary_dir() -> Path | None:
    """The Mac app also looks beside its state folder, where users may have copied releases."""
    if sys.platform != "darwin" or os.environ.get("MEDDRA_DISTRIBUTION_MODE") != "free_mac":
        return None
    return state_dir().parent / "dictionaries"


def unique(items):
    return list(dict.fromkeys(items))


def roots_file() -> Path:
    return state_dir() / "source_roots.json"


def load_roots() -> list[Path]:
    try:
        rows = json.loads(roots_file().read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return []
    paths = [Path(row["path"]).expanduser() for row in rows if isinstance(row, dict) and row.get("path")]
    return unique(paths)


def source_roots() -> list[Path]:
    """Where to look, in priority order: the environment, folders the user picked, then the Mac app fallback."""
    env = [Path(item.strip()).expanduser() for item in os.environ.get("MEDDRA_SOURCE_ROOT", "").split(os.pathsep) if item.strip()]
    fallback = fallback_dictionary_dir()
    return unique([*env, *load_roots(), *([fallback] if fallback else [])])


@dataclass(frozen=True)
class Release:
    """One MedDRA version together with the folder that holds each available language."""

    version: str
    dirs: tuple[tuple[str, Path], ...]  # (language, ASCII folder), English first
    root: Path
    conflicts: tuple[str, ...] = ()

    @property
    def languages(self) -> tuple[str, ...]:
        return tuple(lang for lang, _ in self.dirs)

    @property
    def complete(self) -> bool:
        return len(self.dirs) == 2

    def as_dict(self) -> dict:
        missing = [lang for lang in ("en", "zh") if lang not in self.languages]
        data = {
            "version": self.version,
            "complete": self.complete,
            "usable": bool(self.dirs),
            "available_languages": list(self.languages),
            "missing_languages": missing,
        }
        if self.conflicts:
            data["source_conflicts"] = list(self.conflicts)
        return data


def _walkable(path: Path) -> bool:
    """Skip hidden and build folders, and this repository's own checkouts — not user folders named like the app."""
    try:
        if not path.is_dir() or path.name.startswith(".") or path.name in SKIP_DIRS:
            return False
        checkout = path.name.startswith("meddra-browser-mac") and (path / ".git").exists() and (path / "frontend").is_dir()
        return not checkout
    except OSError:
        return False


def iter_dictionary_dirs(root: Path) -> Iterator[Path]:
    """Bounded breadth-first walk yielding every folder that holds a ``soc.asc``."""
    queue, seen = deque([(root, 0)]), 0
    while queue:
        folder, depth = queue.popleft()
        seen += 1
        if seen > MAX_WALK_DIRS or depth > MAX_WALK_DEPTH:
            continue
        try:
            if (folder / "soc.asc").is_file():
                yield folder
                continue
            if depth == MAX_WALK_DEPTH:
                continue
            children = sorted(folder.iterdir(), key=lambda item: item.name.lower())
        except OSError:
            continue
        queue.extend((child, depth + 1) for child in children if _walkable(child))


def infer_language(path: Path) -> str | None:
    lowered = " ".join(part.lower() for part in path.parts)
    if "chinese" in lowered or "chn" in lowered:
        return "zh"
    if "english" in lowered or "eng" in lowered or path.name.lower() == "medascii":
        return "en"
    return "zh" if path.name.lower().startswith("ascii-") else None


def infer_language_from_content(path: Path) -> str | None:
    try:
        sample = (path / "soc.asc").read_bytes()[:4000].decode("utf-8", "replace")
    except OSError:
        return None
    if re.search(r"[\u4e00-\u9fff]", sample):
        return "zh"
    return "en" if re.search(r"[A-Za-z]", sample) else None


def parse_version(text: str) -> str | None:
    """Read a version from folder names such as ``MedDRA_29_0_English``, ``ascii-290`` or ``28_1_CHN``."""
    name = text.replace("-", "_")
    ascii_release = re.search(r"ascii_(\d{3})", name, re.IGNORECASE)
    if ascii_release:
        digits = ascii_release[1]
        return f"{int(digits[:2])}.{int(digits[2:])}"
    package = re.search(r"MedDRA_(\d{1,2})_(\d+)", name, re.IGNORECASE)
    if package:
        return f"{int(package[1])}.{int(package[2])}"
    whole = re.fullmatch(r"(\d{2})_(?:(\d+)_)?(ENG|CHN)", name, re.IGNORECASE)
    return f"{int(whole[1])}.{int(whole[2] or 0)}" if whole else None


def infer_version(path: Path) -> str | None:
    for part in (path.name, *(parent.name for parent in path.parents)):
        version = parse_version(part)
        if version:
            return version
    return None


def normalize_version(version: str | None) -> str:
    match = re.search(r"(\d{1,2})[._-](\d+)", version or "")
    return f"{int(match[1])}.{int(match[2])}" if match else (version or "").strip()


def version_key(version: str) -> tuple[int, int, str]:
    major, _, minor = normalize_version(version).partition(".")
    try:
        return int(major or 0), int(minor or 0), ""
    except ValueError:
        return 9999, 9999, major  # non-numeric versions (e.g. "dev") sort after real numbers


def version_slug(version: str) -> str:
    return normalize_version(version).replace(".", "_")


def _preference(path: Path) -> tuple:
    """Prefer official MedAscii / ascii-* leaves, then shallower paths, then path text."""
    name = path.name.lower()
    return (0 if name == "medascii" or name.startswith("ascii") else 1, len(path.parts), str(path).lower())


def _scan(root: Path) -> list[Release]:
    """Releases under one folder, duplicates inside it resolved, newest first."""
    found: dict[tuple[str, str], Path] = {}
    conflicts: set[tuple[str, str]] = set()
    if root.is_dir():
        for folder in iter_dictionary_dirs(root):
            if SKIP_DIRS & {part.lower() for part in folder.parts}:
                continue
            if not {f"{name}.asc" for name in SOURCE_FILES} <= {path.name for path in folder.glob("*.asc")}:
                continue
            lang = infer_language(folder) or infer_language_from_content(folder)
            version = infer_version(folder)
            if not version or not lang:
                continue
            key = (version, lang)
            if key not in found:
                found[key] = folder
            elif found[key] != folder:
                conflicts.add(key)
                if _preference(folder) < _preference(found[key]):
                    found[key] = folder
    grouped: dict[str, dict[str, Path]] = {}
    for (version, lang), folder in found.items():
        grouped.setdefault(version, {})[lang] = folder
    releases = [
        Release(version, tuple(sorted(dirs.items())), root, tuple(sorted(lang for ver, lang in conflicts if ver == version)))
        for version, dirs in grouped.items()
    ]
    return sorted(releases, key=lambda release: version_key(release.version), reverse=True)


def scan_sources() -> list[tuple[Path, list[Release]]]:
    """Scan every configured source root exactly once: (root, what was found under it)."""
    return [(root, _scan(root)) for root in source_roots()]


def merge_releases(scans: list[tuple[Path, list[Release]]]) -> list[Release]:
    """Combine per-root scans. The first configured source wins for the same version and language."""
    merged: dict[str, Release] = {}
    for _root, releases in scans:
        for release in releases:
            current = merged.get(release.version)
            if current is None:
                merged[release.version] = release
                continue
            extra = tuple(item for item in release.dirs if item[0] not in current.languages)
            conflicts = tuple(sorted({*current.conflicts, *release.conflicts}))
            if extra or conflicts != current.conflicts:
                merged[release.version] = Release(current.version, (*current.dirs, *extra), current.root, conflicts)
    return sorted(merged.values(), key=lambda release: version_key(release.version), reverse=True)


def discover_releases(root: Path | None = None) -> list[Release]:
    """Usable releases, newest first. Pass ``root`` to look only under one folder."""
    return merge_releases([(root.expanduser(), _scan(root.expanduser()))] if root is not None else scan_sources())


def source_status(scans: list[tuple[Path, list[Release]]]) -> list[dict]:
    """Configured sources for the Settings screen. Local paths are deliberately not exposed."""
    return [
        {
            "id": f"source-{index}",
            "label": "、".join(f"MedDRA {release.version}" for release in releases) or "未识别到MedDRA版本",
            "exists": root.exists(),
            "release_count": len(releases),
            "releases": [release.as_dict() for release in releases],
        }
        for index, (root, releases) in enumerate(scans, start=1)
    ]


def select_release(releases: list[Release], version: str | None = None) -> Release:
    wanted = normalize_version(version) if version else None
    if wanted:
        for release in releases:
            if release.version == wanted:
                return release
        raise ValueError(f"未找到 MedDRA {wanted}；本地版本: {', '.join(row.version for row in releases) or '无'}")
    for release in releases:
        if release.dirs:
            return release
    raise ValueError("未发现可用的MedDRA ASCII词典目录，请在设置中加入词典来源")


def snapshot_path(release: Release) -> Path:
    """Where this release's compact index lives. Complete releases share one file per version."""
    slug = version_slug(release.version)
    if release.complete:
        return state_dir() / f"meddra_{slug}.mdx"
    token = "|".join(str(folder) for _, folder in release.dirs)
    return state_dir() / f"meddra_{slug}_{'_'.join(release.languages)}_{sha1(token.encode('utf-8')).hexdigest()[:8]}.mdx"


def synonym_files(release: Release) -> dict[str, Path]:
    """Optional MDB4 synonym lists beside the release. Never required."""
    bases: list[Path] = []
    if env := os.environ.get("MEDDRA_SYNONYM_ROOT"):
        bases.append(Path(env).expanduser())
    for _, folder in (*release.dirs, ("", release.root)):
        bases.extend((folder, folder.parent))
    bases.append(ROOT / "dictionaries")
    for base in unique(bases):
        try:
            near = sorted(path for path in base.iterdir() if path.is_dir() and path.name.upper().startswith("MDB"))
        except OSError:
            near = []
        for candidate in (base, base / "MDB4", base / "MDB41_D241_B123", *near):
            found = {
                lang: path
                for lang, path in (
                    (lang, candidate / f"meddra_synonym_{name}.asc")
                    for lang, name in (("en", "english"), ("zh", "chinese"))
                )
                if path.is_file()
            }
            if found:
                return found
    return {}


def _stat(path: Path) -> str:
    try:
        info = path.stat()
    except OSError:
        return "missing"
    return f"{info.st_size}:{info.st_mtime_ns}"


def source_signature(release: Release, synonyms: dict[str, Path]) -> str:
    """Fingerprint of the release files. Any size or mtime change invalidates the index."""
    parts = [SIGNATURE_VERSION, release.version]
    for lang, folder in release.dirs:
        parts.append(f"{lang}:{folder.resolve()}")
        parts.extend(f"{name}:{_stat(folder / f'{name}.asc')}" for name in (*SOURCE_FILES, *OPTIONAL_FILES))
    parts.extend(f"syn:{lang}:{path.resolve()}:{_stat(path)}" for lang, path in synonyms.items())
    return sha1("\n".join(parts).encode("utf-8")).hexdigest()


def add_source_root(path: str) -> Path:
    """Remember a dictionary folder, most recent first, written atomically."""
    folder = Path(path).expanduser().resolve()
    if not folder.is_dir():
        raise ValueError("目录不存在或不可读取")
    if not discover_releases(folder):
        raise ValueError("未在所选文件夹或其子文件夹中发现可用的MedDRA ASCII词典目录")
    target = roots_file()
    target.parent.mkdir(parents=True, exist_ok=True)
    roots = [folder, *(item for item in load_roots() if item != folder)]
    staging = target.with_name(f".{target.name}.{os.getpid()}.tmp")
    try:
        staging.write_text(json.dumps([{"path": str(item)} for item in roots], ensure_ascii=False, indent=2), encoding="utf-8")
        os.replace(staging, target)
    finally:
        staging.unlink(missing_ok=True)
    return folder


def pick_dictionary_folder() -> Path | None:
    """Native folder dialog for the browser editions. The Mac app uses its own open panel instead."""
    if sys.platform == "darwin":
        command = ["osascript", "-e", 'POSIX path of (choose folder with prompt "请选择MedDRA ASCII词典文件夹或其上级文件夹")']
    elif sys.platform.startswith("win"):
        script = (
            "Add-Type -AssemblyName System.Windows.Forms; "
            "$d = New-Object System.Windows.Forms.FolderBrowserDialog; "
            "$d.Description = '请选择MedDRA ASCII词典文件夹或其上级文件夹'; $d.ShowNewFolderButton = $false; "
            "if ($d.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) { "
            "[Console]::OutputEncoding = [System.Text.Encoding]::UTF8; Write-Output $d.SelectedPath }"
        )
        command = ["powershell", "-NoProfile", "-STA", "-Command", script]
    else:
        raise ValueError("当前系统不支持本地文件夹选择器，请改用粘贴路径")
    try:
        result = subprocess.run(command, capture_output=True, text=True, encoding="utf-8", errors="replace", timeout=300, check=False)
    except (OSError, subprocess.SubprocessError) as exc:
        raise ValueError("无法打开本地文件夹选择器") from exc
    if result.stdout.strip():
        return Path(result.stdout.strip()).expanduser()
    if result.returncode == 0 or "cancel" in result.stderr.lower() or "用户已取消" in result.stderr:
        return None
    raise ValueError("本地文件夹选择器已关闭或不可用")
