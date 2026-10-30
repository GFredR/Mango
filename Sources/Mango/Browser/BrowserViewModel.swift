import Foundation
import WebKit

/// 微型浏览器的状态模型
@MainActor
final class BrowserViewModel: ObservableObject {
    @Published var urlString = "https://f-droid.org"
    @Published var isLoading = false
    @Published var canGoBack = false
    @Published var canGoForward = false
    /// 地址栏回车后待加载的目标，由视图层消费
    @Published var pendingNavigationURL: URL?
    /// 最近一次接管下载完成的文件
    @Published var lastDownloadedFile: URL?
    /// 轻量提示（M1 阶段用文本条，后续可换 toast）
    @Published var toast: String?

    /// 安装器（M5 接通 APK Installer；由 MiniBrowserScreen 注入）
    var vm: VMProcessManager?

    weak var webView: WKWebView?

    /// 规范化输入：无 scheme 自动补 https
    func normalizedURL(from text: String) -> URL? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let candidate = trimmed.contains("://") ? trimmed : "https://" + trimmed
        return URL(string: candidate)
    }

    func submit() {
        pendingNavigationURL = normalizedURL(from: urlString)
    }

    func goBack() { _ = webView?.goBack() }
    func goForward() { _ = webView?.goForward() }
    func reload() { webView?.reload() }

    /// M5 接通 APK Installer：下载完成后调起安装
    func installDownloaded(_ file: URL) {
        vm?.installApk([file])
        toast = "已调起安装：\(file.lastPathComponent)"
    }
}
