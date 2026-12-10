"""Tests for the coding workspace: listing import, suggestions, validation and export.

XLSX samples are hand-written minimal OOXML so no third-party package is needed.
"""

from __future__ import annotations

import io
import unittest
from zipfile import ZipFile

from . import fixture
from meddra_browser import coding, dictionary as dic, engine as eng

LANGS = ("en", "zh")

_ENGINE = None


def engine() -> eng.Engine:
    """Build the shared index once; afterwards it lives in memory and the temp dictionary can go."""
    global _ENGINE
    if _ENGINE is None:
        with fixture.Dictionary() as root:
            release = dic.discover_releases(root)[0]
            _ENGINE = eng.build(release, dic.synonym_files(release))
    return _ENGINE


# ---- minimal OOXML helpers -------------------------------------------------------------------------


def _esc(text: str) -> str:
    return str(text).replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;").replace('"', "&quot;")


def _cell_xml(reference: str, value, strings: list[str], shared: bool) -> str:
    if value is None:  # a cell the file does not contain at all
        return ""
    if value == "empty":  # a cell that is present but carries no value
        return f'<c r="{reference}"/>'
    if isinstance(value, tuple) and value and value[0] == "s":
        return f'<c r="{reference}" t="s"><v>{value[1]}</v></c>'
    if isinstance(value, tuple) and value and value[0] == "d":
        return f'<c r="{reference}" t="d"><v>{_esc(value[1])}</v></c>'
    if isinstance(value, tuple) and value and value[0] == "rich":
        runs = "".join(f"<r><t>{_esc(part)}</t></r>" for part in value[1])
        return f'<c r="{reference}" t="inlineStr"><is>{runs}</is></c>'
    if isinstance(value, bool):
        return f'<c r="{reference}" t="b"><v>{1 if value else 0}</v></c>'
    if isinstance(value, (int, float)):
        return f'<c r="{reference}"><v>{value}</v></c>'
    if shared:
        strings.append(str(value))
        return f'<c r="{reference}" t="s"><v>{len(strings) - 1}</v></c>'
    return f'<c r="{reference}" t="inlineStr"><is><t>{_esc(value)}</t></is></c>'


def make_workbook(sheets, header_row: int = 1, shared: bool = False) -> bytes:
    """(name, rows) pairs as a minimal xlsx archive. ``header_row`` 2 omits row 1, as Excel does for blanks."""
    strings: list[str] = []
    entries, links, parts = [], [], []
    for number, (name, rows) in enumerate(sheets, start=1):
        entries.append(f'<sheet name="{_esc(name)}" sheetId="{number}" r:id="rId{number}"/>')
        links.append(f'<Relationship Id="rId{number}" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" Target="worksheets/sheet{number}.xml"/>')
        body = []
        for index, row in enumerate(rows):
            excel_row = header_row + index
            cells = "".join(_cell_xml(f"{chr(65 + column)}{excel_row}", value, strings, shared)
                            for column, value in enumerate(row))
            body.append(f'<row r="{excel_row}">{cells}</row>')
        parts.append((f"xl/worksheets/sheet{number}.xml",
                      '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
                      '<worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">'
                      f'<sheetData>{"".join(body)}</sheetData></worksheet>'))
    members = {
        "[Content_Types].xml": '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
                               '<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">'
                               '<Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>'
                               '<Default Extension="xml" ContentType="application/xml"/></Types>',
        "_rels/.rels": '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
                       '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
                       '<Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="xl/workbook.xml"/></Relationships>',
        "xl/workbook.xml": '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
                           '<workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" '
                           'xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">'
                           f'<sheets>{"".join(entries)}</sheets></workbook>',
        "xl/_rels/workbook.xml.rels": '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
                                      '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
                                      f'{"".join(links)}</Relationships>',
    }
    for name, xml in parts:
        members[name] = xml
    if strings:
        body = "".join(f"<si><t>{_esc(text)}</t></si>" for text in strings)
        members["xl/sharedStrings.xml"] = ('<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
                                           '<sst xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">'
                                           f'{body}</sst>')
    return _zip(members)


def make_xlsx(rows, header_row: int = 1, sheet: str = "Data", shared: bool = False) -> bytes:
    return make_workbook([(sheet, rows)], header_row=header_row, shared=shared)


def _zip(members: dict) -> bytes:
    buffer = io.BytesIO()
    with ZipFile(buffer, "w") as archive:
        for name, data in members.items():
            archive.writestr(name, data)
    return buffer.getvalue()


def _sheet_xml(rows_xml: str) -> str:
    return ('<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
            '<worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">'
            f'<sheetData>{rows_xml}</sheetData></worksheet>')


def _inline(reference: str, text: str) -> str:
    return f'<c r="{reference}" t="inlineStr"><is><t>{_esc(text)}</t></is></c>'


def _workbook_xml() -> str:
    return ('<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
            '<workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" '
            'xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">'
            '<sheets><sheet name="AE" sheetId="1" r:id="rId1"/></sheets></workbook>')


def _rels_xml(target: str = "worksheets/sheet1.xml") -> str:
    return ('<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
            '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
            f'<Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" Target="{target}"/>'
            '</Relationships>')


class FakeIndex:
    """A tiny ready index: Heart failure with its LLTs, plus a non-current LLT under Headache."""

    TERMS = {
        ("LLT", "90000401"): {"code": "90000401", "parent_code": "90000306", "zh_name": "心脏衰竭", "en_name": "Failure heart", "is_current": "Y"},
        ("LLT", "90000409"): {"code": "90000409", "parent_code": "90000305", "zh_name": "旧头痛", "en_name": "Old headache", "is_current": "N"},
        ("LLT", "90000410"): {"code": "90000410", "parent_code": "90000305", "zh_name": "头痛", "en_name": "Cephalalgia", "is_current": "Y"},
        ("LLT", "90000499"): {"code": "90000499", "parent_code": "90000498", "zh_name": "孤儿词", "en_name": "Orphan", "is_current": "Y"},
        ("PT", "90000306"): {"code": "90000306", "zh_name": "心脏衰竭", "en_name": "Heart failure"},
    }

    def term_by_code(self, level: str, code: str):
        return self.TERMS.get((level, code))


# ---- coding_type ------------------------------------------------------------------------------------


class CodingTypeTests(unittest.TestCase):
    def test_oid_column_maps_to_coding_type(self) -> None:
        for oid, kind in (("AETERM", "AE"), ("MHTERM", "MH"), ("CMINDC", "CM"), ("DSDECOD", "DS")):
            with self.subTest(oid=oid):
                self.assertEqual(coding.coding_type("AE", f"不良事件名称({oid})"), kind)

    def test_lowercase_oid_is_matched_case_insensitively(self) -> None:
        self.assertEqual(coding.coding_type("AE", "不良事件名称(aeterm)"), "AE")

    def test_sheet_label_matches_coding_hints(self) -> None:
        for sheet, header, kind in (("AE", "不良事件名称", "AE"), ("AE", "不良事件描述", "AE"),
                                    ("MH", "既往病史名称", "MH"), ("CM", "适应症", "CM")):
            with self.subTest(sheet=sheet, header=header):
                self.assertEqual(coding.coding_type(sheet, header), kind)

    def test_sheet_name_prefix_extends_label_match(self) -> None:
        self.assertEqual(coding.coding_type("AESheet", "不良事件名称"), "AE")
        self.assertEqual(coding.coding_type("AE表", "不良事件名称"), "AE")

    def test_meta_and_skipped_headers_return_none(self) -> None:
        headers = ("受试者编号", "行号", "Instance顺序号", "是否严重(AESEV)", "发生日期", "随访备注",
                   "是否为严重事件(AETERM)")  # the skip patterns win even when an OID is present
        for header in headers:
            with self.subTest(header=header):
                self.assertIsNone(coding.coding_type("AE", header))

    def test_oid_beats_a_number_suffix(self) -> None:
        self.assertEqual(coding.coding_type("AE", "事件编号(AETERM)"), "AE")  # 编号$ no longer matches the ending

    def test_blank_or_unknown_headers_return_none(self) -> None:
        self.assertIsNone(coding.coding_type("AE", ""))
        self.assertIsNone(coding.coding_type("AE", "   "))
        self.assertIsNone(coding.coding_type("AE", "诊断名(XXTERM)"))
        self.assertIsNone(coding.coding_type("", "不良事件名称"))  # no OID and no sheet to match labels


# ---- CSV import -------------------------------------------------------------------------------------


class CsvImportTests(unittest.TestCase):
    def test_parse_csv_finds_oid_column_and_records_occurrences(self) -> None:
        content = ("项目编号,受试者编号,不良事件名称(AETERM),严重程度(AESEV)\n"
                   "P1,001,头痛,轻度\nP1,002,头痛,中度\nP1,003,心梗,重度\n").encode("utf-8")
        parsed = coding.parse(content, "ae.csv")
        self.assertEqual(parsed["filename"], "ae.csv")
        self.assertEqual(parsed["coding_targets"],
                         [{"sheet": "ae", "column": "不良事件名称(AETERM)", "coding_type": "AE",
                           "row_count": 3, "non_empty_count": 3}])
        self.assertEqual(parsed["stats"], {"sheet_count": 1, "data_rows": 3, "target_count": 1,
                                           "unique_term_count": 2, "occurrence_count": 3})
        terms = {item["term"]: item for item in parsed["unique_terms"]}
        self.assertEqual(terms["头痛"]["count"], 2)
        self.assertEqual(terms["头痛"]["coding_type"], "AE")
        self.assertEqual(terms["头痛"]["occurrences"][0],
                         {"sheet": "ae", "column": "不良事件名称(AETERM)", "excel_row": 2,
                          "项目编号": "P1", "受试者编号": "001"})
        self.assertEqual(terms["心梗"]["occurrences"][0]["excel_row"], 4)

    def test_parse_csv_reads_utf8_bom_headers(self) -> None:
        content = "﻿不良事件名称(AETERM)\n头痛\n".encode("utf-8")
        parsed = coding.parse(content, "ae.csv")
        self.assertEqual(parsed["sheets"][0]["headers"], ["不良事件名称(AETERM)"])
        self.assertEqual(parsed["unique_terms"][0]["term"], "头痛")

    def test_parse_csv_decodes_gb18030(self) -> None:
        parsed = coding.parse("不良事件名称(AETERM)\n头痛\n".encode("gb18030"), "ae.csv")
        self.assertEqual(parsed["unique_terms"][0]["term"], "头痛")

    def test_parse_csv_rejects_undecodable_bytes(self) -> None:
        with self.assertRaises(ValueError) as raised:
            coding.parse(b"\xff\xff\xff\xff", "ae.csv")
        self.assertEqual(str(raised.exception), "无法按 UTF-8/GB18030 解码 CSV，请另存为 UTF-8 后重试")

    def test_parse_csv_merges_duplicate_terms_into_one(self) -> None:
        content = "不良事件名称(AETERM),受试者编号\n头痛,001\n头痛,002\n头痛,003\n".encode("utf-8")
        parsed = coding.parse(content, "ae.csv")
        self.assertEqual(parsed["stats"]["unique_term_count"], 1)
        item = parsed["unique_terms"][0]
        self.assertEqual((item["term"], item["count"]), ("头痛", 3))
        self.assertEqual([row["excel_row"] for row in item["occurrences"]], [2, 3, 4])
        self.assertEqual([row["受试者编号"] for row in item["occurrences"]], ["001", "002", "003"])

    def test_parse_csv_skips_blank_rows_and_blank_terms_but_keeps_row_numbers(self) -> None:
        content = "项目编号,不良事件名称(AETERM)\nP1,头痛\n\nP2,   \n\nP3,心梗\n".encode("utf-8")
        parsed = coding.parse(content, "ae.csv")
        self.assertEqual(parsed["stats"], {"sheet_count": 1, "data_rows": 3, "target_count": 1,
                                           "unique_term_count": 2, "occurrence_count": 2})
        rows = {item["term"]: item["occurrences"][0]["excel_row"] for item in parsed["unique_terms"]}
        self.assertEqual(rows, {"头痛": 2, "心梗": 6})

    def test_parse_csv_rejects_duplicate_headers(self) -> None:
        content = "不良事件名称(AETERM),不良事件名称(AETERM)\n头痛,头晕\n".encode("utf-8")
        with self.assertRaises(ValueError) as raised:
            coding.parse(content, "ae.csv")
        self.assertEqual(str(raised.exception), "存在重复表头，无法可靠定位来源列：不良事件名称(AETERM)")

    def test_parse_csv_empty_content_yields_empty_listing(self) -> None:
        parsed = coding.parse(b"", "x.csv")
        self.assertEqual(parsed["unique_terms"], [])
        self.assertEqual(parsed["stats"], {"sheet_count": 0, "data_rows": 0, "target_count": 0,
                                           "unique_term_count": 0, "occurrence_count": 0})

    def test_parse_csv_handles_short_and_long_rows(self) -> None:
        content = "项目编号,受试者编号,不良事件名称(AETERM)\nP1\nP2,002,头痛,额外列\n".encode("utf-8")
        parsed = coding.parse(content, "ae.csv")
        self.assertEqual(parsed["stats"]["data_rows"], 2)
        self.assertEqual(parsed["stats"]["occurrence_count"], 1)
        occurrence = parsed["unique_terms"][0]["occurrences"][0]
        self.assertEqual(occurrence["项目编号"], "P2")
        self.assertNotIn("额外列", occurrence)

    def test_parse_csv_carries_row_number_meta_column(self) -> None:
        content = "项目编号,行号,不良事件名称(AETERM)\nP1,R1,头痛\n".encode("utf-8")
        parsed = coding.parse(content, "ae.csv")
        occurrence = parsed["unique_terms"][0]["occurrences"][0]
        self.assertEqual(occurrence["行号"], "R1")
        self.assertEqual(occurrence["excel_row"], 2)

    def test_parse_csv_falls_back_to_sheet_labels_from_filename(self) -> None:
        content = "不良事件名称\n头痛\n".encode("utf-8")
        parsed = coding.parse(content, "ae.csv")  # stem "ae" matches the AE labels
        self.assertEqual(parsed["stats"]["target_count"], 1)
        self.assertEqual(parsed["unique_terms"][0]["coding_type"], "AE")
        other = coding.parse(content, "data.csv")  # stem "data" matches nothing
        self.assertEqual(other["stats"]["target_count"], 0)
        self.assertEqual(other["unique_terms"], [])

    def test_parse_csv_treats_first_row_as_header_without_detection(self) -> None:
        content = "导出报告\n项目编号,不良事件名称(AETERM)\nP1,头痛\n".encode("utf-8")
        parsed = coding.parse(content, "ae.csv")
        self.assertEqual(parsed["sheets"][0]["headers"], ["导出报告"])
        self.assertEqual(parsed["unique_terms"], [])
        self.assertEqual(parsed["stats"]["data_rows"], 2)

    def test_parse_csv_strips_header_and_term_whitespace(self) -> None:
        content = " 不良事件名称(AETERM) ,严重程度\n  头痛 ,轻度\n".encode("utf-8")
        parsed = coding.parse(content, "ae.csv")
        self.assertEqual(parsed["sheets"][0]["headers"], ["不良事件名称(AETERM)", "严重程度"])
        self.assertEqual(parsed["unique_terms"][0]["term"], "头痛")


# ---- XLSX import ------------------------------------------------------------------------------------


class XlsxImportTests(unittest.TestCase):
    def test_parse_xlsx_reads_inline_strings_and_skips_empty_cells(self) -> None:
        rows = [
            ["项目编号", "受试者编号", "不良事件名称(AETERM)", "严重程度(AESEV)"],
            ["P1", "001", "头痛", "轻度"],
            ["P2", "002", "  心梗  ", None],
            ["P3", "003", "empty", "中度"],  # a present but valueless cell
        ]
        parsed = coding.parse(make_xlsx(rows), "listing.xlsx")
        self.assertEqual(parsed["sheets"][0], {"sheet": "Data", "headers": ["项目编号", "受试者编号", "不良事件名称(AETERM)", "严重程度(AESEV)"],
                                               "row_count": 3,
                                               "coding_columns": [{"column": "不良事件名称(AETERM)", "coding_type": "AE"}]})
        self.assertEqual(parsed["stats"], {"sheet_count": 1, "data_rows": 3, "target_count": 1,
                                           "unique_term_count": 2, "occurrence_count": 2})
        self.assertEqual(parsed["coding_targets"][0]["non_empty_count"], 2)
        terms = {item["term"]: item for item in parsed["unique_terms"]}
        self.assertEqual(set(terms), {"头痛", "心梗"})  # terms are stripped
        self.assertEqual(terms["头痛"]["occurrences"][0],
                         {"sheet": "Data", "column": "不良事件名称(AETERM)", "excel_row": 2,
                          "项目编号": "P1", "受试者编号": "001"})

    def test_parse_xlsx_reads_shared_strings(self) -> None:
        rows = [["项目编号", "不良事件名称(AETERM)"], ["P1", "头痛"], ["P2", "心梗"]]
        parsed = coding.parse(make_xlsx(rows, shared=True), "listing.xlsx")
        self.assertEqual([item["term"] for item in parsed["unique_terms"]], ["头痛", "心梗"])

    def test_parse_xlsx_converts_number_bool_and_date_cells_to_text(self) -> None:
        rows = [["不良事件名称(AETERM)"], [90000305], [3.14], [True], [("d", "2024-05-01")], [45292]]
        parsed = coding.parse(make_xlsx(rows), "listing.xlsx")
        # The parser has no date styles: a styled date arrives as its ISO text, a serial number as an int.
        self.assertEqual({item["term"] for item in parsed["unique_terms"]},
                         {"90000305", "3.14", "True", "2024-05-01", "45292"})

    def test_parse_xlsx_joins_rich_text_runs(self) -> None:
        rows = [["不良事件名称(AETERM)"], [("rich", ["头", "痛"])]]
        parsed = coding.parse(make_xlsx(rows), "listing.xlsx")
        self.assertEqual(parsed["unique_terms"][0]["term"], "头痛")

    def test_parse_xlsx_reads_header_below_first_row_when_absent(self) -> None:
        parsed = coding.parse(make_xlsx([["不良事件名称(AETERM)"], ["头痛"]], header_row=2), "a.xlsx")
        self.assertEqual(parsed["unique_terms"][0]["term"], "头痛")
        self.assertEqual(parsed["unique_terms"][0]["occurrences"][0]["excel_row"], 3)
        self.assertEqual(parsed["stats"]["data_rows"], 1)

    # Suspected bug in coding._xlsx (backend/meddra_browser/coding.py line 245): when a sheet's
    # first <row> element has no cells, `max(first[1])` runs on an empty mapping and the caller
    # sees "max() iterable argument is empty" instead of the readable workbook error that every
    # other malformed input gets. Asserting the readable message the module uses everywhere else.
    def test_parse_xlsx_skips_blank_rows_above_the_header(self) -> None:
        rows_xml = f'<row r="1"/><row r="2">{_inline("A2", "不良事件名称(AETERM)")}</row><row r="3">{_inline("A3", "头痛")}</row>'
        archive = _zip({"xl/workbook.xml": _workbook_xml(), "xl/_rels/workbook.xml.rels": _rels_xml(),
                        "xl/worksheets/sheet1.xml": _sheet_xml(rows_xml)})
        parsed = coding.parse(archive, "a.xlsx")
        self.assertEqual(parsed["coding_targets"][0]["column"], "不良事件名称(AETERM)")
        self.assertEqual(parsed["unique_terms"][0]["occurrences"][0]["excel_row"], 3)

    def test_parse_xlsx_numbers_unreferenced_rows_from_position(self) -> None:
        rows_xml = f'<row>{_inline("A1", "不良事件名称(AETERM)")}</row><row>{_inline("A2", "头痛")}</row>'
        archive = _zip({"xl/workbook.xml": _workbook_xml(), "xl/_rels/workbook.xml.rels": _rels_xml(),
                        "xl/worksheets/sheet1.xml": _sheet_xml(rows_xml)})
        parsed = coding.parse(archive, "a.xlsx")
        self.assertEqual(parsed["unique_terms"][0]["occurrences"][0]["excel_row"], 2)

    def test_parse_xlsx_locates_cells_by_reference_column(self) -> None:
        rows_xml = f'<row r="1">{_inline("B1", "不良事件名称(AETERM)")}</row><row r="2">{_inline("B2", "头痛")}</row>'
        archive = _zip({"xl/workbook.xml": _workbook_xml(), "xl/_rels/workbook.xml.rels": _rels_xml(),
                        "xl/worksheets/sheet1.xml": _sheet_xml(rows_xml)})
        parsed = coding.parse(archive, "a.xlsx")
        self.assertEqual(parsed["coding_targets"][0]["column"], "不良事件名称(AETERM)")
        self.assertEqual(parsed["unique_terms"][0]["occurrences"][0]["excel_row"], 2)

    def test_parse_xlsx_skips_toc_sheet_and_reads_others_in_order(self) -> None:
        sheets = [("TOC", [["目录"]]),
                  ("AE", [["项目编号", "不良事件名称(AETERM)"], ["P1", "头痛"]]),
                  ("MH", [["疾病名称(MHTERM)"], ["心梗"]])]
        parsed = coding.parse(make_workbook(sheets), "m.xlsx")
        self.assertEqual([sheet["sheet"] for sheet in parsed["sheets"]], ["AE", "MH"])
        self.assertEqual([(target["sheet"], target["coding_type"]) for target in parsed["coding_targets"]],
                         [("AE", "AE"), ("MH", "MH")])
        self.assertEqual(parsed["stats"]["sheet_count"], 2)

    def test_parse_xlsx_rejects_more_than_40_sheets(self) -> None:
        archive = make_workbook([(f"S{index:02d}", [["x"]]) for index in range(41)])
        with self.assertRaises(ValueError) as raised:
            coding.parse(archive, "m.xlsx")
        self.assertEqual(str(raised.exception), "工作表过多，最多支持 40 个数据表")

    def test_parse_xlsx_without_relationships_uses_default_sheet_member(self) -> None:
        rows_xml = f'<row r="1">{_inline("A1", "不良事件名称(AETERM)")}</row><row r="2">{_inline("A2", "头痛")}</row>'
        archive = _zip({"xl/workbook.xml": _workbook_xml(), "xl/worksheets/sheet1.xml": _sheet_xml(rows_xml)})
        parsed = coding.parse(archive, "a.xlsx")
        self.assertEqual(parsed["unique_terms"][0]["term"], "头痛")

    def test_parse_xlsx_accepts_absolute_relationship_target(self) -> None:
        rows_xml = f'<row r="1">{_inline("A1", "不良事件名称(AETERM)")}</row><row r="2">{_inline("A2", "头痛")}</row>'
        archive = _zip({"xl/workbook.xml": _workbook_xml(),
                        "xl/_rels/workbook.xml.rels": _rels_xml("/xl/worksheets/sheet1.xml"),
                        "xl/worksheets/sheet1.xml": _sheet_xml(rows_xml)})
        parsed = coding.parse(archive, "a.xlsx")
        self.assertEqual(parsed["unique_terms"][0]["term"], "头痛")

    def test_parse_xlsx_rejects_corrupt_archive(self) -> None:
        for content in (b"not-a-zip-workbook", b"", b"PK\x03\x04truncated"):
            with self.subTest(content=content[:8]):
                with self.assertRaises(ValueError) as raised:
                    coding.parse(content, "broken.xlsx")
                self.assertEqual(str(raised.exception), "不是有效的 Excel 工作簿，请检查文件格式或重新导出")

    def test_parse_xlsx_rejects_missing_workbook_part(self) -> None:
        archive = _zip({"xl/worksheets/sheet1.xml": _sheet_xml("")})
        with self.assertRaises(ValueError) as raised:
            coding.parse(archive, "a.xlsx")
        self.assertEqual(str(raised.exception), "不是有效的 Excel 工作簿，请检查文件格式或重新导出")

    def test_parse_xlsx_rejects_missing_sheet_member(self) -> None:
        archive = _zip({"xl/workbook.xml": _workbook_xml(), "xl/_rels/workbook.xml.rels": _rels_xml()})
        with self.assertRaises(ValueError) as raised:
            coding.parse(archive, "a.xlsx")
        self.assertEqual(str(raised.exception), "不是有效的 Excel 工作簿，请检查文件格式或重新导出")

    def test_parse_xlsx_rejects_doctype_in_workbook(self) -> None:
        workbook = '<?xml version="1.0"?><!DOCTYPE workbook [<!ENTITY a "b">]>' \
                   '<workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"/>'
        with self.assertRaises(ValueError) as raised:
            coding.parse(_zip({"xl/workbook.xml": workbook}), "a.xlsx")
        self.assertEqual(str(raised.exception), "文件包含不安全的 XML 声明，已拒绝解析")

    def test_parse_xlsx_rejects_doctype_in_sheet(self) -> None:
        sheet = '<?xml version="1.0"?><!DOCTYPE worksheet [<!ENTITY a "b">]>' \
                '<worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"/>'
        archive = _zip({"xl/workbook.xml": _workbook_xml(), "xl/_rels/workbook.xml.rels": _rels_xml(),
                        "xl/worksheets/sheet1.xml": sheet})
        with self.assertRaises(ValueError) as raised:
            coding.parse(archive, "a.xlsx")
        self.assertEqual(str(raised.exception), "文件包含不安全的 XML 声明，已拒绝解析")

    def test_parse_xlsx_rejects_duplicate_headers(self) -> None:
        archive = make_xlsx([["不良事件名称(AETERM)", "不良事件名称(AETERM)"], ["头痛", "心梗"]])
        with self.assertRaises(ValueError) as raised:
            coding.parse(archive, "a.xlsx")
        self.assertEqual(str(raised.exception), "存在重复表头，无法可靠定位来源列：不良事件名称(AETERM)")

    def test_parse_xlsx_skips_sheet_with_only_blank_header_cells(self) -> None:
        archive = _zip({"xl/workbook.xml": _workbook_xml(), "xl/_rels/workbook.xml.rels": _rels_xml(),
                        "xl/worksheets/sheet1.xml": _sheet_xml(f'<row r="1">{_inline("A1", "")}</row>')})
        parsed = coding.parse(archive, "a.xlsx")
        self.assertEqual(parsed["stats"], {"sheet_count": 0, "data_rows": 0, "target_count": 0,
                                           "unique_term_count": 0, "occurrence_count": 0})

    def test_parse_xlsx_prefers_csv_sniffing_for_text_content(self) -> None:
        content = "项目编号,不良事件名称(AETERM)\nAE,头痛\n".encode("utf-8")
        parsed = coding.parse(content, "listing.xlsx")  # a comma listing stays a listing however it is named
        self.assertEqual(parsed["sheets"][0]["sheet"], "listing")
        self.assertEqual(parsed["unique_terms"][0]["term"], "头痛")


# ---- import limits ----------------------------------------------------------------------------------


class ImportLimitTests(unittest.TestCase):
    def test_parse_rejects_more_than_20000_unique_terms(self) -> None:
        rows = ["不良事件名称(AETERM)"] + [f"术语{index:06d}" for index in range(20001)]
        with self.assertRaises(ValueError) as raised:
            coding.parse("\n".join(rows).encode("utf-8"), "big.csv")
        self.assertEqual(str(raised.exception), "唯一术语过多，最多支持 20000 个")

    def test_parse_rejects_more_than_100000_occurrences(self) -> None:
        rows = ["不良事件名称(AETERM)"] + ["头痛"] * 100001
        with self.assertRaises(ValueError) as raised:
            coding.parse("\n".join(rows).encode("utf-8"), "big.csv")
        self.assertEqual(str(raised.exception),
                         "编码出现次数超过上限 100000，已拒绝导入以避免静默丢行；请拆分 Listing 后重试")

    def test_parse_rejects_more_than_200000_rows_per_sheet(self) -> None:
        content = "项目编号,不良事件名称(AETERM)\n" + "".join(f"P{index},\n" for index in range(200001))
        with self.assertRaises(ValueError) as raised:
            coding.parse(content.encode("utf-8"), "big.csv")
        self.assertEqual(str(raised.exception), "工作表 big 行数超过上限 200000")

    def test_parse_sends_unrecognizable_content_to_the_workbook_reader(self) -> None:
        for content in (b"plain text", b"a\x00b,c"):  # no comma, or a NUL byte: not a text listing
            with self.subTest(content=content[:8]):
                with self.assertRaises(ValueError) as raised:
                    coding.parse(content, "x.dat")
                self.assertEqual(str(raised.exception), "不是有效的 Excel 工作簿，请检查文件格式或重新导出")


# ---- suggestions ------------------------------------------------------------------------------------


class SuggestTests(unittest.TestCase):
    def test_suggest_exact_verbatim_keeps_same_code_pt_and_llt(self) -> None:
        result = engine().suggest("Headache", LANGS, 5)
        self.assertEqual(result["status"], "suggested")
        self.assertEqual([candidate["code"] for candidate in result["candidates"]], ["90000305", "90000305"])
        self.assertEqual([candidate["level"] for candidate in result["candidates"]], ["LLT", "PT"])
        self.assertEqual(result["candidates"][0]["score"], 100.0)
        self.assertEqual(result["candidates"][0]["reason"], "LLT 完全匹配（大小写精确）")
        self.assertEqual(result["candidates"][1]["score"], 99.0)
        best = result["best"]
        self.assertEqual(best["code"], "90000305")
        self.assertEqual(best["pt"], {"level": "PT", "level_label": "首选语", "code": "90000305",
                                      "en_name": "Headache", "zh_name": "头痛", "is_current": "Y",
                                      "match_type": "parent", "score": 100.0, "reason": "LLT 对应 PT",
                                      "parent_code": "", "pt": None})
        self.assertEqual(result["pt"]["code"], "90000305")  # the PT payload is promoted as the PT of the result

    def test_suggest_strips_and_matches_case_insensitively(self) -> None:
        result = engine().suggest("  HEADACHE  ", LANGS, 5)
        self.assertEqual(result["query"], "HEADACHE")
        self.assertEqual(result["best"]["code"], "90000305")
        self.assertEqual(result["best"]["score"], 100.0)
        self.assertEqual(result["best"]["reason"], "LLT 完全匹配")  # not the literal-case wording

    def test_suggest_chinese_verbatim_and_clinical_alias(self) -> None:
        result = engine().suggest("心梗", LANGS, 5)
        self.assertEqual(result["best"]["code"], "90000413")
        self.assertEqual(result["best"]["pt"]["code"], "90000309")
        alias = [candidate for candidate in result["candidates"] if candidate["code"] == "90000309"]
        self.assertEqual([candidate["level"] for candidate in alias], ["LLT", "PT"])
        self.assertEqual(alias[0]["match_type"], "alias")
        self.assertEqual(alias[0]["score"], 88.0)
        self.assertEqual(alias[0]["reason"], "临床口语映射「心梗」→「心肌梗死」")

    def test_suggest_word_order_variant_via_lexical(self) -> None:
        result = engine().suggest("pounding heart", LANGS, 5)
        self.assertEqual(result["best"]["code"], "90000407")
        self.assertEqual(result["best"]["match_type"], "lexical")
        self.assertEqual(result["best"]["score"], 94.0)
        self.assertEqual(result["best"]["reason"], "词元集合一致（词序变体）")
        self.assertEqual(result["best"]["pt"]["code"], "90000310")

    def test_suggest_fuzzy_candidates_for_misspelling(self) -> None:
        result = engine().suggest("heaadche", LANGS, 5)
        self.assertEqual(result["best"]["match_type"], "fuzzy")
        self.assertEqual(result["best"]["code"], "90000305")  # the transposed spelling of Headache
        self.assertEqual(result["best"]["score"], 91.0)
        self.assertEqual(result["best"]["reason"], "拼写或近似文本候选")

    def test_suggest_without_hit_reports_no_match(self) -> None:
        result = engine().suggest("zzzzqq", LANGS, 5)
        self.assertEqual(result["status"], "no_match")
        self.assertEqual(result["candidates"], [])
        self.assertIsNone(result["best"])
        self.assertIsNone(result["pt"])

    # Suspected bug in engine.build (backend/meddra_browser/engine.py line 477): the index column is
    # built as `bytes(row[3] or 1 ...)`, so the stored 0 of a non-current LLT becomes 1 again and
    # fixture LLT 90000409 "Old headache" (currency N) is reported as current. Asserting the
    # non-current contract the suggest code itself implements (score 96, review note in reason).
    def test_suggest_marks_non_current_llt_for_review(self) -> None:
        result = engine().suggest("Old headache", LANGS, 5)
        best = result["best"]
        self.assertEqual(best["code"], "90000409")
        self.assertEqual(best["is_current"], "N")
        self.assertEqual(best["score"], 96.0)
        self.assertEqual(best["reason"], "LLT 完全匹配（大小写精确；非当前术语，建议复核）")

    def test_suggest_respects_limit(self) -> None:
        result = engine().suggest("failure heart", LANGS, 5)
        self.assertEqual([candidate["code"] for candidate in result["candidates"]],
                         ["90000401", "90000306", "90000402", "90000306"])
        self.assertEqual([candidate["level"] for candidate in result["candidates"]],
                         ["LLT", "LLT", "LLT", "PT"])  # the PT and the LLT sharing a code are both kept
        single = engine().suggest("failure heart", LANGS, 1)
        self.assertEqual(len(single["candidates"]), 1)
        self.assertEqual(single["candidates"][0]["code"], "90000401")

    def test_suggest_batch_deduplicates_strips_and_clamps_limit(self) -> None:
        batch = engine().suggest_batch(["Headache", "headache", "   ", ""], mode="both", limit=5)
        self.assertEqual(list(batch), ["Headache", "headache"])
        for query, result in batch.items():
            self.assertEqual(result["query"], query)
            self.assertEqual(set(result), {"query", "best", "pt", "candidates", "status"})
        wide = engine().suggest_batch(["headache"], limit=99)["headache"]["candidates"]
        narrow = engine().suggest_batch(["headache"], limit=0)["headache"]["candidates"]
        self.assertLessEqual(len(wide), 20)
        self.assertEqual(len(narrow), 1)


# ---- validation -------------------------------------------------------------------------------------


class ValidatePairTests(unittest.TestCase):
    def setUp(self) -> None:
        self.lookup = FakeIndex().term_by_code

    def test_validate_pair_requires_both_codes(self) -> None:
        for decision in ({}, {"pt_code": "90000306"}, {"llt_code": "90000401"}):
            with self.subTest(decision=decision):
                checked = coding.validate_pair(decision, self.lookup)
                self.assertEqual(checked, {"ok": False, "reason": "正式编码必须包含当前 LLT 和对应父级 PT"})

    def test_validate_pair_rejects_unknown_llt(self) -> None:
        checked = coding.validate_pair({"pt_code": "90000306", "llt_code": "99999999"}, self.lookup)
        self.assertEqual(checked, {"ok": False, "reason": "LLT 99999999 不在当前词典索引中"})

    def test_validate_pair_rejects_non_current_llt(self) -> None:
        checked = coding.validate_pair({"pt_code": "90000305", "llt_code": "90000409"}, self.lookup)
        self.assertEqual(checked, {"ok": False, "reason": "LLT 90000409 为非当前术语"})

    def test_validate_pair_rejects_parent_mismatch(self) -> None:
        checked = coding.validate_pair({"pt_code": "90000306", "llt_code": "90000410"}, self.lookup)
        self.assertEqual(checked, {"ok": False, "reason": "LLT 90000410 的父级 PT 应为 90000305"})
        # an LLT-only code is not a PT: using it as both levels fails on the parent link
        checked = coding.validate_pair({"pt_code": "90000401", "llt_code": "90000401"}, self.lookup)
        self.assertEqual(checked, {"ok": False, "reason": "LLT 90000401 的父级 PT 应为 90000306"})

    def test_validate_pair_rejects_unknown_pt(self) -> None:
        checked = coding.validate_pair({"pt_code": "90000498", "llt_code": "90000499"}, self.lookup)
        self.assertEqual(checked, {"ok": False, "reason": "PT 90000498 不在当前词典索引中"})

    def test_validate_pair_returns_canonical_codes(self) -> None:
        decision = {"pt_code": "90000306", "pt_zh": "不可信", "pt_en": "untrusted",
                    "llt_code": "90000401", "llt_zh": "不可信", "llt_en": "untrusted"}
        checked = coding.validate_pair(decision, self.lookup)
        self.assertEqual(checked, {"ok": True,
                                   "codes": {"pt_code": "90000306", "pt_zh": "心脏衰竭", "pt_en": "Heart failure",
                                             "llt_code": "90000401", "llt_zh": "心脏衰竭", "llt_en": "Failure heart"}})

    def test_validate_pair_accepts_llt_sharing_pt_code(self) -> None:
        checked = coding.validate_pair({"pt_code": "90000306", "llt_code": "90000306"}, engine().term_by_code)
        self.assertEqual(checked["ok"], True)
        self.assertEqual(checked["codes"]["llt_en"], "Heart failure")  # the LLT that carries its PT's code
        self.assertEqual(checked["codes"]["llt_zh"], "心脏衰竭")

    def test_validate_pair_with_real_engine_resolves_llt_parent_pair(self) -> None:
        checked = coding.validate_pair({"pt_code": "90000306", "llt_code": "90000401"}, engine().term_by_code)
        self.assertEqual(checked["ok"], True)
        self.assertEqual(checked["codes"], {"pt_code": "90000306", "pt_zh": "心脏衰竭", "pt_en": "Heart failure",
                                            "llt_code": "90000401", "llt_zh": "心脏衰竭", "llt_en": "Failure heart"})

    def test_codes_of_reads_flat_and_nested_forms(self) -> None:
        flat = coding.codes_of({"pt_code": "90000306", "pt_zh": "心脏衰竭", "pt_en": "Heart failure",
                                "llt_code": "90000401", "llt_zh": "心脏衰竭", "llt_en": "Failure heart"})
        nested = coding.codes_of({"pt": {"code": "90000306", "zh_name": "心脏衰竭", "en_name": "Heart failure"},
                                  "llt": {"code": "90000401", "zh_name": "心脏衰竭", "en_name": "Failure heart"}})
        self.assertEqual(flat, nested)
        self.assertEqual(flat["pt_code"], "90000306")
        self.assertEqual(flat["llt_en"], "Failure heart")

    def test_codes_of_fills_parent_from_llt_fields(self) -> None:
        codes = coding.codes_of({"llt_code": "90000401", "pt_from_llt_code": "90000306",
                                 "pt_from_llt_zh": "心脏衰竭", "pt_from_llt_en": "Heart failure"})
        self.assertEqual(codes, {"pt_code": "90000306", "pt_zh": "心脏衰竭", "pt_en": "Heart failure",
                                 "llt_code": "90000401", "llt_zh": "", "llt_en": ""})

    def test_codes_of_defaults_to_empty_strings(self) -> None:
        blank = dict.fromkeys(coding.CODE_KEYS, "")
        self.assertEqual(coding.codes_of(None), blank)
        self.assertEqual(coding.codes_of({}), blank)


# ---- export bundle ----------------------------------------------------------------------------------


class ExportBundleTests(unittest.TestCase):
    def test_export_bundle_splits_confirmed_from_exceptions(self) -> None:
        terms = [
            {"term": "头痛", "coding_type": "AE", "count": 2,
             "occurrences": [{"sheet": "ae", "column": "不良事件名称(AETERM)", "excel_row": 2, "受试者编号": "001"},
                             {"sheet": "ae", "column": "不良事件名称(AETERM)", "excel_row": 5, "受试者编号": "002"}]},
            {"term": "皮疹", "coding_type": "AE", "count": 1, "occurrences": [{"sheet": "ae", "column": "c", "excel_row": 3}]},
            {"term": "发热", "coding_type": "AE", "count": 1, "occurrences": [{"sheet": "ae", "column": "c", "excel_row": 4}]},
        ]
        decisions = {
            "AE|头痛": {"status": "accepted", "pt_code": "90000305", "llt_code": "90000305",
                        "note": "ok", "match_type": "exact", "score": 100},
            "AE|皮疹": {"status": "rejected", "llt_code": "90000305"},  # suggested codes must not leak
            "AE|发热": {"pt_code": "90000314", "llt_code": "90000314"},  # no status: still pending
        }
        bundle = coding.export_bundle(terms, decisions)
        self.assertEqual(bundle["stats"], {"unique_term_count": 3, "coded_row_count": 2, "exception_row_count": 2,
                                           "confirmed_term_count": 1, "exception_term_count": 2})
        self.assertEqual([row["受试者编号"] for row in bundle["coded_rows"]], ["001", "002"])
        first = bundle["coded_rows"][0]
        self.assertEqual((first["术语类型"], first["原文术语"], first["编码状态"]), ("AE", "头痛", "accepted"))
        self.assertEqual((first["PT代码"], first["LLT代码"]), ("90000305", "90000305"))
        self.assertEqual((first["备注"], first["匹配方式"], first["匹配分"], first["来源行"]), ("ok", "exact", 100, 2))
        rejected = bundle["exception_rows"][0]
        self.assertEqual((rejected["原文术语"], rejected["编码状态"]), ("皮疹", "rejected"))
        self.assertEqual(rejected["审阅异常原因"], "已拒绝，不得写入正式编码结果")
        self.assertEqual(rejected["LLT代码"], "")
        pending = bundle["exception_rows"][1]
        self.assertEqual((pending["原文术语"], pending["编码状态"]), ("发热", "pending"))
        self.assertEqual(pending["审阅异常原因"], "尚未人工确认")
        self.assertEqual(pending["PT代码"], "")

    def test_export_bundle_normalizes_and_accepts_every_confirmed_status(self) -> None:
        term = [{"term": "头痛", "coding_type": "AE", "count": 1, "occurrences": [{}]}]
        for status in sorted(coding.CONFIRMED):
            with self.subTest(status=status):
                bundle = coding.export_bundle(term, {"AE|头痛": {"status": status.upper() + " ",
                                                                "pt_code": "90000305", "llt_code": "90000305"}})
                self.assertEqual(len(bundle["coded_rows"]), 1)
                self.assertEqual(bundle["coded_rows"][0]["编码状态"], status.lower())
                self.assertEqual(bundle["exception_rows"], [])

    def test_export_bundle_reports_confirmed_without_codes(self) -> None:
        term = [{"term": "头痛", "coding_type": "AE", "count": 1, "occurrences": [{}]}]
        bundle = coding.export_bundle(term, {"AE|头痛": {"status": "confirmed"}})
        self.assertEqual(bundle["coded_rows"], [])
        self.assertEqual(bundle["exception_rows"][0]["审阅异常原因"], "已确认但缺少 PT/LLT 代码")

    def test_export_bundle_reports_unknown_status(self) -> None:
        term = [{"term": "头痛", "coding_type": "AE", "count": 1, "occurrences": [{}]}]
        bundle = coding.export_bundle(term, {"AE|头痛": {"status": "maybe"}})
        self.assertEqual(bundle["exception_rows"][0]["编码状态"], "maybe")
        self.assertEqual(bundle["exception_rows"][0]["审阅异常原因"], "状态 maybe 不可导出为正式编码")

    def test_export_bundle_rejects_count_occurrence_mismatch(self) -> None:
        term = [{"term": "头痛", "coding_type": "AE", "count": 3, "occurrences": [{}]}]
        with self.assertRaises(ValueError) as raised:
            coding.export_bundle(term, {"AE|头痛": {"status": "accepted", "pt_code": "90000305", "llt_code": "90000305"}})
        self.assertEqual(str(raised.exception), "术语「头痛」出现次数 count=3 与 occurrences=1 不一致，拒绝部分导出")

    def test_export_bundle_writes_one_row_for_term_without_occurrences(self) -> None:
        bundle = coding.export_bundle([{"term": "头痛", "coding_type": "AE"}], {})
        self.assertEqual(len(bundle["exception_rows"]), 1)
        self.assertNotIn("来源Sheet", bundle["exception_rows"][0])
        self.assertEqual(bundle["stats"], {"unique_term_count": 1, "coded_row_count": 0, "exception_row_count": 1,
                                           "confirmed_term_count": 0, "exception_term_count": 1})

    def test_export_bundle_ignores_decisions_for_other_keys(self) -> None:
        term = [{"term": "头痛", "coding_type": "MH", "count": 1, "occurrences": [{}]}]
        bundle = coding.export_bundle(term, {"AE|头痛": {"status": "accepted", "pt_code": "90000305", "llt_code": "90000305"}})
        self.assertEqual(bundle["coded_rows"], [])
        self.assertEqual(bundle["exception_rows"][0]["编码状态"], "pending")

    def test_export_bundle_includes_version_and_signature_when_given(self) -> None:
        term = [{"term": "头痛", "coding_type": "AE", "count": 1, "occurrences": [{}]}]
        decision = {"AE|头痛": {"status": "accepted", "pt_code": "90000305", "llt_code": "90000305"}}
        stamped = coding.export_bundle(term, decision, version="9.9", signature="sig")["coded_rows"][0]
        self.assertEqual(stamped["词典版本"], "9.9")
        self.assertEqual(stamped["索引签名"], "sig")
        plain = coding.export_bundle(term, decision)["coded_rows"][0]
        self.assertNotIn("词典版本", plain)
        self.assertNotIn("索引签名", plain)

    def test_export_bundle_with_lookup_rejects_unverifiable_decision(self) -> None:
        term = [{"term": "头痛", "coding_type": "AE", "count": 1, "occurrences": [{}]}]
        decision = {"AE|头痛": {"status": "accepted", "pt_code": "90000305", "llt_code": "90000409"}}
        with self.assertRaises(ValueError) as raised:
            coding.export_bundle(term, decision, lookup=FakeIndex().term_by_code)
        self.assertEqual(str(raised.exception), "术语「头痛」校验失败：LLT 90000409 为非当前术语")

    def test_export_bundle_with_lookup_writes_canonical_codes(self) -> None:
        term = [{"term": "心衰", "coding_type": "AE", "count": 1, "occurrences": [{}]}]
        decision = {"AE|心衰": {"status": "manual", "pt_code": "90000306", "llt_code": "90000401", "pt_zh": "不可信"}}
        bundle = coding.export_bundle(term, decision, version="9.9", signature="sig", lookup=FakeIndex().term_by_code)
        row = bundle["coded_rows"][0]
        self.assertEqual(row["PT中文"], "心脏衰竭")  # from the index, not from the decision
        self.assertEqual(row["LLT英文"], "Failure heart")
        self.assertEqual((row["PT代码"], row["LLT代码"]), ("90000306", "90000401"))

    def test_export_bundle_keeps_row_number_meta_column(self) -> None:
        term = [{"term": "头痛", "coding_type": "AE", "count": 1,
                 "occurrences": [{"行号": "R1", "sheet": "ae", "column": "c", "excel_row": 2}]}]
        decision = {"AE|头痛": {"status": "accepted", "pt_code": "90000305", "llt_code": "90000305"}}
        row = coding.export_bundle(term, decision)["coded_rows"][0]
        self.assertEqual(row["行号"], "R1")


# ---- CSV serialization --------------------------------------------------------------------------------


class CsvExportTests(unittest.TestCase):
    def test_to_csv_empty_rows_returns_empty_string(self) -> None:
        self.assertEqual(coding.to_csv([]), "")

    def test_to_csv_orders_coding_columns_first_then_listing_metadata(self) -> None:
        row = {"术语类型": "AE", "原文术语": "头痛", "编码状态": "accepted", "词典版本": "9.9", "索引签名": "sig",
               "PT代码": "90000305", "PT中文": "头痛", "PT英文": "Headache", "LLT代码": "90000305",
               "LLT中文": "头痛", "LLT英文": "Headache", "匹配方式": "exact", "匹配分": 100, "备注": "",
               "受试者编号": "001", "行号": "R1", "来源Sheet": "ae", "来源列": "不良事件名称(AETERM)", "来源行": 2}
        self.assertEqual(coding.to_csv([row]).splitlines()[0],
                         "术语类型,原文术语,编码状态,词典版本,索引签名,PT代码,PT中文,PT英文,LLT代码,LLT中文,LLT英文,"
                         "匹配方式,匹配分,备注,受试者编号,行号,来源Sheet,来源列,来源行")

    def test_to_csv_drops_code_columns_for_exception_export(self) -> None:
        row = {"术语类型": "AE", "原文术语": "头痛", "编码状态": "pending", "词典版本": "9.9", "索引签名": "sig",
               "PT代码": "1", "PT中文": "头", "PT英文": "H", "LLT代码": "1", "LLT中文": "头", "LLT英文": "H",
               "匹配方式": "exact", "匹配分": 100, "备注": "n", "来源Sheet": "ae", "来源列": "c", "来源行": 2}
        self.assertEqual(coding.to_csv([row], coding=False).splitlines()[0],
                         "术语类型,原文术语,编码状态,词典版本,索引签名,备注,来源Sheet,来源列,来源行")

    def test_to_csv_quotes_commas_quotes_and_newlines(self) -> None:
        self.assertEqual(coding.to_csv([{"原文术语": 'a,b "q" z', "编码状态": "accepted"}]),
                         '原文术语,编码状态\r\n"a,b ""q"" z",accepted\r\n')
        self.assertEqual(coding.to_csv([{"原文术语": "l1\nl2", "编码状态": "accepted"}]),
                         '原文术语,编码状态\r\n"l1\nl2",accepted\r\n')

    def test_to_csv_neutralizes_formula_prefixes(self) -> None:
        text = coding.to_csv([{"原文术语": "=1+2", "编码状态": "accepted", "备注": "+86"}])
        self.assertEqual(text, '原文术语,编码状态,备注\r\n\'=1+2,accepted,\'+86\r\n')

    def test_to_csv_adds_no_bom(self) -> None:
        # the service layer adds the byte-order mark; to_csv itself must not
        self.assertEqual(coding.to_csv([{"原文术语": "头痛", "编码状态": "accepted"}]),
                         "原文术语,编码状态\r\n头痛,accepted\r\n")

    def test_to_csv_merges_columns_across_rows(self) -> None:
        rows = [{"原文术语": "头痛", "编码状态": "accepted", "受试者编号": "001"},
                {"原文术语": "心梗", "编码状态": "pending", "备注": "查一下"}]
        text = coding.to_csv(rows)
        self.assertEqual(text.splitlines()[0], "原文术语,编码状态,备注,受试者编号")  # 备注 belongs to COLUMNS
        self.assertEqual(text.splitlines()[1], "头痛,accepted,,001")
        self.assertEqual(text.splitlines()[2], "心梗,pending,查一下,")

    def test_safe_cell_prefixes_spreadsheet_formulas(self) -> None:
        cases = (("=1", "'=1"), ("+1", "'+1"), ("-1", "'-1"), ("@x", "'@x"), ("\tz", "'\tz"),
                 ("5", "5"), (None, ""), ("", ""), ("'already", "'already"), ("=cmd|'/c calc'!A0", "'=cmd|'/c calc'!A0"))
        for value, expected in cases:
            with self.subTest(value=value):
                self.assertEqual(coding.safe_cell(value), expected)


# ---- Content-Disposition -----------------------------------------------------------------------------


class AttachmentTests(unittest.TestCase):
    def test_attachment_keeps_ascii_name(self) -> None:
        self.assertEqual(coding.attachment("report.csv"),
                         'attachment; filename="report.csv"; filename*=UTF-8\'\'report.csv')

    def test_attachment_pairs_default_fallback_with_utf8_name(self) -> None:
        self.assertEqual(coding.attachment("导出列表.csv"),
                         "attachment; filename=\"meddra_export.csv\"; filename*=UTF-8''%E5%AF%BC%E5%87%BA%E5%88%97%E8%A1%A8.csv")

    def test_attachment_strips_path_components(self) -> None:
        self.assertIn('filename="evil.csv"', coding.attachment("../../evil.csv"))

    def test_attachment_strips_quotes_and_line_breaks(self) -> None:
        self.assertIn('filename="ab.csv"', coding.attachment('a"b.csv'))
        header = coding.attachment("bad\r\nname.csv")
        self.assertIn('filename="badname.csv"', header)
        self.assertNotIn("\r", header)
        self.assertNotIn("\n", header)

    def test_attachment_empty_name_falls_back_to_default(self) -> None:
        self.assertEqual(coding.attachment(""),
                         "attachment; filename=\"meddra_export.csv\"; filename*=UTF-8''meddra_export.csv")

    def test_attachment_truncates_long_stems_to_120_chars(self) -> None:
        header = coding.attachment("x" * 130 + ".csv")
        self.assertIn('filename="' + "x" * 120 + '.csv"', header)
        self.assertNotIn("x" * 121, header)

    def test_attachment_appends_csv_extension_to_other_types(self) -> None:
        self.assertEqual(coding.attachment("listing.xlsx"),
                         "attachment; filename=\"listing.xlsx.csv\"; filename*=UTF-8''listing.xlsx.csv")

    def test_attachment_uses_derived_fallback_when_ascii_survives(self) -> None:
        # "导出.xlsx.csv" cleans to "_.xlsx.csv" -> stripped to "xlsx.csv", which is a usable ASCII name
        self.assertEqual(coding.attachment("导出.xlsx", "exceptions.csv"),
                         "attachment; filename=\"xlsx.csv\"; filename*=UTF-8''%E5%AF%BC%E5%87%BA.xlsx.csv")

    def test_attachment_preserves_spaces_in_utf8_and_underscores_in_fallback(self) -> None:
        header = coding.attachment("  spaced name.csv  ")
        self.assertIn('filename="spaced_name.csv"', header)
        self.assertIn("filename*=UTF-8''spaced%20name.csv", header)


# ---- end to end --------------------------------------------------------------------------------------


class CodingWorkflowTests(unittest.TestCase):
    def test_import_suggest_validate_export_workflow(self) -> None:
        content = ("项目编号,受试者编号,不良事件名称(AETERM)\n"
                   "P1,001,头痛\nP1,002,心梗\nP1,003,完全没见过的词\n").encode("utf-8")
        parsed = coding.parse(content, "ae.csv")
        suggestions = engine().suggest_batch([item["term"] for item in parsed["unique_terms"]], mode="both", limit=5)
        decisions = {}
        for item in parsed["unique_terms"]:
            suggestion = suggestions.get(item["term"])
            if suggestion and suggestion["status"] == "suggested":
                decisions[f"{item['coding_type']}|{item['term']}"] = {
                    "status": "accepted", "pt_code": suggestion["pt"]["code"], "llt_code": suggestion["best"]["code"]}
        self.assertEqual(set(decisions), {"AE|头痛", "AE|心梗"})
        for key, decision in decisions.items():
            self.assertEqual(coding.validate_pair(decision, engine().term_by_code)["ok"], True)
        bundle = coding.export_bundle(parsed["unique_terms"], decisions, version="9.9", signature="sig",
                                      lookup=engine().term_by_code)
        self.assertEqual(bundle["stats"]["coded_row_count"], 2)
        self.assertEqual(bundle["stats"]["exception_row_count"], 1)
        rows = {row["原文术语"]: row for row in bundle["coded_rows"]}
        self.assertEqual((rows["心梗"]["PT代码"], rows["心梗"]["LLT代码"]), ("90000309", "90000413"))
        self.assertEqual((rows["心梗"]["PT中文"], rows["心梗"]["LLT中文"]), ("心肌梗死", "心梗"))
        self.assertEqual((rows["头痛"]["PT代码"], rows["头痛"]["LLT代码"]), ("90000305", "90000305"))
        self.assertEqual(bundle["exception_rows"][0]["原文术语"], "完全没见过的词")
        self.assertEqual(bundle["exception_rows"][0]["审阅异常原因"], "尚未人工确认")


if __name__ == "__main__":
    unittest.main()
