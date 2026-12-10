"""Contract tests for ``meddra_browser.dictionary``: versions, release discovery, sources and snapshot paths."""

from __future__ import annotations

import json
import os
from hashlib import sha1
from pathlib import Path
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch

from . import fixture
from meddra_browser import dictionary as dic


class ParseVersionTests(unittest.TestCase):
    def test_parse_version_reads_common_release_folder_names(self) -> None:
        cases = {
            "MedDRA_29_0_English": "29.0",
            "ascii-290": "29.0",
            "28_1_CHN": "28.1",
            "28_Eng": "28.0",
            "MedDRA_9_9_Chinese": "9.9",
            "random folder": None,
        }
        for text, expected in cases.items():
            with self.subTest(text=text):
                self.assertEqual(dic.parse_version(text), expected)

    def test_normalize_version_keeps_major_minor_pairs_only(self) -> None:
        self.assertEqual(dic.normalize_version("29.0"), "29.0")
        self.assertEqual(dic.normalize_version(" MedDRA_29_1 "), "29.1")
        self.assertEqual(dic.normalize_version("9-10"), "9.10")
        self.assertEqual(dic.normalize_version("dev"), "dev")
        self.assertEqual(dic.normalize_version(None), "")

    def test_version_key_sorts_numerically_with_non_numeric_versions_last(self) -> None:
        versions = ["29.2", "dev", "28.1", "29.10"]
        self.assertEqual(sorted(versions, key=dic.version_key), ["28.1", "29.2", "29.10", "dev"])

    def test_version_slug_replaces_the_dot(self) -> None:
        self.assertEqual(dic.version_slug("9.9"), "9_9")
        self.assertEqual(dic.version_slug("29.10"), "29_10")


class InferLanguageTests(unittest.TestCase):
    def test_infer_language_reads_the_folder_names(self) -> None:
        cases = [
            (Path("/data/MedDRA_29_0_Chinese/MedAscii"), "zh"),
            (Path("/data/MedDRA_28_1_CHN/MedAscii"), "zh"),
            (Path("/data/MedDRA_29_0_English/MedAscii"), "en"),
            (Path("/data/MedAscii"), "en"),
            (Path("/data/ascii-290"), "zh"),
            (Path("/data/unknown"), None),
        ]
        for path, expected in cases:
            with self.subTest(path=str(path)):
                self.assertEqual(dic.infer_language(path), expected)

    def test_infer_language_from_content_reads_the_soc_text(self) -> None:
        with TemporaryDirectory() as tmp:
            zh, en, plain = Path(tmp) / "zh", Path(tmp) / "en", Path(tmp) / "plain"
            for folder, text in ((zh, "90000001$心脏器官疾病$\n"), (en, "90000001$Cardiac disorders$\n"),
                                 (plain, "90000001$90000002$\n")):
                folder.mkdir()
                (folder / "soc.asc").write_text(text, encoding="utf-8")
            self.assertEqual(dic.infer_language_from_content(zh), "zh")
            self.assertEqual(dic.infer_language_from_content(en), "en")
            self.assertEqual(dic.infer_language_from_content(plain), None)
            self.assertEqual(dic.infer_language_from_content(Path(tmp) / "missing"), None)


class DiscoveryTests(unittest.TestCase):
    def test_fixture_dictionary_yields_one_complete_release(self) -> None:
        with fixture.Dictionary(sources=False) as root:
            releases = dic.discover_releases(root)
            self.assertEqual([release.version for release in releases], ["9.9"])
            release = releases[0]
            self.assertEqual(release.languages, ("en", "zh"))
            self.assertEqual(release.complete, True)
            self.assertEqual(release.conflicts, ())
            self.assertEqual(release.root, root)
            self.assertEqual(release.dirs, (("en", root / "MedDRA_9_9_English" / "MedAscii"),
                                            ("zh", root / "MedDRA_9_9_Chinese" / "MedAscii")))
            data = release.as_dict()
            self.assertEqual(data["available_languages"], ["en", "zh"])
            self.assertEqual(data["missing_languages"], [])
            self.assertEqual(data["complete"], True)
            self.assertEqual(data["usable"], True)
            self.assertNotIn("source_conflicts", data)

    def test_second_chinese_only_release_sorts_after_and_stays_incomplete(self) -> None:
        with TemporaryDirectory() as tmp:
            root = fixture.make_dictionary(tmp, synonyms=False, second=True)
            releases = dic.discover_releases(root)
            self.assertEqual([release.version for release in releases], ["9.9", "9.8"])
            data = releases[1].as_dict()
            self.assertEqual(releases[1].languages, ("zh",))
            self.assertEqual(data["complete"], False)
            self.assertEqual(data["available_languages"], ["zh"])
            self.assertEqual(data["missing_languages"], ["en"])

    def test_duplicate_language_folders_flag_a_conflict_and_prefer_the_shallower_medascii(self) -> None:
        with TemporaryDirectory() as tmp:
            root = Path(tmp)
            shallow = fixture.write_release(root / "top", "9.9", ("English",)) / "MedDRA_9_9_English" / "MedAscii"
            fixture.write_release(root / "a" / "b", "9.9", ("English",))
            release = dic.discover_releases(root)[0]
            self.assertEqual(release.version, "9.9")
            self.assertEqual(release.conflicts, ("en",))
            self.assertEqual(release.as_dict()["source_conflicts"], ["en"])
            self.assertEqual(release.dirs, (("en", shallow),))

    def test_official_medascii_leaf_beats_an_equally_deep_plain_copy(self) -> None:
        with TemporaryDirectory() as tmp:
            root = Path(tmp)
            official = fixture.write_release(root / "first", "9.9", ("English",)) / "MedDRA_9_9_English" / "MedAscii"
            fixture.write_release(root / "second", "9.9", ("English",))
            (root / "second" / "MedDRA_9_9_English" / "MedAscii").rename(root / "second" / "MedDRA_9_9_English" / "data")
            release = dic.discover_releases(root)[0]
            self.assertEqual(release.conflicts, ("en",))
            self.assertEqual(release.dirs, (("en", official),))


class SourceScanTests(unittest.TestCase):
    def test_scan_sources_visits_every_configured_root_in_order(self) -> None:
        with TemporaryDirectory() as tmp:
            first = fixture.write_release(Path(tmp) / "one", "9.9", ("English",))
            second = fixture.write_release(Path(tmp) / "two", "9.9", ("Chinese",))
            missing, empty = Path(tmp) / "missing", Path(tmp) / "empty"
            empty.mkdir()
            env_value = os.pathsep.join([str(first), str(second), str(missing), str(empty)])
            with patch.dict(os.environ, {"MEDDRA_SOURCE_ROOT": env_value, "MEDDRA_BROWSER_STATE_DIR": str(Path(tmp) / "state"),
                                         "MEDDRA_DISTRIBUTION_MODE": ""}):
                scans = dic.scan_sources()
            self.assertEqual([root for root, _ in scans], [first, second, missing, empty])
            self.assertEqual([len(releases) for _, releases in scans], [1, 1, 0, 0])

    def test_merge_releases_combines_one_language_per_root_into_a_bilingual_release(self) -> None:
        with TemporaryDirectory() as tmp:
            first = fixture.write_release(Path(tmp) / "one", "9.9", ("English",))
            second = fixture.write_release(Path(tmp) / "two", "9.9", ("Chinese",))
            with patch.dict(os.environ, {"MEDDRA_SOURCE_ROOT": os.pathsep.join([str(first), str(second)]),
                                         "MEDDRA_BROWSER_STATE_DIR": str(Path(tmp) / "state"),
                                         "MEDDRA_DISTRIBUTION_MODE": ""}):
                merged = dic.merge_releases(dic.scan_sources())
            self.assertEqual([release.version for release in merged], ["9.9"])
            release = merged[0]
            self.assertEqual(release.languages, ("en", "zh"))
            self.assertEqual(release.complete, True)
            self.assertEqual(release.conflicts, ())
            self.assertEqual(release.root, first)
            self.assertEqual(release.dirs, (("en", first / "MedDRA_9_9_English" / "MedAscii"),
                                            ("zh", second / "MedDRA_9_9_Chinese" / "MedAscii")))

    def test_first_configured_root_wins_for_the_same_version_and_language(self) -> None:
        with TemporaryDirectory() as tmp:
            first = fixture.write_release(Path(tmp) / "one")
            second = fixture.write_release(Path(tmp) / "two")
            with patch.dict(os.environ, {"MEDDRA_SOURCE_ROOT": os.pathsep.join([str(first), str(second)]),
                                         "MEDDRA_BROWSER_STATE_DIR": str(Path(tmp) / "state"),
                                         "MEDDRA_DISTRIBUTION_MODE": ""}):
                merged = dic.merge_releases(dic.scan_sources())
            self.assertEqual([release.version for release in merged], ["9.9"])
            release = merged[0]
            self.assertEqual(release.root, first)
            self.assertEqual(release.dirs, (("en", first / "MedDRA_9_9_English" / "MedAscii"),
                                            ("zh", first / "MedDRA_9_9_Chinese" / "MedAscii")))
            self.assertEqual(release.conflicts, ())


class SourceStatusTests(unittest.TestCase):
    def test_status_reports_configured_sources_without_local_paths(self) -> None:
        with TemporaryDirectory(prefix="meddra-status-") as tmp:
            root = fixture.make_dictionary(tmp, synonyms=False)
            missing = Path(tmp) / "missing-root"
            with patch.dict(os.environ, {"MEDDRA_SOURCE_ROOT": os.pathsep.join([str(root), str(missing)]),
                                         "MEDDRA_BROWSER_STATE_DIR": str(Path(tmp) / "state"),
                                         "MEDDRA_DISTRIBUTION_MODE": ""}):
                status = dic.source_status(dic.scan_sources())
            self.assertEqual([row["id"] for row in status], ["source-1", "source-2"])
            first, second = status
            self.assertEqual(set(first), {"id", "label", "exists", "release_count", "releases"})
            self.assertEqual(first["exists"], True)
            self.assertEqual(first["release_count"], 1)
            self.assertEqual(first["label"], "MedDRA 9.9")
            self.assertEqual(first["releases"][0]["version"], "9.9")
            self.assertEqual(second["exists"], False)
            self.assertEqual(second["release_count"], 0)
            self.assertEqual(second["label"], "未识别到MedDRA版本")
            self.assertEqual(second["releases"], [])
            text = json.dumps(status, ensure_ascii=False)
            self.assertNotIn(str(root), text)
            self.assertNotIn(str(missing), text)
            self.assertNotIn("missing-root", text)


class SelectReleaseTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        cls._tmp = TemporaryDirectory()
        cls.releases = dic.discover_releases(fixture.make_dictionary(cls._tmp.name, synonyms=False, second=True))

    @classmethod
    def tearDownClass(cls) -> None:
        cls._tmp.cleanup()

    def test_default_selects_the_newest_usable_release(self) -> None:
        self.assertEqual(dic.select_release(self.releases).version, "9.9")
        self.assertEqual(dic.select_release(self.releases).dirs, self.releases[0].dirs)

    def test_explicit_versions_are_normalized_before_matching(self) -> None:
        self.assertEqual(dic.select_release(self.releases, "9.8").version, "9.8")
        self.assertEqual(dic.select_release(self.releases, " 9.9 ").version, "9.9")

    def test_unknown_version_or_empty_list_raises_with_a_readable_message(self) -> None:
        with self.assertRaisesRegex(ValueError, "未找到 MedDRA 7.0"):
            dic.select_release(self.releases, "7.0")
        with self.assertRaisesRegex(ValueError, "未发现可用的MedDRA ASCII词典目录"):
            dic.select_release([])


class SnapshotPathTests(unittest.TestCase):
    def test_complete_release_maps_to_one_file_per_version(self) -> None:
        release = dic.Release("9.9", (("en", Path("/dicts/en")), ("zh", Path("/dicts/zh"))), Path("/dicts"))
        with patch.dict(os.environ, {"MEDDRA_BROWSER_STATE_DIR": "/tmp/meddra-state"}):
            self.assertEqual(dic.snapshot_path(release), Path("/tmp/meddra-state/meddra_9_9.mdx"))

    def test_single_language_release_hashes_its_folders_into_the_name(self) -> None:
        with TemporaryDirectory() as tmp:
            root = fixture.make_dictionary(tmp, synonyms=False, second=True)
            release = dic.select_release(dic.discover_releases(root), "9.8")
            with patch.dict(os.environ, {"MEDDRA_BROWSER_STATE_DIR": str(Path(tmp) / "state")}):
                path = dic.snapshot_path(release)
                token = sha1("|".join(str(folder) for _, folder in release.dirs).encode("utf-8")).hexdigest()[:8]
                self.assertEqual(path.name, f"meddra_9_8_zh_{token}.mdx")
                self.assertEqual(dic.snapshot_path(release), path)
                elsewhere = dic.Release("9.8", (("zh", Path("/dicts/elsewhere")),), root)
                self.assertNotEqual(dic.snapshot_path(elsewhere).name, path.name)


class SynonymFileTests(unittest.TestCase):
    def test_finds_both_language_lists_beside_the_release(self) -> None:
        with fixture.Dictionary(sources=False) as root:
            found = dic.synonym_files(dic.discover_releases(root)[0])
            self.assertEqual(set(found), {"en", "zh"})
            self.assertEqual(found["en"], root / "MDB4" / "meddra_synonym_english.asc")
            self.assertEqual(found["zh"], root / "MDB4" / "meddra_synonym_chinese.asc")

    def test_environment_root_takes_priority_over_the_release(self) -> None:
        with TemporaryDirectory() as tmp:
            custom = Path(tmp) / "custom"
            custom.mkdir()
            (custom / "meddra_synonym_english.asc").write_text("bleed$bleed$105$\n", encoding="utf-8")
            with fixture.Dictionary(sources=False) as root:
                release = dic.discover_releases(root)[0]
                with patch.dict(os.environ, {"MEDDRA_SYNONYM_ROOT": str(custom)}):
                    found = dic.synonym_files(release)
            self.assertEqual(found, {"en": custom / "meddra_synonym_english.asc"})

    def test_without_any_lists_the_result_is_empty(self) -> None:
        with fixture.Dictionary(synonyms=False, sources=False) as root:
            self.assertEqual(dic.synonym_files(dic.discover_releases(root)[0]), {})


class SourceSignatureTests(unittest.TestCase):
    def test_signature_is_stable_until_a_source_or_synonym_file_changes(self) -> None:
        with fixture.Dictionary(sources=False) as root:
            release = dic.discover_releases(root)[0]
            synonyms = dic.synonym_files(release)
            first = dic.source_signature(release, synonyms)
            self.assertEqual(first, dic.source_signature(release, synonyms))
            soc = root / "MedDRA_9_9_English" / "MedAscii" / "soc.asc"
            soc.write_text(soc.read_text(encoding="utf-8") + "90000099$Extra disorder$\n", encoding="utf-8")
            second = dic.source_signature(release, synonyms)
            self.assertNotEqual(second, first)
            os.utime(soc, (1_000_000_000, 1_000_000_000))  # mtime alone invalidates the index too
            third = dic.source_signature(release, synonyms)
            self.assertNotEqual(third, second)
            synonym = synonyms["zh"]
            synonym.write_text(synonym.read_text(encoding="utf-8") + "心$心$101$\n", encoding="utf-8")
            self.assertNotEqual(dic.source_signature(release, synonyms), third)


class AddSourceRootTests(unittest.TestCase):
    def test_added_roots_are_persisted_newest_first_and_readable(self) -> None:
        with TemporaryDirectory() as tmp:
            root_one = fixture.make_dictionary(tmp, synonyms=False)
            root_two = fixture.write_release(Path(tmp) / "second-dict", "27.0", ("English",))
            state = Path(tmp) / "state"
            with patch.dict(os.environ, {"MEDDRA_BROWSER_STATE_DIR": str(state), "MEDDRA_SOURCE_ROOT": "",
                                         "MEDDRA_DISTRIBUTION_MODE": ""}):
                self.assertEqual(dic.add_source_root(str(root_one)), root_one.resolve())
                self.assertEqual(dic.load_roots(), [root_one.resolve()])
                self.assertEqual(dic.add_source_root(str(root_two)), root_two.resolve())
                self.assertEqual(dic.load_roots(), [root_two.resolve(), root_one.resolve()])
                self.assertEqual(json.loads(dic.roots_file().read_text(encoding="utf-8")),
                                 [{"path": str(root_two.resolve())}, {"path": str(root_one.resolve())}])
                self.assertEqual(dic.add_source_root(str(root_one)), root_one.resolve())  # re-adding moves it to the front
                self.assertEqual(dic.source_roots(), [root_one.resolve(), root_two.resolve()])
                self.assertEqual([item.name for item in state.iterdir()], ["source_roots.json"])  # no staging leftovers

    def test_missing_or_dictionary_free_folders_are_rejected(self) -> None:
        with TemporaryDirectory() as tmp:
            plain = Path(tmp) / "plain"
            plain.mkdir()
            with patch.dict(os.environ, {"MEDDRA_BROWSER_STATE_DIR": str(Path(tmp) / "state"), "MEDDRA_SOURCE_ROOT": "",
                                         "MEDDRA_DISTRIBUTION_MODE": ""}):
                with self.assertRaisesRegex(ValueError, "目录不存在"):
                    dic.add_source_root(str(Path(tmp) / "missing"))
                with self.assertRaisesRegex(ValueError, "未在所选文件夹"):
                    dic.add_source_root(str(plain))
                self.assertEqual(dic.load_roots(), [])


class FallbackDictionaryTests(unittest.TestCase):
    def test_free_mac_mode_adds_the_app_dictionaries_folder(self) -> None:
        with TemporaryDirectory() as tmp:
            state = Path(tmp) / "data"
            env = {"MEDDRA_BROWSER_STATE_DIR": str(state), "MEDDRA_DISTRIBUTION_MODE": "free_mac", "MEDDRA_SOURCE_ROOT": ""}
            with patch.dict(os.environ, env), patch.object(dic.sys, "platform", "darwin"):
                expected = state.parent / "dictionaries"
                self.assertEqual(dic.fallback_dictionary_dir(), expected)
                self.assertEqual(dic.source_roots(), [expected])

    def test_other_distribution_modes_have_no_fallback(self) -> None:
        with TemporaryDirectory() as tmp:
            env = {"MEDDRA_BROWSER_STATE_DIR": str(Path(tmp) / "data"), "MEDDRA_SOURCE_ROOT": ""}
            for mode in ("", "portable", "local"):
                with patch.dict(os.environ, {**env, "MEDDRA_DISTRIBUTION_MODE": mode}), \
                        patch.object(dic.sys, "platform", "darwin"):
                    self.assertEqual(dic.fallback_dictionary_dir(), None)


class IterDictionaryDirsTests(unittest.TestCase):
    def test_walk_skips_hidden_and_build_folders_and_stops_at_ascii_leaves(self) -> None:
        with TemporaryDirectory() as tmp:
            root = Path(tmp)
            leaf = root / "real" / "MedAscii"
            leaf.mkdir(parents=True)
            (leaf / "soc.asc").write_text("90000001$Cardiac disorders$\n", encoding="utf-8")
            (leaf / "nested").mkdir()
            (leaf / "nested" / "soc.asc").write_text("deeper$\n", encoding="utf-8")
            for name in (".hidden", "node_modules", "__pycache__", "qa-worktrees"):
                junk = root / name / "inner"
                junk.mkdir(parents=True)
                (junk / "soc.asc").write_text("junk$\n", encoding="utf-8")
            checkout = root / "meddra-browser-mac"
            (checkout / ".git").mkdir(parents=True)
            (checkout / "frontend").mkdir()
            (checkout / "MedAscii").mkdir()
            (checkout / "MedAscii" / "soc.asc").write_text("inside$\n", encoding="utf-8")
            self.assertEqual(list(dic.iter_dictionary_dirs(root)), [leaf])


class StateDirTests(unittest.TestCase):
    def test_environment_value_wins_and_expands_the_home_mark(self) -> None:
        with patch.dict(os.environ, {"MEDDRA_BROWSER_STATE_DIR": "~/meddra-state"}):
            self.assertEqual(dic.state_dir(), Path.home() / "meddra-state")

    def test_unset_or_empty_value_falls_back_to_the_repository_data_folder(self) -> None:
        with patch.dict(os.environ, {"MEDDRA_BROWSER_STATE_DIR": ""}):
            self.assertEqual(dic.state_dir(), dic.ROOT / "backend" / "data")
        with patch.dict(os.environ, {}):
            os.environ.pop("MEDDRA_BROWSER_STATE_DIR", None)
            self.assertEqual(dic.state_dir(), dic.ROOT / "backend" / "data")


class LevelConstantsTests(unittest.TestCase):
    def test_search_levels_and_labels_cover_every_level(self) -> None:
        self.assertEqual(dic.LEVELS, ("SOC", "HLGT", "HLT", "PT", "LLT"))
        self.assertEqual(dic.SEARCH_LEVELS, ("SOC", "HLGT", "HLT", "PT", "LLT", "SMQ"))
        self.assertEqual(set(dic.LEVEL_LABELS), set(dic.SEARCH_LEVELS))
        self.assertEqual(dic.LEVEL_LABELS["SOC"], "系统器官分类")
        self.assertEqual(dic.LEVEL_LABELS["PT"], "首选语")
        self.assertEqual(dic.LEVEL_LABELS["SMQ"], "标准MedDRA查询")


if __name__ == "__main__":
    unittest.main()
