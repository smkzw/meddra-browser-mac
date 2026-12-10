"""In-memory MedDRA index: built once from the ASCII files, saved as a single compact file, searched in microseconds.

Every lookup structure is a sorted array, so loading a saved index costs little more than decoding its text, and a
query is a binary search plus an n-gram posting list instead of a scan of the whole dictionary.
"""

from __future__ import annotations

from array import array
from bisect import bisect_left, bisect_right
from collections import Counter, defaultdict
from heapq import nsmallest
from difflib import SequenceMatcher
from itertools import accumulate, chain, combinations
import json
import os
import re
import sys
import time
import unicodedata
from pathlib import Path
from typing import Any, Callable, Iterator

from . import dictionary as dic
from .dictionary import LEVELS, LEVEL_LABELS

MAGIC = b"MEDDRADX"
FORMAT = 7
INT_SIZE = array("i").itemsize
TERM_FILES = ("soc", "hlgt", "hlt", "pt", "llt")  # in level order
FUZZY_RARE_LISTS = 6  # fuzzy matching reads a needle's rarest n-gram lists: a misspelling shows up exactly there
FUZZY_CANDIDATES = 200
SWAP_MAX = 12  # names this short lose too many n-grams to a traded letter pair to be found by them
LANGS = ("en", "zh")
FIELD = {"en": "英文名称", "zh": "中文名称"}
LANG_OF = {label: lang for lang, label in FIELD.items()}
CATEGORY_LABELS = {
    "exact": "完全匹配",
    "lexical": "词序变体",
    "synonym": "同义词扩展",
    "contains": "包含匹配",
    "code": "代码匹配",
    "fuzzy": "模糊候选",
    "smq": "SMQ匹配",
    "advanced": "高级搜索",
}
CATEGORY_ORDER = ("exact", "lexical", "synonym", "contains", "code", "fuzzy", "smq")
SCOPE_LABELS = {"0": "子级SMQ", "1": "广义", "2": "狭义"}
SMQ_LEVEL_LABELS = {"0": "SMQ", "4": "PT", "5": "LLT"}  # MedDRA term_level inside smq_content
HIER_NAMES = ("soc", "hlgt", "hlt", "pt")  # level order, top-down
SMQ_COLUMNS = ("en_name", "zh_name", "smq_level", "en_description", "zh_description", "en_source",
               "zh_source", "en_note", "zh_note", "version", "status", "algorithmic")
CONTENT_VOCAB = ("level", "scope", "category", "status")
OPERATORS = {
    "contains": lambda name, value: value in name,
    "begins": lambda name, value: name.startswith(value),
    "ends": lambda name, value: name.endswith(value),
    "exact": lambda name, value: name == value,
}
CLINICAL_ZH = (  # colloquial clinical Chinese -> MedDRA Chinese wording; a hint for search and coding only
    ("过敏性", "变应性"),
    ("变态反应性", "变应性"),
    ("过敏性休克", "变应性休克"),
    ("药物过敏", "药物变应性反应"),
    ("青霉素过敏", "青霉素变应性反应"),
    ("高血压病", "高血压"),
    ("上感", "上呼吸道感染"),
    ("上呼吸道卡他", "上呼吸道炎症"),
    ("发热", "体温升高"),
    ("头晕", "眩晕"),
    ("头昏", "眩晕"),
    ("恶心呕吐", "恶心"),
    ("转氨酶升高", "肝酶升高"),
    ("白细胞减少", "白细胞计数降低"),
    ("血小板减少", "血小板计数降低"),
    ("心慌", "心悸"),
    ("气短", "呼吸困难"),
    ("瘙痒", "瘙痒症"),
    # Added in 3.0: each target is the Chinese name of a MedDRA term.
    ("血糖高", "血糖升高"),
    ("血糖低", "血糖降低"),
    ("血压高", "血压升高"),
    ("血压高", "高血压"),
    ("血压低", "血压降低"),
    ("血压低", "低血压"),
    ("心口疼", "胸痛"),
    ("胸口疼", "胸痛"),
    ("胸口痛", "胸痛"),
    ("心口痛", "胸痛"),
    ("胸口闷", "胸闷"),
    ("胸口发闷", "胸闷"),
    ("喘不上气", "呼吸困难"),
    ("喘不过气", "呼吸困难"),
    ("起疹子", "皮疹"),
    ("出疹子", "皮疹"),
    ("睡不着", "失眠"),
    ("睡不好", "失眠"),
    ("没劲", "乏力"),
    ("没力气", "乏力"),
    ("没精神", "乏力"),
    ("拉肚子", "腹泻"),
    ("拉稀", "腹泻"),
    ("吐血", "呕血"),
    ("咳血", "咯血"),
    ("拉血", "便血"),
    ("尿血", "血尿"),
    ("尿里有蛋白", "蛋白尿"),
    ("尿蛋白高", "蛋白尿"),
    ("心梗", "心肌梗死"),
    ("脑梗", "脑梗死"),
    ("中风", "卒中"),
    ("甲亢", "甲状腺功能亢进症"),
    ("甲减", "甲状腺功能减退症"),
    ("肝功异常", "肝功能异常"),
    ("肾功异常", "肾功能异常"),
    ("转氨酶高", "转氨酶升高"),
    ("转氨酶偏高", "转氨酶升高"),
    ("白细胞低", "白细胞计数降低"),
    ("血小板低", "血小板计数降低"),
    ("血红蛋白低", "血红蛋白降低"),
    ("烧心", "胃灼热"),
    ("嗓子疼", "咽痛"),
    ("喉咙痛", "咽痛"),
    ("牙疼", "牙痛"),
    ("肚子疼", "腹痛"),
    ("肚子痛", "腹痛"),
    ("胃疼", "胃痛"),
    ("头疼", "头痛"),
    ("腰疼", "腰痛"),
    ("心跳快", "心动过速"),
    ("心跳快", "心悸"),
    ("心跳慢", "心动过缓"),
    ("心跳不齐", "心律失常"),
    ("眼白发黄", "黄疸"),
    ("皮肤发黄", "黄疸"),
    ("吃不下饭", "食欲减退"),
    ("不想吃饭", "食欲减退"),
    ("没胃口", "食欲减退"),
    ("想吐", "恶心"),
    ("打嗝", "嗳气"),
    ("打嗝", "呃逆"),
    ("肚子胀", "腹胀"),
    ("胃胀", "腹胀"),
    ("发麻", "麻木"),
    ("抽筋", "肌肉痉挛"),
    ("怕冷", "畏寒"),
    ("出虚汗", "多汗"),
    ("掉头发", "脱发"),
    ("长胖", "体重增加"),
    ("瘦了", "消瘦"),
    ("眼皮肿", "眼睑水肿"),
    ("腿肿", "腿肿胀"),
    ("脸肿", "面部水肿"),
    ("看东西模糊", "视物模糊"),
    ("耳朵响", "耳鸣"),
    ("嗓子哑", "声音嘶哑"),
    ("乙肝", "乙型肝炎"),
    ("丙肝", "丙型肝炎"),
    ("甲肝", "甲型肝炎"),
    ("高钾", "高钾血症"),
    ("低钾", "低钾血症"),
    ("低钠", "低钠血症"),
    ("高钠", "高钠血症"),
    ("心衰", "心力衰竭"),
    ("心衰", "心脏衰竭"),
    ("脖子肿", "颈部肿胀"),
    ("肺炎", "感染性肺炎"),
)

Progress = Callable[..., None]


def clinical_zh_expansions(query: str) -> list[tuple[str, str, bool]]:
    """(rewritten query, reason, whole query kept) triples for colloquial Chinese that MedDRA words differently."""
    out = []
    for colloquial, meddra in CLINICAL_ZH:
        at = query.find(colloquial)
        if at < 0:
            continue
        end = at + len(colloquial)
        reason = f"临床口语映射「{colloquial}」→「{meddra}」"
        out.append((query[:at] + meddra + query[end:], reason, True))
        if 0 < at <= 2:  # a short lead-in or tail ("浑身没劲", "睡不着觉") is dropped rather than glued on
            out.append((meddra + query[end:], reason, False))
        if 0 < len(query) - end <= 2:
            out.append((query[:at] + meddra, reason, False))
    return out


def normalize_text(value: str, ignore_diacritics: bool = True) -> str:
    value = value.strip().lower()
    if ignore_diacritics and not value.isascii():
        value = "".join(char for char in unicodedata.normalize("NFD", value) if unicodedata.category(char) != "Mn")
    return " ".join(value.replace("β", "beta").split())


_RUN = re.compile(r"[a-z0-9]+|[^\x00-\x7f]+")
_WORD = re.compile(r"[^a-z0-9]+")


def features(text: str) -> list[str]:
    """Indexable pieces of normalized text: every CJK character plus each adjacent pair inside a script run.

    A string that contains ``text`` contains every feature of ``text``, so intersecting posting lists never
    misses a substring match.
    """
    out: list[str] = []
    for run in _RUN.findall(text):
        out.extend(run[i : i + 2] for i in range(len(run) - 1))
        if run[0] >= "\x80":
            out.extend(run)
    return out


def head(text: str) -> str:
    """The bucket a name is filed under: one CJK character, or the first two characters of a Latin name."""
    return text[0] if text[0] >= "\x80" else text[:2]


def token_key(text: str) -> str:
    """Order-insensitive signature of the Latin words in already-normalized text."""
    return " ".join(sorted(part for part in _WORD.split(text) if part))


def fuzzy_threshold(needle: str) -> float:
    return 82.0 if len(needle) <= 4 else 76.0 if len(needle) <= 8 else 70.0


def _word(char: str) -> bool:
    return char.isascii() and char.isalnum()


STOP_WORDS = frozenset("a an and at by due for from in of on or the to with without".split())
WHOLE_ONLY = frozenset({"renal"})  # also inside "adrenal", which is not the kidney
_REST = re.compile(r"[a-z0-9]+|[\W_]+")


def rest_key(text: str) -> str:
    """What is left of normalized text once its Latin words, digits, punctuation and spaces are removed."""
    return _REST.sub("", text)


def _loose(piece: str, group: str) -> bool:
    """Whether a synonym stem also counts inside a word: ``cardia`` in ``pericardial``, ``hepat`` in ``hepatitis``."""
    return len(piece) >= 5 and piece != group and piece not in WHOLE_ONLY


def _has_piece(name: str, piece: str, group: str = "") -> bool:
    """Whether a name contains a piece of a query where it counts: anywhere for Chinese, at the start of a word for Latin."""
    at = name.find(piece)
    if at < 0:
        return False
    return not piece.isascii() or _loose(piece, group) or at == 0 or not _word(name[at - 1])


def _embedded(name: str, text: str) -> bool:
    """Whether a name sits inside a longer text as a word of its own: "Flu" in "had the flu", not "ADH" in "headhce"."""
    if not name.isascii():
        return name in text
    return re.search(rf"(?<![a-z0-9]){re.escape(name)}(?![a-z0-9])", text) is not None


def one_swap(needle: str, value: str) -> bool:
    """Whether two strings of equal length differ by one pair of neighbouring characters traded places."""
    size = len(needle)
    if size != len(value) or not 5 <= size <= SWAP_MAX:
        return False
    at = next((i for i in range(size) if needle[i] != value[i]), None)
    return at is not None and at + 1 < size and needle[at + 1 : at + 2] == value[at : at + 1] and needle[at : at + 1] == value[at + 1 : at + 2] \
        and needle[at + 2 :] == value[at + 2 :]


def fuzzy_score(needle: str, value: str) -> float:
    """Similarity in percent: the better of the whole-name ratio and of the stretch of the name that lines up with the
    needle. Words in common add nothing: a bonus there let "Factor V deficiency" outrank the term meant.

    For a Latin needle the stretch has to begin at the start of a word inside the name. That keeps a stem variant
    ("nauseous" for "nausea") and a misspelling inside a longer term name ("exertional rhabdomyolysis") while rejecting
    a loose fit onto the middle or end of an unrelated word ("external" or "pregnancy" for "renal").
    """
    if one_swap(needle, value):  # "nuasea" and "haedache" share too few n-grams with what was meant to be found by ratio
        return 91.0
    matcher = SequenceMatcher(None, needle, value)
    best = matcher.ratio() * 100
    blocks = [block for block in matcher.get_matching_blocks() if block.size]
    if len(needle) < len(value) and blocks and blocks[0].a == 0:  # a real misspelling keeps the first character
        start = max(0, blocks[0].b - blocks[0].a)
        end = min(len(value), blocks[-1].b - blocks[-1].a + len(needle))
        if needle.isascii():
            while start < end and start and _word(value[start - 1]):  # move up to the start of the word
                start += 1
        if end - start >= 2:
            best = max(best, SequenceMatcher(None, needle, value[start:end]).ratio() * 100)
    return min(100.0, best + 3.0) if len(needle) >= 5 and needle[:4] == value[:4] else best  # a misspelling rarely touches the opening letters


def _langs(mode: str | None) -> tuple[str, ...]:
    return (mode,) if mode in LANGS else LANGS


# ---- snapshot container ---------------------------------------------------------------------------


def _write_strings(handle, items) -> int:
    """Write a text column as UTF-8 led by a table of offsets. Returns its length in bytes."""
    offsets, size = array("I"), 0
    offsets.append(0)
    for item in items:
        data = item.encode("utf-8")
        handle.write(data)
        size += len(data)
        offsets.append(size)
    handle.write(offsets.tobytes())
    return size + 4 * len(offsets)


def _unpack_strings(blob: memoryview, count: int) -> list[str]:
    table = 4 * (count + 1)  # the text comes first and its offset table last, so a column can stream out
    offsets = array("I")
    offsets.frombytes(blob[len(blob) - table :])
    body = blob[: len(blob) - table]
    return [bytes(body[offsets[i] : offsets[i + 1]]).decode("utf-8") for i in range(count)]


def save(path: Path, meta: dict, columns: dict[str, tuple[str, Any]]) -> None:
    """Write every column into one file and move it into place, so readers never see a partial index."""
    header: dict[str, Any] = {"format": FORMAT, "byteorder": sys.byteorder, "int_size": INT_SIZE, "meta": meta, "columns": {}}
    path.parent.mkdir(parents=True, exist_ok=True)
    staging = path.with_name(f".{path.name}.{os.getpid()}.tmp")
    try:
        with staging.open("wb") as handle:
            handle.write(MAGIC)
            for name, (kind, column) in columns.items():
                offset = handle.tell()
                if kind == "s":
                    length = _write_strings(handle, column)
                else:
                    data = bytes(column) if kind == "b" else array("i", column).tobytes()
                    handle.write(data)
                    length = len(data)
                header["columns"][name] = [kind, len(column), offset, length]
            blob = json.dumps(header, ensure_ascii=False, separators=(",", ":")).encode("utf-8")
            handle.write(blob)
            handle.write(len(blob).to_bytes(4, "big"))  # the header sits at the end so columns can stream out
            handle.flush()
            os.fsync(handle.fileno())
        os.replace(staging, path)
    finally:
        staging.unlink(missing_ok=True)


def read_meta(path: Path) -> dict | None:
    """Metadata of a saved index without loading it, or ``None`` when the file is unusable."""
    try:
        with path.open("rb") as handle:
            if handle.read(8) != MAGIC:
                return None
            handle.seek(-4, os.SEEK_END)
            length = int.from_bytes(handle.read(4), "big")
            if not 0 < length <= os.fstat(handle.fileno()).st_size:
                return None
            handle.seek(-4 - length, os.SEEK_END)
            header = json.loads(handle.read(length))
        return header["meta"] if header.get("format") == FORMAT else None
    except (OSError, ValueError, KeyError, TypeError):
        return None


def _size(path: Path) -> int:
    try:
        return path.stat().st_size if path.is_file() else 0
    except OSError:
        return 0


def _split_quoted(line: str) -> list[str]:
    parts, start, quoted = [], 0, False
    for index, char in enumerate(line):
        if char == '"':
            quoted = not quoted
        elif char == "$" and not quoted:
            parts.append(line[start:index])
            start = index + 1
    parts.append(line[start:])
    return parts


def _rows(path: Path) -> Iterator[list[str]]:
    """Rows of one ``$``-delimited ASCII file, yielded one at a time so even the largest needs little memory."""
    try:
        data = path.read_bytes()
    except OSError:
        return
    try:
        text = data.decode("utf-8-sig")
    except UnicodeDecodeError:
        text = data.decode("latin1")
    del data
    for line in text.split("\n"):
        line = line.rstrip("\r")
        if line:
            yield _split_quoted(line) if '"' in line else line.split("$")


def build(release: dic.Release, synonyms: dict[str, Path], progress: Progress | None = None) -> Engine:
    """Index one release from its ASCII files and save the result for later launches."""
    report: Progress = progress or (lambda **event: None)
    langs = release.languages
    files = [(lang, name, folder / f"{name}.asc") for lang, folder in release.dirs for name in (*dic.SOURCE_FILES, *dic.OPTIONAL_FILES)]
    files += [(lang, "synonyms", path) for lang, path in synonyms.items()]
    where = {(lang, name): path for lang, name, path in files}
    weight = {path: _size(path) for _lang, _name, path in files}
    total, counts, state, skipped = sum(weight.values()), {}, [0, 0, 0], 0  # state: bytes and rows handled so far, and the highest percent told

    def read(lang: str, name: str, path: Path, consume: Callable[[list[str]], None]) -> None:
        # Files are read in several passes, so the bar keeps the highest figure it reached instead of falling back.
        state[2] = max(state[2], state[0] * 70 // max(total, 1))
        report(phase="reading", message=f"读取 {lang.upper()} {name}", percent=state[2], processed_rows=state[1])
        rows = 0
        for parts in _rows(path):
            rows += 1
            consume(parts)
        counts[f"{lang}:{name}"] = rows
        state[0] += weight[path]
        state[1] += rows

    def code(parts: list[str], position: int) -> int:
        """A MedDRA code column, or -1 when the row is malformed (such rows are counted and skipped)."""
        nonlocal skipped
        value = parts[position] if len(parts) > position else ""
        if not value.isdigit():
            skipped += 1
            return -1
        return int(value)

    def stage(phase: str, message: str, percent: int) -> None:
        state[2] = max(state[2], percent)
        report(phase=phase, message=message, percent=state[2], processed_rows=state[1])

    def first_language(name: str) -> str:
        """Hierarchy rows and SMQ content carry only codes, so one language stands for both."""
        return next((lang for lang in langs if weight[where[lang, name]] > 0), langs[0])

    # Terms are ordered by level, then code, which keeps a PT ahead of the LLT sharing its code.
    terms: dict[tuple[int, int], list] = {}  # (rank, code) -> [English, Chinese, parent PT code, LLT current, SOC abbreviation]

    def term_reader(lang: str, name: str) -> Callable[[list[str]], None]:
        slot, rank = LANGS.index(lang), TERM_FILES.index(name)

        def consume(parts: list[str]) -> None:
            key = code(parts, 0)
            if key < 0:
                return
            row = terms.setdefault((rank, key), [None, None, -1, None, ""])
            row[slot] = parts[1] if len(parts) > 1 else ""
            if rank == 4:
                if row[2] < 0:
                    row[2] = code(parts, 2)
                if row[3] is None and len(parts) > 9:
                    row[3] = 0 if parts[9] == "N" else 1  # llt_currency
            elif rank == 0 and len(parts) > 2:
                row[4] = row[4] or parts[2]

        return consume

    for lang, name, path in files:
        if name in TERM_FILES:
            read(lang, name, path, term_reader(lang, name))

    ordered = sorted(terms.items())
    terms.clear()
    index = {key: term for term, (key, _row) in enumerate(ordered)}
    count = len(ordered)
    parents = [index.get((3, row[2]), -1) if row[2] >= 0 else -1 for _key, row in ordered]
    columns: dict[str, tuple[str, Any]] = {
        "rank": ("b", bytes(key[0] for key, _row in ordered)),
        "code": ("i", [key[1] for key, _row in ordered]),
        "en": ("s", [row[0] or "" for _key, row in ordered]),
        "zh": ("s", [row[1] or "" for _key, row in ordered]),
        "parent": ("i", parents),
        "current": ("b", bytes(1 if row[3] is None else row[3] for _key, row in ordered)),  # 0 is a stored "not current", not a missing one
    }
    stage("indexing", "合并中英文术语与层级关系", 74)

    paths: list[tuple[tuple[int, ...], bool]] = []  # (SOC, HLGT, HLT, PT) codes and the primary SOC flag

    def hierarchy(parts: list[str]) -> None:
        if len(parts) >= 4:
            paths.append((tuple(code(parts, position) for position in range(4)), len(parts) > 11 and parts[11] == "Y"))

    base = first_language("mdhier")
    for lang in langs:
        read(lang, "mdhier", where[lang, "mdhier"], hierarchy if lang == base else (lambda parts: None))
    row_ids = [[index.get((rank, codes[3 - rank]), -1) for codes, _primary in paths] for rank in range(4)]  # SOC .. PT
    for rank in range(4):
        order = sorted(range(len(paths)), key=lambda row: row_ids[rank][row])
        columns[f"hier_id_{rank}"] = ("i", row_ids[rank])
        columns[f"hier_key_{rank}"] = ("i", [row_ids[rank][row] for row in order])
        columns[f"hier_row_{rank}"] = ("i", order)
    columns["hier_primary"] = ("b", bytes(primary for _codes, primary in paths))
    paths.clear()

    member = [set() for _term in ordered]  # SOC ids each term belongs to
    for ids in zip(*row_ids):
        for term in ids:
            if term >= 0 and ids[0] >= 0:
                member[term].add(ids[0])
    for key, _row in ordered:
        if key[0] == 0:
            member[index[key]].add(index[key])
    for term, (key, _row) in enumerate(ordered):
        if key[0] == 4 and parents[term] >= 0:  # an LLT belongs to every SOC of its parent PT
            member[term] = member[parents[term]]
    columns["soc_offset"] = ("i", list(accumulate(chain((0,), (len(socs) for socs in member)))))
    columns["socs"] = ("i", [soc for socs in member for soc in sorted(socs)])
    member.clear()

    # Links join each parent level to the one below it: 0 is SOC -> HLGT, 3 is PT -> LLT.
    links: list[set[tuple[int, int]]] = [set() for _ in range(4)]

    def link_reader(relation: int) -> Callable[[list[str]], None]:
        def consume(parts: list[str]) -> None:
            if len(parts) >= 2:
                parent, child = code(parts, 0), code(parts, 1)
                if parent >= 0 and child >= 0:
                    top, bottom = index.get((relation, parent), -1), index.get((relation + 1, child), -1)
                    if top >= 0 and bottom >= 0:
                        links[relation].add((top, bottom))

        return consume

    for lang, name, path in files:
        for relation, table in enumerate(("soc_hlgt", "hlgt_hlt", "hlt_pt")):
            if name == table:
                read(lang, name, path, link_reader(relation))
    links[3].update((parent, term) for term, parent in enumerate(parents) if parent >= 0)
    for relation in range(4):
        pairs = sorted(links[relation])
        by_child = sorted(pairs, key=lambda pair: (pair[1], pair[0]))
        columns[f"down_parent_{relation}"] = ("i", [pair[0] for pair in pairs])
        columns[f"down_child_{relation}"] = ("i", [pair[1] for pair in pairs])
        columns[f"up_child_{relation}"] = ("i", [pair[1] for pair in by_child])
        columns[f"up_parent_{relation}"] = ("i", [pair[0] for pair in by_child])
    links.clear()

    smq: dict[int, list] = {}

    def smq_reader(lang: str) -> Callable[[list[str]], None]:
        slot = LANGS.index(lang)

        def consume(parts: list[str]) -> None:
            key = code(parts, 0)
            if key < 0 or len(parts) < 3:
                return
            row = smq.setdefault(key, [None] * len(SMQ_COLUMNS))  # the first language that has a field keeps it
            for target, source in ((slot, 1), (3 + slot, 3), (5 + slot, 4), (7 + slot, 5), (2, 2), (9, 6), (10, 7), (11, 8)):
                if row[target] is None:
                    row[target] = parts[source] if len(parts) > source else ""

        return consume

    for lang, name, path in files:
        if name == "smq_list":
            read(lang, name, path, smq_reader(lang))
    smq_codes = sorted(smq)
    columns["smq_code"] = ("i", smq_codes)
    for position, name in enumerate(SMQ_COLUMNS):
        columns[name] = ("s", [smq[key][position] or "" for key in smq_codes])
    smq.clear()

    content: list[tuple[int, int, str, str, str, str]] = []  # (SMQ, term, term_level, scope, category, term_status)

    def smq_content(parts: list[str]) -> None:
        if len(parts) >= 5 and code(parts, 0) >= 0 and code(parts, 1) >= 0:
            content.append((int(parts[0]), int(parts[1]), parts[2], parts[3], parts[4], parts[6] if len(parts) > 6 else ""))

    base = first_language("smq_content")
    for lang in langs:
        read(lang, "smq_content", where[lang, "smq_content"], smq_content if lang == base else (lambda parts: None))
    content.sort()
    for name, position in (("level", 2), ("scope", 3), ("category", 4), ("status", 5)):
        values = sorted({row[position] for row in content})
        lookup = {value: code for code, value in enumerate(values)}
        columns[f"vocab_{name}"] = ("s", values)
        columns[f"content_{name}"] = ("b", bytes(lookup[row[position]] for row in content))
    by_term = sorted(range(len(content)), key=lambda row: (content[row][1], content[row][0]))
    columns["content_by_term"] = ("i", by_term)
    columns["content_term_key"] = ("i", [content[row][1] for row in by_term])
    columns["content_smq"] = ("i", [row[0] for row in content])  # sorted by (SMQ, term) already
    columns["content_term"] = ("i", [row[1] for row in content])
    content.clear()
    stage("indexing", "载入 SMQ 与层级关系", 82)

    socs = [term for term, (key, _row) in enumerate(ordered) if key[0] == 0]
    columns["soc_code"] = ("i", [ordered[term][0][1] for term in socs])
    columns["soc_abbrev"] = ("s", [ordered[term][1][4] for term in socs])
    order_of: dict[int, int] = {}

    def intl_order(parts: list[str]) -> None:
        if len(parts) >= 2 and parts[0].isdigit() and parts[1].isdigit():  # the row is: position, SOC code
            order_of[int(parts[1])] = int(parts[0])

    for lang, _folder in reversed(release.dirs):  # the first language wins
        read(lang, "intl_ord", where[lang, "intl_ord"], intl_order)
    columns["soc_order"] = ("i", [order_of.get(ordered[term][0][1], 999) for term in socs])
    order_of.clear()

    syn_rows: list[tuple[str, str, str, int]] = []

    def synonym_reader(lang: str) -> Callable[[list[str]], None]:
        def consume(parts: list[str]) -> None:
            if len(parts) >= 2 and parts[0].strip() and parts[1].strip():
                syn_rows.append((lang, parts[0].strip(), parts[1].strip(), int(parts[2]) if len(parts) > 2 and parts[2].isdigit() else 0))

        return consume

    for lang, name, path in files:
        if name == "synonyms":
            read(lang, name, path, synonym_reader(lang))
    syn_rows.sort()
    for position, (name, kind) in enumerate((("syn_lang", "s"), ("syn_phrase", "s"), ("syn_group", "s"), ("syn_weight", "i"))):
        columns[name] = (kind, [row[position] for row in syn_rows])
    syn_rows.clear()

    # Search structures per language: sorted names, word signatures, n-gram postings and name heads.
    postings: dict[str, list[int]] = defaultdict(list)
    heads: dict[str, list[int]] = defaultdict(list)
    for lang in LANGS:
        norm = [normalize_text(name) for name in columns[lang][1]]
        named = [term for term in range(count) if norm[term]]
        pairs = sorted((norm[term], term) for term in named)
        keys = [token_key(text) for text in norm]
        tokens = sorted((keys[term], term) for term in named if keys[term])
        shuffled = sorted(("".join(sorted(norm[term])), term) for term in named if 5 <= len(norm[term]) <= SWAP_MAX)  # short names by their letters
        sizes = [0] * count
        for term in named:
            found = set(features(norm[term]))
            sizes[term] = min(255, len(found))
            for feature in found:
                postings[lang + feature].append(term)
            heads[lang + head(norm[term])].append(term)
        columns.update({
            f"norm_{lang}": ("s", norm),
            f"name_id_{lang}": ("i", [term for _name, term in pairs]),
            f"token_{lang}": ("s", [key for key, _term in tokens]),
            f"token_id_{lang}": ("i", [term for _key, term in tokens]),
            f"anagram_{lang}": ("s", [signature for signature, _term in shuffled]),
            f"anagram_id_{lang}": ("i", [term for _signature, term in shuffled]),
            f"fcount_{lang}": ("b", sizes),
        })
    stage("indexing", "构建 n-gram 倒排索引", 92)
    keys = sorted(postings)
    columns["feature"] = ("s", keys)
    columns["feature_offset"] = ("i", list(accumulate(chain((0,), (len(postings[key]) for key in keys)))))
    columns["feature_id"] = ("i", array("i", chain.from_iterable(postings[key] for key in keys)))
    postings.clear()
    lengths = {lang: columns[f"norm_{lang}"][1] for lang in LANGS}
    keys = sorted(heads)
    buckets = [sorted(heads[key], key=lambda term: (len(lengths[key[:2]][term]), term)) for key in keys]  # by name length
    columns["head"] = ("s", keys)
    columns["head_offset"] = ("i", list(accumulate(chain((0,), map(len, buckets)))))
    columns["head_id"] = ("i", array("i", chain.from_iterable(buckets)))
    columns["head_length"] = ("i", array("i", (len(lengths[key[:2]][term]) for key, terms in zip(keys, buckets) for term in terms)))
    heads.clear()
    del buckets
    codes = columns["code"][1]
    by_code = sorted(range(count), key=codes.__getitem__)
    columns["code_sorted"] = ("i", [codes[term] for term in by_code])
    columns["code_id"] = ("i", by_code)
    mirrored = [int(f"{code:08d}"[::-1]) for code in codes]  # codes read backwards, so a fragment at the end is a prefix here
    by_mirror = sorted(range(count), key=mirrored.__getitem__)
    columns["code_rev"] = ("i", [mirrored[term] for term in by_mirror])
    columns["code_rev_id"] = ("i", by_mirror)
    index.clear()

    meta = {
        "version": release.version,
        "available_languages": list(langs),
        "complete": len(langs) == 2,
        "source_signature": dic.source_signature(release, synonyms),
        "index_signature_version": dic.SIGNATURE_VERSION,
        "term_count": count,
        "skipped_rows": skipped,
        "source_counts": dict(sorted(counts.items())),
    }
    stage("saving", "写入本地索引", 97)
    save(dic.snapshot_path(release), meta, columns)
    stage("ready", "索引完成", 100)
    return Engine(meta, lambda name: columns[name][1])


class Engine:
    """A loaded index. Read-only once built, so any number of threads may query it at the same time."""

    def __init__(self, meta: dict, get: Callable[[str], Any]):
        self.meta = meta
        self.version: str = meta["version"]
        self.signature: str = meta["source_signature"]
        self.languages: list[str] = meta["available_languages"]
        self.count: int = meta["term_count"]
        self.checked = time.monotonic()  # when the source files were last compared with this index
        self.rank: bytes = get("rank")
        self.code = get("code")
        self.current: bytes = get("current")
        self.parent = get("parent")
        self.name = {lang: get(lang) for lang in LANGS}
        self.norm = {lang: get(f"norm_{lang}") for lang in LANGS}
        self.name_ids = {lang: get(f"name_id_{lang}") for lang in LANGS}
        self.names = {lang: [self.norm[lang][term] for term in self.name_ids[lang]] for lang in LANGS}
        self.tokens = {lang: get(f"token_{lang}") for lang in LANGS}
        self.token_ids = {lang: get(f"token_id_{lang}") for lang in LANGS}
        self.fcount = {lang: get(f"fcount_{lang}") for lang in LANGS}
        self.anagrams = {lang: get(f"anagram_{lang}") for lang in LANGS}
        self.anagram_ids = {lang: get(f"anagram_id_{lang}") for lang in LANGS}
        self.feature_keys, self.feature_offset, self.feature_ids = get("feature"), get("feature_offset"), get("feature_id")
        self.head_keys, self.head_offset, self.head_ids, self.head_length = get("head"), get("head_offset"), get("head_id"), get("head_length")
        self.down = [(get(f"down_parent_{r}"), get(f"down_child_{r}")) for r in range(4)]  # parent id -> children
        self.up = [(get(f"up_child_{r}"), get(f"up_parent_{r}")) for r in range(4)]  # child id -> parents
        self.hier_ids = [get(f"hier_id_{r}") for r in range(4)]  # per level: hierarchy row -> term id
        self.hier_keys = [get(f"hier_key_{r}") for r in range(4)]  # per level: sorted term ids
        self.hier_rows = [get(f"hier_row_{r}") for r in range(4)]  # per level: rows matching a key
        self.primary: bytes = get("hier_primary")
        self.soc_offset, self.socs = get("soc_offset"), get("socs")
        self.code_sorted, self.code_id = get("code_sorted"), get("code_id")
        self.code_rev, self.code_rev_id = get("code_rev"), get("code_rev_id")
        self.soc_code = get("soc_code")
        self.abbrev = dict(zip(self.soc_code, get("soc_abbrev")))
        self.soc_order = dict(zip(self.soc_code, get("soc_order")))  # official SOC sort order
        self.smq_codes = [f"{code:08d}" for code in get("smq_code")]
        self.smq = {name: get(name) for name in SMQ_COLUMNS}
        self.smq_row = {code: row for row, code in enumerate(self.smq_codes)}
        self.content_smq, self.content_term = get("content_smq"), get("content_term")
        self.content_term_key, self.content_by_term = get("content_term_key"), get("content_by_term")
        self.vocab = {name: get(f"vocab_{name}") for name in CONTENT_VOCAB}
        self.content_code = {name: get(f"content_{name}") for name in CONTENT_VOCAB}
        self.synonyms = list(zip(get("syn_lang"), get("syn_phrase"), get("syn_group"), get("syn_weight")))  # language, phrase, group, weight
        self._lower, self._roots, self._smq_roots, self._status_cache = None, None, None, None

    @classmethod
    def load(cls, path: Path) -> Engine:
        data = path.read_bytes()
        if data[:8] != MAGIC:
            raise ValueError("索引文件已损坏，请重建索引")
        size = int.from_bytes(data[-4:], "big")
        try:
            header = json.loads(data[-4 - size : -4])
        except ValueError:
            raise ValueError("索引文件已损坏，请重建索引") from None
        if header.get("format") != FORMAT or header.get("int_size") != INT_SIZE:
            raise ValueError("索引版本过旧，请重建索引")
        body, pool, swap = memoryview(data), {}, header["byteorder"] != sys.byteorder  # offsets count from the file start

        def get(name: str):
            kind, count, offset, length = header["columns"][name]
            if kind == "s":
                return [pool.setdefault(text, text) for text in _unpack_strings(body[offset : offset + length], count)]
            if kind == "b":
                return bytes(body[offset : offset + length])
            values = array("i")
            values.frombytes(body[offset : offset + length])
            return values.byteswap() if swap else values

        try:
            return cls(header["meta"], get)  # equal strings share one object, which keeps a loaded index small
        except (KeyError, TypeError, IndexError):
            raise ValueError("索引文件已损坏，请重建索引") from None

    # ---- lookups ----------------------------------------------------------------------------------

    @staticmethod
    def _span(keys, key) -> slice:
        low = bisect_left(keys, key)
        return slice(low, bisect_right(keys, key, low))

    def level(self, term: int) -> str:
        return LEVELS[self.rank[term]]

    def _current(self, term: int) -> str:
        return ("Y" if self.current[term] else "N") if self.rank[term] == 4 else "Y" if self.rank[term] == 3 else ""

    def _texts(self, ignore_diacritics: bool) -> dict[str, list[str]]:
        """Names to compare with: normalized by default, or with accents kept when accents matter."""
        if ignore_diacritics:
            return self.norm
        if self._lower is None:
            self._lower = {lang: [normalize_text(name, False) for name in self.name[lang]] for lang in LANGS}
        return self._lower

    def _index(self, needle: str, texts) -> str:
        """The form of ``needle`` the n-gram index knows: accent-stripped. It finds a superset of the true hits."""
        return needle if texts is self.norm else normalize_text(needle, True)

    def term_id(self, level: str, code: str) -> int:
        """Term at ``level`` with this code; the PT wins when an LLT shares the code."""
        if not code.isdigit() or level.upper() not in LEVELS:
            return -1
        rank = LEVELS.index(level.upper())
        for term in self.code_id[self._span(self.code_sorted, int(code))]:
            if self.rank[term] == rank:
                return term
        return -1

    def children_count(self, term: int) -> int:
        rank = self.rank[term]
        if rank == 4:
            return 0
        span = self._span(self.down[rank][0], term)
        return span.stop - span.start

    def children(self, term: int) -> list[int]:
        rank = self.rank[term]
        if rank == 4:
            return []
        parents, kids = self.down[rank]
        return sorted(kids[self._span(parents, term)], key=self.code.__getitem__)

    def parents(self, term: int) -> list[int]:
        rank = self.rank[term]
        if rank == 0:
            return []
        kids, ups = self.up[rank - 1]
        return sorted(ups[self._span(kids, term)], key=self.code.__getitem__)

    def node(self, term: int) -> dict:
        level, size = LEVELS[self.rank[term]], self.children_count(term)
        return {
            "level": level,
            "level_label": LEVEL_LABELS[level],
            "code": f"{self.code[term]:08d}",
            "en_name": self.name["en"][term],
            "zh_name": self.name["zh"][term],
            "is_current": self._current(term),
            "parent_code": f"{self.code[self.parent[term]]:08d}" if self.parent[term] >= 0 else "",
            "children_count": size,
            "has_children": size > 0,
        }

    def term_by_code(self, level: str, code: str) -> dict | None:
        term = self.term_id(level, code)
        if term < 0:
            return None
        data = self.node(term)
        data.pop("has_children")
        data["abbrev"] = self.abbrev.get(self.code[term], "")
        return data

    # ---- index lookups ----------------------------------------------------------------------------

    def posting(self, lang: str, feature: str):
        """Ids of the terms whose name in ``lang`` contains ``feature``, in ascending order."""
        keys = self.feature_keys
        low = bisect_left(keys, lang + feature)
        if low < len(keys) and keys[low] == lang + feature:
            return self.feature_ids[self.feature_offset[low] : self.feature_offset[low + 1]]
        return ()

    def exact(self, needle: str, lang: str, texts=None) -> list[int]:
        texts = self.norm if texts is None else texts
        hits = self.name_ids[lang][self._span(self.names[lang], self._index(needle, texts))]
        return hits if texts is self.norm else [term for term in hits if texts[lang][term] == needle]

    def lexical(self, key: str, langs) -> list[tuple[int, str]]:
        """Terms with exactly these words, in any order."""
        return [(term, lang) for lang in langs for term in self.token_ids[lang][self._span(self.tokens[lang], key)]]

    def prefix(self, needle: str, lang: str) -> list[int]:
        key = self._index(needle, self.norm)
        names = self.names[lang]
        low = bisect_left(names, key)
        return list(self.name_ids[lang][low : bisect_left(names, key[:-1] + chr(ord(key[-1]) + 1), low)])

    def contains(self, needle: str, langs, texts=None) -> list[tuple[int, str]]:
        """Every (term, language) whose name contains ``needle``. Candidates come from n-gram posting lists."""
        texts = self.norm if texts is None else texts
        found = set(features(self._index(needle, texts)))
        hits = []
        for lang in langs:
            names = texts[lang]
            lists = sorted((self.posting(lang, feature) for feature in found), key=len)
            if not lists:  # nothing indexable in the needle (a single Latin character): scan this language
                candidates = self.name_ids[lang]
            elif len(lists[0]) < 512 or len(lists) == 1:
                candidates = lists[0]  # short enough to check one by one
            else:
                candidates = set(lists[0]).intersection(*lists[1:])
            hits.extend((term, lang) for term in sorted(candidates) if needle in names[term])
        return hits

    def inside(self, text: str, langs) -> list[tuple[int, str]]:
        """Terms whose whole name is part of ``text``: the verbatim is longer than the dictionary term."""
        hits, size = [], len(text)
        for lang in langs:
            names = self.norm[lang]
            for start in range(size):
                key = lang + head(text[start:])
                low = bisect_left(self.head_keys, key)
                if low == len(self.head_keys) or self.head_keys[low] != key:
                    continue
                first, last = self.head_offset[low], self.head_offset[low + 1]
                stop = bisect_right(self.head_length, size, first, last)  # heads are filed by name length
                hits.extend((term, lang) for term in self.head_ids[first:stop] if _embedded(names[term], text))
        return hits

    def fuzzy(self, needle: str, langs, texts, threshold: float, keep: Callable[[int], bool]) -> list[tuple[float, int, str, str]]:
        """Near matches for a misspelled query, gathered through shared n-grams and scored by edit similarity."""
        scored = []
        for lang in langs:
            names, sizes = texts[lang], self.fcount[lang]
            rarest = sorted((posting for feature in set(features(self._index(needle, texts))) for posting in (self.posting(lang, feature),) if len(posting)), key=len)[:FUZZY_RARE_LISTS]
            lists = [set(posting) for posting in rarest]
            need = max(2, (len(lists) + 1) // 2)  # a candidate shares at least half of the needle's rarest n-grams
            candidates = set().union(*(set.intersection(*group) for group in combinations(lists, need)))
            ranked = sorted(
                (
                    (times / shared, -abs(sizes[term] - len(lists)), term)
                    for term in candidates
                    if keep(term) and sizes[term] and 2 * (times := sum(term in posting for posting in lists)) >= (shared := min(sizes[term], len(lists)))
                ),
                reverse=True,
            )[:FUZZY_CANDIDATES]
            if 5 <= len(needle) <= SWAP_MAX:  # the same letters in another order: a traded pair breaks the n-grams of a short word
                ordered = self.anagrams[lang]
                low = bisect_left(ordered, "".join(sorted(needle)))
                ranked += [(0, 0, term) for term in self.anagram_ids[lang][low : bisect_right(ordered, ordered[low] if low < len(ordered) else "", low)] if keep(term)]
            scored.extend(
                (score, term, FIELD[lang], f"拼写或近似文本候选；候选字段为“{FIELD[lang]}”")
                for _ratio, _gap, term in ranked
                if (score := fuzzy_score(needle, names[term])) >= threshold
            )
        return scored

    def _code_hits(self, query: str, ranks) -> list[tuple[float, int, str, str]]:
        """Terms whose 8-digit code equals, starts with, ends with or contains the digits."""
        number, mirror, size, terms = int(query), int(query[::-1]), len(query), set()
        step = 10 ** (8 - size)
        forward = [(number * step, (number + 1) * step)]  # codes that start with the digits
        backward = [(mirror * step, (mirror + 1) * step)]  # codes that end with them
        for before in range(1, 8 - size):  # digits in the middle: every position, read from whichever end is nearer
            after = 8 - size - before
            if before <= after:
                base, span = number * 10 ** after, 10 ** after
                forward += [(top * 10 ** (size + after) + base, top * 10 ** (size + after) + base + span) for top in range(10 ** before)]
            else:
                base, span = mirror * 10 ** before, 10 ** before
                backward += [(top * 10 ** (size + before) + base, top * 10 ** (size + before) + base + span) for top in range(10 ** after)]
        for keys, ids, ranges in ((self.code_sorted, self.code_id, forward), (self.code_rev, self.code_rev_id, backward)):
            for low, high in ranges:
                terms.update(term for term in ids[bisect_left(keys, low) : bisect_left(keys, high)] if self.rank[term] in ranks)
        out = []
        for term in sorted(terms):
            code = f"{self.code[term]:08d}"
            score, reason = (100, "代码完全匹配") if code == query else (86, "代码前缀匹配") if code.startswith(query) else (74, "代码片段匹配")
            out.append((score, term, "代码", reason))
        return out

    # ---- reading the dictionary -------------------------------------------------------------------

    def _content_rows(self, smq: int) -> range:
        low = bisect_left(self.content_smq, smq)
        return range(low, bisect_right(self.content_smq, smq, low))

    def _content(self, row: int) -> dict:
        scope, status, level = (self.vocab[name][self.content_code[name][row]] for name in ("scope", "status", "level"))
        code = f"{self.content_term[row]:08d}"
        if level == "0":  # the row points at a sub-SMQ, which is named in the SMQ list
            target = self.smq_row.get(code)
            names = (self.smq["en_name"][target], self.smq["zh_name"][target]) if target is not None else ("", "")
        else:
            term = self.term_id(SMQ_LEVEL_LABELS.get(level, ""), code)
            names = (self.name["en"][term], self.name["zh"][term]) if term >= 0 else ("", "")
        return {
            "smq_code": f"{self.content_smq[row]:08d}",
            "term_code": code,
            "term_level": SMQ_LEVEL_LABELS.get(level, level),
            "scope": scope,
            "scope_label": SCOPE_LABELS.get(scope, scope),
            "status": status,
            "status_label": "有效" if status == "A" else "非活动",
            "category": self.vocab["category"][self.content_code["category"][row]],
            "en_name": names[0],
            "zh_name": names[1],
        }

    def hierarchies(self, level: str, term: int) -> list[dict]:
        """Paths from each SOC down to this term, one per distinct upper path, primary SOC first."""
        rank = LEVELS.index(level)
        if rank == 4:  # an LLT shows the paths of its parent PT
            term, rank = self.parent[term], 3
            if term < 0:
                return []
        seen, rows = set(), []
        for row in self.hier_rows[rank][self._span(self.hier_keys[rank], term)]:
            path = tuple(self.hier_ids[k][row] for k in range(rank + 1))
            if path not in seen:
                seen.add(path)
                rows.append(row)
        rows.sort(key=lambda row: (not self.primary[row], self.soc_order.get(self.code[self.hier_ids[0][row]], 999)))
        out = []
        for row in rows:
            data = {"primary_soc": "Y" if self.primary[row] else "N", "soc_abbrev": self.abbrev.get(self.code[self.hier_ids[0][row]], "")}
            for position, name in enumerate(HIER_NAMES[: rank + 1]):
                target = self.hier_ids[position][row]
                if target >= 0:
                    data[f"{name}_code"] = f"{self.code[target]:08d}"
                    data[f"en_{name}_name"], data[f"zh_{name}_name"] = self.name["en"][target], self.name["zh"][target]
            out.append(data)
        return out

    def memberships(self, term: int) -> list[dict]:
        """SMQ rows that contain this term. An LLT is also found through its parent PT."""
        codes = {self.code[term]}
        if self.rank[term] == 4 and self.parent[term] >= 0:
            codes.add(self.code[self.parent[term]])
        out = []
        for code in sorted(codes):
            for row in self.content_by_term[self._span(self.content_term_key, code)]:
                data = self._content(row)
                smq = self.smq_row[f"{self.content_smq[row]:08d}"]
                data["smq_en_name"], data["smq_zh_name"] = self.smq["en_name"][smq], self.smq["zh_name"][smq]
                out.append(data)
        out.sort(key=lambda item: (int(item["smq_code"]), item["term_code"]))
        return out

    def details(self, level: str, code: str) -> dict:
        level = level.upper()
        if level == "SMQ":
            return self.smq_details(code)
        term = self.term_id(level, code)
        if term < 0:
            return {"found": False, "level": level, "code": code}
        return {
            "found": True,
            "term": self.term_by_code(level, code),
            "hierarchies": self.hierarchies(level, term),
            "parents": [self.node(parent) for parent in self.parents(term)],
            "children": [self.node(child) for child in self.children(term)],
            "smq_memberships": self.memberships(term),
        }

    def code_lookup(self, code: str) -> dict:
        """Every term with this exact code. When a PT and an LLT share it, only the PT is returned."""
        terms = list(self.code_id[self._span(self.code_sorted, int(code))]) if code.isdigit() else []
        if any(self.rank[term] == 3 for term in terms):
            terms = [term for term in terms if self.rank[term] != 4]
        return {"code": code, "matches": [self.details(LEVELS[self.rank[term]], code) for term in terms]}

    def tree(self, view: str, level: str | None = None, code: str | None = None) -> list[dict]:
        """Root nodes of a view, or the children of one node."""
        if view == "smq":
            rows = self.smq_children(int(code)) if code and code.isdigit() else [row for row, depth in enumerate(self.smq["smq_level"]) if depth == "1"]
            if not code and self._smq_roots is not None:
                return self._smq_roots
            out = []
            for row in rows:  # a card can be entered only when the SMQ holds a sub-SMQ
                node, size = self.smq_node(row), len(self.smq_children(int(self.smq_codes[row])))
                out.append(dict(node, children_count=size, has_children=size > 0))
            if not code:
                self._smq_roots = out  # the list never changes while the index is loaded
            return out
        if level:
            term = self.term_id(level, code or "")
            return [self.node(child) for child in self.children(term)] if term >= 0 else []
        if self._roots is None:  # terms are filed by level, so the SOCs are the first ids, in code order
            self._roots = [self.node(term) for term in sorted(range(len(self.soc_code)), key=lambda term: (self.soc_order.get(self.code[term], 999), self.code[term]))]
        return self._roots

    def smq_children(self, code: int) -> list[int]:
        """SMQ list rows of the sub-SMQs directly inside this SMQ."""
        return sorted(
            {
                self.smq_row[f"{self.content_term[row]:08d}"]
                for row in self._content_rows(code)
                if self.vocab["level"][self.content_code["level"][row]] == "0" and f"{self.content_term[row]:08d}" in self.smq_row
            }
        )

    def smq_parents(self, code: int) -> list[int]:
        return sorted({self.smq_row[f"{self.content_smq[row]:08d}"] for row in self.content_by_term[self._span(self.content_term_key, code)]})

    def smq_node(self, row: int) -> dict:
        data = {"smq_code": self.smq_codes[row], "code": self.smq_codes[row], "level": "SMQ", "level_label": LEVEL_LABELS["SMQ"]}
        data.update({name: values[row] for name, values in self.smq.items()})
        return data

    def smq_search(self, query: str, langs) -> list[dict]:
        """SMQs whose name contains the query, or whose own code or a member's code starts with it.

        A query that only appears in an SMQ's description is still a lead, scored below the names and
        limited to the closest few."""
        needle, members = normalize_text(query), set()
        described: list[tuple[int, str]] = []
        if query.isdigit():  # an empty SMQ has no content rows, so its own code range is checked separately
            low, high = int(query) * 10 ** (8 - len(query)), (int(query) + 1) * 10 ** (8 - len(query))
            members = {self.content_smq[row] for row in self.content_by_term[bisect_left(self.content_term_key, low) : bisect_left(self.content_term_key, high)]}
            members.update(self.content_smq[row] for row in range(bisect_left(self.content_smq, low), bisect_left(self.content_smq, high)))
        out = []
        for row, code in enumerate(self.smq_codes):
            if not needle or code.startswith(query) or int(code) in members or any(needle in normalize_text(self.smq[f"{lang}_name"][row]) for lang in langs):
                out.append(self._smq_hit(row, "SMQ名称/代码/内容术语", 90, "SMQ名称、SMQ代码或内容术语代码匹配"))
            elif len(needle) >= 4 or len(needle) >= 2 and not needle.isascii():
                size = min((len(normalize_text(self.smq[f"{lang}_description"][row])) for lang in langs if needle in normalize_text(self.smq[f"{lang}_description"][row])), default=0)
                if size:
                    described.append((size, code))  # the shortest description that holds the query is the closest fit
        for _size, code in sorted(described)[:8]:
            out.append(self._smq_hit(self.smq_row[code], "SMQ描述", 80, "SMQ描述文本包含查询（线索，低于名称匹配）"))
        return out

    def _smq_hit(self, row: int, field: str, score: int, reason: str) -> dict:
        return {
            "level": "SMQ",
            "level_label": LEVEL_LABELS["SMQ"],
            "code": self.smq_codes[row],
            "en_name": self.smq["en_name"][row],
            "zh_name": self.smq["zh_name"][row],
            "is_current": self.smq["status"][row],
            "category": "smq",
            "category_label": CATEGORY_LABELS["smq"],
            "matched_field": field,
            "score": score,
            "reason": reason,
        }

    def smq_details(self, code: str) -> dict:
        row = self.smq_row.get(code) if code.isdigit() else None
        if row is None:
            return {"found": False, "smq_code": code}
        content = [self._content(item) for item in self._content_rows(int(code))]
        content.sort(key=lambda item: (-int(item["scope"]) if item["scope"].isdigit() else 0, item["en_name"] or item["zh_name"] or "", item["term_code"]))
        return {
            "found": True,
            "smq": self.smq_node(row),
            "parents": [self.smq_node(item) for item in self.smq_parents(int(code))],
            "children": [self.smq_node(item) for item in self.smq_children(int(code))],
            "content": content,
        }

    # ---- search -----------------------------------------------------------------------------------

    def search(self, query: str, *, mode: str = "both", levels=("PT",), soc_codes=(), include_synonyms: bool = True,
               ignore_diacritics: bool = True, include_non_current: bool = True, limit: int = 60, offset: int = 0) -> dict:
        """Terms grouped by how they match, the group with the best score first: exact, word order, synonym, substring, code, fuzzy, SMQ."""
        query = (query or "").strip()
        langs, texts = _langs(mode), self._texts(ignore_diacritics)
        needle = normalize_text(query, ignore_diacritics)
        ranks = {LEVELS.index(level.upper()) for level in levels if level.upper() in LEVELS}
        socs = {term for soc in soc_codes if (term := self.term_id("SOC", soc)) >= 0}
        found: dict[str, list] = {category: [] for category in CATEGORY_ORDER}
        seen: set[int] = set()

        def allowed(term: int) -> bool:
            if self.rank[term] not in ranks or not (include_non_current or self.current[term]):
                return False
            span = slice(self.soc_offset[term], self.soc_offset[term + 1])
            return not socs or not socs.isdisjoint(self.socs[span])

        def add(category: str, hits) -> None:
            for score, term, field, reason in sorted(hits, key=lambda hit: hit[1]):  # lowest id first keeps the PT ahead of its LLT
                if self.code[term] not in seen and allowed(term):
                    seen.add(self.code[term])
                    found[category].append((score, term, field, reason))

        if needle:
            add("exact", [(100, term, FIELD[lang], "术语文本与查询完全一致") for lang in langs for term in self.exact(needle, lang, texts)])
            key = token_key(self._index(needle, texts))
            if key:
                rest = rest_key(needle)  # the words outside its Latin words must agree too, or 4a alone would pair unrelated Chinese
                add("lexical", [(94, term, FIELD[lang], "英文词序不同但词元集合一致") for term, lang in self.lexical(key, langs)
                                if texts[lang][term] != needle and rest_key(texts[lang][term]) == rest])
            if include_synonyms:
                for category, score, term, lang, reason in self._phrase_hits(self._plan(needle, langs, ignore_diacritics), needle, langs, texts):
                    add(category, [(score, term, FIELD[lang], reason)])
                if "zh" in langs:
                    for rewritten, reason, _whole in clinical_zh_expansions(query):
                        expanded = normalize_text(rewritten, ignore_diacritics)
                        if expanded and expanded != needle:
                            add("synonym", [(90, term, FIELD["zh"], reason) for term in self.exact(expanded, "zh", texts)])
                            add("synonym", [(86, term, FIELD["zh"], reason) for term, _lang in self.contains(expanded, ("zh",), texts)])
            add("contains", [(self._contain_score(texts[lang][term], needle), term, FIELD[lang], "术语文本包含查询字符串") for term, lang in self.contains(needle, langs, texts) if texts[lang][term] != needle])
        if 2 <= len(query) <= 8 and query.isdigit():
            add("code", self._code_hits(query, ranks))
        if len(needle) >= 3:
            add("fuzzy", self.fuzzy(needle, langs, texts, fuzzy_threshold(needle), lambda term: self.code[term] not in seen and allowed(term)))
        if "SMQ" in {level.upper() for level in levels}:
            found["smq"] = self.smq_search(query, langs)
        groups, end = [], offset + limit
        # the closest group comes first: a synonym expansion scored below a literal hit never hides the literal one
        present = [category for category in CATEGORY_ORDER if found[category]]
        present.sort(key=lambda category: (-max(row["score"] if category == "smq" else row[0] for row in found[category]), CATEGORY_ORDER.index(category)))
        for category in present:
            hits = found[category]
            if category == "smq":
                hits.sort(key=lambda row: (-row["score"], int(row["code"])))
                page = hits[offset:end]
            else:
                page = [self._result(*hit, category) for hit in nsmallest(end, hits, key=lambda hit: self._order(category, hit))[offset:]]  # only the page is ordered
            groups.append({"category": category, "label": CATEGORY_LABELS[category], "results": page, "count": len(page), "total_count": len(hits)})
        return {
            "query": query,
            "groups": groups,
            "count": sum(group["count"] for group in groups),
            "total_count": sum(group["total_count"] for group in groups),
            "next_offset": end if any(group["total_count"] > end for group in groups) else None,
        }

    def _order(self, category: str, hit: tuple) -> tuple:
        """Best score first; then the shorter name, which is the more general term, except for exact and code hits."""
        if category in {"exact", "code"}:
            return -hit[0], self.code[hit[1]], self.rank[hit[1]]
        return -hit[0], len(self.name["en"][hit[1]] or self.name["zh"][hit[1]]), self.code[hit[1]], self.rank[hit[1]]

    def _result(self, score: float, term: int, field: str, reason: str, category: str) -> dict:
        level = LEVELS[self.rank[term]]
        return {
            "level": level,
            "level_label": LEVEL_LABELS[level],
            "code": f"{self.code[term]:08d}",
            "en_name": self.name["en"][term],
            "zh_name": self.name["zh"][term],
            "is_current": self._current(term),
            "category": category,
            "category_label": CATEGORY_LABELS[category],
            "matched_field": field,
            "reason": reason,
            "score": round(float(score), 1),
        }

    @staticmethod
    def _alternatives(piece: str, group: str, rows) -> list[tuple[str, str]]:
        """A piece and the phrases that may stand in for it, the longest first: the closest fit is claimed before a stem."""
        found = {piece}
        near = sorted(((other, group) for _lang, owner, other in rows if owner == group and other not in found and not found.add(other)), key=lambda met: -len(met[0]))
        return [(piece, "")] + near

    def _plan(self, needle: str, langs, ignore_diacritics: bool) -> list[list[tuple[str, str]]]:
        """The pieces a name must contain for the query to be met with synonyms, each as its (piece, synonym group)
        alternatives: the piece itself first, then the phrases of the synonym groups it belongs to. A Latin word is
        one piece. A Chinese word has no boundaries, so the synonym phrases inside it cut it into pieces."""
        rows = [(lang, group, normalize_text(phrase, ignore_diacritics)) for lang, phrase, group, _weight in self.synonyms]
        rows = [row for row in rows if row[0] in langs and len(row[2]) >= 2]
        plan = []
        for atom in needle.split():
            if atom in STOP_WORDS:
                continue
            if atom.isascii():
                groups = {group for _lang, group, key in rows if key == atom or len(key) >= 3 and key in atom}
                plan.append(self._alternatives(atom, next(iter(groups)), rows) if groups else [(atom, "")])
                continue
            pieces, at = [], 0
            for start, size, key, group in sorted((atom.find(key), len(key), key, group) for _lang, group, key in rows if key in atom):
                if start < at:
                    continue  # inside a longer phrase that was already taken
                if start > at:
                    pieces.append([(atom[at:start], "")])
                pieces.append(self._alternatives(key, group, rows))
                at = start + size
            if at < len(atom):
                pieces.append([(atom[at:], "")])
            plan += pieces or [[(atom, "")]]
        return plan

    def _phrase_hits(self, plan, needle, langs, texts) -> list[tuple[str, float, int, str, str]]:
        """(category, score, term, language, reason): names that contain every piece of the plan, each piece by itself
        or through a synonym group. This is a substitution, not a flood: a name must still carry the whole query."""
        single = len(plan) == 1
        plain = sorted((alternates for alternates in plan if len(alternates) == 1), key=lambda alternates: -len(alternates[0][0]))  # longest first: it leaves the fewest names to check
        rich = [alternates for alternates in plan if len(alternates) > 1]
        hits = []
        for lang in langs:
            names = texts[lang]
            kept: dict | None = None  # term -> (original piece, synonym used, group) for each piece met so far
            for alternates in plain + rich:
                found: dict[int, list] = {}
                for piece, group in alternates:
                    if single and not group:
                        continue  # one piece on its own is a plain substring match, and those belong to "contains"
                    met = (term for term in kept if _has_piece(names[term], piece, group)) if kept is not None and len(kept) <= 400 else (
                        term for term, _lang in self.contains(piece, (lang,), texts) if _has_piece(names[term], piece, group))
                    for term in met:
                        found.setdefault(term, []).append((alternates[0][0], piece, group))
                kept = found if kept is None else {term: kept[term] + found[term] for term in found if term in kept}
                if not kept:
                    break
            for term, met in (kept or {}).items():
                used = [info for info in met if info[2]]
                if not used:
                    if len(plan) > 1:
                        hits.append(("lexical", 90, term, lang, "查询的全部单词都出现，顺序或词形不同"))
                elif single and _has_piece(names[term], plan[0][0][0]):
                    continue  # the query itself fits this name: it is listed under "contains"
                else:
                    rewritten = needle
                    for original, piece, _group in used:
                        rewritten = rewritten.replace(original, piece, 1)
                    _original, piece, group = used[0]
                    if names[term] == rewritten:  # the same term in the words of the synonym list
                        hits.append(("synonym", 92, term, lang, f"查询词通过同义词组“{group}”改写为“{piece}”"))
                    else:
                        hits.append(("synonym", 88 if len(plan) > 1 else 78, term, lang, f"查询词通过同义词组“{group}”扩展为“{piece}”"))

        return hits

    def _contain_score(self, name: str, needle: str) -> float:
        """A match at the start of one of a name's words outranks one buried inside another word."""
        at = name.find(needle)
        return 83.0 if at == 0 or not _word(name[at - 1]) else 82.0

    def advanced_search(self, payload: dict) -> dict:
        """Boolean search on names: up to five conditions joined by AND / OR / NOT, paged."""
        langs = _langs(payload.get("mode"))
        ranks = {LEVELS.index(level.upper()) for level in payload.get("levels") or ("PT",) if level.upper() in LEVELS}
        boolean = (payload.get("boolean") or "AND").upper()

        def never(_name: str, _value: str) -> bool:
            return False

        active = [(normalize_text(str(item.get("value") or "").strip()), OPERATORS.get(item.get("operator") or "contains", never)) for item in (payload.get("conditions") or [])[:5]]
        active = [item for item in active if item[0]]
        offset, limit = max(0, int(payload.get("offset") or 0)), min(500, max(1, int(payload.get("limit") or 200)))
        empty = {"results": [], "count": 0, "total_count": 0, "next_offset": None}
        if not active:
            return empty
        # Start from the candidate set of a positive condition instead of testing every term.
        sets = []
        for value, match in active[:1] if boolean == "NOT" else active:  # NOT keeps only what matches the first condition
            if match is OPERATORS["exact"]:
                found = {term for lang in langs for term in self.exact(value, lang)}
            elif match is OPERATORS["contains"]:
                found = {term for term, _lang in self.contains(value, langs)}
            elif match is OPERATORS["begins"]:
                found = {term for lang in langs for term in self.prefix(value, lang)}
            else:
                sets = []  # "ends" has no index: every term has to be tested
                break
            sets.append(found)
        universe = [term for term in range(self.count) if self.rank[term] in ranks]
        if sets:
            candidates = set.union(*sets) if boolean == "OR" else set.intersection(*sets)
            universe = [term for term in universe if term in candidates]
        results, total = [], 0
        for term in universe:
            checks = [any(match(self.norm[lang][term], value) for lang in langs) for value, match in active]
            ok = any(checks) if boolean == "OR" else checks[0] and not any(checks[1:]) if boolean == "NOT" else all(checks)
            if ok:
                if offset <= total < offset + limit:
                    results.append(self._result(100, term, "高级搜索", "符合高级搜索条件", "advanced"))
                total += 1
        return {"results": results, "count": len(results), "total_count": total, "next_offset": offset + limit if offset + limit < total else None}

    def suggest(self, query: str, langs, limit: int) -> dict:
        """Coding candidates for one verbatim: its exact or word-order matches first, then what synonyms and looser
        matching add. A strategy that is only looser runs when nothing firmer was found."""
        query = query.strip()
        needle = normalize_text(query)
        hits: list[dict] = []
        seen: set[tuple[int, int]] = set()  # a PT and the LLT sharing its code are both kept
        size = len(needle)

        def push(term: int, match_type: str, score: float, reason: str) -> None:
            key = (self.rank[term], self.code[term])
            if key in seen or self.rank[term] < 3:
                return
            seen.add(key)
            payload = self._suggestion(term, match_type, score, reason)
            if self.rank[term] == 4 and self.parent[term] >= 0:
                payload["pt"] = self._suggestion(self.parent[term], "parent", 100, "LLT 对应 PT")
            hits.append(payload)

        def exact(term: int, literal: bool) -> None:
            llt, stale = self.rank[term] == 4, self.rank[term] == 4 and not self.current[term]
            if literal:
                score, reason = (96, "LLT 完全匹配（大小写精确；非当前术语，建议复核）") if stale else (100, "LLT 完全匹配（大小写精确）") if llt else (99, "PT 完全匹配（大小写精确）")
            else:
                score, reason = (96, "LLT 完全匹配（非当前术语，建议复核）") if stale else (100, "LLT 完全匹配") if llt else (99, "PT 完全匹配")
            push(term, "exact", score, reason)

        for lang in langs:
            same = self.exact(needle, lang)
            for term in same:
                if self.name[lang][term] == query:
                    exact(term, literal=True)
            for term in same:
                exact(term, literal=False)
        firm = bool(hits)  # the verbatim is a name: everything below only widens the choice
        if not hits:
            key = token_key(needle)
            if key:
                rest = rest_key(needle)
                for term, _lang in self.lexical(key, langs):
                    if rest_key(self.norm[_lang][term]) == rest:
                        push(term, "lexical", 94, "词元集合一致（词序变体）")
        partial = []  # a match for the mapped part alone is only a lead while the verbatim says more
        for rewritten, reason, whole in clinical_zh_expansions(query):
            expanded = normalize_text(rewritten)
            if expanded and expanded != needle:
                for lang in langs:
                    for term in self.exact(expanded, lang):
                        if whole:
                            push(term, "alias", 88 if firm else 92, reason)
                        else:
                            partial.append((term, reason))
        if len(hits) < limit:  # every word of the verbatim met, possibly through a synonym group
            plan = self._plan(needle, langs, True)
            if len(plan) > 1 or plan and not plan[0][0][0].isascii():  # a single Latin word expands too loosely to suggest
                ranked = sorted(self._phrase_hits(plan, needle, langs, self.norm), key=lambda hit: (-hit[1], 0 if self.rank[hit[2]] == 4 else 1, len(self.norm[hit[3]][hit[2]])))
                for category, score, term, _lang, reason in ranked[:limit]:
                    push(term, "synonym" if category == "synonym" else "lexical", min(score, 88) if firm else score, reason)
        firm = bool(hits)
        near = []
        if not firm and size >= 3:
            near = sorted(self.fuzzy(needle, langs, self.norm, fuzzy_threshold(needle), lambda term: self.rank[term] >= 3),
                          key=lambda hit: (-hit[0], 0 if self.rank[hit[1]] == 4 else 1, len(self.name["en"][hit[1]] or self.name["zh"][hit[1]])))
            sure = False
            if near:
                name = self.norm[LANG_OF[near[0][2]]][near[0][1]]
                sure = near[0][0] >= 90 and (one_swap(needle, name) or SequenceMatcher(None, needle, name).ratio() >= 0.9)
            if sure:  # a misspelling of a real name beats a fragment of the verbatim that happens to be one
                for score, term, _field, _reason in near[:limit]:
                    push(term, "fuzzy", score, "拼写或近似文本候选")
        if not hits and size >= 2:
            candidates = [
                (84 - min(20, (len(self.norm[lang][term]) - size) * 0.3), term, "术语文本包含原文")
                for term, lang in self.contains(needle, langs)
                if len(self.norm[lang][term]) - size <= max(24, size) and _has_piece(self.norm[lang][term], needle)
            ]
            candidates += [
                (84 if len(self.norm[lang][term]) * 5 >= size * 3 else 80 - min(15, (size - len(self.norm[lang][term])) * 0.3), term, "原文包含术语文本")
                for term, lang in self.inside(needle, langs)  # a name that makes up most of the verbatim ("卒中" in "脑卒中") is its term
                if self._substantial(self.norm[lang][term]) and size - len(self.norm[lang][term]) <= max(24, size)
            ]
            candidates.sort(key=lambda item: (-item[0], 0 if self.rank[item[1]] == 4 else 1, abs(len(self.name["en"][item[1]] or self.name["zh"][item[1]]) - size)))
            for score, term, reason in candidates[:limit]:
                push(term, "contains", score, reason)
        lead = 78 if hits else 92
        for term, reason in partial:
            push(term, "alias", lead, reason)
        if not hits:
            for score, term, _field, _reason in near[:limit]:
                push(term, "fuzzy", score, "拼写或近似文本候选")

        def order(item: dict) -> tuple:
            return (-item["score"], 0 if item["level"] == "LLT" else 1, 0 if item["match_type"] == "exact" and "大小写精确" in item["reason"] else 1,
                    0 if item["match_type"] == "exact" and item["level"] == "LLT" and item["parent_code"] == item["code"] else 1,  # of two exact LLTs, the one carrying its PT's code
                    len(item["en_name"] or item["zh_name"]), item["code"])

        hits.sort(key=order)
        best = hits[0] if hits else None
        return {"query": query, "best": best, "pt": best["pt"] if best and best["level"] == "LLT" else best, "candidates": hits[:limit], "status": "suggested" if best else "no_match"}

    def _substantial(self, name: str) -> bool:
        """Whether a name inside a verbatim can be meant by it; a Latin one only counts as a whole word."""
        return len(name) >= 2

    def _suggestion(self, term: int, match_type: str, score: float, reason: str) -> dict:
        level = LEVELS[self.rank[term]]
        return {
            "level": level,
            "level_label": LEVEL_LABELS[level],
            "code": f"{self.code[term]:08d}",
            "en_name": self.name["en"][term],
            "zh_name": self.name["zh"][term],
            "is_current": self._current(term),
            "match_type": match_type,
            "score": round(float(score), 1),
            "reason": reason,
            "parent_code": f"{self.code[self.parent[term]]:08d}" if self.parent[term] >= 0 else "",
            "pt": None,
        }

    def suggest_batch(self, terms, mode: str = "both", limit: int = 5) -> dict[str, dict]:
        limit, langs = max(1, min(int(limit), 20)), _langs(mode)
        return {query: self.suggest(query, langs, limit) for query in dict.fromkeys(term.strip() for term in terms) if query}

    def synonyms_list(self, lang: str, limit: int) -> dict:
        lang = "zh" if lang == "zh" else "en"
        rows = sorted((group, phrase, weight) for language, phrase, group, weight in self.synonyms if language == lang)
        return {"lang": lang, "count": len(rows), "results": [{"lang": lang, "phrase": phrase, "synonym_group": group, "weight": weight} for group, phrase, weight in rows[:limit]]}

    def identity(self) -> dict:
        """Path-free identity that binds a coding session to exactly one index."""
        return {"version": self.version, "available_languages": list(self.languages), "source_signature": self.signature, "index_signature_version": self.meta["index_signature_version"]}

    def status(self) -> dict:
        if self._status_cache is None:  # the index is read-only, so the figures never change
            self._status_cache = self._figures()
        return self._status_cache

    def _figures(self) -> dict:
        counts = Counter(self.rank)
        return {
            **self.identity(),
            "search_levels": list(dic.SEARCH_LEVELS),
            "term_counts": [{"level": level, "n": counts[rank]} for rank, level in enumerate(LEVELS)],
            "smq_count": len(self.smq_codes),
            "skipped_rows": self.meta.get("skipped_rows", 0),
            "source_counts": self.meta["source_counts"],
        }
