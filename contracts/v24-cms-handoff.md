# v2.4 CMS 端点与词典交接

## SettingsSheet 接线

- 端点直接绑定 AppState.endpointID，按 EndpointID.allCases 展示 CMS、DGX、自定义。展示当前配置用 currentAIPreset，地址用 endpointID.url()。迁移时旧公网和未知预设回到 CMS，原 DGX 的有效模型选择沿用。
- CMS 只读展示 LLMPreset.cmsModel，固定为 glm-5.3-flash。隐藏 DGX 选择器。档位用 LLMPreset.cmsEfforts，依次为轻度、标准、深度。读取 LLMPreset.cmsEffort(appState.effortByModel[LLMPreset.cmsModel])，写回同一字典项。其他模型 ID 在状态层不能赋给 CMS，请求层也会拒绝。切换配置后清除旧目录。
- DGX 初选 deepseek，模型绑定 modelID，分组及可选档位用 DGXModel.all。deepseek 和 qwen 均默认 low，可选 none、low、medium、high、xhigh。旧 qwen off 和 deepseek max 自动迁移，DeepSeek 超深在请求中映射回 max。提示 qwen 开启思考可能耗时较长。自定义继续绑定 aiCustomURL 和 aiCustomModel，沿用 HTTPS 校验和按地址隔离的钥匙串。
- 只展示 credentialStatus。credentialSource 的 environment、envFile、sharedEnvFile 均属自动识别。SecureField 只绑定临时覆盖 aiApiKey，切换端点或自定义地址时清空。saveAIOverride 保存到钥匙串，传 nil 移除。禁止回显、复制或记录自动识别值。
- 内存覆盖优先，随后依次是钥匙串、进程环境、用户目录 .omp/agent/.env、/Users/Shared/PersonalAppData/ai.env。CMS 和 DGX 分别使用 CMS_SMK_API_KEY 和 DGX_HOME_API_KEY。个人文件要求本人所有且权限 0400 或 0600，共享文件另允许 0440 或 0640。拒绝符号链接和不安全文件。自定义不读内置凭据。

## 测通和批量

沿用 aiConfigRevision 拒绝迟到回调。probeCatalog() 返回的 CMS 模型列表已经过滤，缺少指定模型时报错。probeFirstToken() 会再次核对目录，CMS 固定 low。DGX 按原目录状态和一次确认执行，禁止后台探活按需模型。请求预算按深度为 32,768 或 65,536，测通收到首字即止。

| 模型 | 默认并发 × 每包条数 | 时限 |
| --- | --- | --- |
| CMS glm-5.3-flash | 4 × 8，长原话每包 6 条 | 整包 90 秒，块间 45 秒，超时或解析失败仅拆分未通过项 |
| DGX deepseek | 2 × 20 | 首字至少 240 秒，块间 60 秒 |
| DGX qwen | 3 × 15 | 首字 150 秒，块间 60 秒 |

进度使用现有 AIBatchProgress。90 秒是单包上限，关键词二轮和拆分可使整个任务超过 90 秒。实网数据见 [验证记录](v24-validation.md)。

## 词典

普通启动和刷新先查用户目录，无可用版本时依次只读查找 /Users/Shared/PersonalAppData/MedDRA 下的 dictionaries、data、根目录。遇到首个有版本的目录即停止。临时偏好测试隔离真实共享目录。共享来源不写回 roots，界面请按 releases 和 selectedRelease 判断是否有词典，不能仅检查 roots.isEmpty。索引仍写本账户缓存。
