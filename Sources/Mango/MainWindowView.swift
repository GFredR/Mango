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
    /// VM 管理器挂在窗口级：切侧边栏标签时 EmulatorView 销毁重建，
    /// 但 QEMU 进程的所有权与运行状态绝不能跟着视图生命周期走
    /// （否则切标签回来显示"未启动"，进程却成了无人认领的孤儿）。
    @StateObject private var vm = VMProcessManager()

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
            EmulatorView(vm: vm)
        case .appLibrary:
            AppLibraryView(vm: vm)
        case .browser:
            MiniBrowserScreen(vm: vm)
        case .gba:
            ContentUnavailableView {
                Label(SidebarSection.gba.title, systemImage: SidebarSection.gba.icon)
            } description: {
                Text("M7 阶段并入 mGBA 开源核心，独立于 Android 虚拟机运行。")
            }
        }
    }
}
