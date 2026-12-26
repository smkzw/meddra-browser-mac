# MedDRACore API · 2.4

Swift 5.9+ / macOS 14+，无外部依赖。核心不依赖 AppKit/SwiftUI。词典和表格处理均在本机运行。启用 AI 后可通过 LLMClient 访问配置的模型端点，临床审阅状态仅显式保存。

## 2.4 新接口

以 [2.4 后端交接](v24-backend-handoff.md) 为准。ListingExtraction 附 WorkbookSource、SheetStore。CodingSession 提供 tableSnapshot(targetColumns:)、effectiveOccurrenceSnapshot(scope:)、triageCounts(unique:sheetName:)、applyDecision(termID:input:scope:expectedRevision:)、undoRowOverride()、makeCodingAudit()、bindOriginal(_:) 和 exportClinicalExcel(to:targets:)。CSV 与 Excel 共用逐行有效决定。带行覆盖时旧 snapshot() 的组决定仅用于草稿，不可直接广播到全部行。

LLMClient.probeCatalog() 只读 /models。CodingSession.aiEligibleIDs 与 supplementAI(_:confirmed:onBatch:onUpdate:) 共用资格判定，onBatch 在 MainActor 接收 [CodingRowDelta] 和 AIBatchProgress。模型调用使用应用级有界并发和逐请求取消。LLMClient 初始化参数 `batchPolicy: AIBatchPolicy = .init()` 支持按模型设置批量思考、并发和包大小。显式批量策略优先于用户档位，单条复核独立处理。参数范围和输出预算见[模型与运行](v24-backend-handoff.md#模型与运行)。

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
- 版本优先采用 `meddra_release.asc`，目录名为后备。同版本同语言冲突保留排序后首个来源并报告 warning。单个目录无法访问或 SOC 文件无法读取时，记录警告并继续扫描其他目录。
- `signature(directories:synonyms:) throws -> String`：文件尺寸和修改时间的 SHA-256；不是内容完整性签名。基准脚本另行检查真实源文件内容 SHA-256。
- 同级 MDB4 中文/英文文本同义词作为人工确认候选；未注明版本的 MDB4 可被读取，候选必须能解析到当前词典术语。不会把 MDB4 当作当前版本术语真源。
- 构建器和 library 禁止缓存写入 ASCII 来源目录、同义词文件所在目录及识别出的 MedDRA 包目录。调用方应使用系统 Application Support/Caches，禁止使用词典总目录作缓存。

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
- `exportSMQCSV(code:includeNonCurrent:) -> String`：BOM、双引号转义、公式中和、版本与签名独立列。子 SMQ 按 termCode 取中英文名称。所有单元格复用 CSVExporter.neutralized，处理前导制表符、换行及空白后的公式字符。

`SMQ`: code、zh/en、descriptionZh/En、sourceZh/En、noteZh/En、level、status、algorithm、version。

`SMQMember`: smqCode、termCode、termLevel、scope、scopeLabelZh、category、weight、status、可选 term（子 SMQ 为 nil）。Category 原样保留 A/B/C/D 等字母，不把算法式成员合并成普通 A 类。

## 临床检索

`SearchEngine(reader:)`；`search(_:options:) -> SearchResponse`。

`SearchOptions` 为可修改值类型：`levels:Set<TermLevel>`（默认全部）、`socCodes:Set<UInt32>`（默认无限制，包含主/次 SOC）、`includeNonCurrent=false`、`ignoreDiacritics=true`、`limit=50`。`ignoreDiacritics` 同时控制普通检索的名称匹配与高级检索的逐条件判定。普通检索保留原词，并用规范化索引召回候选。

`SearchResponse`: rawQuery、plan、hits、compoundAlert、smqs。C0–C6 在 hits 中按最终展示分降序排列，同分优先通道编号较小者；C7 通过独立 SMQ 集合与复合提示卡返回，不能当作单一 LLT 接受。

`SearchHit`: term、score、matchChannel、matchLabelZh、explanationZh、primarySOC、clinicalWarning、isEligibleForExactBatchAccept。

- C0 原始字面 LLT=100；PT 或忽略大小写=99；8 位码直达=100。
- C1 包括英美拼写、词序、复数和中英文间空格、中文比值分隔符归一。C2 包括 L1/L2/L3、趋势同义词及 MDB4。C3 去修饰，C4 拼音、简拼和音近，C5 包含、原话覆盖和代码片段，C6 编辑距离。名称包含匹配双向校验 ASCII 字母数字边界，避免从 AST 截取 ST。
- 只有区分大小写原始字面、唯一当前 LLT、有效唯一父 PT、非复合事件满足 `isEligibleForExactBatchAccept`。代码查询、大小写归一、规则、拼音和非当前术语都不允许。
- `ClinicalWarningType`: crossSOC、compoundAE、upcodingRisk、ambiguous、distinctPT、nonCurrentLLT；带 `messageZh`。同一候选经多个通道召回时按检索相关性排序，独立保留 L3 警示，返回分数上限 78，禁止精确批量接受。存在 L3 映射时，C3–C6 最高 77 分。L2 检查缩写与词表检查趋势按主 SOC 代码 10022891 筛选。中文升降方向变体只按完整名称查词，不赋予字面精确接受资格。
- `CompoundAlert`: reasonZh、segments；每项 text/candidates（最多 3）。整词字面或规范化命中当前 LLT、PT 时不拆分。最多拆为 6 项。支持分号、顿号、加号、汉字之间的斜杠和已知组合。逗号、单字连接词及英文 and、& 需各段有独立词典依据。多项检查可共用升降方向，单一比值保留为一个术语。
- `QueryPlan`: rawQuery、normalized、core、removedModifiers；合法“注射部位”等定位前缀保留。

`advanced(_:_:operation:options:) -> [MedDRATerm]`：跳过空白条件，两项均空时返回空数组。两条件 `.and/.or/.not`（NOT 为 A AND NOT B）；每个 `SearchCondition(text,operation:)` 支持 `.contains/.exact/.begins/.ends`；在中英文名称及代码上匹配，再应用层级、SOC、当前状态和变音符选项。没有全量结果总数接口，返回受 limit 限制。

## 语言学与资源

`ClinicalLinguistics.rules` 为结构化 ClinicalRule（source/target/tier/warningType/note/investigations）；提供 normalize、englishKey、grams、plan、compoundSegments、distance。distance 为 unrestricted Damerau-Levenshtein。

`PinyinIndex.keys(_:)` 返回 full/initials/fuzzy；`fuzzy(_:)`、coveredCharacterCount 可供验证。压缩表 6,780 字，由 Apple Foundation 转写一次性生成，运行时只依赖随包数据和系统 zlib。生成工具见 scripts/generate_pinyin.py。

## Listing 导入、表头与列映射

所有公开输出模型都是 `Sendable` 值类型。索引列号始终 **0-based**；原始行号 **1-based**（CSV 是逻辑记录行，不把引号内换行另算一行）。CSV 导出时来源列显示为 1-based。术语原话保留大小写和首尾空白，仅跳过空白单元格；聚合键是 `SHA256(codingType + NUL + rawTerm)`，同原话同类型跨行/Sheet 聚合，每个出现位置仍独立保留。

```swift
let document = try await Task.detached {
    try ListingParser.parse(url: selectedURL)
}.value
// 用 summaries 展示表头，建议值预填，可修改后重新调用 extract。
let extraction = try await Task.detached {
    try ListingParser.extract(document,
        columnOverrides: document.suggestedColumns,
        selectedMetaColumns: document.suggestedMetaColumns)
}.value
let session = try CodingSession(listing: extraction, reader: activeReader)
```

| API / 模型 | 契约 |
|---|---|
| `ListingParser.parse(url:limits:) throws -> ListingDocument` | 文件只读；UTF-8/BOM、GB18030；CSV/TSV/TXT、XLSX/XLSM；不支持旧二进制 XLS |
| `ListingParser.parse(data:filename:limits:)` | 同上，按文件扩展名分派；filename 仅保留末级文件名 |
| `XLSXParser.parse(data:filename:limits:)` | XLSX/XLSM 便利入口，默认文件名 Listing.xlsx |
| `ListingParser.extract(_:columnOverrides:selectedMetaColumns:) throws -> ListingExtraction` | 同一 document 可重复调用，无需重新读文件；nil 使用自动建议；传入数组**完整替换**，空数组表示不选任何列；无效/重复/隐私列抛错 |
| `ListingParser.isSensitiveHeader(_:) -> Bool` | UI 可复用的隐私列判定 |
| `ImportLimits(...)` | 可调低、不可调高：512 MiB 输入及每阶段实际解压量、16 GiB ZIP 总声明解压量、256 Sheet、200,000 行/Sheet（包括表头行）、20,000 唯一术语、100,000 出现次数；单元格 1 MiB，最多 16,384 列 |
| `ListingDocument` | `sourceFilename`、`summaries:[SheetSummary]`、`suggestedColumns:[ColumnOverride]`、`suggestedMetaColumns:[ColumnReference]`；默认仅推荐含编码目标列的工作表内的溯源列。提取时按最终目标列所在工作表过滤溯源列，无关表不因溯源列进入完整解压范围。内部持有已过滤隐私列的数据，用完释放 |
| `SheetSummary` | `name`、`columns`、`headerRows:[Int]`、`dataRowCount`、`headersVerified`、`rowCountIsComplete` |
| `ListingColumn` | `index`、`name`、`oid:String?`、`displayName`、`isSensitive`、`suggestedCodingType:CodingType?`、`suggestedMetadata`；含空列位置 |
| `ColumnReference(sheetName:columnIndex:)` | 可 Hashable/Codable 的精确列标识 |
| `ColumnOverride(sheetName:columnIndex:codingType:)` | 一列一种编码类型；`reference` 是对应 ColumnReference |
| `CodingType` | `.ae / .mh / .cm / .ah / .alr / .ds / .procedure / .other`；原始值 AE/MH/CM/AH/ALR/DS/PROCEDURE/OTHER；这是导入分类，不扩展词典内容 |
| `ListingExtraction` | `sourceFilename`、有效列配置 `columnOverrides/selectedMetaColumns`、`terms`、`occurrenceCount` |
| `ListingTerm` | `id`、`rawTerm`、`codingType`、`occurrences:[ListingOccurrence]` |
| `ListingOccurrence` | `sheet`、`column`、`row`、`metadata:[MetadataValue]` |
| `MetadataValue` | `column:ColumnReference`、`name`（合并表头显示名）、`value`（保留原值，例如 001） |

CSV/TSV/TXT 解析结束时 `headersVerified` 和 `rowCountIsComplete` 均为 true，可直接提取，`prepareSelection` 原样返回。识别 OID 行后合并上方相邻标签行，任一行命中隐私特征即整列禁用。`headerRows` 给出实际行号。普通 Sheet1、导出结果、CSV 不依赖 Sheet 前缀，也能识别中文不良事件、既往病史、过敏史、手术/操作名称等列。无法自动识别的表头仍可手工选择。

目录或变量说明页按首行表头结构、同列不同表单名的枚举特征识别，不按表名排除。目录列不预选，非敏感列仍可人工选择。支持 TERM/TRT 前后编号和 AHSP 过敏症状。关联编号、是非标记及 INDC 选项不根据“不良事件”“病史”等标签自动推断为待编码列。CMTERM、MHATRT、SHREAS、MHPADESC 仍需人工指定。

默认溯源支持中文项目/中心/受试者/筛选/访视/表单/行号，以及 STUDYID/SITEID/USUBJID/SUBJID/VISIT/VISITNUM/FORM/FOLDER/AESPID/MHSPID/AESTDAT/MHSTDAT。隐私判定同时检查中文表头和英文 OID；姓名/NAME/PATNAME/INITIALS、受试者或患者缩写、SUBJINIT、生日、出生年月、BIRTHDATE、BRTHDTC、证件、手机/电话、地址/邮箱等列在形成可复用行结构前丢弃值，不能手动选回。原始输入字节与共享字符串解析缓冲在解析期间仍短暂存在；这不是对原话或备注中的自由文本个人信息做内容脱敏。UI 不应额外记录输入正文或解析缓冲。

ZIP 不落盘解包，中央目录处理 Store/Deflate、ZIP64 和 data descriptor；XML 通过有上限的解压 InputStream 交给 XMLParser。拒绝 CRC/尺寸不符、截断、加密、符号链接、成员路径穿越、跨根/外部工作表关系、重复路径/工作表部件、DOCTYPE/实体声明。解析共享/内联/富文本字符串、稀疏坐标、数字与布尔值；公式只读缓存值，所选编码列的公式缺少缓存时抛出含表名和坐标的 `ListingError.invalidFile`，需在 Excel 中重新计算并保存后导入。XLSM 的 VBA 内容不执行。

解析、重新聚合是同步 throwing API，应在后台 Task 中执行；检查取消，不自行写文件。`ListingError`：`.invalidFile / .unsafeContent / .limitExceeded / .invalidColumn(String)`，`localizedDescription` 可直接展示。唯一术语和出现次数上限在 extract 阶段检查，超限整次提取失败，不交付截断的 Listing。

## 批量审阅：CodingSession actor

`init(listing:reader:) throws` 绑定词典版本与来源签名，所有条目 `.pending`。`dictionary:DictionaryIdentity` 含 `version/sourceSignature`。调用方必须在每次切换活动 reader（包括同版本重建索引）时，先 `await session.updateActiveDictionary(newReader)`；UI 不得只换全局 reader 而不通知已打开会话。该方法使进行中的建议任务失效。身份不符即 `.versionLocked(reason)`，切回原身份可恢复 `.ready`。

```swift
try await session.suggestBatch(chunkSize: 20, candidateLimit: 5) { progress in
    Task { @MainActor in /* progress.completed / progress.total */ }
}
let snapshot = await session.snapshot()
try await session.applyDecision(termID: item.term.id,
    input: DecisionInput(state: .modified, lltCode: selectedLLT.code,
                         ptCode: selectedLLT.parentPT, note: reviewNote))
let accepted = try await session.acceptExactMatches() // 可选 termIDs 限定勾选项
let csvData = try await session.exportCodedCSV()
// 仅 UI 在用户选择保存位置后写 csvData。
```

- `suggestBatch(chunkSize:candidateLimit:progress:) async throws`：chunkSize 默认 20，限制 1...200；候选默认 5，限制 1...50，仅 LLT。后台 detached 分块搜索，主 actor 保留会话决定；回调先报 0，再每块完成报数。取消不修改决定，可能保留已完成块建议；再次调用可重跑。后启动任务替代旧任务，旧任务抛 `.superseded`。建议永不自动接受，重跑不覆盖任何人工决定。
- `snapshot() -> CodingSnapshot`：sourceFilename、dictionary、status、columnOverrides、selectedMetaColumns、items、summary。`CodingItem` = term + 可选 suggestion(SearchResponse) + decision；候选可为 nil（尚未生成/草稿恢复后）。
- `CodingSummary`：totalTerms、occurrenceCount、pending、accepted、modified、rejected、querySplit、eligibleExact、withWarnings；除 occurrenceCount 外均按唯一术语计数。eligibleExact 仅 ready 状态下待审且有安全精确建议的项；withWarnings 统计已生成建议中的警示/复合项，未生成建议不推断为无风险。
- `ReviewState`：pending 待人工确认、accepted 人工接受、modified 人工改码、rejected 人工拒绝、querySplit 待质疑/复合拆分；`labelZh` 为界面中文。
- `applyDecision(termID:input:) throws`：`DecisionInput(state:lltCode:ptCode:note:)`；accepted/modified 必须提供当前 LLT，PT 可省略由词典确定，若提供必须一致；主 SOC 总是由词典确定。其他状态不得携带代码。pending 清除编码以重置待审；note 默认为空，最大 1 MiB。
- `CodingDecision`：termID、state、可选 lltCode/ptCode/primarySOCCode、note、updatedAt；日期为毫秒精度。
- `acceptExactMatches(termIDs:) throws -> BatchAcceptanceResult`：默认全部；传入重复或未知 ID 抛错；已决定项只跳过不覆盖。必须已有安全精确建议，接受瞬间复核版本/签名、C0、大小写敏感字面、唯一当前 LLT、合法父 PT、非复合。批内先准备再整体提交，取消不会部分接受。返回 acceptedCount 与 skipped（termID/reasonZh）。
- 批量建议中，原词按 8 位代码或规范化名称只对应非当前 LLT 时，首项保留原非当前 LLT，标记 `term.current == false`、`clinicalWarning.type == .nonCurrentLLT`、`isEligibleForExactBatchAccept == false`。首项占一个候选名额，仅供核对。前端据此提示并禁用直接接受，核心也拒绝 `.accepted`，即使传入另一个当前代码。核实后可用 `.modified` 选择当前 LLT。普通检索的 includeNonCurrent 默认值不变。
- 复合事件不得直接接受或一键接受；推荐 querySplit，不增行、不改来源行号。如果核查后需要人工改为单一 LLT，必须显式选择 modified 并填写非空依据；后端仍校验 LLT/PT/SOC。
- 锁版拒绝所有决定修改、建议生成以及两种 CSV 导出。`CodingSessionStatus.versionLocked` 携带 `CodingLockReason.versionMismatch(expected:actual:)` 或 `signatureMismatch(expected:actual:)`，`messageZh` 可展示。
- `CodingError`: `.versionLocked(reason)`、`.invalidTerm`、`.invalidDecision(String)`、`.invalidDraft(String)`、`.superseded`；另可能抛出 CancellationError。不要把取消显示为完成。

## 受控 JSON 草稿

`try await session.encodeDraftPack() -> Data`，或 `DraftPack.encodeDraftPack(snapshot:) throws -> Data`。锁版仍可显式保存原身份草稿；无 UserDefaults/缓存自动持久化。由 UI 提供保存/打开 `.meddra-draft.json` 的操作。最大 64 MiB。

写出 Schema 2，兼容读取 Schema 1。新增 overrides 和可选 fingerprint，原字段包括 schemaVersion、exportedAt、dictionaryVersion、sourceSignature、sourceFilename、columnOverrides、selectedMetaColumns、terms、decisions。日期编码为 Unix 毫秒数；terms 使用上述扁平 ListingTerm/ListingOccurrence/MetadataValue；decisions 使用 CodingDecision。不保存候选、词典正文、完整 Listing、未选中元数据或隐私列。备注与原话照存，应由用户在输入时避免混入个人信息。

```swift
switch try DraftPack.decodeDraftPack(data,
    currentRelease: activeReader.dictionaryVersion,
    currentSignature: activeReader.sourceSignature) {
case .ready(let pack):
    let restored = try CodingSession(draft: pack, reader: activeReader)
    // 可重新 suggestBatch；已审决定保留。
case .versionMismatch(let info), .signatureMismatch(let info):
    // 展示 info.pack 的原版本/签名、info.currentVersion/currentSignature、
    // info.decisionsPreview；不生成可修改的旧决定会话。
    // 用户明确选择“保留原话重新审阅”时才调用：
    let restarted = try CodingSession.restarting(draft: info.pack, reader: activeReader)
    // 绑定新身份，所有决定重置 pending，建议清空。
}
```

`decodeDraftPack` 拒绝未知/缺失 Schema 字段、损坏 JSON、非法定位、重复术语或定位、未勾选/敏感元数据、同一工作表内任一出现位置缺少所选溯源列或同列名称不一致、数量超限以及不一致的决定结构；身份不同返回结构化预览，不自动套用决定。`.ready` 表示结构与身份通过；随后 `CodingSession(draft:reader:) throws` 再对每条已编码决定核验当前 LLT、父 PT、主 SOC 和复合边界，伪造代码无法恢复。不要绕过该构造器自行把 JSON 决定用于正式导出。

## 双 CSV 导出

两份 CSV 的编码类型均显示为 AE、MH、CM、AH、ALR、DS、手术或其他。草稿和术语 ID 继续使用原始枚举值。

两个会话方法均为 actor 隔离、throwing、返回 `Data`，只读会话，无文件副作用；UI await 后保存。两者均重新检查身份，正式编码还逐条重新校验代码。输出 UTF-8 BOM + CRLF，所有单元格双引号转义。

- `exportCodedCSV()`：仅 accepted/modified；每个原始出现位置一条记录，含独立词典版本、索引签名、审阅状态、原词、编码类型、源文件、Sheet、来源列、原始行号、LLT/PT/主 SOC 的 code/中文/英文、选定元数据、原样备注（不追加版本号）。
- `exportExceptionsCSV()`：pending/querySplit（rejected 在 ignored.csv），同样逐原始出现位置输出，附拆分建议参考，含每个子项的前 3 参考候选和 PT/主 SOC。恢复草稿尚未生成建议时，导出会按需补算复合参考，仍不改变决定或拆行。
- `CSVExporter.neutralized(_:)` 和 `encode(rows:) -> Data` 可复用通用转义；所有以 = / + / - / @ / TAB / CR 开始的值（含前导空白变体及前导换行）前置单引号。原文以单引号开头且紧跟危险前缀、空白或单引号时，也前置一个单引号。该通用 encode 不承担会话校验；正式编码必须调用 session 的两种导出方法。
- 输出按唯一术语首次出现顺序及其 occurrence 顺序展开；不保证物理行排序，但来源行号完整保留。同一来源行选中多个待编码列时，每个原始单元格独立一条。

## Swift 并发与 UI 责任

Reader/SearchEngine 可共享读取；ListingDocument/Extraction/Snapshot/DraftPack 为值类型。同步解析、extract、搜索、树/SMQ 调用、草稿 decode/encode 应放后台，避免 MainActor 卡顿。CodingSession actor 串行保护审阅状态，批量建议仅计算块在 detached Task 上运行；同一会话快照可安全传到 MainActor。所有进度回调 `@Sendable`，不保证主线程，界面更新显式切换 MainActor。

列映射变更后重新 extract，并创建新 CodingSession，不能把旧决定盲目复用到另一批术语。词典切换通知、打开/保存面板、安全作用域 URL 生命周期、错误提示、人工确认、界面选择状态由 MedDRAApp 负责。核心不实现 UI、联网、后台自动保存或文件发布。

## MEDDRAX2 格式 2

魔数、UInt32 小端版本、端序 sentinel、JSON 元数据长度和头，11 个 UInt32 术语列、UTF-8 名称池、排序映射表段。映射表使用 key offset/length、value offset/length 四列和字节池，直接二分 UTF-8 key，不在 reader 建堆索引。

段内容包括 raw/n/g、uk/word、pf/pi/px、idf 文档频数、层级 down/path/roots、SMQ 元数据与七列成员、成员反查、MDB4 同义词组。二字 IDF 权重在查询时由文档频数计算。源关系和 metadata 原样保留；英美/拼音等是派生索引，不替代官方术语。

`MedDRAError`: invalidIndex(String)、invalidSource(String)、sourceChanged；另可能抛出 Cocoa/JSON/CancellationError。取消或失败不应显示“完成”。

## Visual Token

共享 JSON 原件不变，MedDRA 层级色在 tokens/meddra-levels.json。scripts/sync_tokens.py 生成 ThemeTokens.swift 与 DMG CSS，--check 无写入检出漂移。颜色仍是原始字符串，UI 负责 Color/NSColor 适配。

设置页可直接检视 `ClinicalLinguistics.rules` 的分层与警示字段（只读），不要复制一套可漂移规则；离线资源随 SwiftPM Bundle.module 打包。主题变更先编辑单源 JSON，再运行 `python3 scripts/sync_tokens.py`；CI/测试使用 `--check`，不由 UI 启动时改写生成文件。

## v2.0 frozen additions — Sprint V2-1

Format **3** invalidates earlier caches. No new SwiftPM dependency is required.

```swift
reader.pathsPage(for: MedDRATerm, offset: Int = 0, limit: Int = 50,
                 filter: String? = nil) -> PathPage
reader.indexOfChild(_ child: MedDRATerm, under parent: MedDRATerm,
                    includeNonCurrent: Bool = false) -> Int?
reader.smqMembershipSummaries(for: MedDRATerm,
                             includeNonCurrent: Bool = false) -> [SMQMembershipSummary]
reader.searchSMQRanked(_ query: String,
                       includeNonCurrent: Bool = false) -> [SMQSearchHit]
try ListingParser.prepareSelection(_ document: ListingDocument,
                                   sheetNames: Set<String>) -> ListingDocument
await session.itemsPage(filter: CodingFilter = CodingFilter(), sort: CodingSort = .source,
                        offset: Int = 0, limit: Int = 50) -> CodingItemsPage
await session.occurrencesPage(termID: String, offset: Int = 0, limit: Int = 100) -> OccurrencePage
try await session.applyBatchDecision(termIDs: [String], input: DecisionInput)
try await session.exportBundle(to: URL) -> CodingExportBundle
try await session.saveDraftPack(to: URL) -> UInt64
await session.markSaved(revision: UInt64)
try await DraftPack.decodeDraftPack(url: URL, currentRelease: String,
                                   currentSignature: String) -> DraftDecodeResult
```

### Hierarchy and SMQ

`PathPage` exposes `items`, exact `total`, and `nextOffset`. Paths are deduplicated and sorted at build time: primary first, official SOC order, HLGT, HLT, PT. Unfiltered paging reads only the requested contiguous records (limit capped at 200), without materializing the full path list. Negative offsets clamp to zero; nonpositive limits and offsets beyond the end return empty items. A new text filter resolves matching offsets once; the immutable reader caches up to eight filter results, and subsequent pages decode only their selected offsets. Initial text filtering is O(total paths), explicitly distinct from the O(page size) paging operation. The cache belongs to the reader/version identity.

Child postings have separate current/all lists. `indexOfChild` performs binary search in the corresponding list, returning the exact offset used by `children`; it never decodes all siblings.

`SMQMembershipSummary` exposes `smq`, stored `scope`, `category`, `memberCode`, `memberLevel`, and `status`. Multiple records for one SMQ are preserved rather than collapsing different scopes or categories. Parent-SMQ records have scope 0; they do not imply a narrow/broad membership. Current-only membership follows only active edges through active intermediate SMQs and current terms. Queries use the precomputed reverse posting and never inspect a truncated member page.

`SMQSearchHit` exposes `smq` and `matchSource` (`name`, `code`, `member`, `description`), ordered in that priority with code as a stable tiebreaker. Exact member names and codes are resolved through reverse membership. A numeric description match is not mislabeled as member evidence.

### Listing workflow

1. For XLSX/XLSM, `parse` reads the directory and at most 32 worksheet rows for preview. The decompression stream itself stops, with a bounded read-ahead block. Shared-string references are collected first; only referenced strings are retained in a compact UTF-8 pool. All ZIP paths and workbook relationships are validated. Default maximum sheets: 256.
2. Display candidate columns and `SheetSummary.requiresHeaderConfirmation`. `headersVerified == false` indicates that a preview has not read trailing merge metadata. `dataRowCount` is a window count unless `rowCountIsComplete` is true; do not label it a workbook total.
3. After the user selects business sheets, call `prepareSelection` off the main actor. It fully scans only those sheets under the inflated-byte budget, reads trailing `mergeCells`, propagates header titles, re-evaluates privacy, and returns verified summaries. Reconfirm the resulting column mapping before extraction. This is the coordinator-approved deferred merge strategy; unrelated sheets are never scanned to the end for merge metadata.
4. `extract` reads only selected sheets and retains selected term/provenance fields. It rechecks sensitive headers after merge propagation. Selected coding cells containing Excel errors produce an explicit import error rather than silently disappearing or entering coding suggestions. Date styles recognize 1900/1904 systems; Excel serial 60 is represented explicitly as its fictitious 1900-02-29 date.
5. Release the `ListingDocument` when replacing/closing its preview. Coding sessions retain the extraction, not the original workbook.

`ListingColumn.role` distinguishes `privateField`, `existingCoding`, `requiresExplicitSelection`, `recommendedTerm`, `metadata`, and `other`. CMTERM, MHATRT, SHREAS and MHPADESC require explicit selection; LLT/PT/HLT/HLGT/SOC coding fields are references. Numbered domain OIDs (e.g. MH1TERM, PR2TERM) use a generic domain rule. Private fields, including DOB/BIRTH/出生日期, remain prohibited even when manually selected.

ZIP declared total size is capped separately at 16 GiB. Actual decompression across each parsing phase is bounded by `ImportLimits.maxUncompressedBytes` (up to 512 MiB), independently of the directory's declared total. CRC and size are verified for every completely consumed member. Intentionally truncated previews cannot certify the CRC or XML after the preview window; selected-sheet preparation/extraction performs complete validation. Macros and formulas are never executed.

### Coding, revisions and file ownership

`CodingItemsPage` exposes `items`, `total`, and `revision`. Each `CodingItemRow` contains ID, raw term, type, occurrence count, decision, resolved LLT/PT and primary SOC; it contains no expanded occurrence array. Text filters match the raw term, coding type, selected LLT/PT codes and names, and the top suggested LLT code and names. Changes to suggestions or decisions invalidate cached filters. `OccurrencePage` exposes bounded `items` and `total` (limit capped at 500). Obtain `session.summary` directly for incrementally maintained counts.

`applyBatchDecision` rejects `.accepted`. Only `acceptExactMatches` can batch accept. Other batch changes are validated in full before any mutation. `editRevision` is monotonic. `savedRevision` advances only to a revision actually written; `isDirty` compares the two. `saveDraftPack(to:)` freezes a snapshot/revision, writes term/decision records in the background, atomically replaces the destination, then marks only that revision saved. The existing save action also checks session identity and its UI edit generation before clearing its unsaved flag. Custom save integrations must capture the revision together with the saved snapshot and call `markSaved` only after success.

`exportBundle(to:)` requires a new destination directory. It freezes one snapshot/revision before asynchronous I/O, writes 64 KiB-buffered CSVs and a manifest with `revision`, `terms`, `occurrences`, `dictionaryVersion`, `sourceSignature`, `codedRowCount`, `exceptionRowCount`, `codedCSVSHA256` and `exceptionsCSVSHA256` in a private sibling directory, then moves the complete directory to the destination. Row counts exclude headers. Lowercase SHA-256 digests cover the exact file bytes including the BOM. Existing bundles are never overwritten. `CodingExportBundle` exposes `directory`, `revision`, `codedCSV`, `exceptionsCSV`, and `manifest` URLs. Cancellation/failure removes the private staging directory. Export does not mark a draft saved.

The draft URL decoder checks size before mapping the file, frames top-level JSON and decodes terms/decisions one record at a time, retaining the resulting review model. Maximum encoded size remains 64 MiB. A single very large term record can still require memory proportional to its occurrences; this is record streaming, not an assertion of constant memory. Unknown schema fields and duplicate root fields are rejected. The older Data APIs remain source-compatible.

## v2.1.0 冻结增补 · 切库复审与 AE/MH 互通

### 调用边界

```swift
// 同步文件读取与受控字段提取，请在后台执行。
let baseline = try CodingBaseline.load(from: url)
let result = try await session.compareBaseline(baseline)
let applied = try await session.applyInheritedDecisions() // 全部符合条件的待审项
let remaining = await session.itemsPage(filter: CodingFilter(diff: .changesOnly))
```

|类型|公开成员或签名|
|---|---|
|CodingBaseline: Sendable|static func load(from url: URL) throws -> Self，sourceName: String，dictionaryVersion: String?。仅提供受控读取入口。|
|CodingSession|@discardableResult func compareBaseline(_ baseline: CodingBaseline) throws -> CodingDiffSummary，var diffSummary: CodingDiffSummary?，@discardableResult func applyInheritedDecisions(termIDs: [String]? = nil) throws -> Int。func clearBaselineComparison() 清除比对摘要、逐项结果与分页缓存，保留既有审阅决定。跨 actor 调用均加 await。|
|CodingDiffCategory: String, CaseIterable, Sendable|unchangedInherited、added、modifiedVerbatim、dictionaryConflict|
|DiffMatchMode: String, Sendable|recordMatched、termMatched。表示对齐所用规则，新增行不代表已有匹配。|
|DictionaryConflictReason: String, Sendable|missingLLT、nonCurrentLLT、parentPTChanged|
|CodingDiff: Sendable|category: CodingDiffCategory，matchMode: DiffMatchMode，previousVerbatim: String?，previousLLTCode / priorLLTCode（同义）/ previousPTCode / currentPTCode: UInt32?，changedFields: [String]，conflictReason: DictionaryConflictReason?，inheritedOccurrenceCount / addedOccurrenceCount: Int，previousState: ReviewState?，previousNote: String?|
|CodingDiffSummary: Sendable|baselineSourceName: String，baselineDictionaryVersion: String?，total / unchangedInherited / eligible / inherited / added / modifiedVerbatim / dictionaryConflict: Int，skippedFraction: Double|
|CodingItem、CodingItemRow、CodingSnapshot|前两者各增 diff: CodingDiff?，快照增 diffSummary: CodingDiffSummary?。未比对为 nil。|
|DiffFilter: String, CaseIterable, Sendable|all、changesOnly、added、modifiedVerbatim、dictionaryConflict、unchangedInherited。func matches(_ diff: CodingDiff?, decision: CodingDecision) -> Bool|
|CodingFilter|var diff: DiffFilter，init(state: ReviewState? = nil, text: String = "", diff: DiffFilter = .all)|
|CodingDecision|inheritedFromBaseline: Bool（由来源推导），baselineSourceName: String?，baselineDictionaryVersion: String?|
|ListingOccurrence|sourceDomain: String?，按目标列记录编码域，保留同属 procedure 的 SH / PR 原始域。旧草稿缺失时使用术语的编码类型。|

### 基线及判定规则

- 上轮正式 CSV 按表头识别 VERBATIM / raw_term / 原词和 LLT_CODE / LLT代码。支持 PT_CODE、SOC_CODE、DECISION、NOTE、SOURCE_SHEET、TERM_TYPE、DICTIONARY_VERSION / MEDDRA_VERSION、下表各临床列及 v2.0 中文导出和旧版带工作表前缀的元数据。无 DECISION 列视为用户指定的正式编码文件，无法据此验证签核人身份。有该列时仅接受 accepted / modified 或对应中文审阅状态。跳过 pending、rejected、queried、querySplit 及对应中文状态。重复列、冲突值、非法代码、未知状态、空基线等拒绝导入。CSV 沿用 Listing 的编码、分隔符、行列和字节限制，已签核记录最多 100,000 条；敏感列及其余无关列不进入比对对象。
- 受控草稿使用原有 64 MiB 受限解析和完整结构校验。仅提取 accepted / modified。允许将异版草稿用于比对，直接恢复草稿仍须版本和签名一致。导入基线不会恢复上轮会话、改写本轮决定或增加编辑修订号。成功重比对替换上次比对，失败不覆盖当前结果。
- 有受试者键时按受试者、可用的域、工作表和事件编号匹配，不按物理行号。缺失或占位受试者键的个别记录不能跨受试者回退。无事件编号的同组记录优先按日期与原话消歧，无法唯一对齐时列入复核。整份基线无受试者键时按域和规范化原话比对，同时核对可用的工作表和事件编号。每个已签核位置只能匹配本轮一处，超出部分计入 addedOccurrenceCount。缺域且本轮有多个编码类型时不自动沿用。
- 逐位置核对原话、起止日期、严重性、严重程度和因果关系。遇到已知异版且缺上轮 PT 时，列为 PT_CODE 待复核。复合原话必须有上轮 modified 和有效依据。substantiveRationale(from:) 排除系统沿用标记、空白与分隔符，沿用时仅附加一次标记。多个上轮 LLT、相互矛盾的依据或不明确的记录定位均须复核。changedFields 按名称排序，含 VERBATIM、标准临床列、同义来源列的规范化名称或 RECORD_ANCHOR、TERM_TYPE、LLT_CODE、PT_CODE、DECISION、NOTE。词典冲突保留优先冲突位置的旧码、新旧父 PT 和原因。
- 按本轮唯一术语汇总，优先级为词典冲突、原话或字段变化、新增、全部未变。仅按术语匹配时，如有未匹配位置且无词典冲突，整项归为新增。上轮消失的行不进入本轮工作表。inheritedOccurrenceCount 统计比对中符合条件的位置，addedOccurrenceCount 统计本轮新增位置。同一原话有新增位置时禁止部分沿用。比对只提供参考，唯一术语的决定仍覆盖其全部出现位置。
- 沿用时仅处理 pending 且全部未变的项目。显式传入 ID 时排重并逐条复核，任一不符整批抛错。省略 ID 时仅选符合条件的项目，返回实际沿用的唯一术语数。写入前再次校验活动词典身份、现行 LLT、父 PT、主 SOC 与复合事件依据，保留原审阅状态及备注并加“沿用上轮签核”。人工重新决定时清除结构化沿用来源。Schema 1 增加上述可选来源字段，旧草稿可读，旧客户端可能拒绝含新增字段的草稿。基线记录和比对结果均不写入草稿，重新打开后可按需再比对。
- 统计按唯一术语计。unchangedInherited 是未变更总数，eligible 是当前未锁版且仍待审的可沿用数，inherited 是能在当前比对下跳过的已沿用数。skippedFraction 为 inherited / total，空集取 0。changesOnly 隐藏已沿用行，保留尚未沿用的待审行；重新比对有变化或旧 LLT 不再对应时仍显示。只恢复草稿时可按来源标记跳过已沿用行。分类筛选结合状态和文本筛选，分页、计数、全选共用规则。

### 正式 CSV 的固定列

原有中文列、所选元数据和备注位置不变。备注后新增 CSV_ESCAPE 列，值为 MedDRA-1。仅对带此标记的本软件格式按中和规则逆转一个前导单引号。无标记且前缀含义不明的记录保留待审。末尾 16 个标准列顺序如下，每个出现位置一行。无对应值留空，英文名称仍在原双语列。所有字段均经 CSVExporter.neutralized 和双引号转义。异常 CSV 沿用原契约，两文件仍从同一快照原子导出。

```text
SUBJID,VERBATIM,LLT_CODE,LLT_NAME,PT_CODE,PT_NAME,SOC_CODE,SOC_NAME,AUDIT_PROVENANCE,TERM_TYPE,AESPID,START_DATE,END_DATE,SERIOUS,SEVERITY,RELATIONSHIP
```

|字段|来源与边界|
|---|---|
|SUBJID|仅取已选非敏感溯源列，非空 SUBJID 优先，其次 USUBJID，再按规范化列名选取受试者别名，如 Subject、Subject ID、参与者编号、受试者编号、筛选号。旧编号和重筛关联字段不推作当前编号。|
|VERBATIM、TERM_TYPE|原词及来源域 AE、MH、CM、AH、ALR、DS、SH、PR 等。手选手术列无可核验来源域时为 PROCEDURE，其他为 OTHER。|
|LLT / PT / SOC 的 CODE 与 NAME|活动词典代码和中文名，中文空缺用英文；SOC 取主 SOC。|
|AUDIT_PROVENANCE|人工接受、人工改码、沿用上轮签核。原审阅状态及改码依据分别见审阅状态和备注。|
|AESPID|事件编号、序号、MHSPID、AESEQ、MHSEQ 等。|
|START_DATE、END_DATE|AE/MH 的 STDAT、STDTC、ENDAT、ENDTC 含编号域，开始日期、发生日期、结束日期、转归日期等。保留输入值，不推算时间窗。|
|SERIOUS、SEVERITY、RELATIONSHIP|分别取 AESER / AESERYN / 是否为 SAE 等，AESEV / AETOXGR / CTCAE 分级等，AEREL / 与试验药物相关性 / 因果关系等。标志、分级和因果关系不相互代填。先取编码域内的非空 OID，再取通用列。同级按规范化列名排序。AESER 优先于 SERIOUS，AESEV 优先于 AETOXGR，AESPID 优先于 AESEQ。正式 CSV 与草稿均保留所选原始元数据，比对时分别核对本域各来源列，包括未用于标准列显示的值。|
