# 参与贡献 Contributing

**中文**

先说清楚现状，免得你有预期落差：**Mango 刚公开，0 star / 0 fork / 0 PR，一个人维护。** 收到的问题多半是「VM 起不来」，代码贡献极少。所以下面「怎么让报告可被处理」写得比「怎么提 PR」详细。

## 提 issue 前，先自查三条

这三条挡掉了大部分报告：

1. **QEMU 装了吗？** App 检测不到会在「模拟器」页顶部提示 `brew install qemu`。探测顺序：Homebrew(ARM/Intel) → MacPorts(`/opt/local`) → UTM 目录（**历史候选，UTM 4/5 的 QEMU 是动态库、不可直接执行**）→ PATH。Intel Mac 没有 brew bottle 时用 MacPorts：`sudo port install qemu`。
2. **走的是哪条启动路径？** 没有模板盘的用户走 **Android-x86 ISO 路径**（一键下载 → 首次启动自动安装 3–5 分钟）。**键位映射 / 虚拟摇杆目前只在模板盘路径生效**——ISO 路径上按 WASD 没反应不是 bug。
3. **图形后端是哪个？** 窗口底部状态栏写 `virgl` / `软渲染` / `软件渲染`。多数 QEMU 构建不带 `egl-headless`，会自动降级到软件渲染，3D 手游帧率受限——这是已知限制，不是 bug。

另外：**2.1 GB 的 Bliss 模板盘没有公开分发渠道**，公开仓库的用户请走 ISO 路径，不要提「为什么我没有模板」。

## 提一份有用的 issue

| 项 | 为什么需要 |
|---|---|
| Mango 版本（commit hash）+ macOS 版本 + Intel/Apple Silicon | 问题跟架构强相关（HVF 仅 Intel；ARM 走 TCG 软渲染） |
| QEMU 来源与版本（`qemu-system-x86_64 --version`） | 不同构建的图形后端能力不同 |
| **启动路径**：ISO / 模板盘 | 决定键位映射是否可用 |
| 图形后端（状态栏文字） | 决定帧率问题的归因 |
| 你做了什么 / 你以为会发生什么 / 实际发生了什么 | 三段式，比「没用」有用一百倍 |
| 日志：窗口底部日志区 + 自检报告 | `~/Library/Application Support/Mango/smoke-history/` |
| 截图 | UI 问题必附 |

**脱敏提醒**：请不要贴真实用户名、私人路径、APK 里可能带个人信息的界面。写 `/Users/xx/...` 就够了。

## 想提 PR

**先开 issue 讨论。** 这个项目没有多人协作，PR 直接扔过来大概率不合上下文。

如果你确定要提：

1. 从一个干净分支开始，一次改动只做一件事；
2. 提交信息写「改了什么」和「为什么」，别写「fix bug」；
3. **本地跑通验证再推**：

```bash
bash Scripts/verify.sh          # 构建 + 174 单测，日志落 /tmp/mango-test.log
```

   要求：**0 编译警告、174 测试全绿**。CI 会在 push 后自动再跑一遍。

4. 涉及界面的改动请附截图（改动前后各一）。

### 什么改动我大概率会拒绝

- ❌ **捆绑 APK / ROM / Google 系统镜像 / 金手指**。项目立场是全开源组件、用户自备内容；任何「内置一个就能玩」的改动都违背这条。
- ❌ **把监听端口绑到 `0.0.0.0`**。VNC / adb / 文件服务器现在只绑 `127.0.0.1`，是为了不让局域网访问到未加密的 guest 桌面。要改先开 issue 说服我。
- ❌ **引入第三方 Swift 依赖**。当前零三方（Sparkle 未来接更新时才引），保持供应链干净。
- ❌ **把未实现的功能写成已实现**。README 里的「Demo 核心」「模板盘无公开分发」都是如实标注，别在 PR 里顺手抹掉。
- ❌ **顺手重构**。与改动无关的格式化会把 diff 淹掉，重构单独一个 commit。

如果你认为某个决定该推翻，**先开 issue 说服我**，比直接改高效。

## 代码风格

跟仓库现有代码保持一致：

- 注释解释**为什么**，不解释是什么；
- **新逻辑尽量写成纯函数**（例：`effectiveBackend`、`fps(in:window:now:)`、`GuestSmoke.runChecks(runner:)`）——副作用壳层薄到不可测为止，这是这个项目能维持高覆盖率的关键；
- 测试要测**真实产品代码**，靠注入 runner 验证分支，不要在测试里重演一遍产品逻辑；
- 用户可见文案目前是中文硬编码（仓库无 `Localizable.strings`），新增文案保持一致；双语是未来工作，别在没有基础设施时半途加一套；
- 不写死绝对路径（历史教训：`verify.sh` 曾用硬编码路径，公开前不得不重写全历史）；产物放仓库外；
- ⚠️ 本仓库的 Swift 并发警告较少但真实——后台闭包读主线程隔离属性会报 warning，不要靠 `nonisolated` 掩盖，用局部快照传递。

---

**English**

State of the project, up front: **Mango just went public — 0 stars, 0 forks, 0 PRs, one maintainer.** Most reports are "the VM won't boot", not code contributions, so "how to make your report actionable" gets more space than "how to submit a PR".

## Three checks before you file

1. **Is QEMU installed?** If not, the Emulator tab shows `brew install qemu`. Detection order: Homebrew (ARM/Intel) → MacPorts (`/opt/local`) → UTM directory (**historical candidate only — UTM 4/5 ship QEMU as a dylib, not executable**) → PATH. On Intel Macs without a brew bottle, use `sudo port install qemu`.
2. **Which boot path?** Without the template disk you're on the **Android-x86 ISO path** (one-click download → first boot installs for 3–5 minutes). **Key mapping / virtual joystick only work on the template path** — WASD doing nothing on the ISO path is not a bug.
3. **Which graphics backend?** The status bar says `virgl` / `软渲染` / `软件渲染`. Most QEMU builds lack `egl-headless` and fall back to software rendering, limiting heavy 3D games — a known limitation, not a bug.

Also: **the 2.1 GB Bliss template has no public distribution channel**. Public users should use the ISO path.

## What makes a report actionable

Include: version (commit hash) + macOS version + Intel/Apple Silicon · QEMU source and version (`qemu-system-x86_64 --version`) · **boot path (ISO / template)** · graphics backend (status bar text) · what you did, expected, and got · logs (window log area + `~/Library/Application Support/Mango/smoke-history/`) · screenshots for UI issues.

**Redact** real usernames, private paths, and anything personal inside an APK — `/Users/xx/...` is enough.

## Pull requests

**Open an issue first.** With no collaborators, a PR that arrives without context usually won't land.

If you proceed:

1. One clean branch, one concern per change;
2. Say *what* and *why* in the commit message;
3. **Verify locally before pushing**:

```bash
bash Scripts/verify.sh          # build + 174 tests, log at /tmp/mango-test.log
```

   Required: **zero warnings, 174 tests green**. CI re-runs on push.

4. Include before/after screenshots for UI changes.

### Changes I'll likely decline

- ❌ **Bundling APKs / ROMs / Google images / cheat codes.** The project deliberately uses only open components and user-supplied content.
- ❌ **Binding listening ports to `0.0.0.0`.** VNC / adb / the file server are loopback-only so an unencrypted guest desktop isn't exposed to the LAN. Open an issue first if you disagree.
- ❌ **Third-party Swift dependencies.** Zero today (Sparkle only when updates land); keep the supply chain clean.
- ❌ **Documenting unimplemented features as working.** "Demo core" and "no public template" are honest labels — don't erase them in a drive-by.
- ❌ **Drive-by refactors.**

## Code style

- Comments explain *why*, not *what*;
- **Prefer pure functions for new logic** (`effectiveBackend`, `fps(in:window:now:)`, `GuestSmoke.runChecks(runner:)`) — keeping the side-effecting shell thin is how this project stays testable;
- Tests should exercise **real product code** via injected runners, not re-enact logic;
- User-facing strings are currently hardcoded Chinese (no `Localizable.strings` in the repo) — keep new strings consistent; i18n is future work, don't add half a framework now;
- No hardcoded absolute paths (a past `verify.sh` leak forced a full history rewrite); artifacts stay outside the repo;
- ⚠️ Concurrency warnings here are real — a background closure reading a MainActor-isolated property is a data race, not noise. Pass a local snapshot instead of silencing with `nonisolated`.
