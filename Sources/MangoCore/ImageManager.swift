import Foundation

/// 一份可引导的镜像文件（ISO / IMG）
struct ImageEntry: Identifiable, Hashable {
    let url: URL
    let name: String
    let sizeBytes: Int64
    var id: URL { url }
}

/// 镜像校验纯函数（可单测）
enum ImageValidation {
    static let supportedExtensions: Set<String> = ["iso", "img"]
    /// 小于 1MB 的「镜像」基本是误拷的别的东西
    static let minimumPlausibleBytes: Int64 = 1_000_000

    static func isSupported(_ fileName: String) -> Bool {
        supportedExtensions.contains((fileName as NSString).pathExtension.lowercased())
    }

    static func isPlausibleImage(sizeBytes: Int64) -> Bool {
        sizeBytes >= minimumPlausibleBytes
    }

    /// 重名自动加序号：a.iso → (1) a.iso
    static func uniqueDestinationName(_ name: String, existing: Set<String>) -> String {
        guard existing.contains(name) else { return name }
        var index = 1
        while true {
            let candidate = "(\(index)) \(name)"
            if !existing.contains(candidate) { return candidate }
            index += 1
        }
    }
}

/// 镜像目录管理：扫描 / 导入 / 删除
@MainActor
final class ImageManager: ObservableObject {
    @Published private(set) var images: [ImageEntry] = []
    let directory: URL

    init(directory: URL = AppPaths.imagesDirectory) {
        self.directory = directory
        AppPaths.ensureDirectories()
        reload()
    }

    func reload() {
        let fm = FileManager.default
        let contents = (try? fm.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.fileSizeKey]
        )) ?? []
        images = contents
            .filter { ImageValidation.isSupported($0.lastPathComponent) }
            .compactMap { url -> ImageEntry? in
                guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize else {
                    return nil
                }
                let bytes = Int64(size)
                guard ImageValidation.isPlausibleImage(sizeBytes: bytes) else { return nil }
                return ImageEntry(url: url, name: url.lastPathComponent, sizeBytes: bytes)
            }
            .sorted { $0.name < $1.name }
    }

    /// 从任意位置（如浏览器 Downloads）把镜像拷入管理目录；重名自动加序号
    @discardableResult
    func importImage(from source: URL) throws -> URL {
        guard ImageValidation.isSupported(source.lastPathComponent) else {
            throw ImportError.unsupportedType
        }
        let existing = Set(images.map(\.name))
        let name = ImageValidation.uniqueDestinationName(source.lastPathComponent, existing: existing)
        let destination = directory.appendingPathComponent(name)
        try FileManager.default.copyItem(at: source, to: destination)
        reload()
        return destination
    }

    func delete(_ entry: ImageEntry) throws {
        try FileManager.default.removeItem(at: entry.url)
        reload()
    }

    enum ImportError: LocalizedError {
        case unsupportedType
        var errorDescription: String? {
            switch self {
            case .unsupportedType: return "仅支持 .iso / .img 镜像文件"
            }
        }
    }
}
