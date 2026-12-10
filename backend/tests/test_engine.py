"""Engine unit tests beyond ``search``: pure helpers, advanced search, details, tree, SMQ,
suggest, synonym lists, snapshot round-trip and build robustness. Expected values are derived
from the synthetic release in ``fixture.py`` and the engine source."""

from __future__ import annotations

import json
import os
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

from . import fixture
from meddra_browser import dictionary as dic, engine as eng

ALL_LEVELS = (*dic.LEVELS, "SMQ")
_STATE: dict = {}


def setUpModule() -> None:
    context = fixture.Dictionary()
    root = context.__enter__()
    release = dic.discover_releases(root)[0]
    _STATE.update(context=context, release=release, engine=eng.build(release, dic.synonym_files(release)))


def tearDownModule() -> None:
    _STATE["context"].__exit__(None, None, None)


class PureFunctionCase(unittest.TestCase):
    """Module-level helpers with hand-derived expectations."""

    def test_normalize_text_lowercases_and_squeezes_space(self):
        self.assertEqual(eng.normalize_text("  Headache \n"), "headache")
        self.assertEqual(eng.normalize_text("A\tB   C"), "a b c")

    def test_normalize_text_strips_diacritics_and_maps_beta(self):
        self.assertEqual(eng.normalize_text("Hämorrhage"), "hamorrhage")
        self.assertEqual(eng.normalize_text("β blocker"), "beta blocker")

    def test_normalize_text_keeps_accents_when_asked(self):
        self.assertEqual(eng.normalize_text("Hämorrhage", ignore_diacritics=False), "hämorrhage")
        self.assertEqual(eng.normalize_text("头痛"), "头痛")

    def test_features_lists_pairs_and_cjk_characters(self):
        self.assertEqual(eng.features("headache"), ["he", "ea", "ad", "da", "ac", "ch", "he"])
        self.assertEqual(eng.features("头痛2型"), ["头痛", "头", "痛", "型"])
        self.assertEqual(eng.features("a"), [])

    def test_head_buckets_latin_by_two_and_cjk_by_one(self):
        self.assertEqual(eng.head("headache"), "he")
        self.assertEqual(eng.head("头痛"), "头")

    def test_token_key_sorts_latin_words_of_normalized_text(self):
        self.assertEqual(eng.token_key("heart failure"), "failure heart")
        self.assertEqual(eng.token_key("type 2 diabetes mellitus"), "2 diabetes mellitus type")
        self.assertEqual(eng.token_key("头痛"), "")

    def test_rest_key_keeps_only_the_non_latin_remains(self):
        self.assertEqual(eng.rest_key("heart failure"), "")
        self.assertEqual(eng.rest_key("4a型急性心肌梗死"), "型急性心肌梗死")
        self.assertEqual(eng.rest_key("慢性丙型肝炎基因型4a"), "慢性丙型肝炎基因型")

    def test_one_swap_accepts_one_neighbouring_transposition(self):
        self.assertTrue(eng.one_swap("haedache", "headache"))
        self.assertTrue(eng.one_swap("headache", "haedache"))  # symmetric
        self.assertTrue(eng.one_swap("abcde", "bacde"))
        self.assertTrue(eng.one_swap("abcdefghijkl", "bacdefghijkl"))  # at the SWAP_MAX edge, 12

    def test_one_swap_rejects_other_differences_and_lengths(self):
        self.assertFalse(eng.one_swap("abcde", "abcde"))  # identical
        self.assertFalse(eng.one_swap("abcd", "bacd"))  # below the length floor of 5
        self.assertFalse(eng.one_swap("abcdefghijklm", "bacdefghijklm"))  # above SWAP_MAX of 12
        self.assertFalse(eng.one_swap("abcde", "adcbe"))  # two separate swaps are not one

    def test_fuzzy_score_returns_91_for_a_transposition(self):
        self.assertEqual(eng.fuzzy_score("haedache", "headache"), 91.0)
        self.assertEqual(eng.fuzzy_score("nuasea", "nausea"), 91.0)

    def test_fuzzy_score_caps_a_perfect_name_at_100(self):
        self.assertEqual(eng.fuzzy_score("headache", "headache"), 100.0)

    def test_fuzzy_score_bonuses_a_shared_opening(self):
        # "headche" against "headache": ratio 93.33 plus the shared-opening bonus, capped at 100.
        self.assertAlmostEqual(eng.fuzzy_score("headche", "headache"), 96.3, places=1)
        self.assertAlmostEqual(eng.fuzzy_score("heart failure", "renal failure"), 76.9, places=1)

    def test_fuzzy_threshold_shrinks_with_length(self):
        self.assertEqual(eng.fuzzy_threshold("abcd"), 82.0)
        self.assertEqual(eng.fuzzy_threshold("abcde"), 76.0)
        self.assertEqual(eng.fuzzy_threshold("abcdefgh"), 76.0)
        self.assertEqual(eng.fuzzy_threshold("abcdefghi"), 70.0)
        self.assertEqual(eng.fuzzy_threshold("heart failure"), 70.0)

    def test_has_piece_counts_latin_only_at_word_starts(self):
        self.assertTrue(eng._has_piece("renal failure", "renal"))
        self.assertTrue(eng._has_piece("old headache", "headache"))  # after a space
        self.assertFalse(eng._has_piece("headaches", "adac"))  # buried inside a word
        self.assertTrue(eng._has_piece("oedema", "edema"))  # five letters: a loose stem counts anywhere

    def test_has_piece_treats_renal_as_whole_word_only(self):
        # WHOLE_ONLY guards "renal" against "adrenal".
        self.assertFalse(eng._has_piece("adrenal failure", "renal"))
        self.assertTrue(eng._has_piece("renal failure", "renal", "kidney"))

    def test_has_piece_lets_loose_stems_sit_inside_words(self):
        # "hepat" (group "liver") is a stem, so it counts anywhere.
        self.assertTrue(eng._has_piece("steatohepatitis", "hepat", "liver"))
        self.assertTrue(eng._has_piece("chronic hepatitis", "hepat", "liver"))

    def test_has_piece_accepts_chinese_anywhere(self):
        self.assertTrue(eng._has_piece("陈旧性头痛", "头痛"))
        self.assertFalse(eng._has_piece("头痛", "眩晕"))

    def test_embedded_requires_word_boundaries_for_latin(self):
        self.assertTrue(eng._embedded("flu", "had the flu today"))
        self.assertFalse(eng._embedded("flu", "influenza"))

    def test_embedded_is_a_plain_substring_for_chinese(self):
        self.assertTrue(eng._embedded("头痛", "旧头痛"))

    def test_clinical_zh_expansions_rewrite_the_whole_query(self):
        self.assertEqual(eng.clinical_zh_expansions("心慌"),
                         [("心悸", "临床口语映射「心慌」→「心悸」", True)])

    def test_clinical_zh_expansions_drop_short_lead_ins_and_tails(self):
        self.assertEqual(eng.clinical_zh_expansions("浑身没劲"),
                         [("浑身乏力", "临床口语映射「没劲」→「乏力」", True),
                          ("乏力", "临床口语映射「没劲」→「乏力」", False)])
        self.assertEqual(eng.clinical_zh_expansions("睡不着觉"),
                         [("失眠觉", "临床口语映射「睡不着」→「失眠」", True),
                          ("失眠", "临床口语映射「睡不着」→「失眠」", False)])

    def test_clinical_zh_expansions_follow_the_mapping_table_order(self):
        expansions = eng.clinical_zh_expansions("血压高了")
        self.assertEqual([rewritten for rewritten, _reason, _whole in expansions],
                         ["血压升高了", "血压升高", "高血压了", "高血压"])

    def test_clinical_zh_expansions_of_unmapped_text_is_empty(self):
        self.assertEqual(eng.clinical_zh_expansions("abc"), [])
        self.assertEqual(eng.clinical_zh_expansions("头痛"), [])  # already MedDRA wording

    def test_category_order_breaks_ties_between_equally_close_groups(self):
        self.assertEqual(eng.CATEGORY_ORDER, ("exact", "lexical", "synonym", "contains", "code", "fuzzy", "smq"))


class AdvancedSearchCase(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        cls.engine = _STATE["engine"]

    def advanced(self, **payload) -> dict:
        return self.engine.advanced_search(payload)

    def test_and_requires_every_condition(self):
        # "muscle" and "disorders" only meet in HLGT 90000103 "Muscle disorders".
        result = self.advanced(boolean="AND",
                               conditions=[{"operator": "contains", "value": "muscle"},
                                           {"operator": "contains", "value": "disorders"}],
                               levels=["SOC", "HLGT", "HLT", "PT", "LLT"])
        self.assertEqual(result["total_count"], 1)
        self.assertEqual([(row["level"], row["code"]) for row in result["results"]], [("HLGT", "90000103")])

    def test_or_unions_the_conditions(self):
        result = self.advanced(boolean="OR",
                               conditions=[{"operator": "contains", "value": "failure"},
                                           {"operator": "contains", "value": "staphylococcal"}],
                               levels=["PT"])
        self.assertEqual(result["total_count"], 3)
        self.assertEqual([row["code"] for row in result["results"]], ["90000302", "90000306", "90000311"])

    def test_not_keeps_first_and_drops_the_rest(self):
        # "failure" without "cardiac": both Cardiac failure rows fall away, LLT 90000401 stays.
        result = self.advanced(boolean="NOT",
                               conditions=[{"operator": "contains", "value": "failure"},
                                           {"operator": "contains", "value": "cardiac"}],
                               levels=["PT", "LLT"])
        self.assertEqual(result["total_count"], 5)
        self.assertEqual([(row["level"], row["code"]) for row in result["results"]],
                         [("PT", "90000306"), ("PT", "90000311"), ("LLT", "90000306"),
                          ("LLT", "90000311"), ("LLT", "90000401")])

    def test_begins_operator_walks_the_sorted_names(self):
        result = self.advanced(conditions=[{"operator": "begins", "value": "head"}], levels=["PT", "LLT"])
        self.assertEqual(result["total_count"], 27)  # PT + LLT "Headache" plus the 25 variants
        self.assertEqual([row["code"] for row in result["results"]],
                         ["90000305", "90000305"] + [f"{90000500 + number}" for number in range(1, 26)])

    def test_exact_operator_matches_the_whole_name(self):
        result = self.advanced(conditions=[{"operator": "exact", "value": "headache"}], levels=["PT", "LLT"])
        self.assertEqual(result["total_count"], 2)
        self.assertEqual([(row["level"], row["code"]) for row in result["results"]],
                         [("PT", "90000305"), ("LLT", "90000305")])

    def test_ends_operator_scans_every_term(self):
        result = self.advanced(conditions=[{"operator": "ends", "value": "failure"}], levels=["PT", "LLT"])
        self.assertEqual(result["total_count"], 5)
        self.assertEqual([(row["level"], row["code"]) for row in result["results"]],
                         [("PT", "90000306"), ("PT", "90000311"), ("LLT", "90000306"),
                          ("LLT", "90000311"), ("LLT", "90000402")])

    def test_paging_returns_next_offset(self):
        result = self.advanced(boolean="NOT",
                               conditions=[{"operator": "contains", "value": "failure"},
                                           {"operator": "contains", "value": "cardiac"}],
                               levels=["PT", "LLT"], limit=2, offset=1)
        self.assertEqual(result["count"], 2)
        self.assertEqual(result["total_count"], 5)
        self.assertEqual(result["next_offset"], 3)
        self.assertEqual([(row["level"], row["code"]) for row in result["results"]],
                         [("PT", "90000311"), ("LLT", "90000306")])

    def test_empty_conditions_return_the_empty_envelope(self):
        for payload in ({"conditions": []}, {"conditions": [{"operator": "contains", "value": "   "}]}):
            self.assertEqual(self.advanced(**payload), {"results": [], "count": 0, "total_count": 0, "next_offset": None})

    def test_only_the_first_five_conditions_are_joined(self):
        heart = [{"operator": "contains", "value": "heart"}]
        levels = ["PT", "LLT"]
        five = self.advanced(conditions=heart * 5, levels=levels)
        six = self.advanced(conditions=heart * 6, levels=levels)
        self.assertEqual(six["total_count"], five["total_count"])  # the sixth condition is cut
        self.assertEqual(six["total_count"], 4)
        self.assertEqual([row["code"] for row in six["results"]], ["90000306", "90000306", "90000401", "90000407"])

    def test_missing_levels_default_to_pt(self):
        result = self.advanced(conditions=[{"operator": "contains", "value": "failure"}])
        self.assertEqual(result["total_count"], 2)
        self.assertEqual([row["level"] for row in result["results"]], ["PT", "PT"])

    def test_zh_mode_matches_chinese_names_only(self):
        result = self.advanced(mode="zh", conditions=[{"operator": "contains", "value": "心肌"}], levels=["PT", "LLT"])
        self.assertEqual(result["total_count"], 4)
        self.assertEqual([row["code"] for row in result["results"]], ["90000309", "90000309", "90000406", "90000412"])
        self.assertEqual(self.advanced(mode="en", conditions=[{"operator": "contains", "value": "心肌"}],
                                       levels=["PT", "LLT"])["total_count"], 0)

    def test_advanced_rows_carry_the_advanced_category(self):
        result = self.advanced(conditions=[{"operator": "contains", "value": "failure"}])
        row = result["results"][0]
        self.assertEqual(row["category"], "advanced")
        self.assertEqual(row["category_label"], "高级搜索")
        self.assertEqual(row["score"], 100.0)
        self.assertEqual(row["matched_field"], "高级搜索")
        self.assertEqual(row["reason"], "符合高级搜索条件")


class DetailsCase(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        cls.engine = _STATE["engine"]

    def test_pt_details_list_both_hierarchies_primary_first(self):
        data = self.engine.details("PT", "90000303")
        self.assertEqual(data["found"], True)
        self.assertEqual(data["hierarchies"][0], {
            "primary_soc": "Y", "soc_abbrev": "Musc", "soc_code": "90000003",
            "en_soc_name": "Musculoskeletal disorders", "zh_soc_name": "各种肌肉骨骼疾病",
            "hlgt_code": "90000103", "en_hlgt_name": "Muscle disorders", "zh_hlgt_name": "肌肉疾病类",
            "hlt_code": "90000203", "en_hlt_name": "Muscle injuries", "zh_hlt_name": "肌肉损伤",
            "pt_code": "90000303", "en_pt_name": "Rhabdomyolysis", "zh_pt_name": "横纹肌溶解"})
        second = data["hierarchies"][1]
        self.assertEqual((second["primary_soc"], second["soc_code"], second["soc_abbrev"],
                          second["hlt_code"]), ("N", "90000002", "Infec", "90000202"))

    def test_pt_details_parents_children_and_term(self):
        data = self.engine.details("PT", "90000303")
        self.assertEqual([(node["level"], node["code"]) for node in data["parents"]],
                         [("HLT", "90000202"), ("HLT", "90000203")])  # sorted by code
        self.assertEqual([(node["level"], node["code"]) for node in data["children"]], [("LLT", "90000303")])
        self.assertEqual(data["children"][0]["parent_code"], "90000303")
        term = data["term"]
        self.assertEqual((term["level"], term["code"], term["en_name"], term["zh_name"], term["is_current"]),
                         ("PT", "90000303", "Rhabdomyolysis", "横纹肌溶解", "Y"))
        self.assertEqual(term["children_count"], 1)
        self.assertEqual(term["abbrev"], "")  # only SOCs carry an abbreviation

    def test_pt_details_smq_memberships(self):
        memberships = self.engine.details("PT", "90000303")["smq_memberships"]
        self.assertEqual(memberships[0], {
            "smq_code": "20000001", "term_code": "90000303", "term_level": "PT",
            "scope": "2", "scope_label": "狭义", "status": "A", "status_label": "有效",
            "category": "", "en_name": "Rhabdomyolysis", "zh_name": "横纹肌溶解",
            "smq_en_name": "Rhabdomyolysis/myopathy (SMQ)", "smq_zh_name": "横纹肌溶解/肌病 (SMQ)"})
        self.assertEqual((memberships[1]["smq_code"], memberships[1]["scope"],
                          memberships[1]["scope_label"]), ("20000003", "1", "广义"))

    def test_llt_details_show_the_parent_pt(self):
        data = self.engine.details("LLT", "90000413")
        self.assertEqual([(node["level"], node["code"]) for node in data["parents"]], [("PT", "90000309")])
        self.assertEqual(data["children"], [])
        self.assertEqual([(row["soc_code"], row["soc_abbrev"], row["primary_soc"], row["pt_code"])
                          for row in data["hierarchies"]], [("90000001", "Card", "Y", "90000309")])

    def test_llt_details_find_smq_through_parent_and_own_code(self):
        memberships = self.engine.details("LLT", "90000413")["smq_memberships"]
        self.assertEqual(len(memberships), 1)
        row = memberships[0]
        self.assertEqual((row["smq_code"], row["term_code"], row["term_level"], row["scope"],
                          row["smq_en_name"]), ("20000002", "90000413", "LLT", "1",
                                                "Torsade de pointes/QT prolongation (SMQ)"))

    def test_soc_details_carry_the_abbreviation(self):
        data = self.engine.details("SOC", "90000001")
        self.assertEqual(data["term"]["abbrev"], "Card")
        self.assertEqual([(node["level"], node["code"]) for node in data["children"]], [("HLGT", "90000101")])

    def test_missing_term_reports_found_false(self):
        self.assertEqual(self.engine.details("PT", "99999999"), {"found": False, "level": "PT", "code": "99999999"})

    def test_level_argument_is_case_insensitive(self):
        self.assertEqual(self.engine.details("pt", "90000305")["found"], True)
        self.assertEqual(self.engine.details("llt", "90000305")["term"]["level"], "LLT")

    def test_smq_level_forwards_to_smq_details(self):
        self.assertEqual(self.engine.details("SMQ", "20000001"), self.engine.smq_details("20000001"))

    def test_hierarchies_prefer_the_primary_soc_then_official_order(self):
        # Rhabdomyolysis: primary Musc (official order 1) before secondary Infec (order 4).
        hierarchies = self.engine.details("LLT", "90000303")["hierarchies"]
        self.assertEqual([(row["soc_code"], row["primary_soc"]) for row in hierarchies],
                         [("90000003", "Y"), ("90000002", "N")])

    def test_term_by_code_returns_node_without_children_flag(self):
        data = self.engine.term_by_code("PT", "90000303")
        self.assertEqual((data["level"], data["code"], data["en_name"]), ("PT", "90000303", "Rhabdomyolysis"))
        self.assertNotIn("has_children", data)
        self.assertIsNone(self.engine.term_by_code("LLT", "99999999"))


class TreeCase(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        cls.engine = _STATE["engine"]

    def test_soc_roots_follow_the_official_intl_ord_order(self):
        roots = self.engine.tree("soc")
        self.assertEqual([node["code"] for node in roots], ["90000003", "90000001", "90000004", "90000002"])
        self.assertEqual([(node["children_count"], node["has_children"]) for node in roots],
                         [(2, True), (1, True), (2, True), (1, True)])
        head = roots[0]
        self.assertEqual((head["level"], head["level_label"], head["is_current"], head["parent_code"]),
                         ("SOC", "系统器官分类", "", ""))

    def test_soc_children_descend_one_level_at_a_time(self):
        self.assertEqual([(node["level"], node["code"]) for node in self.engine.tree("soc", "SOC", "90000001")],
                         [("HLGT", "90000101")])
        self.assertEqual([node["code"] for node in self.engine.tree("soc", "HLGT", "90000101")],
                         ["90000201", "90000206", "90000209"])
        self.assertEqual([node["code"] for node in self.engine.tree("soc", "HLT", "90000201")], ["90000301"])

    def test_pt_children_are_its_llts_in_code_order(self):
        children = self.engine.tree("soc", "PT", "90000305")
        self.assertEqual([node["code"] for node in children],
                         ["90000305", "90000409", "90000410"] + [f"{90000500 + number}" for number in range(1, 26)])
        stale = children[1]
        self.assertEqual((stale["level"], stale["is_current"], stale["parent_code"],
                          stale["children_count"], stale["has_children"]),
                         ("LLT", "N", "90000305", 0, False))

    def test_leaves_and_unknown_codes_yield_no_children(self):
        self.assertEqual(self.engine.tree("soc", "LLT", "90000305"), [])
        self.assertEqual(self.engine.tree("soc", "PT", "99999999"), [])

    def test_smq_view_lists_top_level_smqs_and_their_children(self):
        self.assertEqual([node["code"] for node in self.engine.tree("smq")], ["20000001", "20000002"])
        self.assertEqual([node["code"] for node in self.engine.tree("smq", "SMQ", "20000001")], ["20000003"])
        counts = {node["code"]: (node["children_count"], node["has_children"]) for node in self.engine.tree("smq")}
        self.assertEqual(counts["20000001"], (1, True))
        self.assertEqual(counts["20000002"], (0, False))  # a leaf SMQ has content terms but no sub-SMQ


class SmqCase(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        cls.engine = _STATE["engine"]

    def test_smq_details_node_fields(self):
        smq = self.engine.smq_details("20000001")["smq"]
        self.assertEqual(smq, {
            "smq_code": "20000001", "code": "20000001", "level": "SMQ", "level_label": "标准MedDRA查询",
            "en_name": "Rhabdomyolysis/myopathy (SMQ)", "zh_name": "横纹肌溶解/肌病 (SMQ)",
            "smq_level": "1", "en_description": "Muscle breakdown.", "zh_description": "Muscle breakdown.",
            "en_source": "Source A", "zh_source": "Source A", "en_note": "Note A", "zh_note": "Note A",
            "version": "9.9", "status": "A", "algorithmic": "N"})

    def test_smq_details_family(self):
        data = self.engine.smq_details("20000001")
        self.assertEqual(data["found"], True)
        self.assertEqual(data["parents"], [])
        self.assertEqual([node["code"] for node in data["children"]], ["20000003"])

    def test_smq_content_orders_narrow_wide_then_sub_smq(self):
        content = self.engine.smq_details("20000001")["content"]
        self.assertEqual([(row["term_code"], row["term_level"], row["scope"], row["scope_label"],
                           row["status"], row["status_label"]) for row in content],
                         [("90000303", "PT", "2", "狭义", "A", "有效"),
                          ("90000408", "LLT", "1", "广义", "I", "非活动"),
                          ("20000003", "SMQ", "0", "子级SMQ", "A", "有效")])
        self.assertEqual((content[1]["en_name"], content[1]["zh_name"]), ("Kidney injury", "肾损伤"))
        self.assertEqual((content[2]["en_name"], content[2]["zh_name"]), ("Myopathy (sub-SMQ)", "肌病 (子SMQ)"))

    def test_sub_smq_details_point_back_to_the_parent(self):
        data = self.engine.smq_details("20000003")
        self.assertEqual([node["code"] for node in data["parents"]], ["20000001"])
        self.assertEqual(data["children"], [])

    def test_unknown_smq_reports_found_false(self):
        self.assertEqual(self.engine.smq_details("99999999"), {"found": False, "smq_code": "99999999"})

    def test_smq_search_by_name_and_own_code(self):
        for query, code in (("rhabdomyolysis", "20000001"), ("20000002", "20000002")):
            rows = self.engine.smq_search(query, ("en", "zh"))
            self.assertEqual([(row["code"], row["score"]) for row in rows], [(code, 90)], query)
            self.assertEqual(rows[0]["matched_field"], "SMQ名称/代码/内容术语")

    def test_smq_search_by_content_term_code(self):
        rows = self.engine.smq_search("90000303", ("en", "zh"))
        self.assertEqual([(row["code"], row["score"]) for row in rows], [("20000001", 90), ("20000003", 90)])

    def test_smq_search_description_hits_are_secondary_leads(self):
        rows = self.engine.smq_search("muscle", ("en", "zh"))
        self.assertEqual([(row["code"], row["score"], row["matched_field"]) for row in rows],
                         [("20000003", 80, "SMQ描述"), ("20000001", 80, "SMQ描述")])

    def test_smq_search_without_a_hit_is_empty(self):
        self.assertEqual(self.engine.smq_search("zzzzz", ("en", "zh")), [])

    def test_smq_search_respects_the_language_list(self):
        self.assertEqual([row["code"] for row in self.engine.smq_search("横纹肌", ("zh",))], ["20000001"])
        self.assertEqual(self.engine.smq_search("rhabdomyolysis", ("zh",)), [])


class CodeLookupCase(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        cls.engine = _STATE["engine"]

    def test_shared_pt_llt_code_returns_the_pt_only(self):
        matches = self.engine.code_lookup("90000305")["matches"]
        self.assertEqual([(match["term"]["level"], match["term"]["code"]) for match in matches],
                         [("PT", "90000305")])

    def test_llt_only_code_returns_the_llt(self):
        matches = self.engine.code_lookup("90000409")["matches"]
        self.assertEqual([(match["term"]["level"], match["term"]["code"]) for match in matches],
                         [("LLT", "90000409")])

    def test_non_numeric_codes_match_nothing(self):
        self.assertEqual(self.engine.code_lookup("abc")["matches"], [])
        self.assertEqual(self.engine.code_lookup("")["matches"], [])


class SuggestCase(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        cls.engine = _STATE["engine"]

    def test_literal_verbatim_suggests_the_llt_and_its_pt(self):
        result = self.engine.suggest("Headache", ("en", "zh"), 5)
        self.assertEqual(result["status"], "suggested")
        best = result["best"]
        self.assertEqual((best["level"], best["code"], best["match_type"], best["score"]),
                         ("LLT", "90000305", "exact", 100.0))
        self.assertIn("大小写精确", best["reason"])
        parent = best["pt"]
        self.assertEqual((parent["level"], parent["code"], parent["match_type"], parent["reason"]),
                         ("PT", "90000305", "parent", "LLT 对应 PT"))
        self.assertEqual(result["pt"], parent)  # the top-level pt mirrors the best LLT's PT
        self.assertEqual([(row["level"], row["code"], row["score"]) for row in result["candidates"]],
                         [("LLT", "90000305", 100.0), ("PT", "90000305", 99.0)])
        self.assertIsNone(result["candidates"][1]["pt"])

    def test_misspelling_suggests_fuzzy_matches(self):
        result = self.engine.suggest("haedache", ("en", "zh"), 5)
        self.assertEqual(result["best"]["match_type"], "fuzzy")
        self.assertEqual(result["best"]["score"], 91.0)
        self.assertEqual(result["best"]["en_name"], "Headache")
        self.assertEqual([(row["level"], row["match_type"], row["score"]) for row in result["candidates"][:2]],
                         [("LLT", "fuzzy", 91.0), ("PT", "fuzzy", 91.0)])
        self.assertEqual(result["candidates"][0]["pt"]["match_type"], "parent")

    def test_colloquial_chinese_suggests_the_exact_llt_then_aliases(self):
        result = self.engine.suggest("心慌", ("en", "zh"), 5)
        self.assertEqual((result["best"]["level"], result["best"]["code"], result["best"]["match_type"]),
                         ("LLT", "90000407", "exact"))  # LLT literally named 心慌
        alias = result["candidates"][1]
        self.assertEqual((alias["code"], alias["match_type"], alias["score"]), ("90000310", "alias", 88.0))

    def test_colloquial_chinese_without_literal_hit_leads_with_the_alias(self):
        result = self.engine.suggest("头疼", ("en", "zh"), 5)
        best = result["best"]
        self.assertEqual((best["level"], best["code"], best["match_type"], best["score"]),
                         ("LLT", "90000305", "alias", 92.0))
        self.assertEqual(best["reason"], "临床口语映射「头疼」→「头痛」")

    def test_unmatchable_verbatim_reports_no_match(self):
        result = self.engine.suggest("xqzjvkw", ("en", "zh"), 5)
        self.assertEqual(result["status"], "no_match")
        self.assertIsNone(result["best"])
        self.assertEqual(result["candidates"], [])

    def test_candidates_respect_the_limit(self):
        self.assertEqual(len(self.engine.suggest("Headache", ("en", "zh"), 1)["candidates"]), 1)
        self.assertEqual(len(self.engine.suggest("Headache", ("en", "zh"), 5)["candidates"]), 2)

    def test_suggest_batch_dedupes_and_clamps_the_limit(self):
        batch = self.engine.suggest_batch(["Headache", "Headache", "   "], limit=3)
        self.assertEqual(list(batch), ["Headache"])  # duplicates and blanks are gone
        self.assertEqual(batch["Headache"]["status"], "suggested")
        self.assertEqual(len(self.engine.suggest_batch(["Headache"], limit=0)["Headache"]["candidates"]), 1)
        self.assertEqual(len(self.engine.suggest_batch(["Headache"], limit=99)["Headache"]["candidates"]), 2)


class SynonymListCase(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        cls.engine = _STATE["engine"]

    def test_english_rows_are_sorted_by_group_then_phrase(self):
        listing = self.engine.synonyms_list("en", 60)
        self.assertEqual(listing["count"], 11)
        self.assertEqual([(row["phrase"], row["synonym_group"], row["weight"]) for row in listing["results"]],
                         [("bleed", "bleed", 105), ("bleeding", "bleed", 108), ("bleeds", "bleed", 106),
                          ("haemorrhage", "bleed", 111), ("hemorrhage", "bleed", 110),
                          ("cardiac", "heart", 107), ("heart", "heart", 105),
                          ("kidney", "kidney", 106), ("renal", "kidney", 105),
                          ("hepat", "liver", 105), ("liver", "liver", 105)])
        self.assertEqual(set(listing["results"][0]), {"lang", "phrase", "synonym_group", "weight"})

    def test_chinese_rows_cover_the_four_phrases(self):
        listing = self.engine.synonyms_list("zh", 60)
        self.assertEqual(listing["count"], 4)
        self.assertEqual([(row["phrase"], row["synonym_group"]) for row in listing["results"]],
                         [("梗塞", "梗死"), ("梗死", "梗死"), ("食管", "食管"), ("食道", "食管")])

    def test_limit_truncates_the_rows_but_not_the_count(self):
        listing = self.engine.synonyms_list("en", 3)
        self.assertEqual(listing["count"], 11)
        self.assertEqual(len(listing["results"]), 3)

    def test_unknown_language_falls_back_to_english(self):
        listing = self.engine.synonyms_list("zz", 60)
        self.assertEqual((listing["lang"], listing["count"]), ("en", 11))


class MetaCase(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        cls.engine = _STATE["engine"]

    def test_meta_records_version_languages_and_clean_counts(self):
        engine = self.engine
        self.assertEqual((engine.version, engine.languages), ("9.9", ["en", "zh"]))
        self.assertEqual(engine.meta["skipped_rows"], 0)
        self.assertEqual(engine.meta["term_count"], 89)  # 4 SOC + 5 HLGT + 12 HLT + 15 PT + 53 LLT
        self.assertEqual(engine.meta["complete"], True)
        self.assertEqual(engine.meta["source_counts"], {
            "en:hlgt": 5, "en:hlgt_hlt": 13, "en:hlt": 12, "en:hlt_pt": 16, "en:intl_ord": 4,
            "en:llt": 53, "en:mdhier": 16, "en:pt": 15, "en:smq_content": 6, "en:smq_list": 3,
            "en:soc": 4, "en:soc_hlgt": 6, "en:synonyms": 11,
            "zh:hlgt": 5, "zh:hlgt_hlt": 13, "zh:hlt": 12, "zh:hlt_pt": 16, "zh:intl_ord": 4,
            "zh:llt": 53, "zh:mdhier": 16, "zh:pt": 15, "zh:smq_content": 6, "zh:smq_list": 3,
            "zh:soc": 4, "zh:soc_hlgt": 6, "zh:synonyms": 4})

    def test_status_reports_term_counts_smq_and_search_levels(self):
        status = self.engine.status()
        self.assertEqual(status["term_counts"], [{"level": "SOC", "n": 4}, {"level": "HLGT", "n": 5},
                                                 {"level": "HLT", "n": 12}, {"level": "PT", "n": 15},
                                                 {"level": "LLT", "n": 53}])
        self.assertEqual(status["smq_count"], 3)
        self.assertEqual(status["search_levels"], ["SOC", "HLGT", "HLT", "PT", "LLT", "SMQ"])
        self.assertEqual(status["skipped_rows"], 0)

    def test_status_carries_the_identity_fields(self):
        status = self.engine.status()
        self.assertEqual(sorted(status),
                         ["available_languages", "index_signature_version", "search_levels", "skipped_rows",
                          "smq_count", "source_counts", "source_signature", "term_counts", "version"])

    def test_identity_is_path_free(self):
        identity = self.engine.identity()
        self.assertEqual(set(identity), {"version", "available_languages", "source_signature",
                                         "index_signature_version"})
        self.assertEqual(json.dumps(identity, ensure_ascii=False).count("/"), 0)
        self.assertEqual(identity["version"], "9.9")
        self.assertEqual(identity["index_signature_version"], "3.0")


class SnapshotCase(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        cls.engine = _STATE["engine"]
        cls.snapshot = dic.snapshot_path(_STATE["release"])

    def test_build_wrote_the_snapshot_for_this_release(self):
        self.assertEqual(self.snapshot.name, "meddra_9_9.mdx")
        self.assertEqual(eng.read_meta(self.snapshot), self.engine.meta)

    def test_loaded_engine_searches_identically(self):
        loaded = eng.Engine.load(self.snapshot)
        self.assertEqual(loaded.search("headache", levels=ALL_LEVELS),
                         self.engine.search("headache", levels=ALL_LEVELS))

    def test_loaded_engine_details_tree_suggest_and_meta_match(self):
        loaded = eng.Engine.load(self.snapshot)
        self.assertEqual(loaded.details("PT", "90000303"), self.engine.details("PT", "90000303"))
        self.assertEqual(loaded.tree("soc"), self.engine.tree("soc"))
        self.assertEqual(loaded.suggest("头疼", ("en", "zh"), 5), self.engine.suggest("头疼", ("en", "zh"), 5))
        self.assertEqual(loaded.meta, self.engine.meta)

    def test_truncated_snapshot_is_rejected_as_corrupt(self):
        with tempfile.TemporaryDirectory() as tmp:
            broken = Path(tmp) / "broken.mdx"
            broken.write_bytes(self.snapshot.read_bytes()[:-4])  # drop the header length
            self.assertEqual(eng.read_meta(broken), None)
            with self.assertRaises(ValueError) as raised:
                eng.Engine.load(broken)
            self.assertIn("已损坏", str(raised.exception))

    def test_wrong_magic_is_rejected_as_corrupt(self):
        data = self.snapshot.read_bytes()
        with tempfile.TemporaryDirectory() as tmp:
            fake = Path(tmp) / "fake.mdx"
            fake.write_bytes(b"NOTMAGIC" + data[8:])
            self.assertEqual(eng.read_meta(fake), None)
            with self.assertRaises(ValueError) as raised:
                eng.Engine.load(fake)
            self.assertIn("已损坏", str(raised.exception))

    def test_older_format_version_is_rejected_as_outdated(self):
        data = self.snapshot.read_bytes()
        size = int.from_bytes(data[-4:], "big")
        blob = data[-4 - size:-4]
        current = f'"format":{eng.FORMAT}'.encode()
        self.assertIn(current, blob)
        downgraded = blob.replace(current, f'"format":{eng.FORMAT - 1}'.encode())
        with tempfile.TemporaryDirectory() as tmp:
            old = Path(tmp) / "old.mdx"
            old.write_bytes(data[:-4 - size] + downgraded + len(downgraded).to_bytes(4, "big"))
            self.assertEqual(eng.read_meta(old), None)  # the length field moves with the blob
            with self.assertRaises(ValueError) as raised:
                eng.Engine.load(old)
            self.assertIn("过旧", str(raised.exception))

    def test_save_creates_missing_directories_and_a_readable_header(self):
        with tempfile.TemporaryDirectory() as tmp:
            target = Path(tmp) / "deep" / "nested" / "index.mdx"
            eng.save(target, {"k": "v"}, {"names": ("s", ["a", "b"]), "nums": ("i", [1, 2, 3])})
            self.assertEqual(eng.read_meta(target), {"k": "v"})


class ProgressCase(unittest.TestCase):
    def test_build_reports_reading_indexing_saving_ready(self):
        events: list[dict] = []
        eng.build(_STATE["release"], dic.synonym_files(_STATE["release"]),
                  progress=lambda **event: events.append(event))
        phases = [event["phase"] for event in events]
        self.assertEqual(phases[0], "reading")
        self.assertEqual(phases[-1], "ready")
        order = [phases.index(name) for name in ("reading", "indexing", "saving", "ready")]
        self.assertEqual(order, sorted(order))  # each phase starts after the previous one
        self.assertEqual(events[-1]["percent"], 100)
        milestones = [event["percent"] for event in events if event["phase"] != "reading"]
        self.assertEqual(milestones, sorted(milestones))  # 74, 82, 92, 97, 100
        self.assertEqual({("processed_rows" in event) for event in events}, {True})


class RobustCase(unittest.TestCase):
    def test_malformed_rows_are_skipped_without_breaking_the_index(self):
        with tempfile.TemporaryDirectory() as tmp:
            base = Path(tmp)
            root = fixture.write_release(base / "src")
            medascii = root / "MedDRA_9_9_English" / "MedAscii"
            with (medascii / "pt.asc").open("a", encoding="utf-8") as handle:
                handle.write("abc$Bad term$$$$\n")  # code column is not a digit
            with (medascii / "mdhier.asc").open("a", encoding="utf-8") as handle:
                handle.write("90000305$90000204\n")  # row misses its columns
            with patch.dict(os.environ, {"MEDDRA_BROWSER_STATE_DIR": str(base / "state")}):
                release = dic.discover_releases(root)[0]
                engine = eng.build(release, {})
            self.assertGreaterEqual(engine.meta["skipped_rows"], 1)
            result = engine.search("headache", levels=("PT",))
            self.assertEqual([row["code"] for row in result["groups"][0]["results"]], ["90000305"])
