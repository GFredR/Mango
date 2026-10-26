# Mango 模拟器

macOS 原生「Android 模拟器 + 复古游戏机」双引擎桌面应用（开发中）。

- 架构与选型：`docs/ARCHITECTURE.md`（PRD 级，自包含）
- 技术路线：QEMU（macOS HVF 加速）+ Android-x86；GBA 长远用 mGBA 核心
- 安全边界：全开源组件、不内置 APK/ROM、不做破解与作弊

## 开发

```bash
swift build          # 编译
swift test           # 单元测试
swift run Mango      # 运行（需 GUI 环境）
```

用 Xcode 直接打开 `Package.swift` 亦可。

## 当前进度

- M0 架构与选型文档 ✅
- M1 工程脚手架 ✅（应用壳三区布局 + 微型内置浏览器 + QEMU 参数构建器 + 单测）
- M2 VM 引擎（QEMU 启动 Android-x86）⏳ 待本机实测
