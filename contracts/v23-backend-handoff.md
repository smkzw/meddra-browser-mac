# MedDRA 智能编码 2.3.0（5）后端交接

2026-12-26 · Mac Studio · 基于 ef5f5de9eb743213df3e70b8c1d0732434e2f15e。范围为 Core、状态层与必要的视图接口适配。未安装或发布。以下是接入约定和本机验证记录。

## DGX 实网记录

独立 Swift 程序链接本树 Release 的 MedDRACore，在私有临时目录中运行。进程移除同名环境变量，检查 CredentialResolver 返回 .envFile，使用默认 DGX 地址 https://spark-a321.tail623d86.ts.net/v1。仅用合成原话。真实 EDC 回归离线进行。未打印或保存密钥、请求头、推理过程。

- 最后一次目录检查耗时 63 ms。带鉴权依次请求 /models 和 /catalog.json，均为 HTTP 200。返回 7 个对话模型，qwen、deepseek 为常驻在线，lingsante、deepseek-x、glm、glm:fast、inkling 均未加载。未列出生图模型。
- 二级探活均重新核对目录。qwen（low）477 ms，deepseek（none）133 ms。收到首个非空文本增量即断流，包含可能先到的思考文本。未向其他模型发推理请求。
- 合成编码走 QuickCoding 建立 CodingSession、本地检索、单行 requestAI 或批量 supplementAI、detail、exportBundle。下表为最后一轮 qwen / high 结果，耗时单位为 ms。理由按模型正文简述，仅供复核。逐条在 29.1 双语词典重查现行 LLT、父 PT 和主 SOC，五条均与界面行摘要一致。

|合成原话|首字 / 总耗时|置信度及归类|LLT|PT|主 SOC|模型理由摘要|
|---|---:|---|---|---|---|---|
|双侧关节疼痛（单条）|761 / 3506|0.70 AI 建议|关节疼痛 10033511|关节痛 10003239|各种肌肉骨骼及结缔组织疾病 10028395|以复数形式表达多个关节疼痛，仍需核对侧别。|
|多处关节疼痛|706 / 2243|0.85 AI 建议|关节疼痛 10033511|关节痛 10003239|各种肌肉骨骼及结缔组织疾病 10028395|保留关节疼痛和多处受累的表述。|
|血小板升高|759 / 1930|0.93 AI 匹配|血小板计数升高 10051608|血小板计数升高 10051608|各类检查 10022891|考虑计数升高，原话没有指明其他血小板指标。|
|这两天吃不下饭|717 / 4833|0.88 AI 建议|食欲减退 10061428|食欲减退 10061428|代谢及营养类疾病 10027433|模型理解为食欲下降，未推断其他病因。|
|每天拉肚子|631 / 3063|0.90 AI 匹配|拉肚子 10024839|腹泻 10012735|胃肠系统疾病 10017947|模型按腹泻理解，“每天”描述频次。|

独立读回 CSV。单条正式 0、异常 1。小批量正式 2、异常 2、跳过 0、失败 0，正式表含“血小板升高”和“每天拉肚子”，来源为“AI 匹配”。两包忽略及质疑均为 0。审核另用“血小板升高”与故意不相符的原码 10019211，proposeAI 返回血小板计数升高 10051608，置信度 0.93，696 / 1735 ms，审核未发生人工修改。

**重复性限制**　开发过程中同四条合成原话三次实测，正式条数依次为 2、1、2。血小板升高分别为 0.93、0.86、0.93，每天拉肚子为 0.90、0.85、0.90。这两天吃不下饭首次建议食欲缺乏 10003017（0.86），第二次和第三次建议食欲减退 10061428（0.93、0.88）。词典核验只能确认编码与层级及已定义的冲突规则。模型自评分未经临床校准，不能据此推定正确率。原始短句“吃不下饭”“拉肚子”已由本地自动匹配，另用单行入口实测，分别返回 10061428（0.88）、10024839（0.68）。

## Neon 接入约定

### AI 设置和操作

- AppState 的 endpointID、modelID、effortByModel、aiCustomURL、aiCustomModel、aiEnabled 可绑定。EndpointID.allCases 为 dgx、publicCN、publicGlobal、custom。DGXModel.all 已排序，按 group 分段，读取 efforts / defaultEffort / isAlwaysResident。默认 DGX、qwen、high。aiEnabledExplicit 为 nil 时由凭证是否可用决定，显式关闭会持久保留。临时偏好模式隔离真实凭证，可注入测试 resolver。
- credentialSource、credentialStatus 展示来源。aiApiKey 只接受临时输入，切换接口即清空。保存或移除覆盖用 saveAIOverride(_:) 传入新值或 nil。不要把自动读取值放入输入框。钥匙串服务 com.meddrabrowser.ai，公网独立，custom 以标准化 HTTPS 地址隔离。resetAICredential() 恢复自动读取。任何配置变化都应丢弃旧 aiConfigRevision 的回调。
- aiClient.probeCatalog() 返回 models、status、elapsedMS、authenticated。probeFirstToken(confirmedEviction:) 返回 .success(milliseconds:) 或 .requiresConfirmation。后者先说明冷加载或暂替主力，经用户同意后用同一客户端重试。发起实际编码若遇 Failure.confirmation，另请用户确认，以 confirmColdLoad(for: aiConfigRevision) 允许当前配置加载，变更配置即失效。取消用 Task.cancel()，取消整个客户端用 cancelAll()。错误读取 localizedDescription。
- 编码用 requestAI(termID:) 和 runAIBatchForAttention()。批量读取 lastAIBatch 的 matched、attention、skipped、failed、firstError。详情从 CodingSession.detail(id:).ai 读 rationale、modelName、confidence、firstTokenMS、totalMS。审核用 requestAuditAI(rowID:) 和 auditSuggestions，底层 AuditEngine.proposeAI(rowID:client:) 只建议，绝不直接改码。
- CodingRowSummary.sourceKind 和 reasonKind、SearchHit.reasonKind 用于筛选及徽标。高分且通过检查标 .aiMatch，低分或风险待核标 .aiSuggestion。CodingSourceDisplay.label 接收整行。ListingColumn.selectionHint 只作相邻结果或单位列的提示，默认选列不变。

### 文档与右键

- recentSessionFiles、taskShelf.active[.coding / .audit] 提供匿名标题 filename、itemCount、dictionaryVersion、openedAt、id 和 isDirty。两类合计最多 5 份，含在用文件。仅保留内存引用，不写入偏好。满时优先移除最早的非活动且已保存任务，无可移除项则拒绝新建。
- closeCurrentCodingSession()、closeCurrentAuditSession() 清空当前工作区，人工修改保留在近期任务。restoreRecentSession(id:) 按词典版本与签名核对后恢复，无自动外发。hasUnsavedEdits 覆盖两类及暂存任务，auditHasUnsavedEdits 只看当前审核，coding.codingDirty 只看当前编码。旧 WindowBridge 使用的 coding.hasUnsavedHumanEdits 已兼容全局检查，下一棒需将提示文字改为同时覆盖编码、审核和近期任务。
- 前端先选择新目录，取消时不调用。try await exportAndContinue(kind:to:) 成功返回 ExportReceipt，失败或任务变化抛错。编码 formalCount / exceptionCount / ignoredCount 按原始位置计，queryCount 是异常中的质疑数。审核 formalCount 为完整报告行数，exceptionCount 为尚未处置的异常，queryCount 为质疑数。目录见 directory。单独 coded.csv 不解除未保存保护。衔接卡由前端展示，用户点“导入下一份”再打开文件选择器。
- 右键捕获实际行 ID 和显示代码，调用 AppState.acceptDisplayed(id:expectedLLT:)。复制用 formatTermSummary(term:path:)、formatVerbatimAndCoding(_:) 或带 verbatim / llt / pt / soc 的重载。请传入可核对的层级路径。自由文本仅有规则脱敏，无法保证识别全部个人信息。
- 审核用 apply(ids:lltCode:note:)、clearResolution(id:)、undoResolution(id:)、undo()。处置类型 AuditResolution.kind 区分 confirmed / changed / query。操作后核对同一 audit 引用再刷新 resolutions 和 consistency()，递增 auditRevision。editRevision / savedRevision 代表人工处置和完整导出版本。

## 验证边界

未实测公网、自定义端点、真实钥匙串写入、冷加载、control-mac 或任何真实患者原话的 AI 推理。未进行前端按钮、双外观对比度、系统关闭弹窗与右键菜单的实机验收。SettingsSheet、CodingTableRepresentable、QuickCodeView 只做原有预设与结构化标签接口适配。设置页旧版关于信息仍写有 v2.2.0，下一棒请改为读取包版本。完整视觉交互与发版验收留给下一棒。

## 本机回归

- swift build 通过。swift test -c release 退出 0，XCTest 114 项通过，0 失败、0 跳过，测试耗时 50.087 秒。挂载授权 MedDRA 29.0、29.1 和 29.1 双语索引（121,106 条）。前两轮分别发现发布版本断言和缺英文词典提示断言仍为旧值，已按新版本和文案同步并重跑。
- 8 份 0700 私有目录中的 EDC 副本默认选列数依次为 3、5、5、5、3、5、5、5，原始位置依次为 1,617、4,659、1,728、4,534、1,089、353、886、1,776，合计 16,642。8 份来源与导出对账均返回 0。第 2 份工作簿的 ALRTERM 检验提示及默认推荐同时通过断言。这里只验证既有选列回归和数据对账，未逐条裁定临床适用性。
- URLProtocol 覆盖两级探测、思考参数、截断与重试、首字/空闲/连接/总超时、同一应用内跨客户端串行、关闭后不再发下一条、二次召回的反向和跨 SOC 反例。另测草稿与 CSV 往返、同名跨文件恢复、仅正式 CSV 与部分审核导出保留未保存状态、完整回执、单行撤销、脱敏复制和 OID 去重。
- python3 scripts/sync_tokens.py --check 退出 0。138 份 .asc 和 8 份原工作簿运行前后逐份比对大小、mtime_ns、SHA-256，均无变化。私有测试目录和副本已清除。
