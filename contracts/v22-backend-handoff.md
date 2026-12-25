# MedDRA v2.2 后端交接

基线为 v2.1.0 的 68887a99fa9223a7cb90bb5ecdf46b3ca53fe3ff。版本 2.2.0，build 4，系统语言 zh-Hans、en。无新增 SwiftPM 依赖。未改 Views 或 Shell。新增编码域后旧前端的两个穷举 switch 编译失败，仅在 Theme/MedDRALocalization.swift 补齐对应分支。

## Neon 接入约定

|入口|使用方式|
|---|---|
|布局与颜色|从 ThemeTokens.geometry 取 toolbarControlHeightPx / toolbarControlRadiusPx（30 / 6）、formControlHeightPx / formControlRadiusPx（34 / 8）。亮暗 CTA 渐变、深墨字、textAccent 在 themes.light / dark 的 interactive 下，莓红在 semantic.p1。打包在临时目录直接生成 DMG CSS，不覆盖旧静态样式。|
|词典|使用 release.languageDisplayLabel。addRoots 对本次目录和签名作比较，按所选根顺序、同根版本降序选择。无新增不重置。isBuildingIndex 只表示冷加载，isSwitchingRelease 表示保留旧工作区时正在换库。旧会话绑定原 reader，isCodingLocked 时禁用写入、导出和旧行下钻。|
|导入|读取 document.focusGroup 的 coreSheets、collapsedSheets、samples[ColumnReference]，只展示建议原话列和词典列的最多 3 个样本。applyColumnMapping(overrides:metaColumns:) 完成表头复核、提取、本地匹配和可选 AI。无需第二次调用 runBatchSuggestions。|
|批量表格|使用 coding.rowSummaries 或 await session.summaries(scope:)。固定 54pt 行高，按 id 选中，节点只显示 CodingRowSummary 的预格式化字段。CodingName.primary 中文优先，缺中文时显示英文。secondary 为另一语种。按需调用 try await session.detail(id:lltCode:) 取原始位置、候选、复合子项、切库差异、AI 建议、路径和 SMQ。|
|单行写回|调用 AppState.applyCodingDecision(termID:input:) 或 requestAI(termID:)。coding.lastDelta 提供全表 index、域内 domainIndex、row、revision、域内 counts。自定义排序或筛选时维护 id → 可见行索引。系统源序使用直接下标，单行变更只 reload 对应行。不要在每次变更重新获取全表，不要长期持有 AppState 数组副本。|
|范围|新清单默认首个有数据的域。coding.codingTypeFilter 为 nil 表示明确选中全部域。切域清理跨域勾选，调用 session.statistics(scope:) 取各状态计数，按 .domain、.ids 或 .all 明确传入。批量操作以可见筛选结果和勾选集合的交集为准。仅导出选中项时调用 session.exportBundle(to:scope:.ids(...)) 或单表接口并传相同集合。|
|快捷编码|try await app.runQuick(text,domain:) 返回按粘贴顺序排列的数组，支持第二列域代码。重复行共享同域同词决定，ForEach 按行序号标识。改码后用 await quick.rows() 或 await quick.tsv()。TSV 无表头，原话、域、状态后依次为 LLT、PT、SOC 的代码、主名、副名。非正式项不填编码。|
|审核|try await app.startAudit(document:sheets:) 后取 app.audit。每个 AuditRow.id 包括批次、表、物理行和列组。original 和 findings 保留原始证据，resolutions 单独保存调整。consistency() 返回两类分组，预览 ids 后 apply(ids:lltCode:note:)，传 nil 记质疑。undo() 撤回最近一批。export(to:ids:) 创建新目录，audit_report.csv 覆盖所选行，queries.csv 仅含明确质疑行。|
|人工决策|仅在明确保存时调用 session.saveDecision(id:to:) 或 audit.saveDecision(id:to:rationale:)。快捷编码共用 quick.session。app.decisionStore 的 list、save、delete、exportJSON、importJSON 管理本机 Application Support/MedDRABrowser/decisions.json。同版本同域同规范原话用 save 更新。session.clearAutomaticCache() 只清会话自动结果。|
|AI 设置|替换 app.aiClient。LLMPreset.builtins 包含 cms、dgx、studio，可自定义 name/baseURL/model。客户端默认关闭，缺 Key 不发出编码请求。可显式使用 cmsFromLocalEnvironment(enabled:)。密钥只驻内存。testConnection() 和 models() 由用户操作发起。coding.supplementingAI 区分本地和 AI 阶段，进度共用 suggestionProgress。取消用 coding.cancelSuggestion()，客户端还提供 cancelAll()。|

## 编码和审核口径

- CodingStatus.group 对应四组。query 和 ignored 在最后一组分开计数。已匹配、已调整进入 coded.csv，需关注、待质疑进入 exceptions.csv，已忽略进入 ignored.csv。manifest.json 另列三表记录数。正式表及审核表沿用 WHODrug 的 16 个标准列。全部 CSV 单元格中和公式，正式表保留旧版转义标识。
- 旧 ReviewState、snapshot()、summary、itemsPage、pagedRows 供 v1 草稿和过渡期前端使用。pending 仅表示未做人工决定。新界面按 CodingRowSummary.status 和 statistics(scope:) 展示。保存草稿保留人工决定，重新加载后重新匹配。旧 PROCEDURE 按原始来源域拆回 SH / PR，混合决定保留旧码和备注并要求分别处理。来源不足的旧条目保留 PROCEDURE。
- 本地自动通过限唯一、无警示、分数至少 91 的 C0–C2 候选，并核对现行 LLT、父 PT、主 SOC。子序列近似结合顺序、覆盖率、首尾和方向。等分时优先展示较大的同名组，避免用数字码顺序确定首组。近似和歧义默认需关注。检索词不添加项目白名单。切库时人工决策重新校验 LLT、PT、主 SOC，异常保留为冲突。上轮沿用需显式应用未变更行。
- 审核按码、名称分别反查后取交集，名称反查只用规范化等值，不用模糊候选作证明。AEBODSYS 按报告分类核对，与主 SOC 不同记 P2。明确的主 SOC 或父 PT 错配记 P0。仅有 PT 不补造 LLT。P1 / P2 属核查线索，未按人工金标准测定灵敏度和特异度。
- AI 仅发送域、经基础遮盖的原话和最多 12 个本地候选。源文件名、来源位置、受试者号、中心及其他元数据不进入请求。自由文本中的隐含身份无法承诺完全去除。仅接受候选内的八位码，无候选时用关键词再查本地唯一高置信术语。验真后置信度至少 0.90 才可自动通过，方向相反、否定、未拆复合、对应候选跨 SOC 警示、非现行或词典冲突仍需关注。阈值为本轮工程取值，尚未临床校准。
- 原生 ephemeral URLSession，SSE 优先兼容 JSON，响应上限 2 MiB，默认并发 6，429 / 5xx 最多重试 4 次，连续 5 次瞬时失败暂停 60 秒，截断后 2048 起翻倍到 16384。测试用 URLProtocol 桩，未连接真实模型或读取密钥。

## 验证方法

在独立 0700 临时目录配置 MEDDRA_BENCHMARK_CACHE、MEDDRA_CACHE_DIR、MEDDRA_EXISTING_INDEX 和 MEDDRA_EDC_DIR。MEDDRA_BENCHMARK_ROOT 指向只读双版本根。工作簿按下表顺序复制为 0.xlsx 至 7.xlsx，副本目录本身须为 0700。使用下列命令。

```sh
python3 scripts/sync_tokens.py --check
swift build
swift build -c release --product MedDRABenchmark
.build/release/MedDRABenchmark build "$MEDDRA_EXISTING_INDEX" "$MEDDRA_BENCHMARK_ROOT"
swift test -c release
```

EDCRegressionTests 调用 scripts/run_real_edc_suite.py 的独立 XML 对账函数，按工作表、物理行、列和中和后的原话核对。多域导出必须指定范围，旧 MedDRABenchmark edc 命令的无范围调用不适用于多域工作簿，该目标不在本轮允许修改范围。使用上述 XCTest 入口。真实工作簿测试不选元数据，隐私列与 AI 请求体的隔离另用合成标记验证。

## 本机核验记录

|副本序号|工作表|默认聚焦|批量原话位置|审核记录|
|---|---:|---:|---:|---:|
|0|53|3|1,617|1,617|
|1|62|6|4,659|4,663|
|2|54|5|1,728|1,728|
|3|73|5|4,534|4,534|
|4|52|6|1,089|1,195|
|5|58|5|353|353|
|6|58|5|886|886|
|7|66|7|1,776|1,839|
|合计|476|42|16,642|16,815|

8/8 份 XML 独立对账均通过，目录表混入 0。审核另保留有编码信息而缺少原话的行或列组，审核记录数不作为批量原话对账分母。核验了 ReviewRowID 唯一性和工作表范围，未逐条作医学判定。

- 真实 MedDRA 29.0、29.1 双版本载入。29.1 映射索引 121,106 个术语。血小板升高召回 10051608、10056923，白细胞升高召回 10021695、10047943、10048553。中性粒细胞降低、血红蛋白下降、肌酐升高均检出相应现行 LLT。另测五个原词首位、否定和其他检验反例。
- 词表实数为 234 条，其中 L2 缩写 123 条。逐条去掉 note 字段后与基线 JSON 内容完全相同。全部 L2 注释与原 target 一致。
- KV 权威文件与仓库逐字节相同，SHA-256 为 f685d84795ff08fc46606fdbad7a4c2c5641637b1d267396a1c9a1e903b68a9a。python3 scripts/sync_tokens.py --check 和 swift build 均退出 0。
- 后端测试覆盖 AppState 和真实 reader。新侧栏、NSTableView 帧率、亮暗外观、几何实测、原生面板显示及打包实物由后续前端和发布验收完成。
- 最终 swift test -c release 运行 90 项，逐项通过 90，失败 0，跳过 0，用时 62.001 秒。LLMClientTests 6 项另连续运行 6 轮。曾出现取消任务完成早于 URLProtocol.stopLoading 回调的时序差，测试改为最多等待 0.5 秒并断言真实停止回调。
- 测前测后核对 138 个 .asc 和 8 份 EDC 原件的相对顺序、路径、尺寸、纳秒 mtime 及逐文件 SHA-256，146 项一致。私有清单整体 SHA-256 为 339696c63cbe4465e89f65b25172b5a4468678dea22a8ea5f1f12930b3f3f4e4。测试临时目录、索引、工作簿副本和导出均已删除并复查目录不存在。
