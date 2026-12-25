# MedDRACore 当前公开 API（基础版本，非完整 M2 契约）

当前不包含搜索或编码 API。不要据此开始完整临床工作台集成。

## 词典发现

`DictionaryDiscovery.scan(roots: [URL], maxDirectories: Int = 4000, maxDepth: Int = 6) throws -> DiscoveryResult`

同步只读 BFS；跳过符号链接目录、隐藏目录和 Git 工作树。结果包含 `releases`、`warnings`、`visitedDirectories`、`limitReached`。版本优先使用 `meddra_release.asc`，其次目录名。重复版本/语言选择排序后的首个目录并给出警告。当前不会默认添加常用目录，调用方应显式传 roots。

`MedDRARelease`：`version`、`directories: [String: URL]`（en/zh）、`synonymFiles`、`sourceSignature`、`isBilingual`。签名为文件大小、修改时间元数据的 SHA-256，不是文件内容完整性证明。

`DictionaryDiscovery.signature(directories:synonyms:) throws -> String` 重新计算签名；`inferVersion(_:) -> String?` 解析路径版本。

## 基础快照

`Mdx2Builder.build(release:destination:progress:) throws`

同步构建基础术语快照；回调 `BuildProgress(stage: String, fraction: Double)` 在调用线程执行。UI 应将构建放在后台任务，回调切回 MainActor 更新状态。结束前重新校验来源签名。destination 必须显式指定缓存路径，不能位于 ASCII 来源目录内部；调用方仍需避免写入词典包的其他子目录。使用原子写入。

当前格式 `MEDDRAX2` version 1：魔数、格式版本、端序标记、JSON 元数据、11 个 UInt32 小端列、UTF-8 字符串池。仅包含双语五级术语、LLT 父 PT、主 SOC 和当前状态。**没有层级路径、SMQ、同义词及查询倒排，不是最终索引格式。**

`Mdx2Reader(url:expectedSignature:) throws` 为不可变、可跨任务共享的 reader。使用 `Data.mappedIfSafe`（Foundation 可选择退回复制），初始化验证长度、排序和字符串区间。

- `count`、`dictionaryVersion`、`sourceSignature`
- `term(at: Int) -> MedDRATerm?`：越界返回 nil。
- `terms(code: UInt32) -> [MedDRATerm]`：二分代码表，同码可分别返回 PT/LLT。
- `MedDRATerm`：`id`、`code`、`level: TermLevel`、`zh`、`en`、`parentPT`、`primarySOC`、`current`。未关联主 SOC 的高层术语值为 0，不能解释为临床分类结果。

`MedDRAError`：`invalidIndex(String)`、`invalidSource(String)`、`sourceChanged`。I/O 与 JSON 解码错误也向上传递。

## Token

`tokens/design-tokens.json` 是共享真源的逐字节副本；Phase 2 §3.3 专属色保存在 `tokens/meddra-levels.json`。`scripts/sync_tokens.py` 生成类型化 `ThemeTokens` 常量与 DMG CSS；`--check` 不写文件并检出漂移。Swift 中颜色是原始字符串，Neon 尚需实现 Color/NSColor 适配，不应重新硬编码数值。
