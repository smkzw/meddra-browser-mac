# MedDRA 2.5 快速初判与定位交接

2026-12-27 · 起点 `9687834f`。Core 与 State 已接入，Views、包装和安装本轮未修改。实网计数见 [D001 全量验证](v25-validation.md#clef2)。

## Neon 的三处界面接线

1. **SettingsSheet** 在 AI 设置中绑定 `appState.enableFastTriage`，标题「快速初判」。可用性取 `fastTriageAvailable`。AI 总开关关闭时禁用控件，保留用户偏好。说明可写「先核对本地首选术语，不能确定的继续交给所选模型。初判服务不可用时自动跳过。」启用后，初判服务会收到脱敏原话、分类与首选 LLT/PT，明确告知用户。不要在设置页发请求、读取密钥或探测服务。
2. **ColumnMapperSheet** 提交失败先按 `if let cell = error as? ListingCellError` 分支。令 `errorSheetTarget = (cell.sheetName, cell.columnIndex)`，调用 `focusSheet(cell.sheetName, columnIndex: cell.columnIndex)`。保留原始行号 `cell.originalRowNumber`，列索引从 0 起，中文显示用第 N+1 列。`localizedDescription` 已包含原表名、行和列。其他错误再用旧逻辑。验收用 SheetAlpha、SheetBravo 两表，第二表 A3 和 B3 的错误应分别指向索引 0 和 1。
3. **QuickCodeView** 示例标注「手术史（SH）」「既往病史（MH）」，实际粘贴第 2 列仍用英文分类代码。错误文案现为「第 N 行请按原话、分类两列粘贴」，计入原文空行。

## 已接好，复测即可

- 失败、跳过及建议复核仍调用 `locateTermIDInActiveTable(_:severity:)`。行模式优先找当前可见原行，必要时清除遮挡条件，按需换表或切换目标列并刷新，再发单选、滚动和高亮请求。唯一术语视图使用 `pendingScrollRowID`。视图需等新筛选结果包含目标再消费请求。实机复测时先搜另一行，再点失败和跳过。
- 初判结果保留 `source == "快速匹配"` 供现有筛选和徽章使用，详情模型名为「快速初判」，把握度取等价概率。统计看 `AIBatchResult.metrics.stage1FastPass`，它已包含在 `matched`，请勿重复相加。直通结果没有人工签核效力。审核态不走初判。
- 仅在检测到可用 DGX 凭据、使用内置端点且非外发版时，默认允许初判。AI 总开关控制实际调用。关闭偏好跨端点保存。未配密钥、自定义端点和外发版均不发初判请求。**外发打包**请给 Core 定义 `-Xswiftc -DMEDDRA_EXTERNAL`，或在签名前将主包 Info.plist 的 `MedDRAExternalDistribution` 设为布尔 true。内用版无需标记。
- 每包最多 12 条，单批一次一个 HTTP，全进程最多两个。失败包和尚未初判的记录并入原 LLM 队列，当前批停止初判。手工改码、质疑、取消、断网、切端点及异常响应均需保留既有保护。结果计时不含界面绘制，终版请补实际点击、滚动和打包验证。
