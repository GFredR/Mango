---
name: Bug 报告
about: 报告一个可复现的问题
title: ''
labels: ''
assignees: ''
---

## 运行环境

- Mango 版本 / commit：
- macOS 版本：
- 芯片：**Intel** / **Apple Silicon**（HVF 仅 Intel；ARM 走 TCG 软渲染）
- QEMU 来源与版本（`qemu-system-x86_64 --version`）：
- adb 版本（`adb version`）：

## 启动路径（决定键位映射是否可用）

- [ ] Android-x86 ISO（一键下载 → 首次自动安装）
- [ ] Bliss 模板盘（自带模板）
- 图形后端（窗口底部状态栏）：`virgl` / `软渲染` / `软件渲染`

## 涉及哪个功能

- [ ] VM 启动 / 引导
- [ ] 键位映射 / 虚拟摇杆
- [ ] 装 APK（拖入 / 应用库 / 内置浏览器）
- [ ] 横竖屏切换
- [ ] GBA（ROM / 存档 / 渲染）
- [ ] 一键自检 `--smoke`
- [ ] 其他

## 现象

三段式，缺一不可：

**我做了什么**：

**我以为会发生什么**：

**实际发生了什么**：

## 日志与截图

- 窗口底部日志区（关键几行）：
- 自检报告：`~/Library/Application Support/Mango/smoke-history/` 里最近的 JSON / PNG
- 截图（UI 问题必附）：

## ⚠️ 脱敏提醒

**请不要贴真实用户名或私人路径**，写 `/Users/xx/...` 即可。截图里如果露出文件名、账号、浏览器历史，请先打码。

## 已自查（能省掉一轮追问）

- [ ] 已装 QEMU，且路径在设置里能被识别（探测顺序：Homebrew → MacPorts → PATH；UTM 4/5 自带的是动态库、不可直接用）
- [ ] 知道 **2.1 GB 模板盘没有公开分发**，公开用户走 ISO 路径
- [ ] 知道 **键位映射只在模板盘路径生效**，ISO 路径按 WASD 无反应不是 bug
- [ ] 知道多数 QEMU 构建无 `egl-headless`，`软渲染` 下 3D 帧率受限是已知限制
- [ ] 用的是最新 commit
