# MedDRA Browser

[![Release](https://img.shields.io/github/v/release/smkzw/meddra-browser-mac?label=Release)](https://github.com/smkzw/meddra-browser-mac/releases)
[![License](https://img.shields.io/badge/license-Personal%20Non--Commercial-blue)](LICENSE.md)
![Platforms](https://img.shields.io/badge/platforms-macOS%2012%2B%20%C2%B7%20Windows%2010%2F11-lightgrey)

在本机浏览 MedDRA 术语、层级和 SMQ，并对 Data Listing 做批量编码审阅。中文界面，可按版本切换中文、英文或双语显示，有浅色、深色两套外观。Mac App 与 Mac/Windows 便携版都自带运行环境：不安装依赖，运行时不联网。

> **应用不包含 MedDRA 词典。** 使用前请准备自己有权使用的 MedDRA ASCII 发行文件。本项目与 ICH、MSSO 没有关系，采用个人非商业许可，详见[许可](#许可)。

![MedDRA Browser 首屏](docs/screenshots/hero-light.png)

## 能做什么

- **检索**：中英文术语、8 位代码、SMQ 名称；口语说法（「心口疼」「心梗」）、MDB4 同义词、颠倒或拼错一个字母也能找到。
- **浏览**：SOC → HLGT → HLT → PT → LLT 逐级下钻，左侧层级树可筛选，右侧详情栏显示全部层级路径和直接子级。
- **SMQ**：查看 SMQ 的说明、上下级和包含的术语，区分广义与狭义范围；从术语反查它属于哪些 SMQ。
- **批量编码审阅**：导入 CSV、XLSX、XLSM 的 Data Listing 或直接粘贴术语列表，逐条接受、改码、拒绝，导出正式编码清单与异常清单。
- **Research Bin 与历史**：收藏术语和 SMQ，回看并重做最近 100 条操作。
- **离线**：检索、编码、导出全部在本机完成，运行时不向外部发送任何请求。

## 界面

### 搜索与详情

输入即搜，不用按回车。结果按匹配方式分组，最接近的组排在前面，每行注明命中的原因。选中一条结果后，右侧详情栏显示层级路径、直接子级和所属 SMQ。

![搜索「头痛」并打开详情](docs/screenshots/search-light.png)

### 层级浏览

左侧是 SOC 层级树或 SMQ 层级树，右侧是当前一级的卡片。点卡片进入下一级，面包屑可以回到任意一级；详情栏跟着显示当前术语。

![层级浏览（深色外观）](docs/screenshots/browse-dark.png)

### 批量编码审阅

每个原文术语给出候选 LLT 与父级 PT，并标明匹配依据（完全匹配、口语映射、同义词、模糊候选）和分数。所有候选默认「待人工确认」。

![批量编码审阅](docs/screenshots/coding-light.png)

### 设置

绑定词典文件夹、切换版本、查看索引状态、预览同义词表、选择外观。

![设置](docs/screenshots/settings-light.png)

## 下载与打开

在 [Releases](https://github.com/smkzw/meddra-browser-mac/releases) 下载。

| 下载 | 适用系统 | 打开方式 |
| --- | --- | --- |
| `meddra-browser-mac.dmg` | macOS 12 及以上，Apple 芯片或 Intel | 双击打开安装盘，按窗口里的步骤把应用拖进「应用程序」 |
| `meddra-browser-mac-app.zip` | 同上 | **先解压**，再把应用拖进「应用程序」 |
| `meddra-browser-portable.zip` | macOS 12 及以上；64 位 Windows 10/11 | 解压到可写目录，双击该系统的第一步文件 |

三个包都自带 Python，不安装任何第三方依赖，首次启动可以离线。

### 校验下载

`SHA256SUMS.txt` 列出 DMG 和两个 ZIP 的 SHA-256。在下载目录运行：

```bash
shasum -a 256 -c SHA256SUMS.txt          # macOS
certutil -hashfile meddra-browser-portable.zip SHA256   # Windows，逐个文件
```

### Mac App

1. 双击 `meddra-browser-mac.dmg`，安装盘的窗口里就是四步指引。把 **MedDRA Browser Mac** 拖进 **Applications**（「应用程序」）。
2. 到「应用程序」里双击打开。**第一次一定会被系统拦下**：Mac 包是本地签名的，没有 Developer ID 签名和公证，macOS 对所有这样下载的 App 都先提示“Apple 无法验证…”。这时点 **「完成」**，不要点「移到废纸篓」（那会删掉 App）。
3. 回到安装盘的窗口，双击 **「放行入口」**，它会打开「系统设置 → 隐私与安全」底部的「安全性」。点 **「仍要打开」**，系统会再提示一次，再点 **「仍要打开」**（有的版本写作「打开」）。
4. 之后就可以像平常一样双击打开。以后每换一份新下载的 App，需要再确认一次。

有的 Mac 会在双击安装盘时就先拦下，提示“未打开…dmg / Apple 无法验证…”。同样点「完成」，再看「系统设置 → 隐私与安全」底部的「安全性」里有没有带 DMG 文件名的「仍要打开」；没有的话，在「终端」运行 `xattr -dr com.apple.quarantine ~/Downloads/meddra-browser-mac.dmg`（路径按实际位置修改），再双击安装盘。

macOS 14 及更早的版本也可以在「应用程序」里右键点按应用，选「打开」。想完全跳过确认，可以在核对 SHA-256 之后运行 `xattr -dr com.apple.quarantine "/Applications/MedDRA Browser Mac.app"`。完整的说明、示意图和常见问题都在安装盘里的《安装与配置指引》里。

关闭工作台窗口或按 `⌘Q` 会退出 App 和它启动的本地服务。

### 便携版

1. 完整解压到一个可写的文件夹。
2. macOS 双击 `【Mac】第一步：请双击我运行.command`；Windows 双击 `【Windows】第一步：请双击我运行.bat`。
3. 启动窗口显示地址后会自动打开浏览器。如果浏览器没有打开，打开同目录的 `第二步：双击我开始MedDRA浏览.html`，或把启动窗口里的地址复制到浏览器。
4. 用完后点击工作台右上角的退出按钮，或在启动窗口按 `Ctrl+C`。

同一个便携文件夹只能运行一个实例。服务运行期间再次双击第一步，只会重新打开工作台。macOS 第一次运行 `.command` 如果被拦截，右键该文件并选择「打开」。

便携版没有数字签名。Windows 如果弹出安全提示，请先核对 `SHA256SUMS.txt`，再决定是否继续。

## 第一次使用：绑定词典

1. 打开「设置」（右上角的齿轮，或 `Alt+8`），点击「选择词典文件夹」。
2. 选择包含 `soc.asc`、`pt.asc`、`llt.asc`、`mdhier.asc` 等文件的目录，或者包含多个语言、版本词典的上级文件夹。完整的 `MedAscii`、`ascii-291` 及其发行包外层目录都可以。找不到系统选择窗口时，也可以把路径粘贴到输入框后点「手动加入路径」。
3. 等待索引完成，界面顶部会显示进度。之后在顶部的版本下拉框里切换版本，默认使用最新的可用版本。

- **多语言**：同一版本的英文和中文发行文件放在同一个上级目录下时，会自动合并为一个双语版本。只有一种语言的版本也可以用，版本列表里会标注「缺少 zh」或「缺少 en」。
- **多版本**：可以选择一个包含多个版本的大目录，应用会自己找到它们。
- **索引**：每个版本生成一个紧凑的索引文件，下次直接载入。词典文件变化后会自动重建。需要时也可以在「设置 → 索引状态」手动重建。
- **同义词表**：MDB4 的 `meddra_synonym_english.asc` 和 `meddra_synonym_chinese.asc` 放在词典文件夹或其上级目录时自动启用，可在「设置 → 同义词表预览」查看。

应用只读取词典文件，不会修改它们。移走原文件夹、切换系统或便携包换电脑之后，在「设置」里重新选择词典路径。

## 功能详解

### 搜索

支持中文、英文、代码和 SMQ 名称。输入 8 位代码会直接打开该术语的详情。

| 结果分组 | 含义 | 例子 |
| --- | --- | --- |
| 完全匹配 | 术语文本与查询完全一致 | `头痛` → 头痛 / Headache（PT 10019211） |
| 词序变体 | 词元相同，词序或词形不同 | |
| 同义词扩展 | 经同义词表或口语映射改写后命中 | `心口疼` → 胸痛 / Chest pain |
| 包含匹配 | 术语名称包含查询 | `头痛` → 偏头痛、紧张性头痛…… |
| 代码匹配 | MedDRA 代码等于或包含这串数字 | `100192` → 代码以其开头的术语 |
| 模糊候选 | 拼写或近似文本候选，数字是相似度 | `myocardial infarctoin` → 心肌梗死 / Myocardial infarction |
| SMQ 匹配 | SMQ 名称、代码、描述或内容术语匹配 | |

- **口语与错拼**：临床口语中文映射把「心口疼」指向「胸痛」、「心梗」指向「心肌梗死」；相邻两个字母颠倒、拼错一个字母都能作为模糊候选找到。每个候选都写明命中的字段和原因，方便判断。
- **筛选**：按层级筛选（默认只搜 PT；可以加入 LLT、HLT、HLGT、SOC 或 SMQ），按 SOC 过滤。LLT 在 SOC 过滤中沿用父级 PT 的归属。
- **三个开关**：使用同义词表、忽略变音符号、显示非当前 LLT 和非活动 SMQ 条目。非当前术语会明确标注，编码时不能作为正式编码。
- **高级搜索**：两个条件，各有「包含 / 开头为 / 完全等于 / 结尾为」，用 AND、OR、NOT 连接。
- **上一条 / 下一条**：在最近做过的查询之间来回。
- **翻页**：每组一次显示 30 条，可以翻页或加载下一批；每组标题上是该组的总数。

### 浏览与详情

- **层级树**：左侧可以在 SOC 层级和 SMQ 层级之间切换，支持按名称或代码筛选，逐级展开。
- **卡片下钻**：点卡片进入下一级，面包屑回到任意一级。没有下级的术语，点卡片直接打开详情。
- **详情栏**：显示术语的全部层级路径（主 SOC 与次 SOC 分列）、直接子级、所属 SMQ 及广义/狭义范围，提供复制代码、复制术语、导出层级路径 CSV。
- **栏宽**：详情栏和层级树的宽度可以拖动分隔条调整，方向键微调，`Home` 复位。窗口较窄时，两者改为抽屉。

### SMQ

- 可以按 SMQ 名称、SMQ 代码、内容术语的代码和 SMQ 说明搜索。
- SMQ 详情显示说明、上级和下级 SMQ、包含的术语；`smq_content.asc` 中的范围 1 / 2 / 0 分别显示为广义、狭义、子级 SMQ，并标明有效或非活动。
- 术语详情里的「SMQ 成员关系」可以从术语反查。
- SMQ 详情可以导出 CSV，包含范围与状态字段。

### Research Bin 与历史

- 搜索结果、浏览卡片和详情都可以加入 Research Bin，支持筛选、清空、导入与导出 CSV/JSON。
- 最近 100 条操作（搜索、查看、编码等）保存在本机，点击可以重新执行。

### 批量编码审阅

1. **导入**：点击「导入 Listing」选择 CSV、XLSX、XLSM 文件（支持多 Sheet），或把文件拖到导入区。应用自动识别需要编码的列：`AETERM`、`MHTERM`、`CMINDC`、`AHDESC`、`ALRTERM`、`DSDECOD`，以及「不良事件名称」「疾病名称」「用药原因」等中文列名。CSV 支持 UTF-8 和 GB18030 编码。也可以直接粘贴术语列表（每行一个）先做一次干跑。
2. **建议**：每个原文术语给出候选 LLT 与父级 PT，全部默认「待人工确认」。没有任何条目会被自动确认为编码。
3. **审阅**：逐条接受、改码、拒绝或重置。改码时在对话框里检索，选中后自动校验 PT 与 LLT 的层级关系；非当前 LLT 不能作为正式编码。
4. **批量接受精确匹配**：只接受同时满足四个条件的条目：与原文同字面（区分大小写）、只有一个候选、是当前术语、父级 PT 已校验。大小写不同、多个候选或没有父级 PT 的条目都会被排除，操作前会再确认一次。
5. **导出**：「导出正式编码清单」只包含已人工接受或改码的条目，带词典版本、索引签名和来源位置（项目编号、表单编号、受试者编号、行号）；「导出异常清单」列出待审和已拒绝的条目。两份都是 CSV。

导出内容只保留定位决定所需的来源信息，不带入其他受试者信息。

> **草稿只保存在当前页面的内存里。** 关闭窗口、刷新页面或更换 Listing 之前，请先导出需要保留的结果；有未导出的草稿时，应用会先提醒。会话绑定导入时的词典版本和索引；版本或词典来源变化后，修改和正式导出会锁定，直到切回原版本或重置重跑。

### 快捷键

| 快捷键 | 作用 |
| --- | --- |
| `Alt+1` / `Alt+2` / `Alt+3` | 切换到搜索、浏览、编码 |
| `Alt+4` | 打开或关闭 Research Bin |
| `Alt+5` | 打开或关闭操作历史 |
| `Alt+8` | 打开设置 |
| `/` | 回到搜索框 |
| `Esc` | 关闭抽屉和对话框 |

Mac 上是 `⌥ Option`，Windows 上是 `Alt`。

### 外观与语言

- 外观在「设置 → 外观与服务」选择：跟随系统、浅色或深色。
- 顶部可以切换中文、英文、双语显示。检索按显示语言进行；当前版本缺少某种语言时会回退显示另一种。

## 数据、隐私与安全

- **只在本机运行**：服务只监听 `127.0.0.1`，优先使用 8765 端口，被占用时改用其他空闲端口。服务校验请求的 Host 和 Origin，其他网页无法调用这个本地接口。
- **不联网**：运行时不向外部发送任何请求，没有遥测，也不需要账号。
- **不改动词典**：应用只读取词典文件。
- **不上传**：导入的 Listing、编码草稿和导出文件都留在本机。

| 内容 | 位置 |
| --- | --- |
| 词典路径配置、索引、启动日志（Mac App） | `~/Library/Application Support/MedDRA Browser Mac/data` |
| 词典路径配置、索引（便携版） | 解压目录下的 `backend/data` |
| 外观、语言、检索选项、Research Bin、历史记录、栏宽 | 工作台所在的浏览器本地存储 |
| 编码草稿 | 仅当前页面的内存，不写入磁盘 |

要彻底清除本机数据：退出应用后删除上面对应的文件夹。便携版删除整个解压目录即可。

## 性能

下面是在一台 Apple 芯片 Mac 上、用 MedDRA 29.1 中英文词典测得的中位数，对比上一版 0.2.1。新旧版本各用自己包内的 CPython 3.13.18，可以用 `scripts/benchmark.py` 复测。

| 项目 | 0.2.1 | 0.3.0 |
| --- | --- | --- |
| 建索引 | 3.6 s | 1.8 s |
| 索引体积 | 114.8 MB | 52.4 MB |
| 精确匹配一个英文术语 | 601 ms | 2.2 ms |
| 常见词 `pain`（PT + LLT） | 2441 ms | 8.0 ms |
| 拼错一个字母 | 515 ms | 2.0 ms |
| 按代码取术语 / 取详情 | 138 ms / 133 ms | 0.011 ms / 0.010 ms |
| SMQ 详情 | 1364 ms | 0.53 ms |
| 高级搜索 | 138 ms | 4.9 ms |
| 冷启动到索引就绪 | 4.26 s | 2.41 s |
| 再次打开页面传输量 | 680 KB | 16 KB |

峰值内存比上一版高一些（323 → 375 MB）。第一次打开会提前载入索引，多花约 0.17 s。

## 常见问题

**打开 Mac App 时提示“Apple 无法验证…”。**
第一次打开一定会出现。点「完成」，然后回到安装盘双击「放行入口」，或在「系统设置 → 隐私与安全」底部的「安全性」点「仍要打开」。不要点「移到废纸篓」。这与 [Apple 对身份不明开发者的 App 的说明](https://support.apple.com/zh-cn/102445)一致。

**双击安装盘（.dmg）时就提示“Apple 无法验证…”。**
有的 Mac 会在打开安装盘之前先检查里面的 App。点「完成」，到「系统设置 → 隐私与安全」底部的「安全性」找带 DMG 文件名的「仍要打开」；没有时运行 `xattr -dr com.apple.quarantine` 加上 DMG 的路径，再双击。

**能不能不出现这个提示？**
装了本地签名的 App 都会出现，安装包无法避免；只有 Apple Developer ID 签名并公证才能免去。另一种办法是先核对 SHA-256，再运行 `xattr -dr com.apple.quarantine "/Applications/MedDRA Browser Mac.app"`。

**版本列表里显示「缺少 zh」或「缺少 en」。**
这个版本只找到了一种语言的词典文件。把另一种语言的同版本发行文件放到同一个上级目录下，再点「重建当前版本」或重新选择词典文件夹。

**换了电脑，或者移动了词典文件夹。**
在「设置」里重新选择可以访问的词典路径。便携版换电脑后需要重新选择。

**什么时候会重建索引？**
词典文件发生变化后自动重建；也可以在「设置 → 索引状态」手动重建。索引文件损坏或缺失时同样会重建。

**支持哪些 MedDRA 版本？**
凡是包含 `soc.asc`、`hlgt.asc`、`hlt.asc`、`pt.asc`、`llt.asc`、`mdhier.asc` 和 SMQ 文件的 ASCII 发行版都可以。开发时用 28.0 到 29.1 的中英文发行文件验证过。

**从 0.2.1 升级需要做什么？**
直接替换「应用程序」里的 App。词典路径配置会沿用；第一次启动会为新版建立索引，之后旧版留下的 `*.sqlite` 缓存可以手动删除。编码草稿不会跨版本保留，替换前请先导出。

**编码审阅的结果会被自动确认吗？**
不会。所有候选默认「待人工确认」，「批量接受精确匹配」只处理同字面、唯一候选、当前术语且父级 PT 已校验的条目，并在操作前再确认一次。

**可以用于商业或机构的生产环境吗？**
不可以。本项目采用个人非商业许可，商业使用、机构生产环境使用和托管服务都需要另行取得许可，见[许可](#许可)。

## 从源码构建

前端是 React 18、TypeScript 与 Vite，需要 Node.js 22.12 或更高版本。后端只用 Python 标准库，可以在 Python 3.9 到 3.14 上运行，发布包内置 CPython 3.13。界面按 Safari 15 的能力构建，不加载图标库等运行时依赖。

### 测试

测试使用仓库内的合成词典，不需要真实 MedDRA 文件。装好 Node.js 与前端依赖后，同一条命令也会运行工作台自身的逻辑测试（接口缓存、CSV 文件、共享状态）：

```bash
PYTHONPATH=backend python3 -B -m unittest discover -s backend -t backend
```

### 开发运行

`MEDDRA_SOURCE_ROOT` 指向已获授权的词典目录。开发模式默认端口 8765，可用 `MEDDRA_BROWSER_PORT` 更改。

```bash
(cd frontend && npm ci && npm run build)
MEDDRA_SOURCE_ROOT="/path/to/licensed/MedDRA" python3 -B backend/meddra_browser/__main__.py --dev
```

改前端时在 `frontend` 下运行 `npm run dev`，Vite 把 `/api` 转发到同一端口。

### 测量

在真实词典上测量索引体积与响应时间：

```bash
python3 scripts/benchmark.py --source "/path/to/licensed/MedDRA"
```

### 构建发布包

需要 macOS、Xcode 命令行工具、Node.js 和 Python 3.12 及以上版本；安装盘的背景和指引用无头 Chrome 渲染，所以还需要 Google Chrome 或 Microsoft Edge。首次构建会联网下载固定版本的 CPython，之后使用 `build/runtime` 中的缓存：

```bash
python3 scripts/build_release.py              # Mac App（ZIP 与 DMG）与便携版
python3 scripts/build_release.py --only app   # 只构建 Mac App
```

产物在 `build/`：`meddra-browser-mac.dmg`、两个 ZIP 和 `SHA256SUMS.txt`。构建器校验 CPython 归档的 SHA-256，裁剪运行时并预编译字节码，给包内的可执行文件和整个 App 逐个签名，最后逐个文件确认包里没有词典、缓存和构建机路径。DMG 的窗口背景和《安装与配置指引》由 `scripts/dmg/` 里的两个页面渲染而成，Finder 的窗口布局由脚本直接写出，不依赖第三方工具。独立 Python 运行时来自 [Astral Python Build Standalone](https://github.com/astral-sh/python-build-standalone/releases)；Python 与 React 的许可文本随包保留在运行时目录和 `notices/` 中。

## 反馈

遇到问题时请到 [Issues](https://github.com/smkzw/meddra-browser-mac/issues) 告诉我们：系统版本、MedDRA 版本、复现步骤和启动日志（Mac App 的「查看启动日志」，或便携版启动窗口里的内容）。**请不要上传词典文件、Data Listing 或任何含受试者信息的内容。**

## 版本记录

各版本的改动见 [CHANGELOG.md](CHANGELOG.md)，下载见 [Releases](https://github.com/smkzw/meddra-browser-mac/releases)。

## 许可

本仓库依据 [MedDRA Browser Personal Non-Commercial License](LICENSE.md) 以源码可见方式提供：可以下载、运行和修改，用于个人非商业目的。商业使用、机构生产环境使用和托管服务需要另行取得许可。MedDRA 数据适用相应的 MedDRA / MSSO / ICH 许可条款，本仓库不包含也不分发这些数据。

---

## English quick start

MedDRA Browser is a local, Chinese-language workbench for browsing MedDRA terms, hierarchies and SMQs, and for reviewing MedDRA coding of a data listing. It ships no dictionary: point it at ASCII distribution files you are licensed to use.

1. Download `meddra-browser-mac.dmg` (macOS 12 or later, Apple silicon or Intel) from [Releases](https://github.com/smkzw/meddra-browser-mac/releases), verify it against `SHA256SUMS.txt`, open it and drag the app to Applications. The window shows the steps. The app is locally signed, so macOS stops the first launch with “Apple 无法验证…”: click 完成 (Done), then open 「放行入口」 in the disk image and click 仍要打开 (Open Anyway). `meddra-browser-mac-app.zip` (extract first) and `meddra-browser-portable.zip` (macOS 12 or later; 64-bit Windows 10/11) are still published.
2. Open it, go to Settings (the gear button) and choose the folder that holds your MedDRA ASCII files.
3. Search, browse and review coding in the three tabs. Everything runs on `127.0.0.1`; the app makes no outbound requests.

The interface is Chinese only. The project is not affiliated with ICH or MSSO and is licensed for personal, non-commercial use; see [LICENSE.md](LICENSE.md).
