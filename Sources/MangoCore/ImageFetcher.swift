import Foundation

/// 官方推荐镜像（一键获取）
struct RemoteImage: Hashable {
    let name: String
    let url: URL
    let expectedBytes: Int64
}

enum ImageCatalog {
    /// Android-x86 9.0-r2 x86_64 官方正式版（SourceForge，约 921MB）
    static let androidX86_9_0_r2 = RemoteImage(
        name: "android-x86_64-9.0-r2.iso",
        url: URL(string: "https://downloads.sourceforge.net/project/android-x86/Release%209.0/android-x86_64-9.0-r2.iso")!,
        expectedBytes: 965_738_496
    )
}

/// 一键下载镜像到 images 目录，带进度。
/// 下载期间数据留在 URLSession 临时目录，成功后才移入 images 目录，
/// 保证 images 目录里永远只有完整可用的镜像。
@MainActor
final class ImageFetcher: ObservableObject {
    enum State: Equatable {
        case idle
        case downloading(fraction: Double)
        case finished
        case failed(String)

        var isBusy: Bool {
            if case .downloading = self { return true }
            return false
        }
    }

    @Published private(set) var state: State = .idle

    private var session: URLSession?
    private var pending: RemoteImage?

    /// 下载进度夹取到 0...1（可单测）
    nonisolated static func clampFraction(_ value: Double) -> Double {
        if value.isInfinite { return value > 0 ? 1 : 0 }
        guard value.isFinite else { return 0 }
        return min(max(value, 0), 1)
    }

    func fetch(_ image: RemoteImage, to directory: URL = AppPaths.imagesDirectory) {
        guard !state.isBusy else { return }
        pending = image
        state = .downloading(fraction: 0)
        let delegate = Delegate { [weak self] event in
            Task { @MainActor in self?.handle(event, directory: directory) }
        }
        let session = URLSession(configuration: .default, delegate: delegate, delegateQueue: nil)
        self.session = session
        session.downloadTask(with: image.url).resume()
    }

    func cancel() {
        session?.invalidateAndCancel()
        session = nil
        pending = nil
        state = .idle
    }

    /// 下载完成后把状态复位（UI 已 reload 镜像列表）
    func reset() {
        state = .idle
    }

    private func handle(_ event: Delegate.Event, directory: URL) {
        switch event {
        case .progress(let fraction):
            if case .downloading = state {
                state = .downloading(fraction: Self.clampFraction(fraction))
            }
        case .finished(let location):
            guard state.isBusy, let image = pending else { return }
            let fm = FileManager.default
            let destination = directory.appendingPathComponent(image.name)
            do {
                try fm.createDirectory(at: directory, withIntermediateDirectories: true)
                try? fm.removeItem(at: destination)
                try fm.moveItem(at: location, to: destination)
                state = .finished
            } catch {
                state = .failed(error.localizedDescription)
            }
            session?.invalidateAndCancel()
            session = nil
        case .failed(let message):
            guard state.isBusy else { return }
            state = .failed(message)
            session?.invalidateAndCancel()
            session = nil
        }
    }
}

/// URLSession 下载回调桥接（回调统一转回主线程）
private final class Delegate: NSObject, URLSessionDownloadDelegate {
    enum Event {
        case progress(Double)
        case finished(URL)
        case failed(String)
    }

    private let onEvent: @Sendable (Event) -> Void

    init(onEvent: @escaping @Sendable (Event) -> Void) {
        self.onEvent = onEvent
    }

    func urlSession(_ session: URLSession,
                    downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64,
                    totalBytesExpectedToWrite: Int64) {
        guard totalBytesExpectedToWrite > 0 else { return }
        onEvent(.progress(Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)))
    }

    func urlSession(_ session: URLSession,
                    downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {
        onEvent(.finished(location))
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error else { return }
        onEvent(.failed(error.localizedDescription))
    }
}
