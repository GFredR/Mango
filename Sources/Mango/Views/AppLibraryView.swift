import SwiftUI

/// 应用库：M5 接入 F-Droid 开源仓库
struct AppLibraryView: View {
    var body: some View {
        ContentUnavailableView {
            Label("应用库", systemImage: "square.grid.2x2")
        } description: {
            Text("M5 将接入 F-Droid 开源应用仓库（合法源），支持搜索、下载与一键安装。")
        }
    }
}
