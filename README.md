# MedDRA Browser

![MedDRA Browser](frontend/public/brand/app-icon-256.png)

在本机浏览 MedDRA 术语、层级和 SMQ，也可导入 Data Listing 做批量编码审阅。界面为中文，可按已导入版本切换中文、英文和双语，并有浅色、深色两套外观。应用不含 MedDRA 词典，使用前请准备自己有权使用的 ASCII 发行文件夹。

## 下载与打开

在 [GitHub Releases](https://github.com/smkzw/meddra-browser-mac/releases) 下载完整压缩包，解压后再打开。

| 下载 | 适用系统 | 打开方式 |
| --- | --- | --- |
| `meddra-browser-mac-app.zip` | macOS 12 及以上，Apple 芯片或 Intel | 将应用拖到「应用程序」，双击打开 |
| `meddra-browser-portable.zip` | macOS 12 及以上，64 位 Windows 10/11 | 解压到可写目录，双击该系统的第一步文件 |

两个包都自带 Python，不安装任何第三方依赖，首次启动可以离线。Mac App 在自己的窗口内运行，外观跟随系统。便携版启动窗口显示地址后会自动打开浏览器；若浏览器没有打开，可打开同目录的第二步 HTML，或把启动窗口显示的地址复制到浏览器。

Mac 包采用本地签名。首次打开如果出现开发者验证提示，请先确认来源和 Releases 中的 `SHA256SUMS.txt`。设备策略允许时，可在「系统设置 → 隐私与安全性」处理本次打开授权，操作路径见 [Apple 支持](https://support.apple.com/zh-cn/102445)。

## 首次导入词典

1. 在工作台点「选择词典文件夹」。也可从「设置」进入。
2. 选择包含 `soc.asc`、`pt.asc`、`llt.asc`、`mdhier.asc` 等文件的目录，或者包含多个语言、版本词典的上级文件夹。完整的 `MedAscii`、`ascii-291` 及其发行包外层目录均可。
3. 选择版本并等待索引完成，界面顶部会显示进度。索引是每个版本一个的紧凑快照文件，下次直接载入；词典文件变化后会自动重建。
4. 词典路径和索引留在本机。移走原文件夹、切换系统或便携包换电脑后，应在「设置」重新选择可访问的词典路径。

同义词表（MDB4 的 `meddra_synonym_*.asc`）放在词典文件夹旁边时自动启用，可在「设置」预览。

Mac App 沿用 `~/Library/Application Support/MedDRA Browser Mac/data` 中的词典路径配置。便携版将配置与索引保存在解压目录的 `backend/data`。

## 查询

- **搜索**。输入即搜，支持中文、英文、代码和 SMQ 名称；口语说法（「心口疼」「拉肚子」）、MDB4 同义词、颠倒或拼错一个字母也能找到。结果按匹配方式分组，最接近的组排在前面，每组标注原因。输入 8 位代码会直接打开该术语。
- **筛选**。按层级（LLT、PT、HLT、HLGT、SOC、SMQ）和 SOC 过滤；三个开关决定是否使用同义词表、忽略变音符号、显示非当前 LLT。
- **高级搜索**。两个条件，各有「包含 / 开头为 / 完全等于 / 结尾为」，用 AND、OR、NOT 连接。
- **浏览**。左侧层级树（SOC 层级或 SMQ 层级）可筛选、逐级展开；右侧卡片逐级下钻到 LLT，面包屑可回到任意一级。
- **详情**。选中术语后，详情栏显示全部层级路径（主 SOC、次 SOC）、直接子级、所属 SMQ 及广义/狭义范围；SMQ 显示说明、上下级和包含的术语。栏宽可拖动分隔条调整，方向键微调，`Home` 复位。窗口较窄时详情和层级树改为抽屉。
- **Research Bin 与历史**。搜索结果、浏览卡片和详情都可收藏，Bin 支持筛选、导入和导出 CSV/JSON；操作历史保存在本机，点击可重新执行。
- **快捷键**。Mac 为 `⌥ Option`，Windows 为 `Alt`：`1`/`2`/`3` 切换搜索、浏览、编码，`4` Research Bin，`5` 历史记录，`8` 设置；`/` 回到搜索框。
- **外观**。在「设置 → 外观与服务」选择跟随系统、浅色或深色。

## 批量编码审阅

1. 导入 CSV、XLSX、XLSM 的 Data Listing（自动识别 AETERM、MHTERM、CMINDC、AHDESC、ALRTERM、DSDECOD），或直接粘贴术语列表。
2. 每个原文给出候选 LLT 与父级 PT。逐条接受、改码、拒绝或重置；改码时在对话框内检索，选中后自动校验 PT 与 LLT 的层级关系，非当前 LLT 不能作为正式编码。
3. 「批量接受精确匹配」只接受同字面、唯一候选、当前术语且父级 PT 已校验的条目，接受后可按状态回看。
4. 「导出正式编码清单」只含已人工接受或改码的条目，带词典版本、索引签名和来源位置；「导出异常清单」列出待审和已拒绝的条目。

编码在本机处理。草稿只保存在当前页面的内存中：导出所需清单后再关闭窗口、刷新或更换 Listing。会话绑定导入时的词典版本和索引；版本或词典来源变化后会锁定修改和正式导出，直到切回原版本或重置重跑。

## 关闭、退出与更新

- **Mac App**。关闭工作台窗口或按 `⌘Q` 可退出 App 和它启动的本地服务；有未导出的审阅草稿时会先询问。
- **便携版**。工作完成后点击「退出便携版」，或在启动窗口按 `Ctrl+C`。关闭浏览器标签页后服务仍在。再次运行第一步会复用服务并打开新页面。
- **重启**。Mac App 启动故障时在窗口中选择「重新启动」或「查看启动日志」。便携版若连不上，检查启动窗口是否报错，再从第一步启动。
- **更新**。退出后替换 Mac App。便携新版应解压到新目录，首次使用重新选择词典。旧工作中的导出文件请单独保留。

## 构建与测试

前端是 React 18、TypeScript 与 Vite，需要 Node.js 22.12 或更高版本。后端只用 Python 标准库，发布包内置 CPython 3.13。界面按 Safari 15 的能力构建，不加载图标库等运行时依赖。

测试使用仓库内的合成词典，不需要真实 MedDRA 文件；装好 Node.js 与前端依赖后，同一条命令也会运行工作台自身的逻辑测试（接口缓存、CSV 文件、共享状态）：

```bash
PYTHONPATH=backend python3 -B -m unittest discover -s backend -t backend
```

开发运行（`MEDDRA_SOURCE_ROOT` 指向已获授权的词典目录；默认端口 8765，可用 `MEDDRA_BROWSER_PORT` 更改）：

```bash
(cd frontend && npm ci && npm run build)
MEDDRA_SOURCE_ROOT="/path/to/licensed/MedDRA" python3 -B backend/meddra_browser/__main__.py --dev
```

改前端时在 `frontend` 下运行 `npm run dev`，Vite 把 `/api` 转发给同一端口。

在真实词典上测量索引体积与响应时间：

```bash
python3 scripts/benchmark.py --source "/path/to/licensed/MedDRA"
```

构建发布包需要 macOS、Xcode 命令行工具、Node.js 和 Python 3.12+；首次构建会联网下载固定版本的 CPython，之后使用 `build/runtime` 中的缓存：

```bash
python3 scripts/build_release.py              # Mac App 与便携版
python3 scripts/build_release.py --only app   # 只构建 Mac App
```

产物在 `build/`：两个 ZIP 和 `SHA256SUMS.txt`。构建器校验 CPython 归档的 SHA-256，裁剪运行时并预编译字节码，给包内的可执行文件和整个 App 逐个签名，最后确认包里没有词典、缓存和构建机路径。独立 Python 运行时来自 [Astral Python Build Standalone](https://github.com/astral-sh/python-build-standalone/releases)；Python 与 React 的许可文本随包保留在运行时目录和 `notices/` 中。

## License

This repository is source-available under the [MedDRA Browser Personal Non-Commercial License](LICENSE.md). MedDRA data are governed by the applicable MedDRA/MSSO/ICH license terms.
