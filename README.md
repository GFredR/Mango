# Mango 模拟器

macOS 原生「Android 模拟器 + 复古游戏机」双引擎桌面应用（开发中）。

- 架构与选型：`docs/ARCHITECTURE.md`（PRD 级，自包含）
- 技术路线：QEMU（macOS HVF 加速）+ Android-x86；GBA 长远用 mGBA 核心
- 安全边界：全开源组件、不内置 APK/ROM、不做破解与作弊

## 开发

**推荐：用 Xcode 直接双击打开 `Mango.xcodeproj`**，选 Mango target 直接 Run（⌘R）。

命令行验证：

```bash
bash Scripts/verify.sh   # swift build + swift test（含 --disable-sandbox，日志落 /tmp/mango-test.log）
```

## 自动化测试

三层，按「谁能跑」划分（细节见 `docs/ARCHITECTURE.md` §13）：

| 层 | 用法 | 覆盖 |
|---|---|---|
| 单元测试 | `swift test`（CI 每次 push 自动跑） | 174 用例，纯逻辑，无需 VM |
| VM 冒烟（附着） | `Scripts/guest-smoke.sh`（app 的 VM 运行时） | 8+1 项 guest 实况体检 |
| VM 冒烟（全自动） | `.build/debug/Mango --smoke` | 无 VM 则无头冷启动 → 等引导 → 体检 → **自动关机** |

冒烟体检项：引导状态、「指针位置」调试浮层（自动关闭并校验）、Download 目录、
应用私有下载目录、磁盘空间、分辨率、前台应用、第三方应用数、
**画面渲染（VNC 抓帧 + 黑屏检测，截图存档）**。

结果落盘 `~/Library/Application Support/Mango/smoke-history/`（JSON 报告 + PNG 截图，
保留最近 10 份），退出码 0/1/2 可挂脚本做回归。

## 当前进度

- M0 架构与选型文档 ✅
- M1 工程脚手架（应用壳三区布局 + 内置浏览器 + QEMU 参数构建器）✅
- M2 VM 引擎（Bliss 13 模板盘免安装路径 + QMP 触摸注入）✅
- M3/M3.5 键位映射 + 摇杆（主机侧 QMP 直接注入，按应用自动切换档案）✅
- M4 APK 安装 + 横竖屏切换 ✅
- M5a 应用下载（F-Droid 应用库 + 内置浏览器下载接管）✅
- M5b 自动更新（Sparkle）⏸ 待 Apple 开发者账号 + 公开 Releases
- M6 性能调优（FPS 浮层 + 降级横幅 + 前台轮询优化）✅ 代码侧；本机帧率实测待用户
- M7 GBA 模块（独立 tab + Metal 渲染 + Demo 核心 + 多存档槽/截图/设置）🟢 骨架已落地；真核心待嵌入 libmgba.framework
