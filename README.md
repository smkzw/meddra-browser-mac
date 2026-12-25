# MedDRA 原生工作站（重建中）

SwiftPM，macOS 14+，无第三方 Swift 依赖。

```sh
python3 scripts/sync_tokens.py --check
swift build
swift test
swift run MedDRAApp
```

**当前只是工程基础，不能用于临床编码，也未达到 M1/M2 完整交付要求。**
现有能力与缺口见 [交接状态](contracts/implementation-status.md) 和 [公开 API](contracts/core-api.md)。

旧 Python/React/Windows 便携实现保留在 `v0.3.3` Git Tag / 既有 Release。
`scripts/dmg/` 的 HTML 是保留的历史素材，尚未完成新版布局与打包验收。
