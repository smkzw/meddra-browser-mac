# MedDRA v2.0 后端终测记录

2026-12-25 在本机以 `83ccbe7` 为基线，使用 MedDRA 29.1 双语词典。未修改前端、设计资源、SwiftPM 依赖或索引格式。

## 验证结果

- `swift build` 成功，`swift test -c release` 通过 55 项，失败 0，跳过 0。新增测试见 `Tests/MedDRACoreTests/FinalBackendTests.swift`。
- 120 条 golden 中，105 条单项的 Recall@1、Recall@5 均为 100%，MRR 为 1.000。15 条复合事件漏识别 0，错误精确接受 0。
- `ALT/AST升高` 等四种连接形式均提示两项检查，候选未出现 10041887。中英文连接词、混合分隔和嵌套事件合计另测 7 例，子项均有候选，直接接受均被拒绝。比值和“中和抗体”未误拆。白蛋白/球蛋白比值降低首位 10001565，AST/ALT 比值升高首位 10092612，空格变体走 C1。
- 普通检索及 LLT 批量建议中，“血氧饱和度下降”首位 10033318，“高钾”首位为高钾血症且保留跨 SOC 提示，两者均需人工确认。分数在排序前确定，同分的 C2 警示候选优先保留与原词相同的前缀。
- 8 个合成隐私列全部被识别，逐列强制指定溯源均被拒绝，草稿和两份 CSV 中探针泄漏为 0。另测双行表头和篡改草稿。子 SMQ 导出含双语名称，复用统一 CSV 公式中和逻辑。

## 原始 EDC 隔离复测

样本按提供的清单顺序编号。独立 XML 解析核对推荐列集合、表头行号及两份 CSV 的来源位置和原词。下表仅列工作表及预期字段 OID，合计 476 张工作表，36/36 列匹配，16,642 个非空位置逐项一致。另以 4 列 10 行 CSV 和 XLSX 验证目录默认推荐 0 列且可手工选择。

|样本|工作表数|自动推荐的工作表与字段|非空位置|目录混入|漏选|
|---|---:|---|---:|---:|---:|
|1|53|AE AETERM、MH MHTERM、PR PRTRT|1,617|0|0|
|2|62|MH MHTERM、SH SHTERM、ALR ALRTERM、PR PRTRT、AE AETERM|4,659|0|0|
|3|54|MH--既往及现病史 MHTERM、AH--过敏史 MHARSN、PR--既往及合并非药物治疗 PRTRT、AE--不良事件 AETERM、DSEOS--研究结束页 DSTERM|1,728|0|0|
|4|73|AE AETERM、MH1 MH1TERM、PR1 PR1TERM、PR2 PR2TERM、PR3 PR3TERM|4,534|0|0|
|5|52|AE AETERM、MH MHTERM、PR PRTERM|1,089|0|0|
|6|58|AE AETERM、AH AHSP、MH MHTERM、PR PRTERM、SH SHTERM|353|0|0|
|7|58|AE AETERM、AH AHSP、MH MHTERM、PR PRTERM、SH SHTERM|886|0|0|
|8|66|AE AETERM、MH MHTERM2、MHDIAG MHTERM、PR PRTRT2、PRSUR PRTRT|1,776|0|0|

修复前样本 4、5、8 的 DOMAIN_NAME 误选列分别有 137、49、63 条，共 249 条。样本 1、2、6、7 的 TOC 也曾被推荐。复测 7 张目录均无推荐列。表头判定基于结构和表单名枚举，无项目或表名排除规则。

核对范围为套件定义的标准、编号及过敏症状字段。根据原始表头增加 AHSP、TERM/TRT 后置编号，排除关联编号、是非项及 INDC 选项。CMTERM、MHATRT、SHREAS、MHPADESC 仍按既有约定手选。模拟审阅仅验证数据处理完整性，不代表真实受试者的编码已通过医学审定。

EDC 仅在权限 0700 的私有临时目录中解析只读副本。138 个源 ASC 和 8 份原始工作簿的 SHA-256、字节数及纳秒级修改时间前后一致，临时副本及索引已清理。

## Neon 交接

- 无新增公开字段。批量建议首项若为非当前原词，沿用 `term.current == false` 和 `.nonCurrentLLT`。实测 10000001、10000012 对应中文名称的带空格及无空格形式。保留首项用于警示，禁用直接接受，核实后走人工改码。复合提示沿用 `compoundAlert`。行为详见 `contracts/core-api.md`。
- 临时应用使用本次打包脚本生成的 plist 与语言资源，在简体中文偏好下读取运行态菜单，文件、编辑、显示、窗口、帮助均为中文。系统和 `MedDRAAppMain.swift` 自定义菜单均叫“显示”，请前端合并或改名。本轮未制作正式 DMG 或安装应用。
