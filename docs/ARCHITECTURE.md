# Mango 模拟器 · 架构与选型文档（PRD 级）

> 工作代号 **Mango**（可随时改名）。这是一份**自包含、可被陌生 AI 无上下文直接执行**的架构文档。
> 目标读者：接手实现的工程师 / 未来的 AI 子代理。读完应能在不知道任何背景的情况下开工。
>
> 文档状态：v0.11（2026-11-30 更新：仓库公开化准备——新增 `docs/新手入门.md`、MIT LICENSE、
> README 按 CacheCleaner 风格补齐安装/使用/安全/FAQ；174 测试全绿、CI 首跑绿；
> 此前 v0.10：M7 GBA 模块体验补强——多存档槽 ×4 / 最近游玩+收藏持久化 / 设置面板 /
> 帧截图落盘，153 测试全绿）。
> 范围边界：性能硬核部分（游戏帧率）必须由用户在自有 Mac 上迭代验证。

---

## 一、项目定位与目标

### 1.1 一句话定义
macOS 原生的「Android 模拟器 + 复古游戏机」双引擎桌面应用。初期只做 Android 模拟器，长远把 GBA 作为第二个独立模块并进来。

### 1.2 用户明确诉求（原话拆解）
| 诉求 | 含义 | 落到本项目的实现 |
|---|---|---|
| 给 apk 就能安装，游戏也可以 | 任意 APK 拖入即装，含游戏 | adb 集成 + 拖拽安装 + 文件选择安装 |
| 可用横屏竖屏切换 | 一键旋转 Guest 显示 | Guest 旋转意图 + 窗口宽高比适配 |
| 不能引起官方注意 | 法律风险低、不被下架/追责 | 全开源组件 + 合法应用源 + 不做破解/作弊 |
| 新版本提示 + 下载安装 | 自动更新 | Sparkle + GitHub Releases appcast |
| 下载 App 安装 | 应用商店/下载 | F-Droid 开源仓库（合法）+ 用户自定义 APK URL |
| 微型内置浏览器 | 输入网址访问页面、点击即可下载 APK | WKWebView 迷你浏览器 + 下载接管（详见 §4.7） |
| 手游性能跟得上 | 高帧率、低延迟 | HVF 加速 + virgl 图形 + 输入桥接 |
| 摇杆/键位自定义映射 | 手柄/键盘映射到触摸 | InputBridge 映射引擎 + 可视化编辑器 |
| 初期只做 Android，长远玩 GBA | 分阶段 | Android 模块先做，GBA(mGBA) 后期并入 |
| 性能非常重要 | 贯穿全局 | 见第六章性能方案 |
| 界面美观不要复杂 | UX 约束 | 三区布局，原生 SwiftUI，克制的视觉 |

### 1.3 非目标（明确不做，避免范围蔓延）
- 不做 iOS/Windows/Linux 版本（仅 macOS）。
- 不做破解、盗版、付费应用白嫖、绕过联网游戏反作弊的作弊功能。
- 不捆绑 Google 闭源系统镜像（规避「官方注意」）。
- 不内置任何 ROM/APK 资源文件（只提供合法获取渠道）。

---

## 二、技术选型与理由

### 2.1 总览（架构图）

```mermaid
flowchart TD
    A[macOS App SwiftUI 原生界面] --> B[VM Engine QEMU+HVF]
    A --> C[Input Mapping 键位映射]
    A --> D[APK Installer adb]
    A --> E[App Catalog F-Droid]
    A --> F[Updater Sparkle]
    A --> G[GBA Module mGBA]
    B --> H[Android-x86 Guest 系统]
    C --> I[InputBridge 安卓端 APK]
    H --> I
    G --> J[Metal 渲染视图]
```

### 2.2 Android 引擎：QEMU + Android-x86（已确认）
- **QEMU**：成熟的开源虚拟机，macOS 上可走 Apple **Hypervisor.framework**（`-accel hvf`）做接近原生的 CPU 虚拟化，无需 root/禁用 SIP。
- **Android-x86**：AOSP 的开源 x86 移植（非 Google 闭源），可直接以 ISO/硬盘镜像方式在 QEMU 里启动。镜像候选：**Android-x86 9.0 / 11.0**，或 **Bliss OS**（维护更活跃、对桌面/游戏更友好）。
- **为什么不是 Google 官方模拟器**：官方模拟器绑定 Google 闭源系统镜像与 SDK 授权，更易「引起官方注意」，且许可不够干净。QEMU+Android-x86 全程零 Google 依赖，天然满足诉求。
- **为什么不是 Waydroid / 容器方案**：Waydroid 仅 Linux 内核可用，macOS 跑不了，排除。

### 2.3 图形与性能
- **virtio-gpu + virgl**：QEMU 的 `virtio-gpu-gl` 设备配合 **virglrenderer**，把 Guest 的 OpenGL 调用转译到宿主机渲染，是手游帧率的关键。
- **macOS 上的现实约束（2026-10-27 实测确认）**：MacPorts 的 QEMU 构建不带 `egl-headless`，virgl 路线当前不可用；且 virtio-gpu 的 DRM 路径上 gralloc-gbm 分配器在 guest 内初始化失败（详见 pitfalls 05），SurfaceFlinger 会崩溃循环黑屏。**当前落地：内核参数 `nomodeset`，走 VESA fbdev + 软件 GL（SwiftShader/libGLES_android）**，稳定可显示但游戏帧率受限。后续解法：寻找带 egl-headless 的 QEMU 构建或自编译 virglrenderer，届时去掉 nomodeset 即可（QEMUCommandBuilder 已按后端自动选择）。
- 其他 virtio 加速设备：`virtio-blk`（磁盘 I/O）、`virtio-net`（网络）。

### 2.4 输入与键位映射
- **主机侧**：Swift 捕获键盘 / 鼠标 / 游戏手柄（Game Controller framework）事件。
- **Guest 侧**：在 Android-x86 内运行一个**开源微型 APK（InputBridge）**，通过 adb 转发的本地 socket 接收映射指令，调用 `InputManager`/`sendevent` 把坐标/按键注入为触摸与实体键。
- **为什么不用 `adb shell input` 直接注入**：`input tap/swipe/keyevent` 走 adb 通道，延迟高、吞吐低，游戏手感差。走 Guest 内 socket 直注是主流模拟器的做法，延迟可控。
- **游戏手柄**：优先用 QEMU `-device usb-host` 把手柄直通给 Guest（最低延迟、即插即用）；手柄按键→屏幕摇杆的映射仍由 InputBridge 完成。

### 2.5 横竖屏切换
- Guest 内执行旋转意图：`settings put system accelerometer_rotation 0` + `settings put system user_rotation <0|1|2|3>`（或 `wm` 调整），通知 SurfaceFlinger 旋转。
- 宿主窗口按目标宽高比（竖屏 9:16 / 横屏 16:9）自动调整 Canvas 尺寸，保持无黑边或可控信箱化。

### 2.6 应用下载（合法源）
- **主源：F-Droid**（https://f-droid.org）。它是完全开源的应用仓库，提供官方 API（`https://f-droid.org/api/v1/packages.json` 等），合法、无版权风险，天然满足「可下载 App 安装」且不会「引起官方注意」。
- **次源：用户自定义 APK URL**。提供输入框/拖拽，由用户自己对来源合法性负责。
- **不接 APKMirror 自动抓取**：其无官方 API、抓取易触 ToS，且存在闭源/版权灰度。文档阶段仅作为「用户手动粘贴 URL」的可选入口，不做自动索引。

### 2.7 自动更新
- **Sparkle**（https://sparkle-project.org）：macOS 应用更新的事实标准，BSD 协议、开源、零服务器依赖。
- **分发后端：GitHub Releases + appcast.xml**。沿用用户已有的 GitHub 账号（GFredR），发布即在 Releases 上传工件并生成 appcast，Sparkle 自动检查新版本、弹窗提示、下载安装。低调度、零自建服务。
- 版本号遵循 SemVer；appcast 含 `sparkle:edSignature`（EdDSA 签名）确保更新包不被篡改。

### 2.8 GBA 模块（长远目标）
- **mGBA 核心**（https://mgba.io，MPL-2.0 开源）：性能极强、跨平台，提供 `libmgba` 库与 libretro 核心两种形态。
- macOS 上以 **动态框架嵌入**，渲染走 **Metal**，音频走 CoreAudio。存档（sav/save state）、金手指、帧率缩放独立实现。
- 作为与 Android 并行的独立 tab/窗口，共享应用壳与设置体系，不共用 VM。
- **集成方式已定（2026-11-03）**：采用「预编译 libmgba.framework 内嵌」路线（用户 Mac 上 CMake 编一次，随 app 分发，零运行时外部依赖），而非源码 vendored 或 libretro 前端。落地细节见 §4.6。

### 2.9 开发栈
- 语言：**Swift 6 + SwiftUI**，macOS 14+（与用户现有 Unroll 技术栈一致，可复用经验）。
- 依赖管理：**SPM**（零三方闭源；Sparkle 走 SPM 官方包）。
- 架构：Android/GBA/输入/更新各为独立模块（Swift Package 或本地 target），App 壳负责编排与 UI。
- 签名/发布：Developer ID 签名 + 公证（notarytool），走用户已有证书体系。

---

## 三、法律与安全边界（必须满足，否则项目不成立）

1. **组件全开源**：QEMU(GPLv2)、Android-x86(Apache2/GPL)、mGBA(MPL-2.0)、Sparkle(BSD)、F-Droid 内容(仅 FOSS)。无闭源内核、无 Google 镜像。
2. **不托管任何受版权资源**：不内置 APK/ROM/付费应用。只提供「获取渠道」（F-Droid 官方源、用户自填 URL）。
3. **不做作弊**：键位映射仅做「输入设备 → 触摸/按键」的合规映射，不提供内存修改、不绕过联网游戏反作弊。
4. **更新包签名**：Sparkle EdDSA 签名，防止供应链篡改。
5. **隐私**：不收集用户数据、不上报使用行为；F-Droid 查询走用户本机网络直连。

---

## 四、模块详细设计

### 4.1 VM Engine（Core/VM）—— 已实现（M2/M3a）
| 职责 | 实现要点 |
|---|---|
| 镜像管理 | 一键获取：内置官方 SourceForge 直链下载（ImageFetcher，进度条 + 成功才落盘）；或 + 导入本地 .iso/.img；落盘 `~/Library/Application Support/Mango/images/` |
| 引导方式 | **直启内核**：用 macOS 自带 tar 从 ISO 抽取 kernel/initrd（缓存于 boot-assets/），`-kernel/-initrd/-append` 带 `nomodeset SETUPWIZARD=0`；抽取失败回退 GRUB `-boot order=d`（ISOBootAssets） |
| 启动 QEMU | 纯函数拼装 argv：`-accel hvf -machine q35 -cpu host -smp N -m NG` + ide-cd 光驱 + qemu-xhci + usb-kbd/tablet + virtio-vga + `-display none -vnc 127.0.0.1:1` |
| 生命周期 | Process 拉起 + terminationHandler 感知退出（状态字段在 run 前就位防竞态）；SIGTERM 优雅停止、3 秒后 SIGKILL |
| 画面 | 自研 RFB 客户端（NWConnection）连 127.0.0.1:5901，Raw 编码 + 增量更新，NSView 内嵌渲染，鼠标=触摸、键盘=按键 |
| 日志 | QEMU stdout/stderr + VNC 事件汇入日志面板（用户可直接查看失败原因） |
| adb 通道 | `-netdev user,...,hostfwd=tcp::5555-:5555` 已就位（M4 接安装器） |

### 4.2 Input Mapping（Core/Input）
- **数据模型（纯值类型，可序列化）**：
  - `MappingProfile`：id、name、packageBound（可选绑定某 App）、`[Binding]`
  - `Binding`：源（键盘键码 / 鼠标区域 / 手柄按键 / 摇杆轴）× 目标（触摸点坐标 / 滑动手势 / Android 键码）
  - `JoystickBinding`：拖拽定义摇杆中心与半径 → 映射到屏幕圆形区域，输出连续方向
- **编辑器 UI**：在模拟器画面上叠加半透明层，点击/拖拽即可绑定「按键→屏幕位置」，所见即所得。
- **运行时**：主机侧事件 → 查当前 profile → 经 adb 转发 socket → Guest InputBridge 注入。
- **默认预设**：针对常见手游类型（MOBA/射击/FPS）提供 2–3 套开箱预设，用户可改。

### 4.3 APK Installer（Core/APK）—— M4 已交付
- **入口**：① 把 .apk 文件拖到模拟器画布（拖拽悬停高亮蓝框）→ 自动安装；② 控制条「安装 APK」按钮 → 文件选择（支持多选批量）。
- **实现**：`AdbChannel.install(apkPath:port:timeout:)` 封装 `adb -s 127.0.0.1:<port> install -r <path>`（直接吃本机 apk 路径，adb 从宿主侧 push 进 guest，Bliss/非 Bliss 均经 hostfwd 5555 通道）。
- **状态机**（`VMProcessManager.installApk`）：`extractApkURLs` 按扩展名过滤 → `looksLikeApk` 把关（PK 魔数 + 体量） → 后台队列 `adb connect` → 顺序安装 → 实时进度 `(done/total)` + 结果 HUD（成功含 `Success`、失败含 `INSTALL_FAILED_*` 原因），结果 6 秒后自动淡出。
- **错误处理**：虚拟机未运行 / 未识别 apk / adb 连接失败 均给出可读提示并写日志；安装态在 VM 停止/退出时复位。
- **测试**：`ApkInstallTests` 覆盖 `extractApkURLs` 过滤（含大写扩展名、混入非 apk 剔除）与 `looksLikeApk` 空文件守卫；`swift test` 107 全绿。
- 注：当前主路径为 Bliss 模板（adb 已验证可用）；非 Bliss 的 android-x86 若 guest 内 adbd 未起，需在 guest 自行 `start adbd`，届时 `connect` 失败会有明确报错而非卡死。

### 4.4 App Catalog（Core/Catalog）✅ 已落地（M5a，2026-10-30）
- **数据来源**：F-Droid 官方仓库索引 `https://f-droid.org/repo/index-v1.json`（全开源、合法）。
- 拉取后解析 `apps[]` + `packages[]`，优先取 `localized.en-US` 的 name/summary/icon；取 `added` 最新版本的 `apkName` 作为下载直链。
- **缓存**：解析出的精简应用列表落盘 `AppPaths.baseDirectory/fdroid-index-cache.json`，重启免重拉。
- **搜索过滤**：按名称 / 包名 / 简介实时过滤（`FdroidCatalog.filtered`）。
- **一键安装**：点「安装」→ 下载 APK 到 `Downloads/`（重名加序号）→ 复用 M4 的 `VMProcessManager.installApk`（Bliss 走 `adb install -r`）；VM 未运行时按钮禁用。
- **自定义 APK URL**：底部输入框校验 `.apk` 直链后直接 `installApk`，方便装非 F-Droid 来源。
- 实现：`Sources/MangoCore/FdroidCatalog.swift`（模型 + 服务）+ `Sources/Mango/Views/AppLibraryView.swift`。

### 4.5 Updater（Core/Updater）—— ⏸ 后置（M5b，待前置条件）
- 集成 Sparkle；appcast.xml 由 GitHub Releases 发布流程生成。
- 设置内可开关「自动检查更新」「预发布频道」。
- **前置依赖（当前未满足）**：① Apple 开发者账号签名/公证；② 公开 GitHub Releases（当前 Mango 仓库仍 private，且用户明确开源偏早）。二者齐备后再接。

### 4.6 GBA Module（Core/GBA）—— ✅ 已落地（M7，2026-11-03；体验补强 2026-11-04）
- 独立 tab（侧边栏「GBA」），与 Android 虚拟机并行，不共用 VM。
- 核心抽象 `GBACore` 协议 + 工厂：优先 `LibmgbaCore`（内嵌 mGBA，`#if MGBA_EMBEDDED` 守卫），缺失则降级到内置 `DemoGBACore`（零依赖演示核心，生成动画测试图 + 按键移动方块 + 存读档），保证 tab 永远可用、可验证链路。
- `LibmgbaCore` 为集成骨架：写明「CMake 编 libmgba.framework → Embed & Sign → Bridging Header 引入 `<mgba/core/*.h>` → 加 `MGBA_EMBEDDED=1`」的激活步骤与待替换的 C API 清单；默认不编译，不破坏构建。
- 渲染：`GBAMetalView`（MTKView + Metal 纹理上传，240×160 RGBA8，最近邻采样，60fps 渲染循环内 step）。
- 输入：屏幕按钮（按住下发 / 松开释放）+ 键盘映射（方向键 / Z X A S / 回车 / Shift）。
- 存档：**多存档槽 ×4**（`GBASaveSlotStore` 纯值类型，槽间互不覆盖，默认槽可在设置里指定）+ 电池存档落地 `App Support/Mango/gba/saves/<rom>.sav`（持久进度）。
- **最近游玩 / 收藏**：`GBAHistoryStore` 落盘 `gba/history.json`（去重、按最近排前、上限 20 条），选择器常驻「最近游玩」列表，可收藏（星标）与移除。
- **设置面板**：`GBASettings`（Codable 落盘 `gba/settings.json`）——缩放模式（1×/2×/3× 整数/自适应）、像素滤镜（最近邻/双线性/扫描线）、音频开关、默认存档槽；`GBASettingsView` 以 sheet 呈现。⚠️ 缩放/滤镜目前仅持久化偏好，待接入 Metal 渲染时生效；音频待接入真核心后生效。
- **截图**：`GBAImage.png(from:)` 把当前帧 RGBA8 转 PNG（纯函数，已单测 PNG 魔数），落盘 `gba/screenshots/Mango_GBA_<rom>_<时间戳>.png`，控制栏一键截图并提示文件名。
- ROM：单文件或目录扫描，用户自选，应用不内置任何 ROM / 受版权资源（法律边界见 §三）。

### 4.7 Mini Browser（微型内置浏览器）✅ 已落地（M5a，2026-10-30）
- 基于 `WKWebView` 的轻量浏览器模块（`Sources/Mango/Browser/`），作为应用库的并列页签：
  - 顶部地址栏：输入网址回车直达，自动补全 `https://` 前缀；前进/后退/刷新。
  - **下载接管**：`WKDownloadDelegate` 接管页面 `.apk` 下载，落盘 `Downloads/`（重名加序号）；下载完成后 `BrowserViewModel.installDownloaded` 调 `vm.installApk([file])` 直接安装（M5a 正式接通，此前为占位提示）。
  - 安全边界：仅是通用 WebView，应用不索引、不推荐任何盗版源；用户对访问站点自负其责（与 §三 合法源原则一致）。

### 4.8 性能观测（Core/Perf）✅ 已落地（M6 代码侧，2026-10-30）
- **FPS 浮层**：`VNCClient` 在 `renderAndRequest` 内基于 `onFrame` 时间戳维护 1 秒滑动窗口统计输出帧率，抽纯函数 `fps(in:window:now:)`（已单测 `VNCClientFrameRateTests`）；每秒经 `onFrameRate` 回调推送主线程。`EmulatorView` 画布右上角叠加 `FPS n` 浮层，由设置「显示帧率」开关控制（默认关）。
  - 语义：VNC 为增量更新，画面静止时不送帧，故 FPS 反映**真实输出帧率**，静止时自然偏低属正常。
- **降级说明横幅**：后端能力探测（`VMProcessManager.effectiveBackend` + `displayHelpOutput`）本就存在——virgl 需要 QEMU 构建带 `egl-headless`，缺则自动落到软件渲染（`nomodeset` 内核参数已落实于 `ISOBootAssets`）。M6 补上 **UI 可见性**：降级时 `graphicsDegraded=true` 并带中文说明，画布顶部弹横幅提示「3D 手游帧率受限，界面/2D 不受影响」，可手动关闭。
- **本机实测仍是闭环短板**：量化具体帧率、寻找可行 virgl 构建路径，必须由用户在自有 Mac 上跑真 Bliss + 真手游完成（沙箱无真实 GPU/游戏，AI 推不动）。

### 4.9 按应用自动切换映射（M3.5 续 / M6 闭环，2026-11-01）
满足「在不同应用可选择开启/关闭摇杆」，且**以易用为第一原则——全程无需手填包名**：
- **零手填绑定**：`MappingEditorView` 打开时**自带实时前台轮询**（`LiveForeground` 持有者 + 编辑器内 3s 定时器，复用 `AdbChannel.foregroundPackageAutoConnect`）。界面显示「当前前台应用：<包名>」+ 一键「绑定到这个应用」按钮；在游戏里打开点一下即绑，退出游戏回桌面时按钮提示「在游戏里打开后再点」。手动输包名降级为「高级」折叠项，普通用户永不接触。
- **状态一目了然**：每档案有 `statusLine` 说明——全局默认（橙色「所有应用都走它」）/ 已绑定（绿色「仅在 <包名> 前台启用」）/ 未绑定（灰色「不会自动启用，请绑定」）；当前生效档案带「当前生效」绿标。
- **开箱即「按应用开关」**：首次启动播种**两个**档案——「日常（无摇杆）」作为全局默认（无摇杆）+「游戏摇杆（WASD）」带默认左摇杆但**初始不绑定任何应用**，故开箱即「非游戏不摇杆」；用户只需在目标游戏里一键绑定「游戏摇杆」档案即可。
- **旧格式自动迁移**：持久化文件由 v1（`[MappingProfile]` 裸数组）升级为 v2 包装格式（`MappingStoreFile`：含 `schemaVersion` / `activeProfileID` / `profiles`）。`load()` 识别旧格式后走 `migrateOldStore → ensureDailyDefault`（已存在「无摇杆且未绑定」的全局默认则不重复添加），补一个「日常（无摇杆）」放最前作为全局默认、旧档案保留为可绑定游戏摇杆；无文件则 `seedIfEmpty` 播种双档案。故存量用户（含开发期已有的 v1 文件）升级后会自动拿到新双档案心智，不会丢自定义配置，也不会出现重复 daily。
- **防发懵 · 取点引导**：虚拟摇杆是「中心点相对偏移」注入，中心点不取会推到默认左下角（0.15,0.8）而非游戏摇杆，是最易让人以为「WASD 没反应」的坑。编辑器官 `joystickSection` 顶部常驻琥珀色提示「点『取点』把中心点放到游戏里的虚拟摇杆上」；取点流程：编辑器点取点 → 关窗 → 画布点目标 → 自动回填并重开编辑器。
- **防发懵 · 主视图上手提示**：`EmulatorView` 在「映射开启 + 运行中 + 存在未绑定到具体应用、却含摇杆的档案」时，画布顶部显示可关闭的横幅，讲清「按 W/A/S/D 推虚拟摇杆；第一次用先去编辑器给摇杆取中心点，需要只在某游戏用就绑上那个应用」。一旦把游戏摇杆绑定应用，横幅自动消失。
- **摇杆常驻指示**：`JoystickOverlay` 由「仅按住时显示」改为常驻——空闲时 0.35 透明度淡显（随时知道虚拟摇杆中心在哪、且只有含摇杆的档案激活时才显示，桌面/日常档不显示），推动时恢复高亮并画出方向线。
- **恢复默认键位**：编辑器页脚新增「恢复默认键位」（二次确认 Alert）。`MappingStore.resetToDefaults()` 清空全部档案并重新播种双档案、激活日常，规避误删/改坏后映射静默全关的死局。
- **解析规则**：`MappingStore.profileID(forForegroundPackage:)` 精确匹配 `packageBound` → 回退全局默认（`packageBound == nil`，即 `globalDefaultProfileID`）→ 全是包名绑定且无匹配则 `nil`（映射关闭）。大小写不敏感。
- **前台包名探测**：`AdbChannel.foregroundPackage(port:)` 经 `dumpsys window/activity` 取前台包名，纯函数 `parseForegroundPackage(from:)` 解析（覆盖 `mCurrentFocus` / `mFocusedApp` / `mResumedActivity`，单位测试覆盖）。
- **自动切换**：`EmulatorView` 在 VM 运行时每 3s 轮询前台包名（后台跑 adb，结果回主线程改 `activeProfileID`），触发既有 `syncMapping()` 重推绑定——进游戏自动启用其摇杆档案，退到桌面/其它 App 自动回全局默认；**仅当存在「绑定到具体应用」的档案时才真正启动轮询**（无绑定档案时全局默认已覆盖全程，避免无谓的 adb dumpsys 开销）。adb 异常时保留当前档案不强行切换。
- **稳态免重连**：新增 `AdbChannel.foregroundPackageAutoConnect(port:)`，查询失败才主动 `connect` 一次并重试；常驻运行期间绝大多数轮询只走一次 `adb shell`，不再每次重连 adb，降低软渲染 guest 负担并消除双重轮询叠加。
- **总开关**：编辑器头部「映射总开关」绑定 `MappingStore.mappingEnabled`（UserDefaults 持久化）。关 → 所有映射停用，WASD 退回普通按键转发；`syncMapping()` 据此清空控制器。
- **约束**：前台探测依赖 adb 连通（Bliss 模板路径、VM 运行中）；VM 停止/视图消失即停轮询。

---

---

## 五、UI / UX 设计（美观但不复杂）

**布局：三区**
- 左：实例/模块侧栏（Android 实例、GBA 入口、应用库）
- 中：模拟器画布（显示区 + 可叠加键位编辑层）
- 右/底：轻量控制条（旋转、键位开关、设置、全屏）

**风格**
- 原生 SwiftUI，macOS 14 视觉语言；单一强调色；圆角、克制分隔线。
- 设置用 sheet 弹窗：性能档位（内存/CPU/图形后端）、默认竖屏或横屏、更新偏好。
- 所有用户可见字符串走 `Localizable.strings`（中文 base + 英文）。

---

## 六、性能方案（核心诉求）

1. **CPU**：`-accel hvf` 硬件加速；默认分配 4 核 / 可至 8 核，按宿主核数给档位。
2. **内存**：默认 4 GB，档位 2/4/8 GB；`virtio-balloon` 动态回收。
3. **图形**：优先 `virtio-gpu-gl` + virgl；若本机实测 virgl 不可用，降级 SwiftShader 并明确提示「性能模式受限」。
4. **存储 I/O**：`virtio-blk` + 预分配 qcow2，避免动态扩容抖动。
5. **输入延迟**：Guest socket 直注（非 adb input）；手柄 usb-host 直通；映射表常驻内存、零反射。
6. **帧率可观测**：内置 FPS 浮层（调试期），便于用户本机调优时量化。

> **性能风险声明**：手游满帧的成败 80% 取决于「macOS 宿主上 virgl 能否跑通且稳定」。这是文档阶段**无法验证**、必须由用户在 Mac 上实测迭代的唯一关键未知数。若 virgl 在目标 macOS 版本上不可行，本项目将退化为「能玩、但重负载 3D 手游帧率有限」的可接受形态，并在 UI 明示。

---

## 七、目录结构（计划）

```
Mango/
├── Mango.xcodeproj          # Xcode 直接双击打开（文件系统同步组，加文件无需改工程）
├── Sources/
│   ├── App/                 # SwiftUI 应用壳、窗口、设置、主布局
│   ├── Core/
│   │   ├── VM/              # QEMU 封装、HVF、镜像管理
│   │   ├── Graphics/        # virgl/virtio 配置、显示
│   │   ├── Input/           # 映射引擎、InputBridge 客户端、编辑器
│   │   ├── APK/             # adb 安装、拖拽
│   │   ├── Catalog/         # F-Droid 集成、下载
│   │   ├── Updater/         # Sparkle appcast
│   │   └── GBA/             # mGBA 核心封装
│   ├── Models/              # MappingProfile / DeviceConfig / AppEntry ...
│   └── Resources/
├── GuestTools/              # 开源 InputBridge APK 源码（独立小工程）
├── Scripts/                 # 构建、签名、打包、生成 appcast
├── docs/ARCHITECTURE.md     # 本文件
└── README.md
```

---

## 八、里程碑 / 路线图

| 阶段 | 内容 | 交付 | 依赖 |
|---|---|---|---|
| M0 | 架构与选型文档（本次） | 本文档 | — |
| M1 | Xcode 工程脚手架 + 空壳可编译 | 能 run 的空 App | M0 |
| M2 | VM Engine：QEMU 启动 Android-x86（HVF） | 能开机进系统 | M1，需本机实测镜像 |
| M3 | 输入与键位映射（含 InputBridge APK） | 键盘/手柄→触摸 | M2 |
| M4 | APK 安装 + 横竖屏切换 | 拖拽装、一键转 | M2 | **✅ 已交付（2026-10-30）** |
| M5a | 应用下载（F-Droid 应用库 + 微型内置浏览器下载接管） | 商店列表 + 浏览器直下 + 一键安装 | M1 | **✅ 已交付（2026-10-30）** |
| M5b | 自动更新（Sparkle） | 版本提示 + 下载安装 | M1 | ⏸ 后置：待 Apple 开发者账号签名 + 公开 GitHub Releases |
| M6 | 性能调优与实测 | FPS 浮层+降级横幅+按应用自动切换映射 | M2–M5，需本机迭代 | **🟢 代码侧已交付（2026-11-01）；本机帧率实测待用户** |
| M7 | GBA 模块（mGBA） | 独立 tab 玩 GBA | M1 | **🟢 已落地骨架（2026-11-03）+ 体验补强（2026-11-04：多存档槽/最近游玩收藏/设置面板/截图，153 测试全绿）；真核心待用户在 Mac 嵌入 libmgba.framework** |

---

## 八·甲、键位映射实现（M3 / M3.5）

### 甲.1 架构决策：主机侧直接注入，绕开 InputBridge APK

原方案（§1.2 / §八 M3）依赖 Guest 侧开源 InputBridge APK 接收键码再转触摸。
实际落地改为 **macOS 主机侧直接经 QMP 注入指针事件**，理由：

- Bliss 模板盘已确认 QMP 通道可用（`qmpClient` 存在即可注入），零 Guest 侧依赖、零权限弹窗；
- 不依赖 InputBridge 的 SAW 悬浮窗权限（见 pitfalls 系列「Taskbar 三坑」），规避 Android 13 的 appops 二进制编码坑；
- 帧率/延迟更好（事件不绕 Guest 进程）。

> 注意：当前注入**只在 Bliss 模板路径生效**（`qmpClient != nil`）。非模板 ISO 镜像没有
> QMP 通道，`sendPointer` 为 `nil`，映射控制器不消费按键（按键照常转 guest keysym）。
> 这与 M2 的「鼠标=触摸」基础输入是两回事，互不影响。

### 甲.2 三类目标（TouchTarget）

| 目标 | 语义 | 注入序列 |
|---|---|---|
| `.tap(x,y)` | 单点触摸 | down(true) → down(false) |
| `.swipe(x1,y1,x2,y2,durationMs)` | 一次性滑动手势 | down(true) → 按 duration 分步 move(nil) → down(false) |
| `.androidKey(code)` | 映射为 Android 键码 | **暂未接**（占位，返回 false 放行 guest） |

滑动插值：步数 `max(2, durationMs/16)`，每步经 `DispatchQueue.main.asyncAfter` 增量下发，
主线程串行，避免和摇杆移动竞争。

### 甲.3 摇杆（M3.5，提前自 M7）：多键共享一个屏幕圆形区域

摇杆与「一键一目标」的 `Binding` 本质不同——**一组方向键共享一个圆形区域**，因此独立成
`JoystickBinding` 数组（不塞进 `Binding`，否则无法表达多键→同一区域）。

- 字段：`id` / `name` / `cx,cy`（归一化中心）/ `radius`（最大偏移，按宽度计）/ `assignments: [Direction:Int]`（方向→macOS keyCode）
- 默认预置 WASD：`up=A? 不，W=up(13) A=left(0) S=down(1) D=right(2)`（macOS keyCode 标准布局）

**运行时合成（JoystickMath 纯函数，已单测）：**

1. `activeDirections(heldKeys, assignments)`：当前按住键集合 ∩ 赋值表 → 激活方向集合。
2. `resultant(directions)`：各方向单位向量相加后归一化（W+D → 右上，模长 1；无激活 → nil）。

**注入状态机（KeyMappingController.recomputeJoysticks，主线程）：**

```
对每个摇杆：
  dirs = 激活方向
  guard 有 vec else { 若已 down → pointer(中心, false 抬起); 标回中; continue }
  if 未 down: pointer(中心, true)   // 仅在中心按下一次
  pointer(中心 + vec*radius, nil)   // 移动并保持
```

- 按下一键 = 在中心 pointer down，移动到对应偏移（按住不动 = 持续同一偏移）；
- 松开 → `heldKeys` 移除该键 → 重新合成，若所有方向释放则 pointer(false) 抬起到中心；
- 多键组合自动出 8 方向（W+D 右上），**无需为对角单独配键**。

### 甲.4 输入拦截链路

```
键盘 keyDown ─▶ VNCScreenView.keyDown ─▶ externalKeyDown(EmulatorView.handleKeyDown)
                                          ├─ 取点模式(pendingPick/pendingJoystick)：吞掉，Esc 取消
                                          └─ mappingController.handleKeyDown(code)
                                                ├─ tap/swipe → 注入，return true（不转发 guest）
                                                ├─ 摇杆方向键 → heldKeys.insert + recompute，return true
                                                └─ 未命中 → false（转发 guest keysym）

键盘 keyUp ──▶ VNCScreenView.keyUp ──▶ externalKeyUp(EmulatorView.handleKeyUp)
                                          └─ mappingController.handleKeyUp(code)：heldKeys 移除 + recompute
```

### 甲.5 编辑器与可视化

- `MappingEditorView`：绑定列表（一键一点 + 取点）、摇杆列表（中心点取点、半径滑杆、WASD 四向改键录制）；
- 画布 `JoystickOverlay`：编辑模式常显摇杆圈 + 方向；游戏中仅在推动时显示（看得到方向反馈）；
- 取点模式：在画布点一下即把 guest 归一化坐标写回档案中心（tap 绑定中心 / 摇杆中心）。

### 甲.6 测试

- `JoystickMathTests`：方向合成（W+D=右上、W+S 抵消、单方向、空集合）、step 计算边界；
- `KeyMappingControllerTests`：tap/swipe/joystick 路由、heldKeys 增删、抬起幂等；
- `MappingStoreTests`：`joystickBindings` 编解码往返；
- 全量 `swift test` 通过（当前 102 项，90 原 + 12 新增）。

---

## 九、待用户本机实测 / 未决项（诚实列出）

1. **virgl 在目标 macOS 上是否可用、帧率几何**（最高风险，决定手游上限）。
2. Android-x86 具体选用哪个版本/BlissOS，需实测兼容性。
3. InputBridge APK 在目标 Android-x86 上的注入权限与稳定性。
4. 手柄 usb-host 直通在 macOS 上的设备授权体验。
5. Sparkle 公证流程与 GitHub Releases 发布脚本的最终打通。

---

## 十、真实架构与关键流程图（2026-10-27，与实现同步）

### 11.1 系统架构图（当前实现）

```mermaid
flowchart TD
    subgraph App[Mango.app SwiftUI 进程]
        UI[主窗口 三区布局 模拟器/应用库/浏览器] --> EV[EmulatorView 状态栏 画布 控制条]
        EV --> VM[VMProcessManager 进程与状态机]
        EV --> IM[ImageManager 镜像目录]
        EV --> IF[ImageFetcher 一键下载镜像]
        EV --> VC[VNCClient RFB 客户端]
        EV --> BA[ISOBootAssets 抽取 kernel initrd]
        VC --> VV[VNCScreenView NSView 帧渲染 鼠标键盘事件]
    end
    VM -->|Process 拉起| Q[qemu-system-x86_64 子进程 MacPorts]
    BA -->|kernel initrd append| Q
    Q -->|VNC 127.0.0.1:5901 RFB| VC
    VV -->|PointerEvent KeyEvent| Q
    Q --> G[Android-x86 guest 内核 4.19]
    G --> S[SurfaceFlinger 图形栈 软件渲染 nomodeset]
    Q -->|hostfwd 5555| A4[adb 通道 M4 接入]
```

### 11.2 VM 启动流程图

```mermaid
flowchart TD
    S0[用户点 启动] --> S1{QEMU 可用 且 有镜像}
    S1 -->|否| S2[无镜像则弹导入面板 或提示安装 QEMU]
    S1 -->|是| S3[探测后端能力 display help]
    S3 --> S4{有 egl-headless}
    S4 -->|是| S5[virgl 硬件加速]
    S4 -->|否| S6[回退软件渲染 并记日志]
    S5 --> S7[抽取 ISO 内 kernel initrd 已缓存则复用]
    S6 --> S7
    S7 --> S8[拼装 argv 纯函数]
    S8 --> S9[process 赋值于 run 之前 防竞态]
    S9 --> S10[run QEMU stderr 接入日志]
    S10 --> S11[状态 运行中]
    S11 --> S12[VNCClient 连 5901 失败自动重试 10 次]
    S12 --> S13[RFB 握手 收帧 渲染进画布]
    S10 -->|异常退出| S14[状态 失败 退出码与日志可见]
```

### 11.3 VNC 帧循环时序图

```mermaid
sequenceDiagram
    participant V as EmulatorView
    participant C as VNCClient
    participant Q as QEMU VNC 服务
    V->>C: connect(5901) 失败退避重试
    C->>Q: TCP 连接
    Q-->>C: RFB 003.008
    C->>Q: 版本选定 + None 认证 + ClientInit
    Q-->>C: ServerInit 宽高 像素格式
    C->>Q: SetPixelFormat 20 字节 + SetEncodings Raw
    C->>Q: FramebufferUpdateRequest 全量
    loop 帧循环
        Q-->>C: FramebufferUpdate 矩形列表 Raw 像素
        C->>C: 按矩形 memcpy 进整帧缓冲 合成 CGImage
        C-->>V: onFrame 渲染
        C->>Q: FramebufferUpdateRequest 增量
    end
    V->>C: 用户鼠标/键盘
    C->>Q: PointerEvent / KeyEvent
```

### 11.4 黑屏诊断流程（排查方法论）

```mermaid
flowchart TD
    P0[启动后无画面] --> P1{QEMU 进程存在 且 5901 监听}
    P1 -->|否| P2[状态机或参数问题 查日志面板]
    P1 -->|是| P3[外部 RFB 探针抓帧]
    P3 -->|画面正常 App 黑| P4[App VNC 客户端问题]
    P3 -->|画面是控制台或黑| P5[串口进 guest]
    P5 --> P6[getprop sys.boot_completed]
    P6 -->|空| P7[getprop init.svc.surfaceflinger 看崩溃服务]
    P7 --> P8[logcat -b crash -d 看崩溃栈]
    P8 --> P9[按栈定位 HAL 或参数问题]
```

### 11.5 文档体系索引

| 目录 | 性质 | 内容 |
|---|---|---|
| `docs/ARCHITECTURE.md` | 入库 · 项目文档 | 本文件：选型、架构、流程图、时序图、路线图 |
| `docs/pitfalls/` | 不入库 · 踩坑记录 | 一坑一文档：现象/根因/解法/教训/相关代码（2026-10-27 已建 7 篇） |
| `docs/tech/` | 不入库 · 技术讲解 | QEMU-HVF 原理、RFB-VNC 协议精讲、Android-x86 引导链、黑屏诊断工具箱（4 篇） |

---

## 十一、下一步（确认后执行）

用户确认本文档方向后，进入 **M1：搭建 Xcode 工程脚手架**，建立可编译的 SwiftUI 空壳与模块目录，随后按 M2→M7 顺序逐项推进。每阶段交付以「可编译 + 该模块真实逻辑 + 双语文档同步 + 记忆日志」为完成标准（沿用用户既有工程纪律）。

## 十二、Bliss 模板盘路线与真全屏（2026-10-29 落地，与实现同步）

### 12.1 模板盘（MuMu 同款免安装）

- **分发**：`mango-bliss13-v1.tar` = manifest.json（format 1 / system bliss13）
  + 预装 qcow2 + kernel + initrd.img，逐文件 sha256（BlissTemplate.unpack，先校验后使用）
- **数据隔离**：guest 永远只写工作盘 `bliss.qcow2`（provisionWorkingDisk 幂等复制，
  模板只读）；「重置如新」= 删工作盘重复制，绝不触碰模板本体
- **持久化机制**：/data 由 initrd `mount_data` 挂载，模板的 SRC 分区内置
  `android-2024-10-11/data/` 目录 → bind mount 持久化（tmpfs 兜底即失忆，
  详见 pitfalls 16）
- **启动优先级**：模板就绪 → 无 ISO 直接启动；未就绪 → 经典 ISO 安装流程
- **触摸管线**：virtio-multitouch-pci（本机 QEMU 设备名实测）+ QMP input-send-event
  注入 MTT 序列；拖动/按下归一见 pitfalls 17；诊断落 TouchTrace（pitfalls 18）
- **「指针位置」浮层自动清理**（2026-11-04）：M2/M3 验证触摸时在 guest 里打开了开发者选项
  「指针位置」，模板盘持久化 → 每次启动画面顶部都有灰红调试条（P/dx/dy/Xv/Yv/Pr/Size）+
  蓝色轨迹线。`VMProcessManager` 启动后等 `sys.boot_completed=1`（最多 3.5 分钟）自动
  `settings put secure pointer_location 0`（幂等，成功一次即持久）。
- **状态栏后端徽标显示实际生效值**（2026-11-04）：`backendLabel` 在 `graphicsDegraded` 时
  如实显示「软渲染」，修复「徽标写 virgl、横幅却说已降级」的矛盾；降级横幅本就只在真降级时出现。

### 12.2 真全屏（用户体验决策）

- 全屏 = 纯净画面：状态栏/控制条/日志/全部边距隐藏，画面拉伸铺满（4:3 fb 在
  16:10 屏的取舍：stretch 变形换无黑边；等比铺满需 fb 动态 resize，暂不做）
- **退出全屏双保险**：① keyDown 对 Esc 特判——全屏时放行给系统退出全屏而不发
  guest（控制条隐藏后 Esc 是唯一键盘退出通道，被吞即"退不出"）；② 鼠标顶部
  唤出系统菜单栏点绿按钮（macOS 原生通道，App 无法破坏）
- 实现只改客户端绘制/坐标映射，不触碰 VM/guest 状态 = 无卡死路径

### 12.3 文档索引补充

- pitfalls 16-20（2026-10-29）：tmpfs 失忆 / 拖动归一 / 日志不可用与 ABX /
  Taskbar 授权 / 无头验证 VM
- BlissOS16-迁移方案.md 末尾附实施结果与遗留清单

## 十三、自动化测试体系（2026-11-05）

三层，按「谁能跑」划分：

### 13.1 单元测试（AI/CI 可跑，无需 VM）

- `swift test` 全量 **153 用例**（映射 155 系、转换/ADB/模板/GBA/VNC 帧率等 16 个套件），
  全部纯函数/JVM 级，不依赖真 VM 与 GPU。原则：**新逻辑尽量写成纯函数**（如
  `effectiveBackend(configured:displayHelp:)`、`fps(in:window:now:)`、`GBAImage.png(from:)`），
  副作用壳层薄到不可测为止。

### 13.2 CI（GitHub Actions，push 后自动）

- `.github/workflows/ci.yml`：`macos-latest` 上 `swift build` + `swift test`，
  push/PR 触发。仓库接远端后自动生效，本地无需手动跑全量。

### 13.3 Guest 冒烟自检（两用：附着体检 / `--smoke` 完全自动化）

- **检查逻辑**：`GuestSmoke`（MangoCore）——8 项 adb 检查全部对应真实踩坑：
  引导状态、**「指针位置」浮层是否已关**（先主动关再校验，幂等）、**Download 目录内容**
  与**应用私有下载目录**（「下载了却找不到」两处现场）、/sdcard 剩余空间、
  分辨率/方向、前台包名（映射自动切换数据源）、第三方应用数。
  `runChecks(runner:)` 注入即纯函数，单测覆盖。
- **第 9 项「画面渲染」**（2026-11-05）：VNC 抓帧（多轮取最不黑帧，静止画面
  `replayAndRefresh` 强制全帧重发）+ **黑屏检测**（`nonBlackRatio` 纯函数：非黑像素
  <0.5% 判渲染故障）+ 截图存档 PNG——唯一能自动发现「VM 起来了但黑屏」的手段。
- **报告落盘**：`SmokeReportStore` 存 JSON 到 `smoke-history/`（保留最近 10 份），
  供「上次过这次挂」的历史对比。
- **用法一（附着）**：`Scripts/guest-smoke.sh`——app 正跑着 VM 时体检，不动它。
- **用法二（完全自动化）**：`.build/debug/Mango --smoke`（或 Xcode 跑加 `--smoke` 参数）——
  `SmokeRunner` 无头运行：已有 VM → 附着体检；没有 → **无头冷启动**（复用 `VMProcessManager`
  全套编排：模板解包/工作盘/端口分配/孤儿清理）→ 等引导（最长 5 分钟）→ 体检 →
  **自动关机** → 退出码 0/1/2（全过/有失败/环境缺失）。全程无 GUI。
  引导超时自动拖出 `touch-trace.log` 末尾 30 行辅助定位。
- **边界（诚实列出）**：① UI 手感、帧率、Metal 渲染、真手游体验不在自动化射程内；
  ② CI runner 无嵌套虚拟化，VM 冒烟只能在本机跑（CI 只跑 §13.1/13.2）；
  ③ 2026-11-05 实测：冷启动→引导→体检全链路通过（引导/指针位置浮层 PASS）；
  SIGPIPE 截断输出产生的孤儿 QEMU 会被下次启动的 OrphanCleaner 清掉，属本机环境产物非产品缺陷。
