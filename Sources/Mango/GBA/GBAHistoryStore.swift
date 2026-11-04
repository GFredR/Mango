import Foundation

/// 最近游玩 + 收藏，落盘 JSON（本地文件绝对路径，不依赖 App Sandbox 书签）。
/// 文件 URL 可注入，便于单测用临时文件。
final class GBAHistoryStore {
    static let maxRecent = 20

    private struct Persisted: Codable {
        var recents: [URL]
        var favorites: [URL]
    }

    private(set) var recents: [URL] = []
    private(set) var favorites: Set<URL> = []

    private let fileURL: URL

    init(fileURL: URL = AppPaths.gbaHistoryFile) {
        self.fileURL = fileURL
        load()
    }

    func addRecent(_ url: URL) {
        recents.removeAll { $0 == url }
        recents.insert(url, at: 0)
        if recents.count > Self.maxRecent {
            recents = Array(recents.prefix(Self.maxRecent))
        }
        persist()
    }

    func toggleFavorite(_ url: URL) {
        if favorites.contains(url) { favorites.remove(url) }
        else { favorites.insert(url) }
        persist()
    }

    func isFavorite(_ url: URL) -> Bool {
        favorites.contains(url)
    }

    func removeRecent(_ url: URL) {
        recents.removeAll { $0 == url }
        persist()
    }

    private func load() {
        guard let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder().decode(Persisted.self, from: data) else { return }
        recents = decoded.recents
        favorites = Set(decoded.favorites)
    }

    private func persist() {
        let p = Persisted(recents: recents, favorites: Array(favorites))
        if let data = try? JSONEncoder().encode(p) {
            try? data.write(to: fileURL)
        }
    }
}
