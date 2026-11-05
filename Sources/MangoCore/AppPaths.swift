import Foundation

/// 应用数据目录约定（App Support/Mango/ 下）
enum AppPaths {
    static var baseDirectory: URL {
        FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)
            .first!
            .appendingPathComponent("Mango", isDirectory: true)
    }

    /// Android-x86 / BlissOS 的 ISO 镜像目录
    static var imagesDirectory: URL {
        baseDirectory.appendingPathComponent("images", isDirectory: true)
    }

    /// 内置浏览器下载落盘目录
    static var downloadsDirectory: URL {
        baseDirectory.appendingPathComponent("Downloads", isDirectory: true)
    }

    /// 持久化系统盘（首次启动自动安装 Android-x86 到这里；存在 = 已安装）
    static var systemDiskURL: URL {
        baseDirectory.appendingPathComponent("android.qcow2")
    }

    /// Bliss 模板路径的独立工作盘（与旧 android-x86 系统盘隔离：
    /// 旧盘上没有模板的 SRC 目录，混用会让 Bliss initrd 卡死在找系统——实机踩坑）
    static var blissWorkingDiskURL: URL {
        baseDirectory.appendingPathComponent("bliss.qcow2")
    }

    /// 串口 socket 路径（安装驱动 / guest 命令通道共用）
    static var consoleSocketPath: String {
        baseDirectory.appendingPathComponent("console.sock").path
    }

    /// QMP socket 路径（Bliss 模板路径的触摸注入通道）
    static var qmpSocketPath: String {
        baseDirectory.appendingPathComponent("qmp.sock").path
    }

    static func ensureDirectories() {
        for dir in [baseDirectory, imagesDirectory, downloadsDirectory, gbaRomsDirectory,
                    gbaSavesDirectory, gbaScreenshotsDirectory, smokeHistoryDirectory] {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
    }

    // MARK: - 下载文件名安全化（防路径穿越）

    /// 把任意来源建议的文件名（HTTP Content-Disposition、F-Droid 索引字段等）安全化为 Downloads 内的纯文件名。
    /// 防御路径穿越：取 `lastPathComponent` 剥离任何目录前缀与 `../`，并剔除残留的路径分隔符；
    /// 结果为空或非法（`.`/`..`）时回退到默认值。
    static func safeDownloadName(_ suggested: String, defaultName: String = "download") -> String {
        let base = (suggested as NSString).lastPathComponent
        let cleaned = base
            .replacingOccurrences(of: "/", with: "")
            .replacingOccurrences(of: "\\", with: "")
        if cleaned.isEmpty || cleaned == "." || cleaned == ".." {
            return defaultName
        }
        return cleaned
    }

    /// 校验「Downloads 目录内某路径」确实落在 `downloadsDirectory` 之下（防穿透兜底）。
    static func isInsideDownloads(_ url: URL) -> Bool {
        let resolved = url.standardized.path
        let root = downloadsDirectory.standardized.path
        return resolved == root || resolved.hasPrefix(root + "/")
    }

    /// 中文输入法 APK 的缓存位置（首次使用时从 GitHub 下载）
    static var imeApkURL: URL {
        baseDirectory.appendingPathComponent("trime.apk")
    }

    // MARK: - Bliss 模板盘（免安装快速路径）

    /// 模板分发档案的落盘位置（下载或手工放置）
    static var templateArchiveURL: URL {
        baseDirectory
            .appendingPathComponent("templates", isDirectory: true)
            .appendingPathComponent(BlissTemplate.archiveFileName)
    }

    /// 模板档案的解包目录（校验过的模板 qcow2 + kernel + initrd）
    static var templateUnpackDirectory: URL {
        baseDirectory.appendingPathComponent("templates/unpacked", isDirectory: true)
    }

    // MARK: - GBA 模块目录（M7）

    /// GBA ROM 默认目录（用户自选，不内置任何 ROM）
    static var gbaRomsDirectory: URL {
        baseDirectory.appendingPathComponent("gba/roms", isDirectory: true)
    }

    /// GBA 电池存档（SRAM 持久进度）目录
    static var gbaSavesDirectory: URL {
        baseDirectory.appendingPathComponent("gba/saves", isDirectory: true)
    }

    /// GBA 截图目录
    static var gbaScreenshotsDirectory: URL {
        baseDirectory.appendingPathComponent("gba/screenshots", isDirectory: true)
    }

    /// GBA 设置文件
    static var gbaSettingsFile: URL {
        baseDirectory.appendingPathComponent("gba/settings.json")
    }

    /// GBA 最近游玩 / 收藏记录
    static var gbaHistoryFile: URL {
        baseDirectory.appendingPathComponent("gba/history.json")
    }

    /// 冒烟体检历史（JSON 报告 + 截图，保留最近 10 份）
    static var smokeHistoryDirectory: URL {
        baseDirectory.appendingPathComponent("smoke-history", isDirectory: true)
    }
}
