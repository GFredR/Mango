import SwiftUI
import WebKit

/// 微型内置浏览器：地址栏 + WKWebView + 下载接管
struct MiniBrowserScreen: View {
    @ObservedObject var vm: VMProcessManager
    @StateObject private var model = BrowserViewModel()

    var body: some View {
        VStack(spacing: 0) {
            addressBar
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
            Divider()
            MiniBrowserView(model: model)
            if let file = model.lastDownloadedFile {
                Divider()
                downloadBanner(file)
            }
            if let toast = model.toast {
                Divider()
                Text(toast)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(6)
            }
        }
        .frame(minWidth: 640)
        .onAppear { model.vm = vm }
    }

    private var addressBar: some View {
        HStack(spacing: 8) {
            Button {
                model.goBack()
            } label: {
                Image(systemName: "chevron.left")
            }
            .disabled(!model.canGoBack)

            Button {
                model.goForward()
            } label: {
                Image(systemName: "chevron.right")
            }
            .disabled(!model.canGoForward)

            Button {
                model.reload()
            } label: {
                Image(systemName: "arrow.clockwise")
            }

            TextField("输入网址，回车访问", text: $model.urlString)
                .textFieldStyle(.roundedBorder)
                .onSubmit { model.submit() }

            if model.isLoading {
                ProgressView()
                    .controlSize(.small)
            }
        }
    }

    private func downloadBanner(_ file: URL) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "arrow.down.circle.fill")
                .foregroundStyle(.green)
            Text(file.lastPathComponent)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer()
            Button("安装") { model.installDownloaded(file) }
            Button {
                model.lastDownloadedFile = nil
            } label: {
                Image(systemName: "xmark.circle")
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }
}

// MARK: - WKWebView 桥接

struct MiniBrowserView: NSViewRepresentable {
    @ObservedObject var model: BrowserViewModel

    func makeCoordinator() -> Coordinator {
        Coordinator(model: model)
    }

    func makeNSView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = context.coordinator
        webView.allowsBackForwardNavigationGestures = true
        context.coordinator.webView = webView
        model.webView = webView
        if let url = model.normalizedURL(from: model.urlString) {
            webView.load(URLRequest(url: url))
        }
        return webView
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        if let pending = model.pendingNavigationURL {
            model.pendingNavigationURL = nil
            if webView.url != pending {
                webView.load(URLRequest(url: pending))
            }
        }
    }
}

// MARK: - Coordinator（导航 + 下载接管）

@MainActor
final class Coordinator: NSObject {
    var model: BrowserViewModel
    weak var webView: WKWebView?
    private let downloadsDirectory: URL

    init(model: BrowserViewModel) {
        self.model = model
        self.downloadsDirectory = AppPaths.downloadsDirectory
        super.init()
        try? FileManager.default.createDirectory(
            at: downloadsDirectory,
            withIntermediateDirectories: true
        )
    }

    /// 重名自动加序号，避免静默覆盖用户文件；文件名先安全化（防路径穿越）
    private func uniqueDestination(_ suggested: URL) -> URL {
        let name = AppPaths.safeDownloadName(suggested.lastPathComponent)
        var candidate = downloadsDirectory.appendingPathComponent(name)
        var index = 1
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = downloadsDirectory
                .appendingPathComponent("(\(index)) \(name)")
            index += 1
        }
        // 兜底：若最终路径仍逃出 Downloads（理论上不会发生），回退到带序号的默认名
        if !AppPaths.isInsideDownloads(candidate) {
            candidate = downloadsDirectory.appendingPathComponent("download-\(index).bin")
        }
        return candidate
    }
}

extension Coordinator: WKNavigationDelegate {
    /// 只放行 http/https 导航；屏蔽 file://、javascript:、data: 等可能泄露本地文件或执行脚本的 scheme
    func webView(_ webView: WKWebView,
                 decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let url = navigationAction.request.url,
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            decisionHandler(.cancel)
            return
        }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView,
                 didStartProvisionalNavigation navigation: WKNavigation!) {
        model.isLoading = true
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        model.isLoading = false
        model.canGoBack = webView.canGoBack
        model.canGoForward = webView.canGoForward
        if let url = webView.url {
            model.urlString = url.absoluteString
        }
    }

    func webView(_ webView: WKWebView,
                 didFail navigation: WKNavigation!,
                 withError error: Error) {
        model.isLoading = false
    }

    /// 点击页面链接触发的下载 → 由应用接管
    func webView(_ webView: WKWebView,
                 navigationAction: WKNavigationAction,
                 didBecome download: WKDownload) {
        download.delegate = self
    }

    /// 服务端响应触发的下载 → 由应用接管
    func webView(_ webView: WKWebView,
                 navigationResponse: WKNavigationResponse,
                 didBecome download: WKDownload) {
        download.delegate = self
    }
}

extension Coordinator: WKDownloadDelegate {
    /// 决定下载落盘位置：Mango/Downloads/ 下，重名自动加序号
    func download(_ download: WKDownload,
                  decideDestinationUsing response: URLResponse,
                  suggestedFilename: String,
                  completionHandler: @escaping (URL?) -> Void) {
        let name = AppPaths.safeDownloadName(suggestedFilename.isEmpty ? "download.bin" : suggestedFilename)
        completionHandler(uniqueDestination(URL(fileURLWithPath: name)))
    }

    func download(_ download: WKDownload,
                  didFinishWith result: Result<URL, any Error>) {
        switch result {
        case .success(let url):
            model.lastDownloadedFile = url
        case .failure(let error):
            model.toast = "下载失败：\(error.localizedDescription)"
        }
    }

    func download(_ download: WKDownload, didFailWith error: Error) {
        model.toast = "下载失败：\(error.localizedDescription)"
    }
}
