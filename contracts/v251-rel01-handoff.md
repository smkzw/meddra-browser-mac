# MedDRA 智能编码 2.5.1（9）｜REL-01 Stage 1 交接

2026-12-28，工作树分支 `smkzw/meddra-v251-rel01`，起点 `fa8c6956e8c06874d13a916877b09bea9a801032`。默认构建和外发包均不定义 `INTERNAL_DGX`。本阶段保留原有视图布局，新增标签、配置按钮和全流程界面验收交 Neon。

## 已定接口

- `EndpointID.allCases` 依次为 `.cms`、`.custom`。下拉菜单使用 `id.title`，分别显示「CMS 网关（默认 · GLM-5.3 Flash）」和「通用可配置网关」。`LLMPreset.builtins` 只有 `.cms`，地址为 `https://new-api.mediportal.com.cn/v1`，模型为 `glm-5.3-flash`。通用网关由输入生成，继续要求 HTTPS，密钥按规范化地址隔离。切换地址或端点会清空临时密钥。
- `StoredPreferences` 解码旧 `dgx` 或未知端点为 `.cms`，忽略旧模型和 `enableFastTriage`，下次保存不写废弃开关。保留总开关、其他偏好和通用网关字段。CMS 依次使用当前手填值、个人钥匙串、进程变量、个人 `~/.omp/agent/.env` 中的 `CMS_SMK_API_KEY`。不再读取跨账户共享密钥文件。首次未指定开关时，按当前端点是否发现密钥决定是否开启。
- 统一读取 `AppState.aiAvailabilityState`，取值为 `.configured`、`.disabled`、`.missingCMSKey`、`.incompleteGateway`、`.missingGatewayKey`。视图用 `isAIConfigured` 控制入口，用 `aiUnconfiguredReason: String?` 说明原因，用 `aiStatusSummary` 显示摘要。该状态只反映配置是否齐全，连通性另测。总开关绑定 `aiEnabled`。
- `openAISettings()` 无需参数。有词典时切到设置工作区，无词典时打开设置面板，两者均选择 `.ai`。点击「需配置 AI」「前往配置 AI」直接调用此方法。
- `applyColumnMapping` 和 `runQuick(_:domain:)` 始终允许执行。无配置时只做本地匹配，不启动 AI 进度，不产生 AI 失败记录。未命中条目保留原有 `.attention` 状态，其中 `.aiPending` 表示可供后续 AI 辨析，界面应显示待人工确认。已有医学审核编码不自动改写。
- `runAIBatchForAttention()` 与 `CodingSession.supplementAI` 未配置时返回 `AIBatchResult.unconfigured`，`requiresConfiguration == true`、`failed == 0`、`firstError == nil`。自动导入跳过 AI 时 `app.lastAIBatch == nil`。`retryFailedAIBatch()` 直接返回。`requestAI(termID:)`、`requestAuditAI(rowID:)`、`CodingSession.requestAI(id:client:)` 和 `AuditEngine.proposeAI` 均返回 nil。先看配置状态，已配置下的 nil 也可能表示没有合适建议。
- 默认版 `CodingPipeline` 无可构造实例。调度器直接处理首轮包，遇关键词则本地重查、校验现行候选、优先送第二轮。只接受本包候选中的有效代码。拆项或人工复核标记优先，保留待核状态。`BatchMetrics.firstWrites/secondWrites` 按唯一原话统计实际代码回写，`splitHolds` 单列明确的 `needs_split`，属于 `manualHolds`，均已计入 `skipped`。

## Neon 视图接手

| 文件 | 待完成的界面行为 |
|---|---|
| SettingsSheet.swift | 保留两项菜单、CMS 固定模型及 `LLMPreset.cmsEfforts`。通用网关绑定 `aiCustomURL`、`aiCustomModel`、`aiApiKey`，补充按 `effortByModel[modelID]` 选取 `LLMPreset.customEfforts` 的控件，未选时允许省略。保留 `saveAIOverride(_:)`、测通及目录刷新。配置不全显示原因。 |
| ProjectOverviewView.swift、ColumnMapperSheet.swift | 当前树没有 ProjectWorkspaceView.swift。项目导入入口和映射确认处展示「未配置 AI · 仅本地词典匹配」及「前往配置 AI」，不禁用本地导入。 |
| CodingWorkspaceView.swift、DualFrozenCodingTableView.swift | 编码与审核共用工作台。执行区、进度区、批量补齐、单条建议和重试处使用统一状态。无配置时不显示等待 AI 或处理失败，不增加初判芯片。 |
| AuditWorkbenchView.swift、QuickCodeView.swift | 审核顶部显示「未配置 AI」，复核和建议入口显示「需配置 AI」。快捷编码保留本地执行，AI 辨析按钮引导设置。 |
| Shell/SidebarView.swift | 已接入摘要、状态点和导航。确认窄窗口、浅色与深色下文案可见。 |

### Stage 1 逐处改动（本次提交行号）

- `SettingsSheet.swift` 43 版号兜底，46–50 选中模型、105 验证目录、302 标题、308–310 副标题、315–349 内部模型说明、367 密钥状态、375–379 分组、551–678 内部模型控件、681–721 初判开关、879–885 目录选择、1129 密钥说明、1147 和 1257 未配置时停止探测。
- `CodingWorkspaceView.swift` 1450–1457、1720–1722、1735–1739、1903–1907、2190–2197 将初判计数、芯片和完成文案限于内部构建。2712–2713、2737–2738 的动作检查改为统一状态和导航。
- `DualFrozenCodingTableView.swift` 53–57 默认使用「AI 已确定」。`AuditWorkbenchView.swift` 1060–1061 和 `QuickCodeView.swift` 497–498 改用统一状态与导航，取消缺密钥错误提示。`Shell/SidebarView.swift` 458、462 同步使用导航和状态。

## CMS 单层实网记录

在私有目录用默认 Release 的 MedDRACore 对象文件链接一次性测量程序。测量进程只注入 CMS 凭据及测试路径和运行标志。未向网关提供工作簿、受试者标识、来源位置或元数据。仅发送经筛选的术语、域、批内编号、轮次及词典候选。报告只保留汇总数。

D001-02-001 默认原话列 1,617 个位置，共 837 条唯一原话。本地匹配 349 条，另有 8 条须人工处理、480 条可供 AI 辨析。从中排除含日期、标识符模式和脱敏前后不一致的原话，优先选取含并列词或标点以及较长的表述，再按原序补足 48 条。含并列标记 9 条，长度至少 10 字 18 条，两者可重叠。该抽样用于验证流程，不能外推编码准确率或整体拆项比例。

| 项目 | 实测 |
|---|---|
| CMS 模型及请求参数 | glm-5.3-flash，low，32,768，PROMPT-01，峰值 4 路，每包至多 6 条 |
| 计时 | 预先打开 29.1 索引。工作簿解析开始至完成 65.841099 秒，其中本地匹配 1.553515 秒，AI 阶段 62.248070 秒 |
| 首轮 | 48 条、8 包，回写 21 条 |
| 二轮 | 本地重查后 17 条进入复核，6 包，回写 11 条 |
| 最终分布 | 自动匹配 15 条，建议复核 17 条，跳过 16 条。其中明确要求人工复核 8 条，含拆项 6 条。失败 0 条 |
| 网络 | URLProtocol 仅计数并交系统发送。目录 1 次，对话 14 次，SystemOne 0 次，其他 0 次。未编入初判调用，等待 0 ms。请求错误、截断、校验拆包及退避均为 0 |

实网测量后修复兼容响应中缺失拆项统计字段时的解码问题，调整 JSON 斜线转义和打包优化选项。实网数据为该轮记录，最终代码另以自动化回归复核。

## 构建和验证

- `python3 scripts/sync_tokens.py --check`、`swift build` 均通过。默认 `swift test -c release --scratch-path <私有目录>/final` 通过 200/200，0 失败、0 跳过，XCTest 95.785 秒。首轮测试暴露旧格式响应缺少新增统计字段、通用模型目录数量断言过时等问题，均已修正。
- 真实 MedDRA 29.0、29.1 和 8 份 EDC 使用私有副本。共 476 张工作表，按清单顺序核对 1,617、4,659、1,728、4,534、1,089、353、886、1,776 处，合计 16,642 处。独立 Python 读取原表后与导出逐项比较，8/8 返回 0，差异 0。独立审核 8,792 行，工作台载入已有编码 8,293 行。
- 无凭据测试通过独立空环境、缺失的个人文件、空钥匙串查询和空偏好启动 AppState，确认 `isAIConfigured == false`。导入、单条、批量、审核、快捷编码均无网络请求，无失败，原码保留。单层模拟测试核实首轮直配、关键词重查与二轮复核、拆项保留、进度完成及实际请求路径。
- `swift build -Xswiftc -DINTERNAL_DGX` 通过。内部测试使用运行时 `MEDDRA_INTERNAL_BASE_URL=https://internal.invalid/v1` 与 URLProtocol 模拟服务，执行 `swift test -Xswiftc -DINTERNAL_DGX --filter 'LLMClientTests|CMSConfigurationTests'`，57/57 通过。未连接真实内网服务。内部部署需注入有效 HTTPS 基址，缺失时不启用初判。外发打包不要注入内部编译选项。
- `python3 -B scripts/build_release.py --arch universal` 本地构建成功，含 x86_64 与 arm64。最初整模块优化和随后尝试的 `-Osize` 均在 arm64 机器指令中偶然生成密钥前缀的三个字节，两次都被拦截。最终使用 `-no-whole-module-optimization` 保留逐文件 Release 优化，未修改签名后的字节，未放宽检查。未来编译器或源码变动仍须逐包扫描。
- 版本 2.5.1（9），主程序和签名包共 11 个文件，REL-01 指定五项在 UTF-8、UTF-16LE、UTF-16BE 下均为 0，另查「快速初判」、systemone、clef-2 也为 0。单独查三个 ASCII 字母 DGX 时，只有 AppIcon.icns 压缩数据的两个非文本片段，主程序为 0。五项各三种编码的临时反例 15/15 均拦截。通过资源自检、签名校验、ZIP 解包复扫及 DMG/ZIP SHA-256 校验。全仓 Git 跟踪文件未检出个人内网主机名或网域片段。
- 在临时 HOME、空偏好、无环境密钥和个人密钥文件下冷启动签名 App，使用隔离词典副本。通过内置 GUI 验证脚本切换并查看两个端点的设置页截图，均显示未配置密钥，总开关关闭，侧栏显示「未配置 AI」。端点数由枚举断言验证，未实点展开菜单。批量、审核和快捷编码的新增标签、入口点击与截图由 Neon 完成后复验。
- 138 份 ASC 与 8 份 EDC 逐份核验隔离副本的 SHA-256，执行前后复查原件大小、纳秒级修改时间和 SHA-256。146/146 三项一致。私有工作目录及测试副本、索引、测量程序、截图和日志均已清除。未部署、推送、打标签或发布。
