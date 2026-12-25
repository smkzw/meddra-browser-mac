# M2-A / M2-B 实施与验收状态

2026-12-25；分支 `smkzw/meddra-swift-rebuild`；工作树 `/Users/smkzw/orca/workspaces/meddra-browser-mac/meddra-swift-rebuild`。

**M2-B 批量编码后端已完成，可交接 Neon 构建原生 UI。** 新增 ListingParser、XLSXParser、CodingSession、DraftPack、CSVExporter；完整接口已在 core-api.md 冻结。没有改动 M2-A 索引或检索算法。

按本次授权，M2-A 已知的单次建库耗时与完整查询峰值内存缺口不再作为 M2-B 阻塞项；保留原实测，不把它们改写成达标。完整 SwiftUI/AppKit 界面、可用性/视觉验收、.app/DMG 打包仍由后续阶段完成。

## M2-A 已交付实现

- MEDDRAX2 格式 2：双语五级术语列、父 PT/主 SOC、完整关系与主/次路径、官方 SOC 顺序、SMQ metadata 和成员七列、SMQ 反查、MDB4 确定性同义词组。
- 映射倒排：raw/n-gram、全拼/首字母/模糊音、英美/词元、中文二字文档频数；二分查键时不解包全量术语。键池与 posting 值池分离以降低无关页访问。
- 最近两个版本的 MedDRALibrary actor，后台构建、进度、取消、来源签名复核、缓存路径保护。
- C0–C7 临床查询、高级 AND/OR/NOT、层级/SOC/当前状态/变音符过滤、复合事件原词优先及子项候选、严格精确批量接受标记。
- L1 78 条（原审计 72 条加补充）、L2 123 条、L3 26 条结构化警示、7 条趋势入口；英美词形 88 对；压缩拼音 6,780 字，含医学多音字。
- 官方格式文档复核确认 SMQ term_level=4 PT / 5 LLT / 0 子 SMQ，修正旧技能说明中的歧义；category/weight/status 全保留。
- 接口、线程模型、过滤语义与分页边界见 core-api.md；评测口径见 golden-evaluation.md。

## M2-A 历史独立进程实测

环境：Apple Swift 6.4.4、arm64、macOS 27.2.1。运行 `python3 scripts/benchmark_m2a.py <词典总目录> --test`。完整 stdout 见 benchmark-m2a.log。

| 项目 | 实测 | 目标/结论 |
|---|---:|---|
| 29.1 双语术语数 | 121,106 | 实际来源 |
| 完整 .mdx2 体积 | 78,103,332 字节 | 含全部倒排与关系 |
| 独立构建 | 6.377048 秒 | **未达 <3 秒** |
| 独立构建进程峰值 RSS | 610,664,448 字节 | 仅构建，不计入 reader |
| 只加载 reader 耗时 | 3.239036 ms | 达 <20 ms |
| 只加载 reader 进程峰值 RSS | 9,584,640 字节 | 达 <50 MB |
| 读取并执行 120 查询进程峰值 RSS | 61,587,456 字节 | **完整查询工作负载未达 <50 MB** |
| 查询中位数 / P95 | 1.340985 / 7.732034 ms | P95 达 <15 ms |
| Recall@1 | 104/105 = 99.0476% | 达 ≥85% |
| Recall@5 | 105/105 = 100% | 达 ≥96% |
| MRR | 0.992857 | 达 ≥0.90 |
| 复合事件漏检 | 0/15 | 达 0% |
| 不允许精确接受的查询出现误放行 | 0/93 | 达 0% |

120 条共 8 类，每类 15 条；排序指标使用 105 条非复合项，复合项独立统计，延迟使用全部 120 条。该集是开发过程中使用的回归评测集，**不是独立医学专家盲审或未见过的留出集**。当前唯一非第一名期望项为「高钾」，其诊断参考排第 4 位；L3 仍带核对提示，没有进入精确批量接受。

## M2-A 已接受的性能边界

已优化 ASCII/纯汉字规范化、SMQ 描述预处理、候选编辑距离开销、IDF 频数压缩、posting 去重及键/值池局部性。独立构建从约 8.6 秒降至 6.38 秒，P95 从约 45 ms 降至 7.73 ms。

最终阶段计时：源读取约 0.78 秒；至临床倒排完成累计 4.31 秒；关系/SMQ/同义词及 posting 整理至 5.34 秒；排序编码和原子写入至 6.37 秒。主要瓶颈仍是 Swift 字符串派生和倒排装配、全表排序与输出分配。

完整查询 RSS 仍超过 50 MB。当前映射文件约 78.1 MB，查询访问分散的键、posting 和术语页，另含语言学资源和候选工作内存；不能用只加载 reader 的 9.58 MB 掩盖该缺口。本次协调者明确接受该边界，不继续以压缩布局优化扩大 M2-B 范围。

## M2-A 历史验证与保护

- `swift build && swift test` 调试构建通过；默认 13 项中 2 项真实词典检查按环境跳过。
- 最终带真实词典环境的 `swift test -c release`：**13 项全部通过、零跳过**。覆盖官方序、主/次路径、分页、SMQ Category/活动过滤/父 SMQ 反查/CSV、双版本缓存和取消、同义词确定性、重复当前 LLT、大小写/代码精确接受限制、拼音错字、缩写边界、检验 SOC、变音符、高级布尔、L3 警示及 Token 防漂移。
- 最终基准前后 **138 个 ASC** 的 SHA-256、尺寸和纳秒修改时间完全一致；脚本临时缓存自动删除，早期手工创建的基准缓存也已清理。
- 回归中曾发现测试共享缓存被先行测试删除，已改为独立测试构建子目录；曾发现 UUID 路径误识别版本导致同义词漏检，已收紧版本解析并加回归。
- 没有 push、远端分支/Tag 变更或 /Applications 写入。M0 本地收口与上轮 99cd032 保持不变。

## M2-B 新增实现

- 安全只读 ZIP/XML：Store/Deflate、ZIP64、data descriptor、UTF-8/CP437 名称、CRC/尺寸验证；XML 流式解压、不写磁盘、不执行宏/公式。拒绝 DOCTYPE/XXE、路径穿越、外部表格关系、重复部件、加密、符号链接和超限数据。
- CSV/TSV 按字节逐单元格解析，UTF-8 验证不创建整份解码字符串，GB18030 回退；BOM、引号内换行、双引号转义、中文无 Sheet 前缀兜底及双行表头。
- 映射候选完整保留列坐标，可用完整替换配置增删待编码列/溯源列；已识别隐私列值在行缓存中丢弃、不可手工恢复。限制 512 MiB、40 Sheet、200,000 行/Sheet、20,000 唯一术语、100,000 出现次数。
- CodingSession actor 绑定版本/签名；后台分块建议/进度/取消；所有建议保持待审，独立统计人工决定。活动 reader 变更后锁定修改与 CSV 导出；批量精确接受重查四重条件；人工决定核验当前 LLT、父 PT、主 SOC。
- 复合事件保留原行，直接接受被拒绝；querySplit 在异常清单展示所有子项参考。明确人工改码需填写依据，不自动拆行。
- Schema 1 草稿仅显式编解码，无自动落盘；严格字段/结构/隐私/身份验证，错版/错签名返回可恢复预览；恢复会话再次查验代码。显式 restarting 丢弃旧决定，以新身份保留原话重新审阅。
- 正式编码/异常清单分离，每个原始单元格出现位置一条；UTF-8 BOM、公式中和、独立版本与签名列、原样备注。

## M2-B 验证

最终实测日志：`contracts/benchmark-m2b.log`；日期 2026-12-25；相同 Swift/macOS 环境。

- `swift build && swift test`：26 项，默认环境下 3 项真实词典测试按预期跳过，其余全部通过。
- 带真实 29.1 索引及源词典环境的 `swift test -c release`：**26 项全部通过，0 失败，0 跳过**。新增真实词典批量建议/精确接受/复合质疑/草稿回导/双 CSV 往返测试；输入使用合成 Listing，无真实受试者资料。
- 新增 13 项测试：CSV/GB18030/双行表头/中文兜底；共享/内联/富文本/空列/数字/布尔；Store/Deflate/ZIP64/descriptor/CRC/CP437；40 Sheet 和数量限制；DOCTYPE/XXE/UTF-16 注入/路径/外部关系/重复部件拒绝；映射增删与隐私过滤；精确四条件、锁版、非当前及父 PT 伪造拒绝；建议取消/进度/不覆盖决定；复合保留原行；草稿同版恢复/错版预览/敏感字段和 PT/SOC 篡改拒绝/重新审阅；双 CSV/公式中和/纯备注。
- Token 防漂移、M2-A 合成词典/黄金集/源路径保护/层级/SMQ/高级查询测试全部保留通过；未修改索引或检索生产代码。
- 基准前后 **138 个源 ASC 的 SHA-256、尺寸和纳秒 mtime 完全一致**。TemporaryDirectory 正常清理；复查系统临时目录中 `meddra-m2a-*` 为零。

| 同口径独立进程复测 | M2-B 最终实测 |
|---|---:|
| .mdx2 大小 | 78,103,332 字节 |
| 独立建库耗时 / 峰值 RSS | 6.623393 秒 / 618,545,152 字节 |
| 独立只读 reader 加载 / 峰值 RSS | 3.762960 ms / 9,633,792 字节 |
| 120 查询进程峰值 RSS | 63,537,152 字节 |
| 查询中位数 / P95 | 1.240015 / 7.871032 ms |
| Recall@1 / Recall@5 | 104/105 = 99.0476% / 105/105 = 100% |
| MRR | 0.992857 |
| 复合漏检 / 不允许接受项误放行 | 0/15 / 0/93 |

质量指标与 M2-A 一致，P95 仍小于 15 ms；单条冷查询 Headache 为 19.16 ms，不隐去该尾部样本。建库和完整工作负载 RSS 仍超过原始 3 秒/50 MB 目标，按本次明确授权接受，不另做性能冲刺。独立 reader 与整个 XCTest 进程内存分开报告；日志中的 MDX2_BASELINE 是综合测试进程，不能替代独立 reader 内存。

## 交接与未验证边界

- core-api.md 覆盖发现/多版本库、检索/高级搜索、层级/SMQ、列映射、批量审阅、草稿、CSV、规则检视、Token 与线程模型。UI 切换词典必须调用已打开会话的 updateActiveDictionary；所有保存动作由 UI 显式执行。
- ZIP 兼容性测试使用真实 OPC 结构的程序构造 XLSX/XLSM 包，覆盖所述 ZIP 变体；没有声称逐一安装并验证 Excel/WPS/Numbers 等全部厂商版本。日期样式不格式化，数字单元格保留原数值；公式只取已有缓存值。
- 隐私过滤基于中文/英文表头及 OID，不是自由文本脱敏服务。原始文件/共享字符串解析缓冲短暂包含输入值，返回的行结构、溯源、草稿与 CSV 不包含已识别隐私列值。备注和原话中的个人信息需要输入侧审阅。
- 120 条查询是开发回归集，不是独立医学专家盲审。建议、分数与通过测试均不能替代人工医学审阅。
- 后续仅剩 Neon 原生 UI 与视觉验收，以及之后的打包/全量应用验证；M2-B 后端无占位实现。没有 push、Tag/远端改动或 /Applications 写入。

## M3 原生 SwiftUI + AppKit 界面与实机视觉验收

2026-12-25；分支 `smkzw/meddra-swift-rebuild`；零第三方 SwiftPM 依赖；未修改 `Sources/MedDRACore/`、`Tests/MedDRACoreTests/`、`ThemeTokens.swift`、`scripts/dmg/tokens.css` 或 `Package.swift`。

### 已交付模块

- **主题与原子组件（`Sources/MedDRAApp/Theme/`）**：`AppTheme.swift`（单源解析 `ThemeTokens` 的浅/深色、四档圆角、系统无衬线 + 等宽 `tabular-nums`、MedDRA 五级暖棕与 SMQ 岩蓝、P0–P3/OK 告警色）、`MedDRALocalization.swift`（全中文临床文案映射，消除裸露英文枚举）、`DesignComponents.swift`（矢量琥珀白线家族微标、`GlassSurface` 按系统版本自动切 macOS 26 `.glassEffect(.regular)` / `.regularMaterial` + 1px rim、`DataReadingSurface` 高散射纯净阅读面、`LevelBadge`/`SMQBadge`/`CodeChip`/`PrimarySOCChip`/`SeverityBadge`/单主 CTA 按钮层级/`ToastOverlay`）。
- **状态与隐私安全（`Sources/MedDRAApp/State/`）**：`AppPreferences.swift`、`AppState.swift`（对接 `MedDRALibrary`，默认缓存目录 `~/Library/Caches/MedDRABrowser/`，支持 `MEDDRA_CACHE_DIR`/`MEDDRA_SOURCE_ROOT` 环境变量；仅持久化非敏感偏好与收藏代码；切版同步通知 `CodingSession.updateActiveDictionary` 并清零 `Browse` 树缓存与面包屑栈；`UITermPage`/`UIBuildProgress`/`UISuggestionProgress` 为 UI 层轻量包装，不改动后端内部构造器）。
- **融合玻璃顶栏与窗口骨架（`Sources/MedDRAApp/Shell/` 与 `MedDRAAppMain.swift`）**：`WindowBridge.swift`（`.hiddenTitleBar`、外观切换、未保存修改关闭/退出原生 `NSAlert` 保护、快捷键与批量编码单键 `A/E/R/U/D/O`）、`MergedToolbarView.swift`（54pt 单行玻璃顶栏）、`RootWindowView.swift`（支持文件拖拽导入、弹层与 Toast）。
- **三大核心工作区与辅助面板（`Sources/MedDRAApp/Views/`）**：
  - `EmptyLibraryView.swift`：无词典空态引导卡（单一深钴蓝主按钮）与构建进度条/取消。
  - `SearchWorkspaceView.swift`：临床智能检索与布尔高级搜索（共享层级/SOC/变音符/非当前过滤条均实时传入 `SearchOptions`）、150 ms 防抖与取消、`QueryPlan.removedModifiers` 提示条、`CompoundAlert` 复合不良事件警示卡与子项候选、C0–C7 分组高密度纯净列表。
  - `BrowseWorkspaceView.swift`：官方序（`intl_ord`）SOC 5 级树懒加载（50/页）与可搜索 SMQ 列表、面包屑与无主按钮下钻卡片网格；SMQ 模式下避免左右双栏重复展示同一 SMQ，点击成员术语在右侧联动检查器。
  - `TermInspectorView.swift`（含 `SMQDetailView`）：4 列固定横排统计（`<340pt` 自动规整折为 `2×2`）、主/次 SOC 层级路径、直接子级分页、SMQ 反查；SMQ 详情含范围/Category/活动筛选、完整 `Category` 列与成员 CSV 导出。
  - `CodingWorkspaceView.swift`、`ColumnMapperSheet.swift`、`RecodeSheet.swift`、`DraftMismatchSheet.swift`：严格单主 CTA 切换（无会话「导入 Data Listing」，有已编码记录后「导出正式编码清单」）、锁版 `P0` 警示条与一键切回、可展开出现位置（隐私列屏蔽不出现）、复合事件禁用一键接受并支持质疑拆分或填据改码、四重条件批量接受确认 Sheet、列映射配置、受控 `.meddra-draft.json` 草稿包错版预览与重新审阅、双 CSV 分离导出。
  - `CommandPaletteSheet.swift`（`⌘K`）、`BinAndHistorySheet.swift`（`⌘4`/`⌘5`）、`SettingsSheet.swift`（`⌘,` 含只读 `ClinicalLinguistics.rules` 检视器与缓存管理）。
- **DMG 视觉模板（`scripts/dmg/`）**：更新 `background.html` 与 `guide.html`，引入 `tokens.css`，彻底移除暖纸色、旧砖红、`.patch` 白块遮盖与 `border-left` 色条，文案更新为原生 macOS 14+ 工作站指引（注明 Windows 便携用户可沿用 `v0.3.3` Release）。

### 构建、测试与深/浅双色实机截图验收

- **Token 防漂移**：`python3 scripts/sync_tokens.py --check` 返回 `TOKENS_OK`。
- **构建**：`swift build`（Debug）与 `swift build -c release --product MedDRAApp`（Release）均通过，最终 Release 0 错误 0 警告。
- **测试**：`swift test` 26 项执行、0 失败（默认环境下 3 项真实词典测试按预期跳过，未改动后端源码）。
- **实机截图验收（MedDRA 29.1 只读目录 + 独立临时缓存，合成临床 Listing CSV 含隐私列 `患者姓名`）**：共截取 6 张 Retina PNG 并逐张调用 `read_file` 目视复核，位于 `/Users/smkzw/Library/Application Support/orca/agy-sessions/1fe5968106cf166a90184fb48acd3554/brain/fd86b50c-40f1-4c41-9507-23e11475b1ef/scratch/screenshots/`：
  - `01-search-compound-light.png`（浅色：临床检索 `恶心呕吐`，P0 复合警示分项卡 + C5 结果 + 4 格统计检查器）
  - `02-search-fuzzy-dark.png`（深色：冷曜石 `右侧轻度膝关节疼痛` 修饰语剥离 + C3 结果 + 检查器）
  - `03-browse-tree-light.png`（浅色：官方序 5 级树 + 面包屑 + 无主按钮下钻卡片 + 2410 路径检查器）
  - `04-browse-smq-dark.png`（深色：SMQ 列表 + `心力衰竭 (SMQ)` 成员表显式 `Category` 列 + 右侧联动 `LLT 10024102 左心衰` 详情）
  - `05-coding-review-light.png`（浅色：批量编码表含接受/改码/待质疑/复合拆分参考/展开出现位置且隐私列已过滤/单主按钮）
  - `06-coding-review-dark.png`（深色：批量编码表冷曜石抬升、轻钴蓝选中态、零边条）
- **目视 QA 修复项**：修复了启动场景未等待 `buildTask` 完成的竞态、顶栏安全区偏移（`.ignoresSafeArea(.container, edges: .top)`）、SMQ 模式下左右重复展示同一 SMQ、`共 N 项` 窄栏折行及硬编码 SOC 总数。
- **环境与词典完整性**：验证后临时缓存目录已删除，无残留 `MedDRAApp` 进程；词典目录 `/Users/smkzw/Documents/指导原则及临床试验规范合集/MedDRA` 全部 `.asc` 校验和前后完全一致（`11106a5da88e8ec9c8e620857d18a6a15d669afa4aa2bb1fdc003cf6bab24b11`）。

### 未验证与后续工作

- `WindowBridge.swift` 的交通灯居中辅助在 macOS 27 原生标题栏布局下仍由系统维持默认左上位置，界面无遮挡重叠。
- 本阶段未执行最终 `.app` Bundle 打包、签名、DMG 构建与发布级端到端验收，留待 M4 完成。
- 无 `git push`、无 Tag 变更、无 `/Applications` 写入。


## M4 本地候选包与最终实机验证（2026-12-25）

已完成两处临床文案调整：79 条内部 Phase 2 说明改为临床同义参考说明，未改变规则目标/分层；出现位置提示改为“按源表行/列定位”。新增原生打包及只读实机验证脚本，README/CHANGELOG 已更新。

- `python3 scripts/sync_tokens.py --check` 通过；真实 29.1 环境 `swift test -c release` **26/26 通过，0 失败、0 跳过**。
- 120 条开发回归查询：Recall@1 104/105=99.0476%、Recall@5 105/105=100%、MRR 0.992857；复合漏检 0/15、误放行 0/93。中位 1.174 ms、P95 7.653 ms；单条冷查询 Headache 20.154 ms。
- 双语 121,106 条术语；索引 78,103,332 字节，建库 6.661 秒；独立 reader 加载 4.002 ms / 峰值 RSS 9,650,176 字节，完整查询 RSS 63,422,464 字节。原先建库/全查询内存目标的缺口依授权保留。
- Universal 实际包含 **x86_64 + arm64**；两个切片的 LC_BUILD_VERSION 最低系统均为 14.0。Apple Silicon 本机真实启动，未声称 Intel 硬件实测。
- 实际资源包名 `MedDRAWorkstation_MedDRACore.bundle`，放置 `Contents/Resources`，与当前 SwiftPM 生成访问器一致；`--verify-resources` 独立进程校验规则、英美拼写和 6,000+ 字拼音表，输出 MEDDRA_RESOURCES_OK。
- `.app`、ZIP 解包 `.app`、挂载 DMG 内 `.app` 均通过 `codesign --verify --deep --strict`。逐文件扫描拒绝词典/索引/SQLite、__MACOSX、AppleDouble 和 UTF-8/UTF-16 构建机路径；ZIP 与 DMG 也复查通过。
- DMG 真实挂载，包含应用、Applications 链接、3 页安装 PDF、放行入口与图形背景/布局；背景与 PDF 实际渲染目视检查，删除了过时网页设置截图。
- 脱离 .build 的独立拷贝在临时目录真实运行，读取 29.1 后报告 `MEDDRA_SMOKE_READY version=29.1 terms=121106 hits=47`，当时进程存活；随后 SIGTERM 退出，卸载卷并删除临时缓存。资源包没有崩溃。系统出现非致命 sandbox_extension_issue_file_to_process 日志，不影响加载与检索。
- 测试和最终挂载启动前后 **138 个 ASC 的 SHA-256/尺寸/纳秒 mtime 完全一致**。无词典写入、无 /Applications 写入、无 push/PR/Tag 操作。

最终产物（`dist/`，以及已校验复制到协调者指定 scratch/release/）：

| 产物 | 大小 |
|---|---:|
| MedDRA Browser Mac.app（文件大小合计） | 15,978,371 字节 |
| meddra-browser-mac.dmg | 5,170,392 字节 |
| meddra-browser-mac-app.zip | 3,720,863 字节 |
| SHA256SUMS.txt | 两个分发包 SHA-256 |

日志：`m4-build.log`、`m4-tests.log`、`m4-smoke.log`。图形安装盘使用与本机 Mac解霸同源的纯标准库 `.DS_Store` 写入器；最初 Finder Apple Events 返回 -1743 未授权，因此没有修改系统权限，改为直接写布局。Finder 窗口的最终交互目视检查未完成；背景/PDF 已检查，挂载与布局文件存在性已验证。本地 ad-hoc 签名未做 Apple Developer ID/公证；未在 macOS 14/26 或 Intel 实机重测，未实测浏览器下载后的 Gatekeeper 放行交互，也未做独立临床专家盲测。现为待主人审阅的本地候选包，不是已发布版本。
