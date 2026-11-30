# 安全策略 Security Policy

**中文**

## 先说清楚 Mango 是什么

Mango 是一个**本地运行的 Android / GBA 模拟器**：它在你的 Mac 上启动 QEMU 虚拟机，加载你自己提供的系统镜像与应用。**没有云端、没有账号、没有遥测**。所以它的安全考量不是「服务器被攻破」，而是三件更具体的事：

1. **你下载并运行的东西**（系统镜像、APK、ROM）来自哪里；
2. **本机上开的端口**会不会被局域网甚至公网访问到；
3. **guest 内部的行为**会不会意外碰到你的真实数据。

## 数据边界（逐条据实）

| 项 | 事实 |
|---|---|
| **遥测 / 统计 / 崩溃上报** | **零**。无埋点、无分析 SDK、无自动上传 |
| **账号 / 登录** | **无**。不需要任何账号 |
| **网络出口** | 只有 4 类，且全部由用户动作触发或可关闭，见下表 |
| **本地监听端口** | VNC、adb 转发、guest 文件服务器**全部只绑 `127.0.0.1`**，局域网访问不到 |
| **持久化位置** | `~/Library/Application Support/Mango/`（镜像、工作盘、映射档案、自检报告） |
| **删除行为** | 只在用户明确操作时删除自己创建的工作盘 / 自检旧报告；不扫描、不清理系统目录 |

### 4 类网络出口（源码核对）

| 出口 | 触发条件 | 用途 |
|---|---|---|
| `downloads.sourceforge.net` | 点「一键获取 Android-x86 镜像」 | 下载官方 Android-x86 9.0-r2 ISO（约 921 MB） |
| `f-droid.org/repo` | 打开「应用库」 | 拉取 F-Droid 开源应用目录索引与 APK |
| `api.github.com` | 点「安装中文输入法」 | 从开源项目 [trime](https://github.com/osfans/trime) 的 Releases 取 APK |
| 内置浏览器 | 你在地址栏输入网址 | 默认首页 `f-droid.org`；**你输入什么就访问什么**，Mango 不过滤内容 |

下载完成后，host 会在 `127.0.0.1` 上起一个临时文件服务器，guest 内用 `wget` 取 APK——这一步**只在本机回环地址上进行**。全部 URL 都在 `Sources/` 里可 grep 到，没有隐藏请求。

### 关于端口探测的一个细节

`PortAllocator` 在**判断端口是否空闲**时会用 `INADDR_ANY`（`0.0.0.0`）做一次探测绑定——这是 BSD 语义下避免误判孤儿 QEMU 占 port 的必要做法，**探测完立即释放，不提供任何服务**。真正提供服务的 VNC / adb / 文件服务器全是 `127.0.0.1`。见 `QEMUCommandBuilder.swift`、`GuestConsole.swift`。

## ⚠️ 两件你需要知道的事

### 1. 未签名、未沙盒

Mango 没有 Apple Developer 签名，也**没有 App Sandbox**。这意味着：

- 首次打开需要在「系统设置 → 隐私与安全性」点「仍要打开」；
- macOS 不会像 App Store 应用那样限制它的文件访问；
- 它可以访问你用户账户下能访问的文件（但它本身不做全盘扫描）。

这是个人项目的现状（签名需 $99/年）。如果你觉得风险不可接受，**不用它就完全没问题**。

### 2. guest 里装什么、跑什么，由你负责

Mango **不内置任何 APK、ROM、Google 系统镜像或金手指**，也不做任何破解 / 作弊。你拖进去安装的 APK、你选择的 GBA ROM，来源与合法性由你判断。guest 通过 QEMU 用户模式 NAT 上网，它与你 Mac 的共享目录仅限其工作盘与临时文件传输端口——**默认没有把宿主整个 home 目录挂进 guest**。

## 报告问题

### 普通 bug

开公开 issue 即可，用模板填写运行环境、启动路径、现象。日志和自检报告里若含你的私人路径，请先脱敏成 `/Users/xx/...`。

### 真正的安全问题

（可被利用的那种，例如构造特定 ISO / APK 名导致宿主命令执行，或发现端口实际暴露到局域网）请**不要开公开 issue 贴细节**，改用 GitHub 的 **Security Advisories → Report a vulnerability** 私聊我。

这个项目攻击面不大（本地工具、零三方依赖、端口只绑回环），但如果你找到了，那是我该知道的。

## 已知风险边界（据实列出）

- **未签名** ⇒ 首次打开需手动放行；ad-hoc 签名不提供完整性保证。
- **未沙盒** ⇒ 见上文。
- **QEMU 是外部依赖** ⇒ 它的安全更新由你安装的发行版负责（`brew upgrade qemu`）。
- **guest 网络是用户模式 NAT** ⇒ 从 guest 侧可访问宿主所在网络；别在里面登录敏感账号。
- **内置浏览器无内容过滤** ⇒ 它就是一个浏览器，信任你输入的网址。
- **GBA 核心当前是 Demo** ⇒ 只验证链路，别拿它当稳定的模拟器用。
- **自检 `--smoke` 会启动 VM 并关机** ⇒ 会写工作盘与 `smoke-history/`，退出前自动清理 VM，但报告文件保留最近 10 份。

---

**English**

## What Mango is

Mango is a **local Android / GBA emulator**. It starts a QEMU VM on your Mac and loads a system image and apps that **you** provide. No cloud, no account, no telemetry. Its security story is about three concrete things:

1. **what you download and run** (system image, APK, ROM);
2. **which local ports are open** and whether the LAN can reach them;
3. **what happens inside the guest** and whether it can touch your real data.

## Data boundary

| | |
|---|---|
| **Telemetry / analytics / crash upload** | **None.** No SDKs, no automatic uploads |
| **Accounts / login** | **None.** |
| **Network egress** | Four kinds only, all user-triggered or disableable (below) |
| **Local listening ports** | VNC, adb forwarding and the guest file server are **bound to `127.0.0.1` only** — unreachable from the LAN |
| **Persistent data** | `~/Library/Application Support/Mango/` (images, working disks, mapping profiles, smoke reports) |
| **Deletion** | Only working disks / old smoke reports you explicitly act on. No system scans, no cleanup |

### Four network egresses (verified in source)

| Egress | Trigger | Purpose |
|---|---|---|
| `downloads.sourceforge.net` | "Download Android-x86 image" | Official Android-x86 9.0-r2 ISO (~921 MB) |
| `f-droid.org/repo` | Opening "App library" | F-Droid catalogue index and APKs |
| `api.github.com` | "Install Chinese IME" | APK from the open-source [trime](https://github.com/osfans/trime) Releases |
| Built-in browser | You type a URL | Home page is `f-droid.org`; **Mango does not filter what you open** |

After a download, the host starts a temporary file server on `127.0.0.1` for the guest to fetch the APK with `wget` — loopback only. Every URL is greppable in `Sources/`; there are no hidden requests.

### A note on port probing

`PortAllocator` briefly binds `INADDR_ANY` (`0.0.0.0`) **to test whether a port is free** — necessary under BSD semantics to detect orphaned QEMU processes. It releases immediately and serves nothing. The actual VNC / adb / file servers all bind `127.0.0.1`. See `QEMUCommandBuilder.swift` and `GuestConsole.swift`.

## ⚠️ Two things you should know

### 1. Unsigned, not sandboxed

There is no Apple Developer signature and **no App Sandbox**. So:

- first launch requires "Open Anyway" in System Settings → Privacy & Security;
- macOS won't constrain its file access the way it does for App Store apps;
- it can access files under your user account (though it never scans your whole disk).

That's the reality of a personal project (signing costs $99/year). If that trade-off isn't acceptable, **not using it is a perfectly good decision**.

### 2. You decide what goes inside the guest

Mango ships **no APK, no ROM, no Google system image, no cheat codes**, and does no cracking or bypassing. The APKs you drag in and the GBA ROMs you pick are your responsibility. The guest uses QEMU user-mode NAT; your home directory is **not** shared into the guest by default — only the working disk and a temporary transfer port.

## Reporting

For ordinary bugs, open a public issue with the template. If logs contain private paths, redact them to `/Users/xx/...` first.

For a real security issue — e.g. a crafted filename causing host command execution, or a port actually reachable from the LAN — please **don't post details publicly**. Use GitHub's **Security Advisories → Report a vulnerability** to contact me privately.

The attack surface is small (local tool, zero third-party Swift dependencies, loopback-only services), but if you find something, I need to know.

## Known risk boundaries (stated plainly)

- **Unsigned** ⇒ manual first launch; ad-hoc signing gives no integrity guarantee.
- **Not sandboxed** ⇒ see above.
- **QEMU is external** ⇒ its security updates come from your package manager (`brew upgrade qemu`).
- **User-mode NAT** ⇒ the guest can reach your network; don't sign into sensitive accounts inside it.
- **Browser has no content filter** ⇒ it's a browser; trust the URLs you type.
- **GBA core is a Demo** ⇒ it validates the pipeline, not a stable emulator.
- **`--smoke` starts and stops a VM** ⇒ writes the working disk and keeps the last 10 reports in `smoke-history/`.
