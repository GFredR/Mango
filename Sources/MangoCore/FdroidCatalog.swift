import Foundation

// MARK: - F-Droid 数据模型

/// 应用库里展示用的精简应用条目（仅保留 UI 需要的字段）
public struct FdroidApp: Identifiable, Codable, Hashable {
    public let id: String          // packageName
    public let name: String
    public let summary: String
    public let icon: String        // 图标文件名（如 icon_xxx.png）
    public let categories: [String]
    public let versionName: String
    public let apkName: String     // 下载用文件名（如 com.x.y_123.apk）
    public let size: Int

    /// F-Droid 仓库根地址
    static let repoBase = "https://f-droid.org/repo"

    /// 图标直链（icons-640 高密度图标目录）
    public var iconURL: URL? {
        URL(string: "\(Self.repoBase)/icons-640/\(icon)")
    }

    /// APK 直链
    public var apkURL: URL? {
        URL(string: "\(Self.repoBase)/\(apkName)")
    }

    public var sizeDescription: String {
        let mb = Double(size) / 1_000_000
        return mb >= 1 ? String(format: "%.1f MB", mb) : "\(size / 1000) KB"
    }
}

// MARK: - 原始索引解析（容错：优先 localized.en-US，回退顶层旧字段）

struct FdroidRawIndex: Codable {
    let apps: [FdroidRawApp]
    let packages: [String: [FdroidRawPackage]]
}

struct FdroidRawApp: Codable {
    let packageName: String
    let categories: [String]?
    let suggestedVersionName: String?
    let localized: [String: FdroidRawLocalized]?
    // 顶层 fallback（兼容旧格式索引）
    let name: String?
    let summary: String?
    let icon: String?
}

struct FdroidRawLocalized: Codable {
    let name: String?
    let summary: String?
    let icon: String?
}

struct FdroidRawPackage: Codable {
    let apkName: String
    let versionName: String?
    let added: Int?       // 毫秒时间戳
    let size: Int?
    let minSdkVersion: Int?
}

// MARK: - F-Droid 应用库服务

/// 负责拉取 / 解析 / 缓存 F-Droid 索引，并提供搜索过滤
@MainActor
public final class FdroidCatalog: ObservableObject {
    @Published public var apps: [FdroidApp] = []
    @Published public var isLoading = false
    @Published public var errorMessage: String?
    @Published public var query = ""
    /// 正在安装的应用包名（用于 UI 禁用 / 进度提示）
    @Published public var installingPackage: String?

    private let cacheFile: URL = AppPaths.baseDirectory
        .appendingPathComponent("fdroid-index-cache.json")

    /// 按名称 / 包名 / 简介过滤
    public var filtered: [FdroidApp] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return apps }
        return apps.filter {
            $0.name.lowercased().contains(q)
            || $0.id.lowercased().contains(q)
            || $0.summary.lowercased().contains(q)
        }
    }

    /// 若已有数据则不重复拉取（视图 onAppear 安全调用）
    public func loadIfNeeded() async {
        if !apps.isEmpty { return }
        await load()
    }

    /// 强制刷新：先尝试磁盘缓存，再拉远程索引
    public func load() async {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }

        if let cached = loadCache() {
            self.apps = cached
            return
        }

        guard let url = URL(string: "\(FdroidApp.repoBase)/index-v1.json") else {
            errorMessage = "F-Droid 索引地址非法"
            return
        }
        do {
            let (data, _) = try await URLSession.shared.data(from: url)
            let parsed = try Self.parse(data)
            self.apps = parsed
            saveCache(parsed)
        } catch {
            errorMessage = "拉取 F-Droid 索引失败：\(error.localizedDescription)"
        }
    }

    /// 纯函数解析：便于单元测试（直接喂入 index JSON Data）。
    /// 不隔离 MainActor（仅用 Foundation），同步可调用。
    public nonisolated static func parse(_ data: Data) throws -> [FdroidApp] {
        let decoder = JSONDecoder()
        let raw = try decoder.decode(FdroidRawIndex.self, from: data)
        var result: [FdroidApp] = []
        for app in raw.apps {
            let loc = app.localized?["en-US"] ?? app.localized?.first?.value
            let name = loc?.name ?? app.name ?? app.packageName
            let summary = loc?.summary ?? app.summary ?? ""
            let icon = loc?.icon ?? app.icon ?? ""

            let pkgs = raw.packages[app.packageName] ?? []
            let latest = pkgs.max { ($0.added ?? 0) < ($1.added ?? 0) }
            let apkName = latest?.apkName ?? "\(app.packageName).apk"
            let version = app.suggestedVersionName ?? latest?.versionName ?? ""
            let size = latest?.size ?? 0

            result.append(FdroidApp(
                id: app.packageName,
                name: name,
                summary: summary,
                icon: icon,
                categories: app.categories ?? [],
                versionName: version,
                apkName: apkName,
                size: size
            ))
        }
        return result.sorted {
            $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }

    // MARK: - 磁盘缓存（仅存精简字段，控制体积）

    private func loadCache() -> [FdroidApp]? {
        guard let data = try? Data(contentsOf: cacheFile) else { return nil }
        return try? JSONDecoder().decode([FdroidApp].self, from: data)
    }

    private func saveCache(_ apps: [FdroidApp]) {
        guard let data = try? JSONEncoder().encode(apps) else { return }
        try? FileManager.default.createDirectory(
            at: AppPaths.baseDirectory, withIntermediateDirectories: true)
        try? data.write(to: cacheFile)
    }
}
