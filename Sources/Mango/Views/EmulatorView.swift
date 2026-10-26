import SwiftUI
import MangoCore

/// 模拟器画布 + 底部轻控制条（M2 接通 QEMU 后替换画布占位）
struct EmulatorView: View {
    @AppStorage("device.cpuCores") private var cpuCores = 4
    @AppStorage("device.memoryGB") private var memoryGB = 4
    @AppStorage("device.graphicsBackend") private var graphicsBackend = DeviceConfig.GraphicsBackend.virgl

    @State private var isLandscape = true
    @State private var isMappingEditing = false
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        VStack(spacing: 0) {
            canvas
            Divider()
            controlBar
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
        }
    }

    private var canvas: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.black.opacity(0.85))
            VStack(spacing: 10) {
                Image(systemName: "power")
                    .font(.system(size: 36))
                    .foregroundStyle(.secondary)
                Text("虚拟机尚未启动")
                    .font(.headline)
                    .foregroundStyle(.secondary)
                Text("M2 接通 QEMU + Android-x86 后，此处为模拟器画面")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var controlBar: some View {
        HStack(spacing: 14) {
            // M4 接通真实旋转
            Button {
                isLandscape.toggle()
            } label: {
                Label(isLandscape ? "切换竖屏" : "切换横屏",
                      systemImage: "arrow.triangle.2.circlepath")
            }

            // M3 接通键位映射编辑器
            mappingButton

            Spacer()

            Text("\(cpuCores) 核 · \(memoryGB) GB · \(backendLabel)")
                .font(.caption)
                .foregroundStyle(.secondary)

            Button {
                openSettings()
            } label: {
                Image(systemName: "gearshape")
            }
        }
    }

    @ViewBuilder
    private var mappingButton: some View {
        if isMappingEditing {
            Button {
                isMappingEditing.toggle()
            } label: {
                Label("键位映射", systemImage: "keyboard")
            }
            .buttonStyle(.borderedProminent)
        } else {
            Button {
                isMappingEditing.toggle()
            } label: {
                Label("键位映射", systemImage: "keyboard")
            }
            .buttonStyle(.bordered)
        }
    }

    private var backendLabel: String {
        switch graphicsBackend {
        case .virgl: return "virgl"
        case .swiftShader: return "软件渲染"
        }
    }
}
