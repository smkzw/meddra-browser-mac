"""A tiny MedDRA release in the official ASCII layout, so the engine is tested without licensed data.

Every term has its Chinese name in a parallel folder, and each PT has the LLT that shares its code, as MedDRA does.
"""

from __future__ import annotations

import os
from pathlib import Path
from tempfile import TemporaryDirectory


def terms() -> list[tuple[int, int, str, str, int, str]]:
    """(level rank, code, English, Chinese, parent PT code, currency) with one row per term."""
    rows = [
        (0, 90000001, "Cardiac disorders", "心脏器官疾病", -1, "Y"),
        (0, 90000002, "Infections - infestations", "感染及侵染类疾病", -1, "Y"),
        (0, 90000003, "Musculoskeletal disorders", "各种肌肉骨骼疾病", -1, "Y"),
        (0, 90000004, "Nervous system disorders", "各类神经系统疾病", -1, "Y"),
        (1, 90000101, "Cardiac arrhythmias", "心律失常类", -1, "Y"),
        (1, 90000102, "Bacterial infectious disorders", "细菌感染类疾病", -1, "Y"),
        (1, 90000103, "Muscle disorders", "肌肉疾病类", -1, "Y"),
        (1, 90000104, "Headache disorders", "头痛类疾病", -1, "Y"),
        (1, 90000105, "Gastrointestinal disorders", "胃肠疾病类", -1, "Y"),
        (2, 90000201, "Ventricular arrhythmias", "室性心律失常", -1, "Y"),
        (2, 90000202, "Staphylococcal infections", "葡萄球菌感染", -1, "Y"),
        (2, 90000203, "Muscle injuries", "肌肉损伤", -1, "Y"),
        (2, 90000204, "Headaches", "头痛", -1, "Y"),
        (2, 90000205, "Gastric disorders", "胃部疾病", -1, "Y"),
        (2, 90000206, "Cardiac failure", "心力衰竭", -1, "Y"),
        (2, 90000207, "Gingival disorders", "牙龈疾病", -1, "Y"),
        (2, 90000208, "Oesophageal disorders", "食管疾病", -1, "Y"),
        (2, 90000209, "Myocardial disorders", "心肌疾病", -1, "Y"),
        (2, 90000210, "Renal failure", "肾功能衰竭类", -1, "Y"),
        (2, 90000211, "Glucose metabolism disorders", "葡萄糖代谢疾病类", -1, "Y"),
        (2, 90000212, "Hepatic disorders", "肝脏疾病", -1, "Y"),
        (3, 90000301, "Torsade de pointes", "尖端扭转型室性心动过速", -1, "Y"),
        (3, 90000302, "Staphylococcal bacteraemia", "葡萄球菌菌血症", -1, "Y"),
        (3, 90000303, "Rhabdomyolysis", "横纹肌溶解", -1, "Y"),
        (3, 90000304, "Nausea", "恶心", -1, "Y"),
        (3, 90000305, "Headache", "头痛", -1, "Y"),
        (3, 90000306, "Heart failure", "心脏衰竭", -1, "Y"),
        (3, 90000307, "Gum haemorrhage", "牙龈出血", -1, "Y"),
        (3, 90000308, "Oesophageal stenosis", "食管狭窄", -1, "Y"),
        (3, 90000309, "Myocardial infarction", "心肌梗死", -1, "Y"),
        (3, 90000310, "Palpitations", "心悸", -1, "Y"),
        (3, 90000311, "Renal failure", "肾衰竭", -1, "Y"),
        (3, 90000312, "Type 2 diabetes mellitus", "2型糖尿病", -1, "Y"),
        (3, 90000313, "Oedema", "水肿", -1, "Y"),
        (3, 90000314, "Fever", "发热", -1, "Y"),
        (3, 90000315, "Hepatitis C", "丙型肝炎", -1, "Y"),
    ]
    for rank, code, en, zh, _parent, _current in [row for row in rows if row[0] == 3]:
        rows.append((4, code, en, zh, code, "Y"))  # the LLT that carries its PT's code
    rows += [
        (4, 90000401, "Failure heart", "心脏衰竭", 90000306, "Y"),
        (4, 90000402, "Cardiac failure", "心力衰竭", 90000306, "Y"),
        (4, 90000403, "Bleeding gums", "牙龈出血", 90000307, "Y"),
        (4, 90000404, "Gum bleeding", "牙衄", 90000307, "Y"),
        (4, 90000405, "Esophageal stricture", "食道狭窄", 90000308, "Y"),
        (4, 90000406, "Infarct myocardial", "心肌梗塞", 90000309, "Y"),
        (4, 90000407, "Heart pounding", "心慌", 90000310, "Y"),
        (4, 90000408, "Kidney injury", "肾损伤", 90000311, "Y"),
        (4, 90000409, "Old headache", "旧头痛", 90000305, "N"),
        (4, 90000410, "Cephalalgia", "头痛", 90000305, "Y"),
        (4, 90000411, "Chronic hepatitis C genotype 4a", "慢性丙型肝炎基因型4a", 90000315, "Y"),
        (4, 90000412, "Acute myocardial infarction type 4a", "4a型急性心肌梗死", 90000309, "Y"),
        (4, 90000413, "MI", "心梗", 90000309, "Y"),
    ]
    rows += [(4, 90000500 + number, f"Headache variant {number:02d}", f"头痛变异{number:02d}", 90000305, "Y") for number in range(1, 26)]
    return rows


# Each hierarchy path: (SOC, HLGT, HLT, PT, whether this is the PT's primary SOC)
PATHS = [
    (90000001, 90000101, 90000201, 90000301, "Y"),
    (90000001, 90000101, 90000206, 90000306, "Y"),
    (90000001, 90000101, 90000206, 90000310, "Y"),
    (90000001, 90000101, 90000209, 90000309, "Y"),
    (90000002, 90000102, 90000202, 90000302, "Y"),
    (90000002, 90000102, 90000202, 90000303, "N"),  # Rhabdomyolysis is also filed under Infections, secondarily
    (90000003, 90000103, 90000203, 90000303, "Y"),
    (90000003, 90000103, 90000207, 90000307, "Y"),
    (90000003, 90000103, 90000208, 90000308, "Y"),
    (90000003, 90000105, 90000205, 90000304, "Y"),
    (90000003, 90000105, 90000210, 90000311, "Y"),
    (90000003, 90000105, 90000212, 90000315, "Y"),
    (90000004, 90000104, 90000204, 90000305, "Y"),
    (90000004, 90000104, 90000206, 90000313, "Y"),  # pt 90000313 Oedema filed under headaches: only the order matters here
    (90000004, 90000105, 90000211, 90000312, "Y"),
    (90000004, 90000105, 90000212, 90000314, "Y"),
]

SMQS = [  # code, English name, Chinese name, level, description, source, note, version, status, algorithm
    (20000001, "Rhabdomyolysis/myopathy (SMQ)", "横纹肌溶解/肌病 (SMQ)", "1", "Muscle breakdown.", "Source A", "Note A", "9.9", "A", "N"),
    (20000002, "Torsade de pointes/QT prolongation (SMQ)", "尖端扭转型室速/QT延长 (SMQ)", "1", "QT prolongation.", "Source B", "Note B", "9.9", "A", "N"),
    (20000003, "Myopathy (sub-SMQ)", "肌病 (子SMQ)", "2", "Muscle disease.", "Source C", "Note C", "9.9", "A", "Y"),
]

SMQ_CONTENT = [  # SMQ, term, level, scope, category, weight, status
    (20000001, 20000003, "0", "0", "", "1", "A"),  # a sub-SMQ, not a term
    (20000001, 90000303, "4", "2", "", "1", "A"),
    (20000001, 90000408, "5", "1", "", "1", "I"),  # withdrawn from the definition; 5 is an LLT, 4 a PT
    (20000002, 90000301, "4", "2", "", "1", "A"),
    (20000002, 90000413, "5", "1", "", "1", "A"),
    (20000003, 90000303, "4", "1", "", "1", "A"),
]

INTL_ORDER = [(1, 90000003), (2, 90000001), (3, 90000004), (4, 90000002)]

SYNONYMS = {
    "english": [("bleeds", "bleed", 106), ("bleeding", "bleed", 108), ("bleed", "bleed", 105), ("haemorrhage", "bleed", 111), ("hemorrhage", "bleed", 110),
                ("cardiac", "heart", 107), ("heart", "heart", 105), ("renal", "kidney", 105), ("kidney", "kidney", 106), ("hepat", "liver", 105), ("liver", "liver", 105)],
    "chinese": [("食管", "食管", 102), ("食道", "食管", 102), ("梗死", "梗死", 102), ("梗塞", "梗死", 102)],
}

ABBREVIATIONS = {90000001: "Card", 90000002: "Infec", 90000003: "Musc", 90000004: "Nerv"}


def _lines(rows: list[list[str]]) -> str:
    return "".join("$".join(str(item) for item in row) + "$\n" for row in rows)


def write_release(root: Path, version: str = "9.9", languages: tuple[str, ...] = ("English", "Chinese")) -> Path:
    """Write the release under ``root`` and return it. Rows are identical in both languages except for names."""
    rows = terms()
    name = {"English": 2, "Chinese": 3}
    for language in languages:
        folder = root / f"MedDRA_{version.replace('.', '_')}_{language}" / "MedAscii"
        folder.mkdir(parents=True)
        slot = name[language]
        for rank, title in enumerate(("soc", "hlgt", "hlt", "pt", "llt")):
            lines = []
            for row in rows:
                if row[0] != rank:
                    continue
                if rank == 0:
                    lines.append([row[1], row[slot], ABBREVIATIONS[row[1]], "", "", "", "", "", "", ""])
                elif rank == 4:
                    lines.append([row[1], row[slot], row[4], "", "", "", "", "", "", row[5], "", ""])
                else:
                    lines.append([row[1], row[slot], "", "", "", "", ""])
            (folder / f"{title}.asc").write_text(_lines(lines), encoding="utf-8")
        named = {row[1]: row for row in rows}
        (folder / "mdhier.asc").write_text(_lines([  # pt, hlt, hlgt, soc, then names from the term up to its SOC
            [pt, hlt, hlgt, soc, named[pt][slot], named[hlt][slot], named[hlgt][slot], named[soc][slot], ABBREVIATIONS[soc], "", "", primary]
            for soc, hlgt, hlt, pt, primary in PATHS]), encoding="utf-8")
        for title, (top, bottom) in (("soc_hlgt", (0, 1)), ("hlgt_hlt", (1, 2)), ("hlt_pt", (2, 3))):
            (folder / f"{title}.asc").write_text(_lines([list(pair) for pair in _links(top, bottom)]), encoding="utf-8")
        (folder / "smq_list.asc").write_text(_lines([[code, row[0 if language == "English" else 1], *row[2:]] for code, *row in SMQS]), encoding="utf-8")
        (folder / "smq_content.asc").write_text(_lines([list(row) for row in SMQ_CONTENT]), encoding="utf-8")
        (folder / "intl_ord.asc").write_text(_lines([list(row) for row in INTL_ORDER]), encoding="utf-8")
    return root


def _links(top: int, bottom: int) -> list[tuple[int, int]]:
    """Parent-to-child links of two neighbouring levels, read from the hierarchy paths."""
    return sorted({(path[top], path[bottom]) for path in PATHS})


def write_synonyms(root: Path) -> Path:
    """The MedDRA Browser synonym lists beside the release."""
    folder = root / "MDB4"
    folder.mkdir(parents=True, exist_ok=True)
    for language, rows in SYNONYMS.items():
        (folder / f"meddra_synonym_{language}.asc").write_text(_lines([list(row) for row in rows]), encoding="utf-8")
    return folder


def make_dictionary(directory: str, synonyms: bool = True, second: bool = False) -> Path:
    """A complete 9.9 release (and optionally a Chinese-only 9.8 one) under a fresh folder."""
    root = Path(directory) / "dictionaries"
    root.mkdir()
    write_release(root)
    if synonyms:
        write_synonyms(root)
    if second:
        write_release(root / "older", "9.8", ("Chinese",))
    return root


class Dictionary:
    """Context manager: a fresh dictionary folder and a private state folder for one test. Every variable it
    touches is restored on exit."""

    VARIABLES = ("MEDDRA_BROWSER_STATE_DIR", "MEDDRA_SOURCE_ROOT", "MEDDRA_BROWSER_OPEN", "MEDDRA_DISTRIBUTION_MODE",
                 "MEDDRA_SYNONYM_ROOT", "MEDDRA_INSTANCE_ID", "MEDDRA_BROWSER_PORT")

    def __init__(self, synonyms: bool = True, sources: bool = True):
        """``sources`` also points ``MEDDRA_SOURCE_ROOT`` at the dictionary, as a configured user folder would."""
        self._tmp = TemporaryDirectory()
        self.synonyms, self.sources = synonyms, sources

    def __enter__(self) -> Path:
        root = make_dictionary(self._tmp.name, self.synonyms)
        self._before = {name: os.environ.get(name) for name in self.VARIABLES}
        os.environ["MEDDRA_BROWSER_STATE_DIR"] = str(Path(self._tmp.name) / "state")
        for name in ("MEDDRA_DISTRIBUTION_MODE", "MEDDRA_SYNONYM_ROOT", "MEDDRA_INSTANCE_ID", "MEDDRA_BROWSER_PORT"):
            os.environ.pop(name, None)
        os.environ["MEDDRA_BROWSER_OPEN"] = "0"
        if self.sources:
            os.environ["MEDDRA_SOURCE_ROOT"] = str(root)
        return root

    def __exit__(self, *_exc) -> None:
        for name, value in self._before.items():
            if value is None:
                os.environ.pop(name, None)
            else:
                os.environ[name] = value
        self._tmp.cleanup()
