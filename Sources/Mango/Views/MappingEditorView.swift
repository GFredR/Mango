import AppKit
import SwiftUI

/// M3 键位映射编辑器：档案管理 + 绑定列表 + 按键录制 + 取点。
/// 取点流程：点「取点」→ 关闭 sheet → 主画布进取点模式 → 点画布回填坐标。
struct MappingEditorView: View {
    @ObservedObject var store: MappingStore
    /// 正在编辑的档案（sheet 生命周期内的草稿，改动即时 upsert）
    @State private var draft: MappingProfile?
    /// 录制中的绑定下标（nil = 未录制）
    @State private var recordingIndex: Int?
    @State private var eventMonitor: Any?

    /// 回调：请求进入取点模式（EmulatorView 关 sheet、点画布回填）
    var onRequestPick: ((Int) -> Void)?

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if store.profiles.isEmpty {
                emptyState
            } else {
                bindingList
                Divider()
                footer
            }
        }
        .frame(width: 460, height: 380)
        .onAppear {
            if draft == nil {
                draft = store.profiles.first
            }
        }
        .onDisappear { stopRecording() }
    }

    private var header: some View {
        HStack {
            Text("键位映射")
                .font(.headline)
            Spacer()
            if let draft {
                Toggle("启用", isOn: SwiftUI.Binding(
                    get: { store.activeProfileID == draft.id },
                    set: { store.activeProfileID = $0 ? draft.id : nil }))
                    .toggleStyle(.switch)
                    .controlSize(.small)
            }
            Button {
                let profile = MappingProfile(name: "档案 \(store.profiles.count + 1)")
                store.upsertProfile(profile)
                draft = profile
            } label: {
                Image(systemName: "plus")
            }
            .help("新建档案")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Spacer()
            ContentUnavailableView {
                Label("还没有映射档案", systemImage: "keyboard")
            } description: {
                Text("点右上角 + 新建档案，然后为按键绑定屏幕位置。")
            }
            Spacer()
        }
    }

    @ViewBuilder
    private var bindingList: some View {
        if let draft {
            List {
                ForEach(draft.bindings.indices, id: \.self) { idx in
                    bindingRow(idx)
                }
                .onDelete { offsets in
                    var updated = draft
                    updated.bindings.remove(atOffsets: offsets)
                    self.draft = updated
                    store.upsertProfile(updated)
                }
            }
            .listStyle(.inset)
        }
    }

    @ViewBuilder
    private func bindingRow(_ idx: Int) -> some View {
        if let draft, idx < draft.bindings.count {
            let binding = draft.bindings[idx]
            HStack(spacing: 10) {
                Text(keyLabel(binding.source))
                    .font(.system(.body, design: .monospaced))
                    .frame(width: 90, alignment: .leading)

                Text(targetLabel(binding.target))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)

                if recordingIndex == idx {
                    Text("按任意键…")
                        .foregroundStyle(.orange)
                        .font(.callout)
                } else {
                    Button("改键") { startRecording(index: idx) }
                        .controlSize(.small)
                }

                if case .tap = binding.target {
                    Button("取点") { onRequestPick?(idx) }
                        .controlSize(.small)
                }
            }
            .padding(.vertical, 2)
        }
    }

    private var footer: some View {
        HStack {
            Button {
                guard let draft else { return }
                var updated = draft
                updated.bindings.append(Binding(source: .keyCode(0),
                                                target: .tap(x: 0.5, y: 0.5)))
                self.draft = updated
                store.upsertProfile(updated)
                startRecording(index: updated.bindings.count - 1)
            } label: {
                Label("添加绑定", systemImage: "plus.circle")
            }
            Spacer()
            if let draft {
                Button("删除档案", role: .destructive) {
                    store.deleteProfile(id: draft.id)
                    self.draft = store.profiles.first
                }
                .controlSize(.small)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    // MARK: - 按键录制（本地事件监视器）

    private func startRecording(index: Int) {
        stopRecording()
        recordingIndex = index
        let monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard let idx = self.recordingIndex, let draft = self.draft,
                  idx < draft.bindings.count else { return event }
            var updated = draft
            updated.bindings[idx].source = .keyCode(Int(event.keyCode))
            self.draft = updated
            self.store.upsertProfile(updated)
            self.recordingIndex = nil
            // 在 monitor 回调里移除自己不安全，延后一拍
            DispatchQueue.main.async { self.stopRecording() }
            return nil // 吞掉录制按键，不传给画布/guest
        }
        eventMonitor = monitor
    }

    private func stopRecording() {
        if let monitor = eventMonitor {
            NSEvent.removeMonitor(monitor)
        }
        eventMonitor = nil
        if recordingIndex != nil { recordingIndex = nil }
    }

    // MARK: - 标签

    private func keyLabel(_ source: InputSource) -> String {
        if case .keyCode(let code) = source {
            return KeyNames.label(for: code)
        }
        return "未知"
    }

    private func targetLabel(_ target: TouchTarget) -> String {
        if case .tap(let x, let y) = target {
            return "点击 \(Int(x * 100))%, \(Int(y * 100))%"
        }
        return "非点击目标"
    }
}
