import AppKit
import ScannerCore
import SwiftUI

/// 草稿留在視窗，不依附會被列表回收的列。只有儲存才改動本機資料。
@MainActor @Observable final class DeviceDraft {
    let host: ScanHost
    var details: DeviceDetails
    var tagText = ""

    init(host: ScanHost, details: DeviceDetails) {
        self.host = host
        self.details = details
    }

    func matches(_ current: ScanHost) -> Bool {
        host.id == current.id && host.favoriteKey == current.favoriteKey
    }

    func commitTags() {
        details.addTags(tagText)
        tagText = ""
    }
}

struct DeviceEditor: View {
    let model: AppModel
    @Bindable var draft: DeviceDraft
    var compact = false
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 9) {
                Text(verbatim: "note").font(Theme.mono(12, .bold))
                    .foregroundStyle(Theme.onAccent)
                    .padding(.horizontal, 7).padding(.vertical, 2).background(Theme.accent)
                Text("設備資料").font(.headline)
                Spacer()
                Text(verbatim: [draft.host.ip, draft.host.name].compactMap { $0 }.joined(separator: " · "))
                    .font(Theme.mono(12)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    .textSelection(.enabled)
            }
            HStack {
                field("設備類型") {
                    TextField("設備類型", text: Binding(get: { draft.details.category ?? "" }, set: { draft.details.category = $0 }))
                }
                Toggle("重要設備", isOn: Binding(get: { draft.details.important == true }, set: { draft.details.important = $0 }))
            }
            if compact {
                HStack(spacing: 12) { alias; location }
                HStack(spacing: 12) { asset; url }
                tags
                notes
            } else {
                HStack(alignment: .top, spacing: 12) { alias; location; asset; url }
                HStack(alignment: .top, spacing: 12) { tags; notes }
            }
            HStack {
                if draft.details.hasInvalidURL {
                    Text("請輸入不含帳密的 HTTP 或 HTTPS 網址。").foregroundStyle(Theme.accent)
                } else if let error {
                    Text(error).foregroundStyle(Theme.accent)
                } else if draft.host.mac == nil {
                    Text("沒有 MAC，資料僅依 IP 保存。").foregroundStyle(.secondary)
                }
                Spacer()
                Button("取消") { model.deviceDraft = nil }
                    .buttonStyle(.bordered)
                    .keyboardShortcut(.cancelAction)
                Button("儲存", action: save)
                    .buttonStyle(AccentButtonStyle())
                    .disabled(draft.details.hasInvalidURL)
            }
            .font(.callout)
        }
        .textFieldStyle(InputFieldStyle())
        .padding(.horizontal, 16).padding(.vertical, 12)
        .background(.quaternary.opacity(0.5))
    }

    private func field<Content: View>(_ label: LocalizedStringKey, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
            content().labelsHidden()
        }
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
    }

    private var alias: some View {
        field("設備別名") {
            TextField("設備別名", text: $draft.details.alias, prompt: Text(verbatim: draft.host.name ?? draft.host.ip))
        }
    }

    private var location: some View {
        field("位置") { TextField("位置", text: $draft.details.location) }
    }

    private var asset: some View {
        field("資產編號") { TextField("資產編號", text: $draft.details.assetID).font(Theme.mono(12)) }
    }

    private var url: some View {
        field("管理網址") {
            HStack(spacing: 6) {
                TextField("管理網址", text: $draft.details.managementURL, prompt: Text(verbatim: "https://"))
                    .font(Theme.mono(12))
                Button {
                    guard model.policy.online, let url = draft.details.webURL else { return }
                    error = NSWorkspace.shared.open(url) ? nil : String(localized: "無法開啟管理網址。")
                } label: {
                    Label("開啟管理網址", systemImage: "arrow.up.right.square").labelStyle(.iconOnly)
                }
                .buttonStyle(.bordered)
                .disabled(!model.policy.online || draft.details.webURL == nil)
                .help("開啟管理網址")
            }
        }
    }

    private var tags: some View {
        field("標籤") {
            HStack(spacing: 6) {
                if !draft.details.tags.isEmpty {
                    ScrollView(.horizontal) {
                        HStack(spacing: 4) {
                            ForEach(draft.details.tags, id: \.self) { tag in
                                HStack(spacing: 4) {
                                    Text(verbatim: tag).lineLimit(1)
                                    Button { draft.details.tags.removeAll { $0 == tag } } label: {
                                        Image(systemName: "xmark").font(.system(size: 9))
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityLabel("移除標籤「\(tag)」")
                                }
                                .font(.callout)
                                .padding(.horizontal, 6).padding(.vertical, 3)
                                .background(.quaternary, in: RoundedRectangle(cornerRadius: 4))
                            }
                        }
                    }
                    .frame(height: 24)
                }
                TextField("新增標籤", text: $draft.tagText, prompt: Text("＋ 新增"))
                    .textFieldStyle(.plain)
                    .frame(minWidth: 75)
                    .onSubmit { draft.commitTags() }
                    .help("按 Return 或用逗號分隔標籤")
            }
            .padding(.horizontal, 6).frame(height: 30)
            .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 5))
            .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(.secondary.opacity(0.55)).allowsHitTesting(false))
        }
    }

    private var notes: some View {
        field("備註") {
            TextField("備註", text: $draft.details.notes, axis: .vertical)
                .lineLimit(compact ? 3...6 : 2...4)
        }
    }

    private func save() {
        draft.commitTags()
        do {
            try model.devices.save(draft.details, for: draft.host)
            model.deviceDraft = nil
        } catch {
            self.error = error.localizedDescription
        }
    }
}
