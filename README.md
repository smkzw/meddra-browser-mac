# MedDRA 原生工作站

SwiftPM、macOS 14+、无第三方 Swift 依赖。当前包含 MedDRACore 的本地索引、五级树、SMQ 与临床检索；SwiftUI 仍为占位入口，尚不能作为完整临床编码应用使用。

```sh
python3 scripts/sync_tokens.py --check
swift build
swift test
swift run MedDRAApp
```

带授权本地词典的完整基准与测试：

```sh
python3 scripts/benchmark_m2a.py '/path/to/MedDRA' --test
```

源词典只读，缓存写入系统临时目录并在结束后删除。默认测试不需要用户词典，真实词典检查按环境跳过。

当前查询质量和 P95 达标；构建时间与完整查询峰值内存尚未全部达标，详见 [实施状态](contracts/implementation-status.md)、[API](contracts/core-api.md)、[评测口径](contracts/golden-evaluation.md)。

旧 Python/React/Windows 版保留在既有 v0.3.3 Release/Tag。scripts/dmg/ 的 HTML 是历史素材，尚未完成新版打包与视觉验收。
