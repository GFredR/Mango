import SwiftUI

/// GBA 设置面板（M7 骨架）：缩放 / 滤镜 / 音频 / 默认存档槽。
/// 注：缩放与滤镜在 Metal 渲染接入时才会真正生效，此处先持久化偏好。
struct GBASettingsView: View {
    @SwiftUI.Binding var settings: GBASettings
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("GBA 设置").font(.headline)

            Form {
                Picker("缩放模式", selection: $settings.scalingMode) {
                    ForEach(GBAScalingMode.allCases) { Text($0.label).tag($0) }
                }
                Picker("像素滤镜", selection: $settings.filter) {
                    ForEach(GBAScalingFilter.allCases) { Text($0.label).tag($0) }
                }
                Toggle("音频（接入真核心后生效）", isOn: $settings.audioEnabled)
                Picker("默认存档槽", selection: $settings.defaultSaveSlot) {
                    ForEach(0 ..< GBASaveSlotStore.count, id: \.self) { Text("槽 \($0 + 1)").tag($0) }
                }
            }
            .formStyle(.grouped)

            Text("缩放 / 滤镜将在后续接入 Metal 渲染时生效。")
                .font(.caption)
                .foregroundStyle(.secondary)

            HStack {
                Spacer()
                Button("完成") {
                    settings.save(to: AppPaths.gbaSettingsFile)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding()
        .frame(width: 380, height: 340)
    }
}
