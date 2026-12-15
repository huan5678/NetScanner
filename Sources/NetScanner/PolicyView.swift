import ScannerCore
import SwiftUI

struct PolicyButton: View {
    let policy: SitePolicy
    @State private var showing = false
    @State private var next: SiteMode?

    var body: some View {
        Button { showing.toggle() } label: {
            PolicyLabel(policy: policy)
        }
        .help("案場操作政策")
        .popover(isPresented: $showing) {
            VStack(alignment: .leading, spacing: 12) {
                Text("案場操作政策").font(.headline)
                Text(verbatim: SiteCatalog.shared.current.name).foregroundStyle(.secondary)
                ForEach(SiteMode.allCases, id: \.self) { mode in
                    Button { next = mode } label: {
                        HStack {
                            Image(systemName: policy.mode == mode ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(policy.mode == mode ? Theme.accent : Color.secondary)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(mode.title).bold()
                                Text(mode.detail).font(.callout).foregroundStyle(.secondary)
                            }
                            Spacer()
                        }.contentShape(Rectangle())
                    }.buttonStyle(.plain).disabled(policy.mode == mode)
                }
                Divider()
                HStack {
                    PolicyLogButton(policy: policy)
                    Spacer()
                    TemporaryAccess(policy: policy)
                }
            }
            .padding(18).frame(width: 380)
            .alert("變更案場操作政策？", isPresented: Binding(get: { next != nil }, set: { if !$0 { next = nil } }), presenting: next) { mode in
                Button("取消", role: .cancel) {}.keyboardShortcut(.defaultAction)
                Button("確認切換") { policy.set(mode); showing = false }
            } message: { mode in
                Text(verbatim: "\(SiteCatalog.shared.current.name) · \(mode.title)\n\(mode.detail)\n" + String(localized: "切換會撤銷臨時授權並取消待確認的寫入。"))
            }
        }
    }
}

struct PolicyLabel: View {
    let policy: SitePolicy

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: policy.temporary ? "lock.open.fill" : policy.online ? "checkmark.shield" : "network.slash")
            if policy.temporary {
                Text("暫時可寫入")
                Text(verbatim: String(format: "%02d:%02d", policy.seconds / 60, policy.seconds % 60)).monospacedDigit()
            } else {
                Text(policy.mode.title)
            }
        }
        .foregroundStyle(policy.mode == .normal ? Color.primary : Theme.accent)
        .lineLimit(1).fixedSize()
    }
}

struct TemporaryAccess: View {
    let policy: SitePolicy
    @State private var asking = false

    var body: some View {
        if policy.temporary {
            Button("立即恢復唯讀") { policy.revoke() }
        } else if policy.mode == .readOnly {
            Button("暫時允許寫入…") { asking = true }
                .alert("暫時允許寫入？", isPresented: $asking) {
                    Button("取消", role: .cancel) {}.keyboardShortcut(.defaultAction)
                    Button("允許 5 分鐘", role: .destructive) { policy.grant() }
                } message: {
                    Text(verbatim: SiteCatalog.shared.current.name + "\n" + String(localized: "全案場可寫入及喚醒 5 分鐘。每次寫入仍須確認。到期、切換案場或結束 App 即恢復唯讀。"))
                }
        }
    }
}

struct PolicyLogButton: View {
    let policy: SitePolicy
    @State private var showing = false

    var body: some View {
        Button("操作紀錄") { showing = true }
            .popover(isPresented: $showing) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("本機操作紀錄").font(.headline)
                    Text(SiteCatalog.shared.current.name).foregroundStyle(.secondary)
                    if policy.entries.isEmpty { Text("尚無操作紀錄") }
                    else {
                        ScrollView {
                            ForEach(policy.entries.indices, id: \.self) { index in
                                let entry = policy.entries[index]
                                HStack {
                                    Text(entry.time, format: .dateTime.month().day().hour().minute().second()).monospacedDigit()
                                    Text(title(entry.action))
                                    Spacer()
                                    Text(result(entry.result)).foregroundStyle(entry.result == .success ? Color.secondary : Theme.accent)
                                }
                                Divider()
                            }
                        }.frame(height: 240)
                    }
                }.padding(16).frame(width: 400)
            }
    }

    private func title(_ action: SitePolicy.Action) -> String {
        switch action {
        case .normal: SiteMode.normal.title
        case .readOnly: SiteMode.readOnly.title
        case .offline: SiteMode.offline.title
        case .grant: String(localized: "臨時授權")
        case .revoke: String(localized: "撤銷授權")
        case .expire: String(localized: "授權到期")
        case .single: String(localized: "單筆寫入")
        case .multiple: String(localized: "多筆寫入")
        case .wake: String(localized: "喚醒")
        }
    }

    private func result(_ result: SitePolicy.Result) -> String {
        switch result {
        case .success: String(localized: "成功")
        case .failure: String(localized: "失敗")
        case .denied: String(localized: "已阻擋")
        }
    }
}
