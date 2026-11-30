# Mango 模拟器

> **macOS 原生「Android 模拟器 + 复古游戏机」双引擎桌面应用** · SwiftUI + QEMU（开发中）

[![CI](https://github.com/GFredR/Mango/actions/workflows/ci.yml/badge.svg)](https://github.com/GFredR/Mango/actions/workflows/ci.yml)

**第一次使用？先看 [新手入门](docs/新手入门.md)——10 分钟把 Android 跑起来。**

- 架构与选型：`docs/ARCHITECTURE.md`（PRD 级，自包含）
- 技术路线：QEMU（macOS HVF 加速）+ Android-x86；GBA 长远用 mGBA 核心
- 安全边界：全开源组件、不内置 APK/ROM、不做破解与作弊

---

## 核心特性

| 页签 | 说明 |
|---|---|
| 📱 **模拟器** | QEMU + Android-x86，鼠标=触摸、键盘=实体按键；一键下载官方镜像、首次自动安装、数据持久 |
| 🎮 **键位映射** | 一键一点/一键滑动 + WASD 虚拟摇杆（8 方向连续偏移）；按前台应用自动切换映射档案 |
| 📦 **应用库 / 浏览器** | F-Droid 目录一键安装；内置浏览器接管 `.apk` 下载；拖入 `.apk` 批量安装 |
| 🕹️ **GBA** | 独立页签：自选 ROM、屏幕按键/键盘映射、4 存档槽、最近游玩与收藏、截图（骨架版 Demo 核心） |
| 🔍 **一键自检** | `Mango --smoke` 无头体检 9 项（含 VNC 抓帧黑屏检测），报告+截图落盘 |

---

## 📦 安装

Mango 当前**没有 DMG 发行包**，从源码构建：

```bash
git clone https://github.com/GFredR/Mango.git
cd Mango
bash Scripts/verify.sh        # 可选：构建 + 174 单测，先验证环境
open Mango.xcodeproj          # Xcode 打开，选 Mango target，⌘R
```

前置：**macOS 14+**（推荐 Intel Mac）、Swift 5.9+ / Xcode、`brew install qemu`、`brew install --cask android-platform-tools`（adb）。无需 Apple 开发者账号。完整步骤与 Apple Silicon 限制见 [新手入门 §1](docs/新手入门.md)。

---

## 🚀 快速上手

1. 左侧「模拟器」→ 点「**一键获取 Android-x86 镜像（约 921 MB）**」→ 下载官方 9.0-r2 ISO；
2. 点右上角「**启动**」→ 首次自动安装约 3–5 分钟 → 进入 Android 桌面；
3. 鼠标=触摸、键盘=实体按键；拖入 `.apk` 装应用；控制条「映射」配键位；
4. 左侧「GBA」选自己的 `.gba` 文件试玩（当前 Demo 核心）。

> ⚠️ 完整图文步骤、键位表、FAQ 见 **[新手入门](docs/新手入门.md)**。

---

## 🛡️ 安全与隐私

- **零账号、零遥测**：不收集任何数据，无统计/埋点。
- **不内置受版权内容**：无 APK、无 ROM、无金手指；镜像取自 Android-x86 官方源，应用目录来自 F-Droid。
- **本地优先**：核心逻辑离线可用；镜像下载、F-Droid 索引、中文输入法、内置浏览器会联网。
- 安全问题请走 GitHub Security Advisories，不要公开贴敏感细节。

---

## 🛠️ 开发与自动化测试

三层（细节见 `docs/ARCHITECTURE.md` §13）：

| 层 | 用法 | 覆盖 |
|---|---|---|
| 单元测试 | `swift test`（CI 每次 push 自动跑） | 174 用例，纯逻辑，无需 VM |
| VM 冒烟（附着） | `Scripts/guest-smoke.sh`（app 的 VM 运行时） | guest 实况体检 |
| VM 冒烟（全自动） | `.build/debug/Mango --smoke` | 无 VM 则无头冷启动 → 体检 → 截图 → **自动关机** |

体检 9 项：引导状态、指针位置浮层、Download 目录、应用私有下载目录、磁盘空间、分辨率、前台应用、第三方应用、**画面渲染（VNC 抓帧 + 黑屏检测）**。结果落盘 `~/Library/Application Support/Mango/smoke-history/`（JSON + PNG，保留最近 10 份），退出码 0/1/2 可挂脚本回归。

---

## ❓ FAQ

| 问题 | 答案 |
|---|---|
| 顶部有灰红调试条和蓝色轨迹？ | Android「指针位置」遗留，VM 启动后自动关闭，重启一次 VM 即消失 |
| 状态栏写「软渲染」？ | QEMU 缺 `egl-headless` 时自动降级，界面/2D 不受影响，3D 手游帧率受限 |
| 在 guest 浏览器下载的文件找不到？ | guest 内部走 `/sdcard/Download/`，慢且可能失败；用左侧「浏览器」或拖入安装更稳 |
| GBA 能玩真游戏吗？ | 当前是 Demo 核心验证链路；真 mGBA 需自行嵌入框架，见 [新手入门 §5](docs/新手入门.md) |
| 有内置模板盘吗？ | 代码支持，但 2.1 GB 档案暂无公开分发；公开用户走 ISO 一键下载路径 |

---

## 🤝 参与贡献

- 提 issue / 提 PR 前请先读 [CONTRIBUTING.md](CONTRIBUTING.md)（三条自查 + 提报告要带什么）
- 安全漏洞走 [SECURITY.md](SECURITY.md) 里的私密渠道，不要公开贴细节
- 社区互动请遵守 [CODE_OF_CONDUCT.md](CODE_OF_CONDUCT.md)

---

## 📄 License

[MIT](LICENSE) © 2026 GFredR

---

## 当前进度

- M0 架构与选型 ✅
- M1 工程脚手架（应用壳三区布局 + 内置浏览器 + QEMU 参数构建器）✅
- M2 VM 引擎（Bliss 13 模板盘免安装路径 + QMP 触摸注入）✅
- M3/M3.5 键位映射 + 摇杆（主机侧 QMP 直接注入，按应用自动切换档案）✅
- M4 APK 安装 + 横竖屏切换 ✅
- M5a 应用下载（F-Droid 应用库 + 内置浏览器下载接管）✅
- M5b 自动更新（Sparkle）⏸ 待 Apple 开发者账号 + 公开 Releases
- M6 性能调优（FPS 浮层 + 降级横幅 + 前台轮询优化）✅ 代码侧；本机帧率实测待用户
- M7 GBA 模块（独立 tab + Metal 渲染 + Demo 核心 + 多存档槽/截图/设置）🟢 骨架已落地；真核心待嵌入 libmgba.framework
