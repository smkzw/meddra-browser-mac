# MDB功能覆盖矩阵

日期：2026-12-10（2026-07-02 版本随 0.3.0 重写后更新）

## 来源

- MedDRA官网 Browsers 页面：`https://www.meddra.org/browsers`
- MDB 4.1 Online User Guide：`https://mssotools.com/mssoweb/mdb/000343%20MDB4%20User%20Guide_4_1/content.htm`
- MDB 5.0 User Guide：`https://mssotools.com/mssoweb/mdb/mdb5_index.pdf`，仅用于交叉核对多版本/导入模式；本项目当前以MDB 4.1功能覆盖为主。

## 覆盖状态

「测试」一栏是 `backend/tests` 中的单元与接口测试，全部使用仓库内的合成词典；「实测」指在真实 MedDRA 29.1 双语词典上用浏览器逐项操作核对。

| MDB功能/交互 | 当前实现 | 验证方式 |
|---|---|---|
| 本地载入MedDRA文件 | 扫描本地MedDRA目录，自动发现各语言版本并合并为双语版本；每个版本一个紧凑索引快照，词典文件变化后自动重建 | `test_fixture_dictionary_yields_one_complete_release`、`test_merge_releases_combines_one_language_per_root_into_a_bilingual_release`、`test_scan_sources_visits_every_configured_root_in_order` |
| 版本选择 | 顶部版本下拉框，默认最新可用版本 | `test_default_selects_the_newest_usable_release`、`test_releases_list_fixture_version`；实测 29.1 与 29.0 来回切换 |
| 中文界面 | 所有导航、按钮、提示为中文 | 实测 |
| 英文/中文/双语显示和搜索 | 顶部中文/英文/双语切换，检索按显示语言进行 | `test_mode_en_ignores_chinese_names`、`test_mode_zh_ignores_english_names` |
| SOC层级浏览 | 左侧SOC树按 `intl_ord.asc` 官方顺序展示，可筛选、逐级展开；卡片逐级下钻 | `test_tree_soc_roots_follow_official_order`、`test_tree_children_of_a_soc_node`；实测 SOC→HLGT→HLT→PT→LLT |
| SMQ层级浏览 | 左侧SMQ树与子SMQ卡片，SMQ详情区展示子SMQ和内容术语 | `test_tree_smq_roots_and_children`、`test_smq_details_of_sub_smq`；实测 |
| 术语搜索结果分组 | 完全匹配、词序变体、同义词扩展、包含匹配、代码匹配、模糊候选、SMQ匹配；分组按最高分排序 | `test_exact_headache_hits_pt_only_at_score_100`、`test_word_order_variant_lands_in_lexical_at_94`、`test_contains_buried_match_scores_below_word_start`、`test_a_weak_synonym_expansion_follows_the_literal_hits` |
| 口语与错拼检索 | 临床口语中文映射、MDB4同义词替换、相邻字母颠倒 | `test_clinical_alias_touteng_finds_every_zh_headache_name`、`test_clinical_alias_xinhuang_finds_palpitations`、`test_chinese_synonym_group_rewrites_shidao_to_shiguan`、`test_transposed_letters_reach_91`；实测「心口疼」「拉肚子」「心梗」 |
| 代码查询 | 在搜索框输入代码；8位代码自动打开该术语详情 | `test_exact_code_match_scores_100`、`test_code_prefix_lists_every_pt_in_code_order`、`test_code_lookup_prefers_pt_over_shared_llt_code` |
| SOC过滤 | 搜索区SOC下拉过滤，含LLT继承父级PT的SOC | `test_soc_filter_keeps_primary_and_secondary_soc_terms`、`test_llt_inherits_parent_soc_in_filter` |
| 非当前LLT处理 | 默认列出并标注，可关闭；编码时不能作为正式编码 | `test_non_current_llt_is_listed_and_marked_by_default`、`test_non_current_llt_is_dropped_when_disabled`、`test_validate_pair_rejects_non_current_llt` |
| 打开详情 | 搜索结果、代码查询、树节点和卡片均可打开右侧详情；窄窗口为抽屉 | `test_details_pt_with_hierarchies_parents_children_smq`、`test_details_unknown_term_is_404`；实测 |
| Hierarchy Analysis | 详情区显示术语的全部层级路径，主SOC与次SOC分列，可导出CSV | `test_details_pt_with_hierarchies_parents_children_smq`；实测导出 |
| SMQ搜索 | 支持SMQ名称、SMQ代码、内容术语代码和SMQ说明 | `test_smq_search_by_name`、`test_smq_group_requires_the_smq_level` |
| SMQ Analysis | 详情区显示术语的SMQ成员关系、广义/狭义范围和状态 | `test_details_pt_with_hierarchies_parents_children_smq`；实测 |
| SMQ广义/狭义和非活动状态 | `smq_content.asc` 的 scope 1/2/0 映射为广义/狭义/子级SMQ，状态显示有效/非活动 | `test_smq_details_of_sub_smq`；实测 |
| SMQ导出 | SMQ详情区导出CSV，包含scope与status字段 | 实测导出 |
| 高级搜索 | 两个条件；包含、开头为、完全等于、结尾为；AND/OR/NOT；切换版本后自动重查 | `test_advanced_search_begins_operator`、`test_advanced_search_ends_operator`、`test_advanced_search_blank_conditions_match_nothing`；实测 |
| 同义词列表和开关 | 搜索选项可开关同义词表；设置页按同义词组预览中/英文同义词表 | `test_synonyms_chinese_sorted_by_group_then_phrase`、`test_include_synonyms_false_drops_the_synonym_group`；实测 |
| 忽略变音符号 | 搜索选项「忽略变音符号」 | `test_normalize_text_strips_diacritics_and_maps_beta`、`test_normalize_text_keeps_accents_when_asked` |
| 清除/取消 | 搜索中可取消；顶部按钮清空搜索与筛选 | 实测 |
| VCR/历史导航 | 历史抽屉保留最近100条操作；搜索区提供上一条/下一条 | 实测 |
| 复制术语/复制代码 | 详情区提供复制代码、复制术语按钮 | 实测 |
| Research Bin | 搜索结果、卡片和详情加入或移除，支持筛选、JSON/CSV导入导出、清空 | `test_export_csv_prepends_bom_and_disposition`、`test_export_csv_neutralizes_formula_cells`；实测导入导出 |
| 导出搜索结果 | 搜索结果与高级搜索结果导出CSV | 实测 |
| 模糊查询说明 | 模糊结果独立分组，显示分数、匹配字段和原因 | `test_fuzzy_score_returns_91_for_a_transposition`、`test_missing_letter_stays_above_the_fuzzy_threshold` |
| 批量编码审阅 | 导入CSV/XLSX/XLSM或粘贴列表；分批建议可取消重试；接受、改码、拒绝、重置；批量接受精确匹配；正式清单与异常清单两种导出 | `test_import_suggest_validate_export_workflow`、`test_suggest_marks_non_current_llt_for_review`、`test_validate_pair_rejects_parent_mismatch`、`test_export_bundle_splits_confirmed_from_exceptions`、`test_to_csv_neutralizes_formula_prefixes`；实测完整流程与两份导出文件内容 |
| 启动与分发 | Mac App、便携版复用同一启动器；同一目录只允许一个实例；原生模式随父进程退出；两个「第一步」启动文件都先回到自己的包目录再启动 | `test_portable_launch_announces_itself_and_shuts_down_cleanly`、`test_second_portable_launch_reuses_the_running_service`、`test_native_mode_reports_ready_and_exits_when_stdin_closes`、`test_mac_command_started_from_another_folder_runs_its_own_package`、`test_windows_batch_file_returns_to_its_own_folder_in_ascii_with_dos_line_endings`；实测 Mac App 构建、启动、搜索与退出（Apple 芯片原生运行；Intel 切片经 Rosetta 2 运行），便携版从主目录启动、入口页跳转、复用与退出 |
| 请求校验 | 仅本机回环地址与同源请求可用；未知路径、方法、无法解析的请求行都返回JSON | `test_unknown_api_path_is_404`、`test_wrong_method_is_405_with_allow_header`、`test_garbage_request_line_gets_json_400`、`test_http2_request_line_gets_json_505` |
| 安装盘与放行 | DMG 打开即是四步指引，随盘的《安装与配置指引》和「放行入口」；本地签名的 App 第一次打开一定被系统拦下，确认一次之后正常打开 | `test_no_page_keeps_an_unfilled_placeholder`、`test_the_window_layout_is_what_the_reference_library_writes`、`test_the_image_holds_the_guide_the_shortcut_and_a_sealed_app`、`test_the_second_prompt_is_confirmed_with_the_same_button_in_heading_and_text`；实测 macOS 27.0.1：Finder 窗口的背景与图标位置（独立窗口和标签页两种方式），被拦 → 「完成」→ 「放行入口」→ 「仍要打开」→ 启动，再次打开不再提示，`xattr` 的办法不出现提示 |

## 当前验收边界

- 自动测试使用合成词典（版本号 9.9），不依赖任何真实 MedDRA 文件；真实词典上的数字来自 `scripts/benchmark.py` 与人工实测。
- 不含RAG/LLM建议功能；所有搜索与编码建议来自本地词典、同义词表和确定性算法。
- 临床口语中文映射表用于检索和编码提示，未经医学团队逐条审阅；正式编码始终需要人工确认。
- Intel Mac 切片在构建机上经 Rosetta 2 跑通了启动、建索引和接口检查，未在真实 Intel 处理器的 Mac 上运行过。Windows 便携版只校验了启动文件、包内容与字节码，未在 Windows 上运行过。
- 安装与放行流程只在 macOS 27.0.1 上实测过，安装盘窗口的独立窗口和标签页两种方式都看过：从没打开过的安装盘第一次开成独立窗口时就是存的 752×608，没有侧边栏、工具栏、路径栏和状态栏；访达设成“以标签页打开”时，它开在现有窗口的标签页里，沿用那个窗口的边栏。同一个盘再打开时，Finder 恢复的是上次显示它的窗口，不再是盘里存的设置。macOS 12–26 的菜单和按钮名称、macOS 14 及更早的「右键 → 打开」、其他窗口宽度下的标签页都没有实测。应用没有 Developer ID 签名和公证，系统的安全提示无法靠打包方式避免。
- 测试中出现过“双击 DMG 时系统连安装盘一起拦下”，后来查明是并发的测试反复终止系统提示进程造成的：不打扰系统时连续六次都在一秒内挂载。常见问题里保留了去掉 DMG 下载标记的做法，它本身实测有效。
