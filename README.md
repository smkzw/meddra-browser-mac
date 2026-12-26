# MedDRA 智能编码 · macOS 原生工作站

SwiftUI + AppKit，macOS 14 及以上；macOS 26 及以上使用 Liquid Glass，较早系统使用原生材质。版本 2.4.0 支持 Apple Silicon 与 Intel（Universal），无第三方 SwiftPM 依赖，默认离线运行，不含 MedDRA 词典。

采用与 WHODrug 工作站一致的左侧 208pt 融合侧栏与 KV v1.1 亮琥珀视觉规范，覆盖六大模块：`查阅`（智能检索 / 5 级树 / SMQ，⌘1）、`快捷编码`（多行粘贴即出结果并复制表格结果，⌘2）、`批量编码`（双联同步冻结全原表列大表、工作表页签、类 Excel 表头排序与漏斗筛选弹窗、逐行原表与去重原话双视图、单行特例改码、三段临床分流、`免 AI 本地确定` 与 `AI 辅助辨析` 分明、纯临床 6 列保真 Excel 导出与 CSV 副出口，⌘3）、`编码审核`（8 位码与术语名双模反查、一致性统一、原生右键菜单与切库对比，⌘4）、`决策库`（持久人工决策与自动匹配结果隔离，⌘5）及 `设置`（零闪跳词典切换、AI-02 极简统一 DGX 7 模型配置与四态模型状态药丸、自动识别密钥及钥匙串覆盖、外观快捷键，⌘6）。

Windows 便携版用户可继续使用历史 [v0.3.3 Release](https://github.com/smkzw/meddra-browser-mac/releases/tag/v0.3.3)，不再同步维护旧 Python/React/Windows 栈。

安装与首次打开：

1. 双击 `meddra-browser-mac.dmg`，将 `MedDRA Browser Mac.app` 拖入“应用程序”。
2. 双击应用；如系统提示无法验证开发者，点“完成”，不要点“移到废纸篓”。
3. 双击安装盘的 `放行入口.webloc`，或进入“系统设置 → 隐私与安全”，在核对来源后点“仍要打开”，按系统提示确认。
4. 打开设置选择已获授权的本地词典目录。词典只读，索引另存系统缓存；编码建议均需人工审阅。

产物仅本地 ad-hoc 签名，未做 Apple Developer ID 签名或公证。可在下载目录运行 `shasum -a 256 -c SHA256SUMS.txt` 校验包完整性；校验和不能替代来源可信度判断。

开发与本地打包：

```sh
python3 scripts/sync_tokens.py --check
swift build
swift test
python3 scripts/build_release.py                  # Universal，失败即停止，不静默降级
python3 scripts/build_release.py --arch arm64     # 指定 Apple Silicon
python3 scripts/benchmark_m2a.py '/path/to/MedDRA' --test
python3 scripts/verify_release.py '/path/to/MedDRA'
```

打包需 macOS 工具、Chrome 和 Python 3。图标校验脚本 `scripts/verify_icon.py` 需要 Pillow，可在当前虚拟环境执行 `python3 -m pip install Pillow`。应用运行时无需 Python。

2.4.0 的输出位于 `dist/`，包括 `MedDRA Browser Mac.app`、`meddra-browser-mac.dmg`、`meddra-browser-mac-app.zip` 与 `SHA256SUMS.txt`。安装盘另含 `安装指引.pdf` 和 `放行入口.webloc`，不包含词典或索引。

开发回归集共 120 条（105 条排序项、15 条复合项）。此前实测 Recall@1 99.05%、Recall@5 100%、MRR 0.992857、复合漏检及不允许精确接受项误放行均为零；查询 P95 约 8 ms，建库约 6–8 秒，独立 reader 约 10 MB、完整查询工作负载约 64 MB。这些是本机开发回归结果，不是独立临床专家盲测，建库及全工作负载内存仍超过最初 3 秒/50 MB 目标。最终本轮数字、验证日志及未验证项见 [实施报告](contracts/implementation-status.md)，接口见 [core-api.md](contracts/core-api.md)。
