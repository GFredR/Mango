import SwiftUI

/// 侧边栏分区
enum SidebarSection: String, CaseIterable, Identifiable, Hashable {
    case emulator
    case appLibrary
    case browser
    case gba

    var id: String { rawValue }

    var title: String {
        switch self {
        case .emulator: return "模拟器"
        case .appLibrary: return "应用库"
        case .browser: return "浏览器"
        case .gba: return "GBA（M7）"
        }
    }

    var icon: String {
        switch self {
        case .emulator: return "smartphone"
        case .appLibrary: return "square.grid.2x2"
        case .browser: return "globe"
        case .gba: return "gamecontroller"
        }
    }
}

/// 三区主布局：左侧栏 / 中画布 / 底部轻控制条
struct MainWindowView: View {
    @State private var selection: SidebarSection = .emulator

    var body: some View {
        NavigationSplitView {
            List(selection: $selection) {
                ForEach(SidebarSection.allCases) { section in
                    Label(section.title, systemImage: section.icon)
                        .tag(section)
                }
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 170, ideal: 200)
        } detail: {
            detailView
        }
    }

    @ViewBuilder
    private var detailView: some View {
        switch selection {
        case .emulator:
            EmulatorView()
        case .appLibrary:
            AppLibraryView()
        case .browser:
            MiniBrowserScreen()
        case .gba:
            ContentUnavailableView {
                Label(SidebarSection.gba.title, systemImage: SidebarSection.gba.icon)
            } description: {
                Text("M7 阶段并入 mGBA 开源核心，独立于 Android 虚拟机运行。")
            }
        }
    }
}
