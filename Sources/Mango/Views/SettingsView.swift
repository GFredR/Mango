import SwiftUI
import MangoCore

struct SettingsView: View {
    @AppStorage("device.cpuCores") private var cpuCores = 4
    @AppStorage("device.memoryGB") private var memoryGB = 4
    @AppStorage("device.graphicsBackend") private var graphicsBackend = DeviceConfig.GraphicsBackend.virgl
    @AppStorage("updater.autoCheck") private var autoCheckUpdates = true

    var body: some View {
        Form {
            Section("性能档位") {
                Stepper("CPU 核数：\(cpuCores)",
                        value: $cpuCores,
                        in: 1...max(1, ProcessInfo.processInfo.activeProcessorCount))
                Stepper("内存：\(memoryGB) GB",
                        value: $memoryGB,
                        in: 2...8,
                        step: 2)
                Picker("图形后端", selection: $graphicsBackend) {
                    Text("virgl 硬件加速（优先）").tag(DeviceConfig.GraphicsBackend.virgl)
                    Text("软件渲染（兜底）").tag(DeviceConfig.GraphicsBackend.swiftShader)
                }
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
