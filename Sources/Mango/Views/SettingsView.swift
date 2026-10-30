import SwiftUI

struct SettingsView: View {
    @AppStorage("device.cpuCores") private var cpuCores = min(8, ProcessInfo.processInfo.activeProcessorCount)
    @AppStorage("device.memoryGB") private var memoryGB = 8
    @AppStorage("device.graphicsBackend") private var graphicsBackend = DeviceConfig.GraphicsBackend.virgl
    @AppStorage("updater.autoCheck") private var autoCheckUpdates = true
    @AppStorage("vm.qemuPath") private var customQemuPath = ""
    @AppStorage("ui.showFps") private var showFps = false

    var body: some View {
        Form {
            Section("性能档位") {
                Stepper("CPU 核数：\(cpuCores)",
                        value: $cpuCores,
                        in: 1...max(1, ProcessInfo.processInfo.activeProcessorCount))
                Stepper("内存：\(memoryGB) GB",
                        value: $memoryGB,
                        in: 2...16,
                        step: 2)
                Picker("图形后端", selection: $graphicsBackend) {
                    Text("virgl 硬件加速（优先）").tag(DeviceConfig.GraphicsBackend.virgl)
                    Text("软件渲染（兜底）").tag(DeviceConfig.GraphicsBackend.swiftShader)
                }
            }
            Section("QEMU") {
                TextField("自定义 qemu-system-x86_64 路径（可选，留空自动探测）",
                          text: $customQemuPath)
                Text("自动探测顺序：Homebrew → UTM.app 自带 QEMU → PATH。Intel Mac 无 brew bottle 时推荐安装 UTM。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section("画面叠加层") {
                Toggle("显示帧率（FPS）", isOn: $showFps)
            }
            Section("更新") {
                Toggle("自动检查新版本（Sparkle + GitHub Releases，M5 接通）",
                       isOn: $autoCheckUpdates)
            }
        }
        .formStyle(.grouped)
        .frame(width: 480, height: 280)
    }
}
