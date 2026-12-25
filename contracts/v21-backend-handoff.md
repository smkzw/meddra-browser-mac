# MedDRA 智能编码 v2.1.0 后端交接

基于 v2.0.0 的 `ebecc46047a2d15805ed0c1f8fc684dfb82fe88c`，2026-12-25 在独立工作树完成。接口见 [core-api.md 的 v2.1.0 增补](core-api.md)。无新增 SwiftPM 包。未改 Views、Shell、设计令牌和索引格式，未发布或安装。

## Neon 接入

1. 本轮 Listing 已建会话且词典身份一致时，允许选取上轮正式 CSV 或受控草稿。调用 `try await appState.compareBaseline(url: url)`，成功后查看 `coding.diffSummary` 和 `coding.diffs[model.id]`。导入、沿用按钮在调用期间互斥，切换文件或词典时取消旧任务。失败展示 localizedDescription，保留并标明仍生效的原基线。请勿把基线交给恢复草稿的入口。
2. 区分“记录匹配”和“仅按术语匹配”。后一种缺少受试者级核验依据。展示 `previousVerbatim`、新旧代码、变化字段和冲突原因；部分新增展示已匹配及新增位置数。不要用历史码代替当前候选，复合事件保持无默认单码。
3. “沿用上轮签核”仅在 `eligible > 0` 且未锁版时开放，调用 `try await appState.applyInheritedDecisions()`，返回实际写入数。按选中行操作可传 `termIDs:`，混入任一不合格行将整批拒绝。不可转用快捷键 A 或精确接受。已沿用行看 `decision.inheritedFromBaseline`，原审阅状态与改码依据仍可查。
4. 设置 `coding.diffFilter`，将 `coding.currentPage` 置零，再调用 `await coding.loadCurrentPage(language: appState.language)`。页脚用 `totalFilteredRows`，全选用 `allFilteredRowIDs()`。筛选 changesOnly 保留尚未沿用的待审行。占比取 `skippedFraction`，按唯一术语计算。草稿只保留决定与沿用来源，重开后若需差异明细须再选基线。
5. 继续调用原有导出入口。正式 CSV 在原列之后追加 16 个标准列，含 TERM_TYPE 和独立的 SERIOUS、SEVERITY。不要把 MH 当作治疗期新发 AE，不能以严重程度推定是否 SAE。未知信息保留空值。无受试者号时无法按受试者关联用药。WHODrug 消费端还需在对方工作树实测。

## 字段依据与限制

- 只读对照 METRIC·M 的 `scripts/data/listing_fields.json`、`inspect_listing.py`、`normalize_listing.py`、`meddra_coding.py`、`meddra_smq.py`，工作台的 `mm3/mm3/intake/{detect,tabular}.py` 与 `knowledge/meddra.py`，另核对两份 `vendor/ae-risk-assessment/scripts/parse_listing.py`。未写入这些仓库。
- 采用中英文标签、括号 OID 及双行表头识别，补充 Subject No、Participant ID、参与者编号、最早开始日期、编号域 MH1STDAT/MH1ENDAT、AESERYN、是否为 SAE、毒性分级、与研究药物的关系等。排除旧编号与重筛关联号，既有 AEDECOD、AELLT、AESOC 等字段保留为编码参考。AESEV2 等随访字段、最高分级及关联事件编号不自动折算。保留全角斜线的趋势复合识别，不剥离临床限定语。空值或占位符不能充当签核依据。
- 受试者号为关联键，仍须按临床数据管理要求处理。隐私保护基于列名和用户选择，无法保证原话、文件名或自由备注本身不含身份信息。外部正式 CSV 缺 DECISION 时由使用者确认文件签核属性；系统不核验签核人的电子签名。旧草稿可读，含新增字段的 v2.1 草稿请用 v2.1 打开。

## 验证记录

- `swift build` 和 `swift test -c release` 通过，69 项、失败 0、跳过 0。其中原有 56 项、IncrementalDiffTests 8 项、UserLifelineTests 5 项。测试目标增加对现有可执行目标的依赖，直接调用 AppState、列映射表单同源状态方法和会话 actor。使用临时偏好与独立缓存，未通过鼠标操作 SwiftUI 窗口。
- 真实 29.0 → 29.1 两种基线均覆盖 10000398 转非现行、10000098 的父 PT 从 10000098 变为 10067265。5 条跨层用例还覆盖 CSV/XLSX 表头复核与隐私拒绝、复合建议屏蔽和快捷键、版本锁与错版草稿恢复、多文件冷启动/运行期、正式与异常两份 CSV 的逐字节摘要及拒绝覆盖。
- 真实工作簿均仅解析 0700 临时目录内的只读副本。原 EDC 套件显式不选元数据。另用临时程序选择业务表的推荐元数据，以模拟决定走完正式导出、独立 CSV 读取与重新加载基线。8 份共 6,250 个文件内唯一术语、16,642 处出现，SUBJID 非空 16,642 处，起始日期 11,810 处，结束日期 4,183 处，严重性 2,814 处，分级 1,443 处，因果关系 2,815 处。未识别可直接填入 AESPID 的事件编号，未以物理行号代填。以上是非空计数，不代表字段完整性、真实编码准确性或医学审定。
- `scripts/run_real_edc_suite.py` 全部通过。8 份工作簿、476 张表，36/36 个目标列命中，目录混入 0 行。独立 XML 与 CSV 核对原词和位置，正式 213 行、异常 16,429 行，合计 16,642 行，未发现重复或漏项。公式中和校验通过，8 个合成隐私探针泄漏 0。120 条查询中 105 条单项的 Recall@1、Recall@5、MRR 均为 1.0，复合漏识别及不安全精确接受均为 0。6,600 条路径独立集合一致且无重复。
- `python3 scripts/sync_tokens.py --check` 通过。按 `scripts/build_release.py` 的 Universal 编译参数构建 MedDRAApp，资源包存在，`lipo -archs` 返回 x86_64、arm64。编译成功，路径映射后的 SDK 预编译模块出现 22 条 `.pcm` 查找警告。另在两版隔离源码上以物理路径执行相同编译命令，两版均成功，去除模块缓存名散列后，22 条警告逐条相同。未制作、签名或安装最终 DMG/ZIP，留待前端完成后统一执行。

### 性能与原件核对

首轮分时测量中，旧版和新版的预览、提取、建议合计分别为 18.417 秒、19.258 秒。为核实差异，另从基线提交导出源码并编译同配置的 Release benchmark，以同一索引、同一只读副本、相反执行顺序对每份工作簿测两轮，32 次均完成。第一轮有 Universal 编译并行，第二轮无该编译。数据按每版 16 次合计。

|版本|预览（秒）|提取（秒）|建议（秒）|三阶段（秒）|进程总耗时（秒）|最大 RSS（字节）|
|---|---:|---:|---:|---:|---:|---:|
|v2.0.0|7.039|12.883|17.834|37.756|39.809|88,915,968|
|v2.1.0|7.070|12.943|17.772|37.785|39.634|89,407,488|

两轮配对的三阶段合计相差约 +0.08%，进程总耗时约 −0.44%，未复现首轮的持续变慢。此处比较原有 EDC 套件相同流程，未计入额外的全字段互通探查。138 个源 ASC 和 8 份原始工作簿逐一比较 SHA-256、字节数与纳秒级修改时间，146 份全部一致。私有副本、索引及临时测量程序均在交付前清理。

### 复跑方式

使用本机授权 29.0 和 29.1 双语词典。下列环境变量须指向独立测试目录，尤其不能将缓存指向词典源目录。

```sh
set -eu
work=$(mktemp -d /tmp/meddra-v21.XXXXXXXX)
trap 'rm -rf "$work"' EXIT
export MEDDRA_BENCHMARK_ROOT="$dictionary_root"
export MEDDRA_BENCHMARK_CACHE="$work"
export MEDDRA_CACHE_DIR="$work/cache"
export MEDDRA_EXISTING_INDEX="$work/index.mdx2"
swift build
swift build -c release --product MedDRABenchmark
.build/release/MedDRABenchmark build "$MEDDRA_EXISTING_INDEX" "$MEDDRA_BENCHMARK_ROOT"
swift test -c release
python3 scripts/sync_tokens.py --check
```

真实工作簿套件另需私有路径清单，命令为 `python3 scripts/run_real_edc_suite.py --dictionary-root "$dictionary_root" --input-manifest "$private_manifest" --report "$work/aggregate.json"`。清单与副本不入库。未配置本地授权资源时，依赖它们的测试会注明跳过，不能据此判断真实词典验证通过。
