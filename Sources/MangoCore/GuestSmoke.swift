import Foundation

/// guest 冒烟体检结果项（自动化测试第三层：VM 实况，docs §13.3）。
struct SmokeCheck: Equatable {
    enum Level: Equatable { case pass, warn, fail }
    let name: String
    let level: Level
    let detail: String
}

/// Guest 一键体检。8 项检查全部对应真实踩坑：
/// 引导状态 / 「指针位置」调试浮层 / Download 目录 / 应用私有下载目录 /
/// /sdcard 剩余空间 / 分辨率 / 前台应用 / 第三方应用数。
///
/// 可测试性：`runChecks(runner:)` 注入即纯函数（单测用）；缺省走 AdbChannel（真 adb）。
/// 阻塞说明：discover/waitBoot 是 adb 同步调用，调用方放后台（SmokeRunner 已处理）。
enum GuestSmoke {
    /// 检查项数量（文档与测试锚点）
    static let checkCount = 8

    // MARK: - 端口发现与引导等待

    /// 扫描 hostfwd 端口段（5555..5564，与 PortAllocator 起点一致），
    /// 返回第一个「已引导」的 Mango guest 端口；没有则 nil。阻塞调用。
    static func discoverPort() -> UInt16? {
        for p in UInt16(5555)...UInt16(5564) where bootCompleted(port: p) {
            return p
        }
        return nil
    }

    /// 等待 guest 引导完成（默认最多约 5 分钟）。阻塞调用。
    static func waitBoot(port: UInt16, attempts: Int = 60, interval: TimeInterval = 5) -> Bool {
        for _ in 0 ..< attempts {
            if bootCompleted(port: port) { return true }
            Thread.sleep(forTimeInterval: interval)
        }
        return false
    }

    private static func bootCompleted(port: UInt16) -> Bool {
        guard case .success = AdbChannel.connect(port: port, timeout: 3),
              case .success(let out) = AdbChannel.shell(port: port, command: "getprop sys.boot_completed", timeout: 5)
        else { return false }
        return out.trimmingCharacters(in: .whitespacesAndNewlines) == "1"
    }

    // MARK: - 检查项

    /// - Parameters:
    ///   - port: guest 的 hostfwd 端口（缺省仅用于注入 runner 的单测场景）
    ///   - runner: adb 命令 → 输出（nil = 失败）。注入即纯函数，单测用。
    static func runChecks(port: UInt16 = 5555, runner: ((String) -> String?)? = nil) -> [SmokeCheck] {
        let sh: (String) -> String?
        if let runner {
            sh = runner
        } else {
            sh = { cmd in
                guard case .success(let out) = AdbChannel.shell(port: port, command: cmd, timeout: 15) else { return nil }
                return out
            }
        }
        let clean = { (s: String) in s.trimmingCharacters(in: .whitespacesAndNewlines) }
        var checks: [SmokeCheck] = []

        // 1. 引导状态
        if clean(sh("getprop sys.boot_completed") ?? "") == "1" {
            checks.append(SmokeCheck(name: "引导状态", level: .pass, detail: "sys.boot_completed=1"))
        } else {
            checks.append(SmokeCheck(name: "引导状态", level: .fail, detail: "guest 未完成引导"))
        }

        // 2. 「指针位置」调试浮层（先主动关再校验——与 app 启动自动清理同一命令，幂等）
        var pl = clean(sh("settings get secure pointer_location") ?? "null")
        if pl == "1" {
            _ = sh("settings put secure pointer_location 0")
            pl = clean(sh("settings get secure pointer_location") ?? "1")
        }
        switch pl {
        case "0", "null", "":
            checks.append(SmokeCheck(name: "指针位置浮层", level: .pass, detail: "已关闭（顶部调试条+轨迹线不显示）"))
        default:
            checks.append(SmokeCheck(name: "指针位置浮层", level: .fail, detail: "仍在显示（pointer_location=\(pl)），关闭命令未生效"))
        }

        // 3. Download 目录（「下载了却找不到」第一现场）
        if let dl = sh("ls /sdcard/Download/") {
            let items = dl.split(separator: "\n").map { clean(String($0)) }.filter { !$0.isEmpty }
            if items.isEmpty {
                checks.append(SmokeCheck(name: "Download 目录", level: .warn,
                                         detail: "为空——刚下载过的话看下一项（应用私有目录）或确认下载是否仍在进行/失败"))
            } else {
                checks.append(SmokeCheck(name: "Download 目录", level: .pass,
                                         detail: "\(items.count) 项：\(items.prefix(5).joined(separator: ", "))"))
            }
        } else {
            checks.append(SmokeCheck(name: "Download 目录", level: .fail, detail: "读不到（目录不存在或 adb 通道异常）"))
        }

        // 4. 应用私有下载目录（第二现场；通配符由 guest shell 展开）
        let priv = sh("ls -d /sdcard/Android/data/*/files/Download 2>/dev/null") ?? ""
        let privDirs = priv.split(separator: "\n").map { clean(String($0)) }.filter { !$0.isEmpty }
        if privDirs.isEmpty {
            checks.append(SmokeCheck(name: "应用私有下载目录", level: .pass, detail: "无应用占用 Android/data/*/files/Download"))
        } else {
            checks.append(SmokeCheck(name: "应用私有下载目录", level: .warn,
                                     detail: "\(privDirs.count) 个应用有私有 Download（下载可能落在里面）：\(privDirs.prefix(3).joined(separator: ", "))"))
        }

        // 5. /sdcard 剩余空间（下载失败的隐形原因）
        if let df = sh("df -h /sdcard") {
            let lines = df.split(separator: "\n").map { clean(String($0)) }.filter { !$0.isEmpty }
            let line = lines.first { $0.contains("/storage/emulated") } ?? lines.last ?? ""
            let cols = line.split(whereSeparator: { $0 == " " }).map(String.init)
            // Android df：Filesystem Size Used Avail Use% Mounted on
            if cols.count >= 4 {
                checks.append(SmokeCheck(name: "sdcard 空间", level: .pass, detail: "剩余 \(cols[3])"))
            } else {
                checks.append(SmokeCheck(name: "sdcard 空间", level: .warn, detail: "输出无法解析：\(line)"))
            }
        } else {
            checks.append(SmokeCheck(name: "sdcard 空间", level: .warn, detail: "df 不可用"))
        }

        // 6. 分辨率（信息项）
        let wm = clean(sh("wm size") ?? "")
        if wm.isEmpty {
            checks.append(SmokeCheck(name: "分辨率", level: .warn, detail: "读不到 wm size"))
        } else {
            checks.append(SmokeCheck(name: "分辨率", level: .pass, detail: wm))
        }

        // 7. 前台应用（按应用映射自动切换的数据源）
        if let dump = sh("dumpsys window") {
            let focus = dump.split(separator: "\n")
                .map { clean(String($0)) }
                .first { $0.contains("mCurrentFocus") }
            if let focus, !focus.isEmpty {
                checks.append(SmokeCheck(name: "前台应用", level: .pass, detail: focus))
            } else {
                checks.append(SmokeCheck(name: "前台应用", level: .warn, detail: "取不到 mCurrentFocus（停在桌面或字段变化）"))
            }
        } else {
            checks.append(SmokeCheck(name: "前台应用", level: .warn, detail: "dumpsys 不可用"))
        }

        // 8. 第三方应用（安装链路是否通）
        if let pkgs = sh("pm list packages -3") {
            let n = pkgs.split(separator: "\n").filter { !clean(String($0)).isEmpty }.count
            if n > 0 {
                checks.append(SmokeCheck(name: "第三方应用", level: .pass, detail: "已装 \(n) 个"))
            } else {
                checks.append(SmokeCheck(name: "第三方应用", level: .warn, detail: "0 个（还没装过 APK）"))
            }
        } else {
            checks.append(SmokeCheck(name: "第三方应用", level: .warn, detail: "pm list 不可用"))
        }

        assert(checks.count == checkCount, "检查项数量应与 checkCount 锚点一致")
        return checks
    }
}

/// 无头自检入口：app 以 `--smoke` 启动时走这里（完全自动化）。
/// - 模式 A：已有 Mango guest 在跑（5555-5564）→ 附着体检，不动它；
/// - 模式 B：无 VM → 无头冷启动（复用 VMProcessManager 全套编排：模板/工作盘/端口），
///   等引导 → 体检 → 自动关机。
/// 退出码：0 全过（可有警告）/ 1 有失败 / 2 环境问题。
@MainActor
enum SmokeRunner {
    static func run() async -> Int32 {
        let vm = VMProcessManager()
        vm.refreshQemu()
        guard vm.qemuAvailable else {
            print("[环境] 未找到 qemu-system-x86_64（brew install qemu）")
            return 2
        }

        print("[发现] 扫描已运行的 Mango guest（5555-5564）…")
        var startedBySmoke = false
        let port: UInt16
        if let existing = await Task.detached(priority: .userInitiated) { GuestSmoke.discoverPort() }.value {
            print("[模式] 附着已运行 VM（127.0.0.1:\(existing)），体检后不动它")
            port = existing
        } else {
            print("[模式] 无运行中 VM → 无头冷启动（模板路径优先，完成后自动关机）")
            do {
                try vm.start(config: DeviceConfig(cpuCores: min(4, ProcessInfo.processInfo.activeProcessorCount),
                                                  memoryGB: 4,
                                                  graphicsBackend: .swiftShader),
                             isoURL: nil)
            } catch {
                print("[启动失败] \(error.localizedDescription)")
                print("  （smoke 走 Bliss 模板/既有系统盘路径；都没有时需先在 app 里完成首次安装）")
                return 2
            }
            startedBySmoke = true
            let p = vm.adbHostPort
            print("[等待] guest 引导中（最长约 5 分钟）…")
            let booted = await Task.detached(priority: .userInitiated) { GuestSmoke.waitBoot(port: p) }.value
            guard booted else {
                print("[FAIL] 5 分钟内未完成引导（QEMU 可能起不来；看 touch-trace.log 定位）")
                vm.stop()
                return 1
            }
            port = p
        }

        print("[检查] guest=127.0.0.1:\(port)\n")
        let checks = await Task.detached(priority: .userInitiated) { GuestSmoke.runChecks(port: port) }.value
        var pass = 0, fail = 0, warn = 0
        for c in checks {
            let mark: String = switch c.level {
            case .pass: "PASS"
            case .warn: "WARN"
            case .fail: "FAIL"
            }
            print("[\(mark)] \(c.name) — \(c.detail)")
            switch c.level {
            case .pass: pass += 1
            case .warn: warn += 1
            case .fail: fail += 1
            }
        }
        print("\n结果: \(pass) 通过 / \(fail) 失败 / \(warn) 警告")

        if startedBySmoke {
            print("[收尾] 关闭 smoke 拉起的 VM…")
            vm.stop()
            try? await Task.sleep(nanoseconds: 2_000_000_000)
        }
        return fail > 0 ? 1 : 0
    }
}
