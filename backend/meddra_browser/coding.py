"""Coding workspace: read a data listing (xlsx or CSV), find the columns that need MedDRA coding, export the decisions."""

from __future__ import annotations

import csv
import io
import re
import xml.etree.ElementTree as ET
from pathlib import Path
from typing import Any, Callable, Iterator
from urllib.parse import quote
from zipfile import BadZipFile, ZipFile

# Columns of a data listing that usually need MedDRA coding. Priority 1 is the field OID that EDC
# listings put in trailing parentheses; priority 2 is a sheet-specific Chinese label.
OID_CODING_MAP = {"AETERM": "AE", "MHTERM": "MH", "CMINDC": "CM", "AHDESC": "AH", "ALRTERM": "ALR", "DSDECOD": "DS"}
CODING_COLUMN_HINTS = {
    "AE": ("不良事件名称", "不良事件描述"),
    "MH": ("疾病名称", "既往病史名称", "现病史名称"),
    "CM": ("用药原因", "适应症"),
    "AH": ("过敏史详述", "过敏描述"),
    "ALR": ("项目名称",),
    "DS": ("提前退出原因",),
}
# Headers that look similar but are never coding targets.
SKIP_HEADER = (
    re.compile(r"^是否"),
    re.compile(r"编号$"),
    re.compile(r"^(项目编号|表单编号|受试者编号)$"),
    re.compile(r"(日期|时间|备注|说明|其他)"),
    re.compile(r"(剂量|频率|途径|严重|程度|转归|关系|措施|标准|状态)"),
)
META_HEADERS = {"项目编号", "表单编号", "受试者编号", "姓名缩写", "受试者状态", "试验中心编号", "试验中心名称", "数据节",
                "Instance顺序号", "数据块", "Block顺序号", "数据页", "最后修改时间", "行号"}
META = ("项目编号", "表单编号", "受试者编号", "行号")  # kept with each occurrence: enough to locate a decision, no patient context
OID = re.compile(r"\(([A-Za-z0-9_]+)\)\s*$")
INT = re.compile(r"-?\d+")
NS = "{http://schemas.openxmlformats.org/spreadsheetml/2006/main}"
RID = "{http://schemas.openxmlformats.org/officeDocument/2006/relationships}id"

MAX_SHEETS = 40
MAX_EXPANDED_BYTES = 512 * 1024 * 1024
MAX_ROWS_PER_SHEET = 200_000
MAX_UNIQUE_TERMS = 20_000
MAX_OCCURRENCES = 100_000  # exceeding it fails the import: never keep a count larger than the rows kept
CONFIRMED = frozenset({"accepted", "edited", "manual", "confirmed"})
FORMULA_PREFIXES = ("=", "+", "-", "@", "\t", "\r", "\n")
CODE_KEYS = ("pt_code", "pt_zh", "pt_en", "llt_code", "llt_zh", "llt_en")
COLUMNS = ("术语类型", "原文术语", "编码状态", "词典版本", "索引签名", "PT代码", "PT中文", "PT英文", "LLT代码", "LLT中文", "LLT英文",
           "匹配方式", "匹配分", "备注", "审阅异常原因")


def coding_type(sheet: str, header: str) -> str | None:
    """The kind of coding a column needs, judged from its field OID or its sheet-specific label."""
    header, sheet = (header or "").strip(), (sheet or "").strip().upper()
    if not header or header in META_HEADERS or any(pattern.search(header) for pattern in SKIP_HEADER):
        return None
    oid = OID.search(header)
    if oid and oid.group(1).upper() in OID_CODING_MAP:
        return OID_CODING_MAP[oid.group(1).upper()]
    for kind, labels in CODING_COLUMN_HINTS.items():
        if sheet and (sheet == kind or sheet.startswith(kind)) and any(header == label or header.startswith(label) for label in labels):
            return kind
    return None


class Listing:
    """A parsed data listing: which columns need coding, and every distinct term with its occurrences."""

    def __init__(self, filename: str):
        self.filename = filename
        self.sheets: list[dict] = []
        self.targets: list[dict] = []
        self.unique: dict[tuple[str, str], list] = {}  # (term, coding type) -> [term, coding type, count, occurrences]
        self.occurrences = 0

    def add_sheet(self, name: str, headers: list[str], rows: Iterator[tuple[int, dict]]) -> None:
        """Consume one sheet. ``rows`` yields (Excel row number, {header: value})."""
        found = [(column, kind) for column in headers if (kind := coding_type(name, column))]
        if not found and name:  # a CSV named after its file: fall back to labels alone
            found = [(column, kind) for column in headers if (kind := coding_type("", column))]
        filled, non_empty = 0, {column: 0 for column, _kind in found}
        for number, cells in rows:
            if filled >= MAX_ROWS_PER_SHEET:
                raise ValueError(f"工作表 {name} 行数超过上限 {MAX_ROWS_PER_SHEET}")
            filled += 1
            for column, kind in found:
                value = cells.get(column)
                term = "" if value is None else str(value).strip()
                if not term:
                    continue
                if self.occurrences >= MAX_OCCURRENCES:
                    raise ValueError(f"编码出现次数超过上限 {MAX_OCCURRENCES}，已拒绝导入以避免静默丢行；请拆分 Listing 后重试")
                non_empty[column] += 1
                self.occurrences += 1
                item = self.unique.setdefault((term, kind), [term, kind, 0, []])
                item[2] += 1
                item[3].append({"sheet": name, "column": column, "excel_row": number,
                                **{key: "" if cells.get(key) is None else str(cells.get(key)) for key in META if key in cells}})
        self.sheets.append({"sheet": name, "headers": headers, "row_count": filled,
                            "coding_columns": [{"column": column, "coding_type": kind} for column, kind in found]})
        self.targets += [{"sheet": name, "column": column, "coding_type": kind, "row_count": filled, "non_empty_count": non_empty[column]} for column, kind in found]

    def result(self) -> dict:
        terms = sorted(self.unique.values(), key=lambda item: (-item[2], item[1], item[0]))
        if len(terms) > MAX_UNIQUE_TERMS:
            raise ValueError(f"唯一术语过多，最多支持 {MAX_UNIQUE_TERMS} 个")
        return {
            "filename": self.filename,
            "sheets": self.sheets,
            "coding_targets": self.targets,
            "unique_terms": [dict(zip(("term", "coding_type", "count", "occurrences"), item)) for item in terms],
            "stats": {"sheet_count": len(self.sheets), "data_rows": sum(sheet["row_count"] for sheet in self.sheets),
                      "target_count": len(self.targets), "unique_term_count": len(terms), "occurrence_count": self.occurrences},
        }


# ---- reading files --------------------------------------------------------------------------------


def _guard(stream) -> None:
    """Refuse XML with a document type: entity expansion can turn a small file into an endless one."""
    if re.search(rb"<!DOCTYPE|<!ENTITY", stream.peek(1024)):
        raise ValueError("文件包含不安全的 XML 声明，已拒绝解析")


def _text(element) -> str:
    return "".join(node.text or "" for node in element.iter(f"{NS}t"))


def _cell(cell, shared: list[str]) -> Any:
    """A cell as a spreadsheet shows it: text, number or boolean."""
    kind = cell.get("t")
    if kind == "inlineStr":
        return _text(cell)
    value = cell.find(f"{NS}v")
    if value is None or value.text is None:
        return None
    if kind == "s":
        return shared[int(value.text)]
    if kind == "b":
        return bool(int(value.text))
    if kind in ("str", "e", "d"):
        return value.text
    if INT.fullmatch(value.text):
        return int(value.text)
    try:
        return float(value.text)
    except ValueError:  # a text stored in a numeric cell: keep what the file says
        return value.text


def _column(reference: str) -> int:
    column = 0
    for char in reference or "":
        if char.isdigit():
            break
        column = column * 26 + ord(char) - ord("A") + 1
    return max(column - 1, 0)


def _shared_strings(archive: ZipFile) -> list[str]:
    if "xl/sharedStrings.xml" not in archive.namelist():
        return []
    shared = []
    with archive.open("xl/sharedStrings.xml") as stream:
        _guard(stream)
        for _event, item in ET.iterparse(stream, events=("end",)):
            if item.tag == f"{NS}si":
                shared.append(_text(item))
                item.clear()
    return shared


def _xlsx_rows(stream, shared: list[str]) -> Iterator[tuple[int, dict[int, Any]]]:
    """(Excel row number, {column index: value}) of one worksheet, streamed so large sheets stay small in memory."""
    following = 1
    with stream:
        _guard(stream)
        for _event, row in ET.iterparse(stream, events=("end",)):
            if row.tag != f"{NS}row":
                continue
            number = int(row.get("r") or following)
            following = number + 1
            cells, column = {}, 0
            for cell in row:
                if cell.tag != f"{NS}c":
                    continue
                column = _column(cell.get("r")) if cell.get("r") else column
                if (value := _cell(cell, shared)) is not None:
                    cells[column] = value
                column += 1
            yield number, cells
            row.clear()


def _xlsx_sheets(archive: ZipFile, shared: list[str]):
    with archive.open("xl/workbook.xml") as stream:
        _guard(stream)
        workbook = ET.parse(stream).getroot()
    links = {}
    if "xl/_rels/workbook.xml.rels" in archive.namelist():
        with archive.open("xl/_rels/workbook.xml.rels") as stream:
            _guard(stream)
            links = {rel.get("Id"): rel.get("Target") or "" for rel in ET.parse(stream).getroot()}
    for sheet in workbook.iter(f"{NS}sheet"):
        target = links.get(sheet.get(RID), "worksheets/sheet1.xml")
        member = target.lstrip("/") if target.startswith("/") else f"xl/{target}"
        yield sheet.get("name") or "", _xlsx_rows(archive.open(member), shared)


def _headers(cells: dict[int, Any], width: int) -> list[str]:
    return ["" if cells.get(column) is None else str(cells.get(column)).strip() for column in range(width)]


def _validate(headers: list[str]) -> None:
    duplicates = sorted({header for header in headers if header and headers.count(header) > 1})
    if duplicates:
        raise ValueError(f"存在重复表头，无法可靠定位来源列：{'、'.join(duplicates)}")


def _blank(values: list) -> bool:
    return all(value is None or str(value).strip() == "" for value in values)


def _xlsx(content: bytes, filename: str) -> Listing:
    listing = Listing(filename)
    invalid = "不是有效的 Excel 工作簿，请检查文件格式或重新导出"
    try:
        with ZipFile(io.BytesIO(content)) as archive:
            if sum(member.file_size for member in archive.infolist()) > MAX_EXPANDED_BYTES:
                raise ValueError("工作簿解包后超过 512 MB，请拆分后导入")
            shared = _shared_strings(archive)
            sheets = list(_xlsx_sheets(archive, shared))  # (name, stream); a broken workbook fails here, not half way
            kept = 0
            for name, rows in sheets:
                if name.strip().upper() == "TOC":
                    continue
                kept += 1
                if kept > MAX_SHEETS:
                    raise ValueError(f"工作表过多，最多支持 {MAX_SHEETS} 个数据表")
                first = next(((number, cells) for number, cells in rows if cells), None)  # blank rows above the header are not one
                if first is None:
                    continue
                headers = _headers(first[1], max(first[1]) + 1)
                _validate(headers)
                if any(headers):
                    width = len(headers)
                    listing.add_sheet(name, headers, ((number, {header: cells.get(column) for column, header in enumerate(headers) if header}) for number, cells in rows if not _blank([cells.get(column) for column in range(width)])))
    except (KeyError, BadZipFile, ET.ParseError, OSError, IndexError, StopIteration) as exc:
        raise ValueError(invalid) from exc
    return listing


def _csv(content: bytes, filename: str) -> Listing:
    text = ""
    for encoding in ("utf-8-sig", "utf-8", "gb18030"):
        try:
            text = content.decode(encoding)
            break
        except UnicodeDecodeError:
            continue
    else:
        raise ValueError("无法按 UTF-8/GB18030 解码 CSV，请另存为 UTF-8 后重试")
    matrix = list(csv.reader(io.StringIO(text)))
    listing = Listing(filename)
    if not matrix:
        return listing
    headers = [cell.strip() for cell in matrix[0]]
    _validate(headers)
    name = Path(filename).stem[:32] or "CSV"
    width = len(headers)
    listing.add_sheet(name, headers, ((number, dict(zip(headers, row))) for number, row in enumerate(matrix[1:], start=2) if not _blank(row)))
    return listing


def parse(content: bytes, filename: str = "listing.xlsx") -> dict:
    """Parse a data listing workbook or CSV file into coding targets and its distinct terms."""
    is_csv = filename.lower().endswith(".csv") or (b"\x00" not in content[:200] and b"," in content[:200] and content[:4] != b"PK\x03\x04")
    return (_csv(content, filename) if is_csv else _xlsx(content, filename)).result()


# ---- export ---------------------------------------------------------------------------------------


def safe_cell(value: Any) -> str:
    """Neutralize spreadsheet formulas: a cell that starts with = + - @ is stored as text."""
    text = "" if value is None else str(value)
    return f"'{text}" if text.startswith(FORMULA_PREFIXES) else text


def codes_of(decision: dict) -> dict[str, str]:
    """PT and LLT codes and names of a decision, whether stored flat or as nested candidates."""
    decision = decision or {}
    pt, llt = decision.get("pt") or {}, decision.get("llt") or {}
    codes = {
        "pt_code": str(decision.get("pt_code") or pt.get("code") or ""),
        "pt_zh": str(decision.get("pt_zh") or pt.get("zh_name") or ""),
        "pt_en": str(decision.get("pt_en") or pt.get("en_name") or ""),
        "llt_code": str(decision.get("llt_code") or llt.get("code") or ""),
        "llt_zh": str(decision.get("llt_zh") or llt.get("zh_name") or ""),
        "llt_en": str(decision.get("llt_en") or llt.get("en_name") or ""),
    }
    if codes["llt_code"] and not codes["pt_code"]:  # an LLT alone: its parent PT is read from the candidate
        codes.update(zip(("pt_code", "pt_zh", "pt_en"), map(str, (decision.get("pt_from_llt_code") or "", decision.get("pt_from_llt_zh") or "", decision.get("pt_from_llt_en") or ""))))
    return codes


def validate_pair(decision: dict, lookup: Callable[[str, str], dict | None]) -> dict:
    """Resolve both confirmed codes and their canonical names from the ready index."""
    codes = codes_of(decision)
    if not codes["pt_code"] or not codes["llt_code"]:
        return {"ok": False, "reason": "正式编码必须包含当前 LLT 和对应父级 PT"}
    llt, pt = lookup("LLT", codes["llt_code"]), None
    if llt is None:
        return {"ok": False, "reason": f"LLT {codes['llt_code']} 不在当前词典索引中"}
    if llt.get("is_current") != "Y":
        return {"ok": False, "reason": f"LLT {codes['llt_code']} 为非当前术语"}
    if llt.get("parent_code") != codes["pt_code"]:
        return {"ok": False, "reason": f"LLT {codes['llt_code']} 的父级 PT 应为 {llt.get('parent_code') or '空'}"}
    pt = lookup("PT", codes["pt_code"])
    if pt is None:
        return {"ok": False, "reason": f"PT {codes['pt_code']} 不在当前词典索引中"}
    return {"ok": True, "codes": {"pt_code": codes["pt_code"], "pt_zh": pt.get("zh_name") or "", "pt_en": pt.get("en_name") or "",
                                  "llt_code": codes["llt_code"], "llt_zh": llt.get("zh_name") or "", "llt_en": llt.get("en_name") or ""}}


def _write_rows(out: list, item: dict, status: str, decision: dict, codes: dict, version: str, signature: str, reason: str = "") -> None:
    term, kind = item.get("term") or "", item.get("coding_type") or ""
    occurrences = list(item.get("occurrences") or [{}])
    count = int(item.get("count") or len(occurrences) or 0)
    if count != len(occurrences):  # fail closed: a truncated occurrence list must not export as complete
        raise ValueError(f"术语「{term}」出现次数 count={count} 与 occurrences={len(occurrences)} 不一致，拒绝部分导出")
    for occurrence in occurrences:
        row = {
            "术语类型": kind,
            "原文术语": term,
            "编码状态": status,
            "匹配方式": decision.get("match_type") or "",
            "匹配分": decision.get("score") or "",
            **dict(zip(("PT代码", "PT中文", "PT英文", "LLT代码", "LLT中文", "LLT英文"), (codes.get(key, "") for key in CODE_KEYS))),
            "备注": decision.get("note") or "",
        }
        if version:
            row["词典版本"] = version
        if signature:
            row["索引签名"] = signature
        if reason:
            row["审阅异常原因"] = reason
        for key in (*META, "sheet", "column", "excel_row"):
            if key in occurrence:
                row[{"sheet": "来源Sheet", "column": "来源列", "excel_row": "来源行"}.get(key, key)] = occurrence.get(key) or ""
        out.append(row)


def export_bundle(unique_terms: list, decisions: dict, *, version: str = "", signature: str = "", lookup=None) -> dict:
    """Split confirmed rows from review exceptions. Suggested codes are promoted into neither."""
    coded, exceptions = [], []
    blank = dict.fromkeys(CODE_KEYS, "")
    for item in unique_terms:
        term, kind = item.get("term") or "", item.get("coding_type") or ""
        decision = decisions.get(f"{kind}|{term}") or {}
        status = (str(decision.get("status") or "pending").strip().lower() or "pending") if decision else "pending"
        codes = codes_of(decision)
        if status in CONFIRMED and lookup is not None:
            checked = validate_pair(decision, lookup)
            if not checked["ok"]:
                raise ValueError(f"术语「{term}」校验失败：{checked['reason']}")
            codes = checked["codes"]
        if status in CONFIRMED and codes["pt_code"] and codes["llt_code"]:
            _write_rows(coded, item, status, decision, codes, version, signature)
            continue
        reason = ("已确认但缺少 PT/LLT 代码" if status in CONFIRMED else "已拒绝，不得写入正式编码结果" if status in {"rejected", "reject"}
                  else "尚未人工确认" if status == "pending" else f"状态 {status} 不可导出为正式编码")
        _write_rows(exceptions, item, status, decision, blank, version, signature, reason)
    return {
        "coded_rows": coded,
        "exception_rows": exceptions,
        "stats": {
            "unique_term_count": len(unique_terms),
            "coded_row_count": len(coded),
            "exception_row_count": len(exceptions),
            "confirmed_term_count": len({(row["术语类型"], row["原文术语"]) for row in coded}),
            "exception_term_count": len({(row["术语类型"], row["原文术语"]) for row in exceptions}),
        },
    }


def to_csv(rows: list, *, coding: bool = True) -> str:
    """CSV text with a stable column order: coding columns first, then whatever metadata the listing carried."""
    if not rows:
        return ""
    keys = dict.fromkeys(key for row in rows for key in row)
    names = [key for key in COLUMNS if key in keys] + [key for key in keys if key not in COLUMNS]
    if not coding:
        dropped = {"PT代码", "PT中文", "PT英文", "LLT代码", "LLT中文", "LLT英文", "匹配方式", "匹配分"}
        names = [key for key in names if key not in dropped]
    out = io.StringIO()
    writer = csv.DictWriter(out, fieldnames=names, extrasaction="ignore")
    writer.writeheader()
    for row in rows:
        writer.writerow({key: safe_cell(row.get(key, "")) for key in names})
    return out.getvalue()


def attachment(name: str, default: str = "meddra_export.csv") -> str:
    """RFC 5987 Content-Disposition: an ASCII fallback plus the original UTF-8 name."""
    cleaned = re.sub(r'[\\/:*?"<>|\r\n]+', "", Path(name or "").name).strip()
    stem = cleaned[:-4] if cleaned.lower().endswith(".csv") else cleaned
    name = (stem[:120] or default[:-4]) + ".csv"
    fallback = re.sub(r"[^A-Za-z0-9._-]+", "_", name).strip("._")
    return f"attachment; filename=\"{(fallback if fallback.endswith('.csv') else default)}\"; filename*=UTF-8''{quote(name)}"
