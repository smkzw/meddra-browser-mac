# MedDRACore API — M2-A

Swift 5.9+ / macOS 14+，无外部依赖。核心不依赖 AppKit/SwiftUI，不发网络请求，不自动保存临床审阅状态。M2-B 编码/Listing API 尚未提供。

## 线程与生命周期

`Mdx2Reader`、`SearchEngine` 是不可变 `Sendable` 对象，允许后台任务并发读取。Reader 持有 Foundation 映射 Data；不会在初始化时解包全量术语字符串。每次结果仅解码用到的名称；posting 查询会分配该次候选数组。Foundation 的 `.mappedIfSafe` 保留平台决定退回复制的可能，不宣称所有文件系统上绝对零复制。

`Mdx2Builder.build(release:destination:progress:) throws` 为同步构建，禁止在 MainActor 调用。`BuildProgress` 含 `stage:String`、`fraction:Double`；回调在构建线程执行。构建循环检查 Task 取消；最终写入采用原子替换，结束前校验来源签名。

`MedDRALibrary(cacheDirectory: URL)` 为 actor：

```swift
let reader = try await library.release(release) { progress in
    Task { @MainActor in /* 更新界面 */ }
}
```

`release(_:progress:) async throws -> Mdx2Reader` 校验来源签名、加载可用缓存或启动 detached 构建；调用者取消会传给构建任务。最近两个版本由 actor 持有，外部仍持有的 reader 不会被强行销毁。`cachedVersions:[String]`、`clearMemoryCache()` 可用于设置界面。缓存名包含格式版本、词典版本和来源签名。修改索引规则或资源时必须提升格式版本，防止沿用旧缓存。

## 词典发现与来源

`DictionaryDiscovery.scan(roots:maxDirectories:maxDepth:) throws -> DiscoveryResult`：默认 4,000 目录、6 层有界只读 BFS；调用方明确传入用户选择目录或常用候选目录。跳过符号链接目录、隐藏目录和 Git 工作树。

- `DiscoveryResult`：`releases`、`warnings`、`visitedDirectories`、`limitReached`。
- `MedDRARelease`：`version`、`directories:[String:URL]`（en/zh）、`synonymFiles`、`sourceSignature`、`isBilingual`。
- 版本优先采用 `meddra_release.asc`，目录名为后备。同版本同语言冲突保留排序后首个来源并报告 warning。
- `signature(directories:synonyms:) throws -> String`：文件尺寸和修改时间的 SHA-256；不是内容完整性签名。基准脚本另行检查真实源文件内容 SHA-256。
- 同级 MDB4 中文/英文文本同义词作为人工确认候选；未注明版本的 MDB4 可被读取，候选必须能解析到当前词典术语。不会把 MDB4 当作当前版本术语真源。
- 构建器和 library 禁止缓存写入 ASCII 来源目录及识别出的 MedDRA 包目录。调用方应使用系统 Application Support/Caches，禁止使用词典总目录作缓存。

## 术语、树与路径

`TermLevel`: `.soc / .hlgt / .hlt / .pt / .llt`。

`MedDRATerm`: `id`（level:code）、`code:UInt32`、`level`、`zh`、`en`、`parentPT`、`primarySOC`、`current`。高层级没有定义唯一主 SOC 时 `primarySOC == 0`，界面应显示多路径而非推测主分类。

Reader：

- `count`、`dictionaryVersion`、`sourceSignature`。
- `term(at:) -> MedDRATerm?`；`term(code:level:) -> MedDRATerm?`；`terms(code:) -> [MedDRATerm]`（同码 PT/LLT 分开）。
- `roots() -> [MedDRATerm]` 按 `intl_ord` 官方序。
- `children(of:offset:limit:includeNonCurrent:) -> TermPage`；默认 0/50/false，单页最多 1,000；`items` 与 `total` 分开。
- `paths(for:) -> [HierarchyPath]`：主路径优先，再按 SOC 官方序及代码排序；路径含 soc/hlgt/hlt/pt、可选 llt、`isPrimary`。对于高层级返回经过该术语的完整 PT 路径集合，可能较大，UI 应按需调用。
- `primarySOC(for:) -> PrimarySOC?`：code/abbrev/zh/en；PT/LLT 返回官方主 SOC，高层级无唯一官方主 SOC 时为 nil。

## SMQ

遵从本地官方 `dist_file_format_29_1_English.pdf` 第 4 章：term_level 4=PT、5=LLT、0=子 SMQ；scope 1=广义、2=狭义、0=子 SMQ。不能因某 PT 同时拥有同码 LLT，就把所有成员都解释为 LLT。

- `smq(code:includeNonCurrent:) -> SMQ?`
- `searchSMQ(_:includeNonCurrent:) -> [SMQ]`：名称、代码、成员代码及描述。
- `smqMembers(code:offset:limit:scope:category:includeNonCurrent:) -> SMQMemberPage`：items/total，默认只含活动 SMQ 的活动、当前术语成员；子 SMQ 也检查活动状态。
- `smqs(containing:includeNonCurrent:) -> [SMQ]`：LLT 自身及父 PT，PT 及其 LLT 的反查，并向上包含活动父 SMQ。
- `exportSMQCSV(code:includeNonCurrent:) -> String`：BOM、双引号转义、公式中和、版本与签名独立列。

`SMQ`: code、zh/en、descriptionZh/En、sourceZh/En、noteZh/En、level、status、algorithm、version。

`SMQMember`: smqCode、termCode、termLevel、scope、scopeLabelZh、category、weight、status、可选 term（子 SMQ 为 nil）。Category 原样保留 A/B/C/D 等字母，不把算法式成员合并成普通 A 类。

## 临床检索

`SearchEngine(reader:)`；`search(_:options:) -> SearchResponse`。

`SearchOptions` 为可修改值类型：`levels:Set<TermLevel>`（默认全部）、`socCodes:Set<UInt32>`（默认无限制，包含主/次 SOC）、`includeNonCurrent=false`、`ignoreDiacritics=true`、`limit=50`。`ignoreDiacritics` 控制高级搜索的逐条件判定；普通临床召回始终并行保留 rawQuery 和规范化通道。

`SearchResponse`: rawQuery、plan、hits、compoundAlert、smqs。C0–C6 在 hits 中分组排序；C7 通过独立 SMQ 集合与复合提示卡返回，不能当作单一 LLT 接受。

`SearchHit`: term、score、matchChannel、matchLabelZh、explanationZh、primarySOC、clinicalWarning、isEligibleForExactBatchAccept。

- C0 原始字面 LLT=100；PT 或忽略大小写=99；8 位码直达=100。
- C1 英美拼写/词序/复数；C2 L1/L2/趋势/MDB4；C3 可逆去修饰；C4 拼音/简拼/音近；C5 包含、原话覆盖、代码片段；C6 编辑距离及 L3 核对。
- 只有区分大小写原始字面、唯一当前 LLT、有效唯一父 PT、非复合事件满足 `isEligibleForExactBatchAccept`。代码查询、大小写归一、规则、拼音和非当前术语都不允许。
- `ClinicalWarningType`: crossSOC、compoundAE、upcodingRisk、ambiguous、distinctPT、nonCurrentLLT；带 `messageZh`。L3 上限 78，始终提示人工核对。
- `CompoundAlert`: reasonZh、segments；每项 text/candidates（最多 3）。原词是当前 LLT 时保留原词匹配；其他复合原话保留各子项，不生成编码决定。
- `QueryPlan`: rawQuery、normalized、core、removedModifiers；合法“注射部位”等定位前缀保留。

`advanced(_:_:operation:options:) -> [MedDRATerm]`：两条件 `.and/.or/.not`（NOT 为 A AND NOT B）；每个 `SearchCondition(text,operation:)` 支持 `.contains/.exact/.begins/.ends`；在中英文名称及代码上匹配，再应用层级、SOC、当前状态和变音符选项。没有全量结果总数接口，返回受 limit 限制。

## 语言学与资源

`ClinicalLinguistics.rules` 为结构化 ClinicalRule（source/target/tier/warningType/note/investigations）；提供 normalize、englishKey、grams、plan、compoundSegments、distance。distance 为 unrestricted Damerau-Levenshtein。

`PinyinIndex.keys(_:)` 返回 full/initials/fuzzy；`fuzzy(_:)`、coveredCharacterCount 可供验证。压缩表 6,780 字，由 Apple Foundation 转写一次性生成，运行时只依赖随包数据和系统 zlib。生成工具见 scripts/generate_pinyin.py。

## MEDDRAX2 格式 2

魔数、UInt32 小端版本、端序 sentinel、JSON 元数据长度和头，11 个 UInt32 术语列、UTF-8 名称池、排序映射表段。映射表使用 key offset/length、value offset/length 四列和字节池，直接二分 UTF-8 key，不在 reader 建堆索引。

段内容包括 raw/n/g、uk/word、pf/pi/px、idf 文档频数、层级 down/path/roots、SMQ 元数据与七列成员、成员反查、MDB4 同义词组。二字 IDF 权重在查询时由文档频数计算。源关系和 metadata 原样保留；英美/拼音等是派生索引，不替代官方术语。

`MedDRAError`: invalidIndex(String)、invalidSource(String)、sourceChanged；另可能抛出 Cocoa/JSON/CancellationError。取消或失败不应显示“完成”。

## Visual Token

共享 JSON 原件不变，MedDRA 层级色在 tokens/meddra-levels.json。scripts/sync_tokens.py 生成 ThemeTokens.swift 与 DMG CSS，--check 无写入检出漂移。颜色仍是原始字符串，UI 负责 Color/NSColor 适配。
