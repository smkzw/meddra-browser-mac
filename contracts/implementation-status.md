# 重建实施状态 — 未完成 M1/M2 验收

日期：2026-12-25。当前分支 `smkzw/meddra-swift-rebuild`，工作树 `/Users/smkzw/orca/workspaces/meddra-browser-mac/meddra-swift-rebuild`。

## 已执行

- M0：指定 4 个历史工作树逐个确认干净后移除；主工作树 main 从 addbd3a 快进到 85c8217；5 条指定旧本地分支移除；确认旧 backend stash 的 5 个文件路径后删除 stash。
- 全部既有本地 Tag 保持不变。只读 `git ls-remote --tags origin refs/tags/v0.3.3*` 确认远端 v0.3.3 为 `85c8217586bdf8a5fe7ef4a5af9c9665c7ee4017`；本地原先没有该 Tag，未擅自新增。
- 删除当前重构工作树旧 Python/React/WKWebView 栈；保留 LICENSE、历史 CHANGELOG、图标 SVG 和 DMG 素材。
- 零第三方依赖 SwiftPM 工程与可编译 SwiftUI 占位入口，最低 macOS 14。
- 共享 Token 原件逐字节同步、独立 MedDRA 层级色源、Swift/CSS 生成与防漂移测试。
- 有界只读词典发现、按元数据确定的 SHA-256 签名；基础 MEDDRAX2 术语列、映射读取和代码二分查询。
- 旧 106 条规则按蓝图原行号保存治理快照：1 条复合规则删除、2 条修正合入 L1，共 L1 72 / L3 26 / trend 7。该资源尚未被检索引擎消费，未完成医学一致性验证。

## 实测

环境：Apple Swift 6.4.4；arm64；macOS 27.2.1（26B131）。

- `swift build && swift test`：构建通过；默认测试中 5 项通过、真实词典基准 1 项按环境条件跳过。
- 配置真实根目录和 Python TemporaryDirectory 后运行 `swift test -c release`：6 项全部通过，没有跳过。
- 29.1 双语基础快照：121,106 术语，11,357,174 字节；构建 0.936681 秒；加载 1.976967 毫秒。
- 测试进程（含前置测试和构建）峰值 RSS 211,812,352 字节。这不是单独 reader 常驻内存，不支持宣称达到 <50 MB 指标。
- 真实基准前后校验 28 个中英文 ASC 原文件：SHA-256、尺寸和纳秒修改时间均相同；临时缓存已删除。
- `git diff --check` 和 Token 源文件 `cmp` 通过。

基础快照不包含倒排、完整层级或 SMQ；以上体积/耗时不是最终索引性能。没有多路查询中位数/P95、Recall@1/5 或 MRR 数据。

## 尚未实现，必须继续工程开发后再交 Neon

1. 全部关系列、官方 SOC 排序、主/次 SOC 全路径与直接子级分页；SMQ 活动过滤、算法 category、反查和 CSV。
2. MDB4 实际导入、多版本 actor、异步取消/管理、构建内存优化、单 reader 常驻内存测量。
3. n-gram、拼音/首字母/模糊音、英美词形、IDF 索引与完整 C0–C7 检索；高级布尔过滤。
4. L2 缩写扩展、临床规范化/修饰语、复合事件子项、L3 逐项警示、拼音压缩资源及英美拼写资源。
5. XLSX/XLSM ZIP/XML 安全解析、CSV/GB18030、双表头、映射与隐私列过滤、批量审阅安全条件、JSON 草稿包、双 CSV 导出。
6. >=120 条独立黄金评测集与所有目标阈值测试；完整公开 API 契约；UI 接口稳定性验收。
7. 完整原生 UI、实际 GUI 启动验证、打包与 DMG 视觉验收均未执行。

因此本次只是可编译工程基础提交，不能视为委派任务完成，也不能用于临床编码。没有外部权限阻断；未完成项是实际开发缺口。
