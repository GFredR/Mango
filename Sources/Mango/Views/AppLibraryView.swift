import SwiftUI

/// 把建议文件名安全化为 Downloads 内不重名的落盘 URL（防路径穿越 + 重名加序号）
private func makeUniqueDownloadURL(_ name: String, defaultName: String = "app.apk") -> URL {
    let dir = AppPaths.downloadsDirectory
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let safe = AppPaths.safeDownloadName(name, defaultName: defaultName)
    var candidate = dir.appendingPathComponent(safe)
    var i = 1
    while FileManager.default.fileExists(atPath: candidate.path) {
        candidate = dir.appendingPathComponent("(\(i)) \(safe)")
        i += 1
    }
    if !AppPaths.isInsideDownloads(candidate) {
        candidate = dir.appendingPathComponent("\(defaultName)-\(i)")
    }
    return candidate
}

/// 应用库：F-Droid 开源仓库集成（M5）
struct AppLibraryView: View {
    @ObservedObject var vm: VMProcessManager
    @StateObject private var catalog = FdroidCatalog()
    @State private var customURL = ""

    private let columns = [GridItem(.adaptive(minimum: 260, maximum: 320), spacing: 12)]

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            content
            Divider()
            customUrlBar
        }
        .frame(minWidth: 640, minHeight: 480)
        .onAppear { Task { await catalog.loadIfNeeded() } }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
            TextField("搜索应用名称 / 包名", text: $catalog.query)
                .textFieldStyle(.roundedBorder)
            if catalog.isLoading {
                ProgressView().controlSize(.small)
            }
            Button("刷新") { Task { await catalog.load() } }
                .help("重新拉取 F-Droid 索引")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    @ViewBuilder
    private var content: some View {
        if catalog.isLoading && catalog.apps.isEmpty {
            VStack(spacing: 10) {
                ProgressView()
                Text("正在加载 F-Droid 应用列表…").font(.caption).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let err = catalog.errorMessage, catalog.apps.isEmpty {
            VStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle").font(.largeTitle)
                Text(err).font(.caption).foregroundStyle(.secondary)
                Button("重试") { Task { await catalog.load() } }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                LazyVGrid(columns: columns, spacing: 12) {
                    ForEach(catalog.filtered) { app in
                        AppCardView(app: app, vm: vm, catalog: catalog)
                    }
                }
                .padding(12)
            }
        }
    }

    private var customUrlBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "link")
            TextField("自定义 APK 直链（https://…apk）", text: $customURL)
                .textFieldStyle(.roundedBorder)
            Button("安装") { installCustom() }
                .disabled(customURL.trimmingCharacters(in: .whitespaces).isEmpty)
        }
        .padding(10)
    }

    private func installCustom() {
        let text = customURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: text), url.pathExtension.lowercased() == "apk" else {
            catalog.errorMessage = "请输入合法的 .apk 直链"
            return
        }
        customURL = ""
        Task {
            do {
                let (tmp, _) = try await URLSession.shared.download(from: url)
                let dest = makeUniqueDownloadURL(url.lastPathComponent.isEmpty ? "custom.apk" : url.lastPathComponent)
                try FileManager.default.moveItem(at: tmp, to: dest)
                vm.installApk([dest])
            } catch {
                catalog.errorMessage = "下载失败：\(error.localizedDescription)"
            }
        }
    }
}

/// 单个应用卡片：图标 + 名称/简介 + 版本 + 安装按钮
private struct AppCardView: View {
    let app: FdroidApp
    @ObservedObject var vm: VMProcessManager
    @ObservedObject var catalog: FdroidCatalog

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 10) {
                icon
                VStack(alignment: .leading, spacing: 2) {
                    Text(app.name).font(.headline).lineLimit(1)
                    Text(app.summary).font(.caption)
                        .foregroundStyle(.secondary).lineLimit(2)
                }
            }
            HStack {
                Text("v\(app.versionName) · \(app.sizeDescription)")
                    .font(.caption2).foregroundStyle(.tertiary)
                Spacer()
                installButton
            }
        }
        .padding(10)
        .background(.background)
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(.separator, lineWidth: 0.5))
    }

    private var icon: some View {
        Group {
            if let url = app.iconURL {
                AsyncImage(url: url) { image in
                    image.resizable().aspectRatio(contentMode: .fit)
                } placeholder: {
                    Image(systemName: "app").foregroundStyle(.secondary)
                }
            } else {
                Image(systemName: "app").foregroundStyle(.secondary)
            }
        }
        .frame(width: 44, height: 44)
    }

    private var installButton: some View {
        Button {
            Task { await downloadAndInstall() }
        } label: {
            if catalog.installingPackage == app.id {
                ProgressView().controlSize(.small)
            } else {
                Label("安装", systemImage: "arrow.down.circle")
            }
        }
        .disabled(vm.status != .running)
        .help(vm.status == .running ? "下载并安装到运行中的模拟器" : "请先启动模拟器")
    }

    private func downloadAndInstall() async {
        guard let apkURL = app.apkURL else { return }
        catalog.installingPackage = app.id
        defer { catalog.installingPackage = nil }
        do {
            let (tmp, _) = try await URLSession.shared.download(from: apkURL)
            let dest = uniqueDest(app.apkName)
            try FileManager.default.moveItem(at: tmp, to: dest)
            vm.installApk([dest])
        } catch {
            catalog.errorMessage = "下载 \(app.name) 失败：\(error.localizedDescription)"
        }
    }

    private func uniqueDest(_ name: String) -> URL {
        makeUniqueDownloadURL(name)
    }
}
