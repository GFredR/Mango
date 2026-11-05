import SwiftUI

@main
struct MangoApp: App {
    /// `--smoke` 无头自检模式（完全自动化）：
    /// 已有 Mango VM → 附着体检；没有 → 无头冷启动 → 体检 → 自动关机 → exit(0/1/2)。
    /// 用法：`swift run Mango --smoke`，或直接跑二进制加 `--smoke` 参数。详见 docs §13.3。
    private static let smokeMode = CommandLine.arguments.contains("--smoke")

    init() {
        if Self.smokeMode {
            Task.detached(priority: .userInitiated) {
                let code = await SmokeRunner.run()
                exit(code)
            }
        }
    }

    var body: some Scene {
        WindowGroup("Mango") {
            if Self.smokeMode {
                // 无头模式：不出主界面（体检完成即退出进程）
                EmptyView()
            } else {
                MainWindowView()
                    .frame(minWidth: 980, minHeight: 640)
            }
        }
        Settings {
            if Self.smokeMode {
                EmptyView()
            } else {
                SettingsView()
            }
        }
    }
}
