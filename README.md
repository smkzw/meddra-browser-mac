# MedDRA 智能编码 v2.5.1 · macOS 原生工作站

SwiftUI + AppKit，macOS 14 及以上；macOS 26 及以上使用 Liquid Glass，较早系统使用原生材质。版本 v2.5.1 支持 Apple Silicon 与 Intel（Universal），无第三方 SwiftPM 依赖，不含 MedDRA 词典。

未开启 AI 或未配置密钥时，仅使用本地词典匹配。CMS 网关固定使用 `glm-5.3-flash`，可在设置中填写密钥，也可从进程环境或 `~/.omp/agent/.env` 读取 `CMS_SMK_API_KEY`。如未手动关闭 AI，首次发现可用密钥时会默认启用。通用可配置网关使用独立的 HTTPS 地址、模型 ID 和密钥。

采用与 WHODrug 工作站一致的左侧 208pt 融合侧栏（含顶部「当前项目切换器」）与 KV v1.1 亮琥珀视觉规范，统一为 4+1 双子架构：

- `词典查阅`（智能检索 / 5 级树 / SMQ，⌘1）
- `快捷编码`（多行粘贴即出结果并复制表格结果，⌘2）
- `项目工作台`（项目总览 ⇄ 全宽双联冻结批次大表，统一承载新建编码与医学审核、流式小包写回、双向可逆一致性抽屉、切库基线增量对比与纯临床 Excel 导出，⌘3）
- `决策库`（分层管理「当前项目专属」与「全局通用」人工决策，支持冲突并排对照与提升为全局通用，⌘4）
- `设置`（零闪跳词典切换、AI 单次连接探测与阶段诊断、外观快捷键，⌘,）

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

v2.5.1 的输出位于 `dist/`，包括 `MedDRA Browser Mac.app`、`meddra-browser-mac.dmg`、`meddra-browser-mac-app.zip` 与 `SHA256SUMS.txt`。安装盘另含 `安装指引.pdf` 和 `放行入口.webloc`，不包含词典或索引。
