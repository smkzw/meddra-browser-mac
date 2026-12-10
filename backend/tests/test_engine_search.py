"""Search contract of ``Engine.search``: categories, scores, filters, paging — all values derived
from the synthetic release in ``fixture.py`` and the engine source, never from recorded output."""

from __future__ import annotations

import unittest

from . import fixture
from meddra_browser import dictionary as dic, engine as eng

ALL_LEVELS = (*dic.LEVELS, "SMQ")  # the five term levels plus SMQ hits
_STATE: dict = {}


def setUpModule() -> None:
    context = fixture.Dictionary()
    root = context.__enter__()
    release = dic.discover_releases(root)[0]
    _STATE.update(context=context, engine=eng.build(release, dic.synonym_files(release)))


def tearDownModule() -> None:
    _STATE["context"].__exit__(None, None, None)


class SearchCase(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        cls.engine = _STATE["engine"]

    def search(self, query: str, **kwargs) -> dict:
        kwargs.setdefault("levels", ALL_LEVELS)
        return self.engine.search(query, **kwargs)

    def group(self, result: dict, category: str) -> dict | None:
        return next((entry for entry in result["groups"] if entry["category"] == category), None)

    def codes(self, entry: dict | None) -> list[str]:
        return [row["code"] for row in (entry or {}).get("results", [])]

    def categories(self, result: dict) -> list[str]:
        return [entry["category"] for entry in result["groups"]]

    def variant_codes(self) -> list[str]:
        return [f"{90000500 + number:08d}" for number in range(1, 26)]

    # ---- exact and contains -----------------------------------------------------------------------

    def test_exact_headache_hits_pt_only_at_score_100(self):
        # PT 90000305 and the LLT sharing its code both equal "headache"; dedup keeps the PT alone.
        exact = self.group(self.search("headache"), "exact")
        self.assertEqual(exact["total_count"], 1)
        self.assertEqual(self.codes(exact), ["90000305"])
        row = exact["results"][0]
        self.assertEqual(row["level"], "PT")
        self.assertEqual(row["score"], 100.0)
        self.assertEqual(row["matched_field"], "英文名称")
        self.assertEqual(row["reason"], "术语文本与查询完全一致")

    def test_exact_match_ignores_case(self):
        exact = self.group(self.search("HEADACHE"), "exact")
        self.assertEqual(self.codes(exact), ["90000305"])

    def test_contains_headache_lists_28_rows_ranked_by_name_length(self):
        # HLT 90000204 "Headaches", LLT 90000409 "Old headache", HLGT 90000104, then the 25 variants.
        contains = self.group(self.search("headache"), "contains")
        self.assertEqual(contains["total_count"], 28)
        self.assertEqual(self.codes(contains)[:3], ["90000204", "90000409", "90000104"])
        self.assertEqual(self.codes(contains)[3:], self.variant_codes())
        self.assertEqual({row["score"] for row in contains["results"]}, {83.0})

    def test_contains_buried_match_scores_below_word_start(self):
        # "edema" sits inside the word "oedema", so PT 90000313 only reaches the 82 bucket.
        result = self.search("edema", levels=("PT",))
        self.assertEqual(self.categories(result), ["contains"])
        self.assertEqual([(row["code"], row["score"]) for row in result["groups"][0]["results"]], [("90000313", 82.0)])

    def test_default_levels_are_pt(self):
        # Without explicit levels only the PT rank is searched, so "headache" has an exact group alone.
        result = self.engine.search("headache")
        self.assertEqual(self.categories(result), ["exact"])
        self.assertEqual(self.codes(self.group(result, "exact")), ["90000305"])

    def test_result_envelope_and_row_shape(self):
        result = self.search("headache", levels=dic.LEVELS)
        self.assertEqual(set(result), {"query", "groups", "count", "total_count", "next_offset"})
        group = result["groups"][0]
        self.assertEqual(set(group), {"category", "label", "results", "count", "total_count"})
        row = group["results"][0]
        self.assertEqual(set(row), {"level", "level_label", "code", "en_name", "zh_name", "is_current",
                                    "category", "category_label", "matched_field", "reason", "score"})
        self.assertEqual(group["category"], "exact")
        self.assertEqual(group["label"], "完全匹配")

    # ---- word order and synonyms ------------------------------------------------------------------

    def test_word_order_variant_lands_in_lexical_at_94(self):
        result = self.search("Heart failure", levels=dic.LEVELS)
        self.assertEqual(self.codes(self.group(result, "exact")), ["90000306"])
        lexical = self.group(result, "lexical")
        self.assertEqual(self.codes(lexical), ["90000401"])  # LLT "Failure heart"
        row = lexical["results"][0]
        self.assertEqual(row["score"], 94.0)
        self.assertIn("词序不同", row["reason"])

    def test_synonym_rewrite_cardiac_failure_scores_92(self):
        # The "heart" group rewrites the query to "cardiac failure", an exact HLT and LLT name.
        synonym = self.group(self.search("Heart failure", levels=dic.LEVELS), "synonym")
        self.assertEqual(self.codes(synonym), ["90000206", "90000402"])
        self.assertEqual([row["score"] for row in synonym["results"]], [92.0, 92.0])
        for row in synonym["results"]:
            self.assertEqual(row["reason"], "查询词通过同义词组“heart”改写为“cardiac”")

    def test_renal_failure_shows_up_only_as_fuzzy_candidate(self):
        # "Renal failure" shares "failure" with the query: no synonym flood, just a loose fuzzy score.
        result = self.search("Heart failure", levels=dic.LEVELS)
        claimed = {category for category in ("exact", "lexical", "synonym", "contains")
                   if any(row["code"] in ("90000210", "90000311") for row in (self.group(result, category) or {"results": []})["results"])}
        self.assertEqual(claimed, set())
        fuzzy = self.group(result, "fuzzy")
        self.assertEqual([(row["code"], row["score"]) for row in fuzzy["results"]],
                         [("90000210", 76.9), ("90000311", 76.9)])

    def test_single_latin_synonym_expansion_does_not_flood(self):
        # "renal" maps to the kidney group, but "Heart failure" must not become a synonym hit.
        result = self.search("renal failure", levels=("PT",))
        self.assertEqual(self.categories(result), ["exact"])
        self.assertEqual(self.codes(self.group(result, "exact")), ["90000311"])
        self.assertEqual([row["code"] for row in result["groups"][0]["results"]], ["90000311"])

    def test_gum_bleeding_rewrites_to_gum_haemorrhage(self):
        result = self.search("gum bleeding", levels=("PT", "LLT"))
        self.assertEqual(self.codes(self.group(result, "exact")), ["90000404"])  # LLT named "Gum bleeding"
        synonym = self.group(result, "synonym")
        self.assertEqual(self.codes(synonym), ["90000307", "90000403"])
        pt = synonym["results"][0]
        self.assertEqual(pt["score"], 92.0)
        self.assertEqual(pt["reason"], "查询词通过同义词组“bleed”改写为“haemorrhage”")
        self.assertEqual(synonym["results"][1]["score"], 88.0)

    def test_chinese_synonym_group_rewrites_shidao_to_shiguan(self):
        result = self.search("食道狭窄", levels=("PT", "LLT"))
        exact = self.group(result, "exact")
        self.assertEqual(self.codes(exact), ["90000405"])  # LLT named 食道狭窄
        self.assertEqual(exact["results"][0]["matched_field"], "中文名称")
        synonym = self.group(result, "synonym")
        self.assertEqual(self.codes(synonym), ["90000308"])  # PT 食管狭窄
        self.assertEqual(synonym["results"][0]["score"], 92.0)

    def test_chinese_synonym_group_rewrites_xinjisai_to_xinjisi(self):
        result = self.search("心肌梗塞", levels=("PT", "LLT"))
        self.assertEqual(self.codes(self.group(result, "exact")), ["90000406"])  # LLT 心肌梗塞
        synonym = self.group(result, "synonym")
        self.assertEqual(self.codes(synonym), ["90000309", "90000412"])
        self.assertEqual([row["score"] for row in synonym["results"]], [92.0, 88.0])

    def test_include_synonyms_false_drops_the_synonym_group(self):
        result = self.search("食道狭窄", levels=("PT", "LLT"), include_synonyms=False)
        self.assertEqual(self.categories(result), ["exact"])

    # ---- clinical colloquial Chinese --------------------------------------------------------------

    def test_clinical_alias_xinhuang_finds_palpitations(self):
        result = self.search("心慌", levels=("PT", "LLT"))
        self.assertEqual(self.codes(self.group(result, "exact")), ["90000407"])  # LLT named 心慌
        synonym = self.group(result, "synonym")
        self.assertEqual(self.codes(synonym), ["90000310"])  # PT 心悸, the LLT sharing its code is deduped
        row = synonym["results"][0]
        self.assertEqual(row["score"], 90.0)
        self.assertEqual(row["reason"], "临床口语映射「心慌」→「心悸」")

    def test_clinical_alias_touteng_finds_every_zh_headache_name(self):
        # 头痛 is the Chinese name of PT 90000305, LLT 90000305 (deduped) and LLT 90000410; the
        # contains pass then adds 旧头痛 and the 25 variants at 86.
        synonym = self.group(self.search("头疼", levels=("PT", "LLT")), "synonym")
        self.assertEqual(synonym["total_count"], 28)
        self.assertEqual(self.codes(synonym)[:3], ["90000305", "90000410", "90000409"])
        self.assertEqual([row["score"] for row in synonym["results"][:3]], [90.0, 90.0, 86.0])

    def test_clinical_alias_xiangtu_finds_nausea_alone(self):
        result = self.search("想吐", levels=("PT", "LLT"))
        self.assertEqual(self.categories(result), ["synonym"])
        self.assertEqual([(row["code"], row["score"]) for row in result["groups"][0]["results"]], [("90000304", 90.0)])

    # ---- fuzzy ------------------------------------------------------------------------------------

    def test_transposed_letters_reach_91(self):
        for query, code in (("haedache", "90000305"), ("nuasea", "90000304"), ("feevr", "90000314")):
            result = self.search(query, levels=("PT",))
            self.assertEqual(self.categories(result), ["fuzzy"], query)
            fuzzy = self.group(result, "fuzzy")
            self.assertEqual(self.codes(fuzzy), [code], query)
            self.assertEqual(fuzzy["results"][0]["score"], 91.0, query)

    def test_missing_letter_stays_above_the_fuzzy_threshold(self):
        result = self.search("headche", levels=("PT",))
        fuzzy = self.group(result, "fuzzy")
        self.assertEqual(self.codes(fuzzy), ["90000305"])
        row = fuzzy["results"][0]
        self.assertAlmostEqual(row["score"], eng.fuzzy_score("headche", "headache"), places=1)
        self.assertGreaterEqual(row["score"], eng.fuzzy_threshold("headche"))

    # ---- code search ------------------------------------------------------------------------------

    def test_exact_code_match_scores_100(self):
        result = self.search("90000305", levels=("PT",))
        self.assertEqual(self.categories(result), ["code"])
        code = self.group(result, "code")
        self.assertEqual(self.codes(code), ["90000305"])
        row = code["results"][0]
        self.assertEqual(row["score"], 100.0)
        self.assertEqual(row["matched_field"], "代码")
        self.assertEqual(row["reason"], "代码完全匹配")

    def test_code_prefix_lists_every_pt_in_code_order(self):
        code = self.group(self.search("900003", levels=("PT",)), "code")
        self.assertEqual(self.codes(code), [f"{90000300 + number}" for number in range(1, 16)])
        self.assertEqual({row["score"] for row in code["results"]}, {86.0})
        self.assertEqual({row["reason"] for row in code["results"]}, {"代码前缀匹配"})

    def test_code_suffix_fragment_scores_74(self):
        code = self.group(self.search("0000305", levels=("PT",)), "code")
        self.assertEqual(self.codes(code), ["90000305"])
        self.assertEqual(code["results"][0]["score"], 74.0)
        self.assertEqual(code["results"][0]["reason"], "代码片段匹配")

    def test_code_middle_fragment_scores_74(self):
        # "0004" sits in the middle of every 900004xx LLT code.
        code = self.group(self.search("0004", levels=("LLT",)), "code")
        self.assertEqual(self.codes(code), [f"{90000400 + number}" for number in range(1, 14)])
        self.assertEqual({row["score"] for row in code["results"]}, {74.0})

    def test_code_search_skips_one_and_nine_digit_queries(self):
        self.assertEqual(self.search("9", levels=("PT",))["groups"], [])
        self.assertEqual(self.search("900003050", levels=("PT",))["groups"], [])

    # ---- language modes ---------------------------------------------------------------------------

    def test_mode_en_ignores_chinese_names(self):
        result = self.search("横纹肌溶解", mode="en")
        self.assertEqual(result["groups"], [])
        self.assertEqual(result["total_count"], 0)

    def test_mode_zh_ignores_english_names(self):
        result = self.search("rhabdomyolysis", levels=("PT", "LLT"), mode="zh")
        self.assertEqual(result["groups"], [])
        self.assertEqual(result["total_count"], 0)

    # ---- SOC filter -------------------------------------------------------------------------------

    def test_soc_filter_keeps_primary_and_secondary_soc_terms(self):
        for soc in ("90000003", "90000002"):  # 90000002 files Rhabdomyolysis secondarily
            result = self.search("横纹肌", levels=("PT", "LLT"), soc_codes=[soc])
            self.assertEqual(self.categories(result), ["contains"], soc)
            self.assertEqual(self.codes(self.group(result, "contains")), ["90000303"], soc)

    def test_soc_filter_outside_membership_yields_nothing(self):
        result = self.search("横纹肌", levels=("PT", "LLT"), soc_codes=["90000001"])
        self.assertEqual(result["groups"], [])
        self.assertEqual(result["total_count"], 0)

    def test_llt_inherits_parent_soc_in_filter(self):
        # An LLT belongs to every SOC of its parent PT, so the secondary SOC finds the LLT of 90000303.
        result = self.search("横纹肌", levels=("LLT",), soc_codes=["90000002"])
        self.assertEqual(self.categories(result), ["contains"])
        self.assertEqual(self.codes(self.group(result, "contains")), ["90000303"])

    # ---- non-current terms ------------------------------------------------------------------------

    def test_non_current_llt_is_listed_and_marked_by_default(self):
        contains = self.group(self.search("headache", levels=("LLT",)), "contains")
        self.assertEqual(contains["total_count"], 26)
        row = next(row for row in contains["results"] if row["code"] == "90000409")
        self.assertEqual(row["is_current"], "N")  # fixture currency column says N

    def test_non_current_llt_is_dropped_when_disabled(self):
        contains = self.group(self.search("headache", levels=("LLT",), include_non_current=False), "contains")
        self.assertEqual(contains["total_count"], 25)
        self.assertNotIn("90000409", self.codes(contains))

    # ---- paging -----------------------------------------------------------------------------------

    def test_first_page_limits_each_group_and_reports_next_offset(self):
        result = self.search("headache", levels=("LLT",), limit=10)
        self.assertEqual(self.group(result, "exact")["count"], 1)
        contains = self.group(result, "contains")
        self.assertEqual(contains["count"], 10)
        self.assertEqual(contains["total_count"], 26)
        self.assertEqual(result["total_count"], 27)  # 1 exact + 26 contains
        self.assertEqual(result["next_offset"], 10)
        self.assertEqual(self.codes(contains), ["90000409"] + self.variant_codes()[:9])

    def test_middle_page_carries_the_following_variants(self):
        result = self.search("headache", levels=("LLT",), limit=10, offset=10)
        self.assertEqual(result["next_offset"], 20)
        self.assertEqual(self.codes(self.group(result, "contains")), self.variant_codes()[9:19])

    def test_last_full_page_has_no_next_offset(self):
        result = self.search("headache", levels=("LLT",), limit=10, offset=20)
        self.assertIsNone(result["next_offset"])
        self.assertEqual(self.codes(self.group(result, "contains")), self.variant_codes()[19:])

    def test_offset_on_last_row_returns_one_row_without_next(self):
        result = self.search("headache", levels=("LLT",), limit=10, offset=25)
        self.assertIsNone(result["next_offset"])
        self.assertEqual(self.codes(self.group(result, "contains")), ["90000525"])

    def test_offset_beyond_total_empties_every_group(self):
        for offset in (26, 50):
            result = self.search("headache", levels=("LLT",), limit=10, offset=offset)
            self.assertEqual([(entry["category"], entry["count"]) for entry in result["groups"]],
                             [("exact", 0), ("contains", 0)], offset)
            self.assertEqual(result["count"], 0)
            self.assertIsNone(result["next_offset"], offset)

    def test_same_offset_applies_to_every_group_independently(self):
        # The exact group holds one row, so offset 1 empties it while contains still shows ten.
        result = self.search("headache", levels=("LLT",), limit=10, offset=1)
        self.assertEqual([(entry["category"], entry["count"]) for entry in result["groups"]],
                         [("exact", 0), ("contains", 10)])

    def test_a_weak_synonym_expansion_follows_the_literal_hits(self):
        # "cardiac" belongs to the "heart" group (78), but the names that contain "cardiac" itself (83) answer first.
        self.assertEqual(self.categories(self.search("cardiac")), ["contains", "synonym"])
        self.assertEqual({row["score"] for row in self.group(self.search("cardiac"), "synonym")["results"]}, {78.0})

    # ---- SMQ group and empty queries --------------------------------------------------------------

    def test_smq_group_requires_the_smq_level(self):
        self.assertEqual(self.categories(self.search("横纹肌", levels=dic.LEVELS)), ["contains"])
        result = self.search("横纹肌")
        self.assertEqual(self.categories(result), ["smq", "contains"])  # an SMQ named like the query (90) outranks names that merely contain it
        smq = self.group(result, "smq")
        row = smq["results"][0]
        self.assertEqual(row["code"], "20000001")
        self.assertEqual(row["score"], 90)
        self.assertEqual(row["matched_field"], "SMQ名称/代码/内容术语")

    def test_empty_query_lists_all_smqs_when_smq_level_asked(self):
        result = self.search("")
        self.assertEqual(self.categories(result), ["smq"])
        self.assertEqual(self.codes(self.group(result, "smq")), ["20000001", "20000002", "20000003"])
        self.assertEqual({row["score"] for row in self.group(result, "smq")["results"]}, {90})

    def test_empty_query_without_smq_level_yields_nothing(self):
        self.assertEqual(self.engine.search("", levels=("PT",)),
                         {"query": "", "groups": [], "count": 0, "total_count": 0, "next_offset": None})

    def test_blank_query_behaves_like_the_empty_one(self):
        self.assertEqual(self.search("   ")["groups"], self.search("")["groups"])  # stripped, then SMQ-only
        self.assertEqual(self.engine.search("   ", levels=("PT",))["groups"], [])
