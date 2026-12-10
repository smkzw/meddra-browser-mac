# 更新记录

本文件记录各版本的改动，格式参照 [Keep a Changelog](https://keepachangelog.com/zh-CN/1.1.0/)。各版本的下载包和 SHA-256 见 [Releases](https://github.com/smkzw/meddra-browser-mac/releases)。

## [0.3.0] - 2026-12-10

整体重做：后端换成紧凑的二进制快照引擎，界面重写，发布流程合并为一个脚本。

### 新增

- **口语说法检索**：临床口语中文映射把口语指向规范措辞，例如「心口疼」→「胸痛」、「心梗」→「心肌梗死」。映射同时用于检索和编码建议，每个候选都写明命中的字段和原因。
- **相邻字母颠倒的容错**：`haedache` 这样的笔误会作为模糊候选找到对应术语。
- **深色外观**：浅色、深色两套外观，可以跟随系统。

### 改进

以下数字是在同一台 Apple 芯片 Mac、同一份 MedDRA 29.1 中英文词典上测得的中位数，对比 0.2.1。

| 项目 | 0.2.1 | 0.3.0 |
| --- | --- | --- |
| 建索引 / 索引体积 | 3.6 s / 114.8 MB | 1.8 s / 52.4 MB |
| 精确匹配一个英文术语 | 601 ms | 2.2 ms |
| 常见词 `pain`（PT + LLT） | 2441 ms | 8.0 ms |
| 拼错一个字母 | 515 ms | 2.0 ms |
| 按代码取术语 / 取详情 | 138 ms / 133 ms | 0.011 ms / 0.010 ms |
| SMQ 详情 | 1364 ms | 0.53 ms |
| 高级搜索 | 138 ms | 4.9 ms |
| 编码建议 20 个词 | 20.9 ms | 1.0 ms |
| 冷启动到索引就绪 | 4.26 s | 2.41 s |
| 再次打开页面 | 13 个请求 / 680 KB | 8 个请求 / 16 KB |
| 输入到出结果 | 531–744 ms（需按回车） | 206–223 ms（即搜即出） |
| JS + CSS | 311.9 KB | 277.5 KB |
| Mac App 体积 | 174 MB | 102 MB |

没有提升或略有下降的：热启动基本持平（0.56 → 0.50 s），编码建议 19–21 倍，高级搜索 28 倍，静态页面 6 倍；峰值内存 323 → 375 MB，首次打开多花 0.17 s 提前载入索引。

- **引擎**：每个版本生成一个紧凑的二进制快照，查询直接查快照，不再逐次扫描词典或经过 SQLite 缓存。后端只用 Python 标准库。
- **搜索**：输入即搜，不用按回车。结果按匹配方式分组，按最高分排序，每行注明命中原因。输入变化时，不再对应当前输入的旧结果会立刻变淡。
- **界面**：搜索、浏览、编码、设置四个区域重做，编码审阅、Research Bin、历史记录和 SMQ 详情沿用同样的用途。详情栏和层级树的宽度可拖动分隔条调整，方向键微调；窗口较窄时改为抽屉。界面不再加载图标库，图标全部内联。
- **启动**：Mac App 的外观跟随系统。
- **发布**：只剩 `scripts/build_release.py` 一个脚本。三个平台（Apple 芯片 Mac、Intel Mac、Windows）的运行时都会裁剪并预编译；发布前逐个文件检查，带词典、缓存、构建机路径或 macOS 文件属性的包不会被发布，Mac App 用任何解压工具解压后签名都有效。两个「第一步」启动文件都有自动化测试。

### 行为变化

- SOC 按官方 `intl_ord.asc` 的顺序展示。
- 层级浏览先走主 SOC；LLT 在 SOC 筛选中沿用父级 PT 的归属。
- 同义词替换和口语映射默认开启，可以在搜索区关闭同义词表。
- 旧版留下的 `*.sqlite` 缓存不再使用，新版本在首次启动时建立自己的索引；词典路径配置自动沿用。

### 移除

- App Store 打包、提审脚本和相关文档。
- 后端的第三方依赖（原先基于 FastAPI）和 `requirements.txt`。
- 旧的构建脚本（`build_macos_app.sh`、`build_portable_package.sh`、`build_free_release.sh`、`build_runtime.py` 等）和 `install_macos_dictionaries.sh`。词典统一在「设置」里选择文件夹。

### 开发

- 测试从 1,322 行增加到 5,023 行，共 430 项，在 Python 3.9、3.12、3.13、3.14 上通过；其中 15 项是工作台自身的逻辑检查（Node）。
- 产品代码 15,445 行 / 554 KB → 9,446 行 / 442 KB。
- 功能与测试的对应关系见 [覆盖矩阵](docs/mdb_manual_coverage.md)。

### 已知限制

- Windows 便携版只校验了启动文件、包内容和字节码，没有在 Windows 上运行过。
- Intel Mac 切片通过 Rosetta 2 验证，没有在真实的 Intel 处理器上运行过。
- 临床口语中文映射表（106 条）没有经过医学团队逐条审阅。正式编码始终需要人工确认。

## [0.2.1] - 2026-11-20

- 统一工作台和便携入口的卡片样式，保留高密度布局。
- 通用 Mac App 优先使用 Apple 芯片原生运行时，兼容 Intel Mac；便携版在 Rosetta 终端中启动时也会为 Apple 芯片选择 arm64 运行时。

## [0.2.0] - 2026-11-20

- 工作台采用高密度的暖白橙色界面，层级树、搜索和关系面板并排显示。结果显示真实总数，可以继续加载。
- CSV 和 Excel Listing 可以本地导入。候选默认待审，支持人工接受与改码。正式编码只导出当前 LLT 及经校验的父级 PT，并记录词典版本、索引签名与来源行；待审和拒绝的条目另有异常清单。
- Mac App 与便携版都随包提供运行环境。Mac App 提供启动恢复和系统文件选择、保存对话框。便携版支持端口占用恢复，可以从工作台退出并清除旧启动地址。

## [0.1.14] - 2026-08-17

- 修复本机 8765 端口被其他程序占用时 macOS 提示「本地服务启动失败」。
- 从 Finder 启动的 App 在旧的 Documents 路径不可用时，回退到应用自带的词典目录。
- 加固 Windows 便携启动器的 UTF-8 控制台和离线依赖检测。便携包选择可用的本地端口，为第二步入口页写入实际地址，正常退出时清除。

## [0.1.8] - 2026-07-03

- 索引进度显示百分比、阶段和已处理 / 总记录数，全部来自真实的索引流程。
- 重建索引期间，搜索、详情、层级树等操作等待索引就绪，不再弹出内部错误。
- 修复重建索引时旧的 SQLite 缓存导致进度提前显示为就绪。

## [0.1.7] - 2026-07-03

- 切换版本时的解析状态改为顶部提示，不再显示成错误。
- 设置页显示识别到的版本和语言状态。
- 新安装默认不绑定任何词典，只使用用户在设置里选择的文件夹。

## [0.1.6] - 2026-07-03

- 修复 Mac 便携版第一步显示已启动、服务实际没有运行的问题。
- 便携入口页改为等本地服务可以访问后再进入工作台。

## [0.1.5] - 2026-07-03

- 便携包合并为 Windows 与 Mac 共用的一个版本，根目录提供「第一步」启动文件和「第二步」入口页。
- Mac App 和便携版改为进入系统后在设置页选择词典文件夹，并增加没有绑定词典时的引导。

## [0.1.4] - 2026-07-03

- 设置页和发布元数据不再暴露本机路径和 SQLite 缓存。
- 增加系统原生的词典文件夹选择窗口，保留手动输入路径的方式；支持多个词典根目录和上级文件夹。

## [0.1.3] - 2026-07-03

- 修复最大化或拖动左右栏之后，中间结果列表被压缩成窄列的问题。

## [0.1.2] - 2026-07-03

- 修复 macOS 双击启动 `/Applications/MedDRA Browser Mac.app` 的问题，按打包时的 Python 架构匹配，避免 Apple 芯片上的架构不兼容。
- 增加把已授权的词典复制到应用数据目录的脚本；README 增加 Documents 隐私权限说明。

## [0.1.1] - 2026-07-03

- 修复移动到 `/Applications` 之后的相对路径和运行时依赖下载问题。此版本随即被 [0.1.2] 替代。

## [0.1.0] - 2026-07-02

- 首个源码可见的个人非商业版本。本地服务加浏览器界面，便携包一个。

[0.3.0]: https://github.com/smkzw/meddra-browser-mac/releases/tag/v0.3.0
[0.2.1]: https://github.com/smkzw/meddra-browser-mac/releases/tag/v0.2.1
[0.2.0]: https://github.com/smkzw/meddra-browser-mac/releases/tag/v0.2.0
[0.1.14]: https://github.com/smkzw/meddra-browser-mac/releases/tag/v0.1.14
[0.1.8]: https://github.com/smkzw/meddra-browser-mac/releases/tag/v0.1.8
[0.1.7]: https://github.com/smkzw/meddra-browser-mac/releases/tag/v0.1.7
[0.1.6]: https://github.com/smkzw/meddra-browser-mac/releases/tag/v0.1.6
[0.1.5]: https://github.com/smkzw/meddra-browser-mac/releases/tag/v0.1.5
[0.1.4]: https://github.com/smkzw/meddra-browser-mac/releases/tag/v0.1.4
[0.1.3]: https://github.com/smkzw/meddra-browser-mac/releases/tag/v0.1.3
[0.1.2]: https://github.com/smkzw/meddra-browser-mac/releases/tag/v0.1.2
[0.1.1]: https://github.com/smkzw/meddra-browser-mac/releases/tag/v0.1.1
[0.1.0]: https://github.com/smkzw/meddra-browser-mac/releases/tag/v0.1.0
