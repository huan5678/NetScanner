import ScannerCore
import SwiftUI

struct SiteSwitcher: View {
    let catalog: SiteCatalog
    let routes: RoutesModel
    let model: AppModel
    @Binding var presented: Bool
    @State private var draft = Site(name: "")
    @State private var editing = false
    @State private var target: Site?
    @State private var problem: String?

    private var candidates: [Site] { catalog.candidates(network: routes.network, profiles: routes.profiles) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let target {
                Text("切換到「\(target.name)」？").font(.headline)
                Text("切換會停止所有視窗的掃描和監測，捨棄未儲存的設備編輯。系統路由不會改變。")
                    .fixedSize(horizontal: false, vertical: true)
                if let profile = target.profile { LabeledContent("路由設定檔", value: profile) }
                HStack {
                    Spacer()
                    Button("取消") { self.target = nil }.keyboardShortcut(.cancelAction)
                    Button("確認切換") {
                        presented = false
                        catalog.activate(target.id)
                    }.buttonStyle(AccentButtonStyle())
                }
            } else if editing {
                editor($draft)
            } else {
                list
            }
        }
        .padding(16).frame(width: 350)
        .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(.separator))
        .shadow(color: .black.opacity(0.22), radius: 14, y: 5)
        .onExitCommand { presented = false }
    }

    private var list: some View {
        Group {
            HStack {
                Text("案場工作區").font(.headline)
                Spacer()
                Button("新增案場") { draft = Site(name: ""); editing = true }
            }
            if let network = routes.network {
                Text(verbatim: "\(network.service ?? network.device) · \(network.gateway ?? "—")")
                    .font(Theme.mono(12)).foregroundStyle(.secondary)
            }
            if !candidates.isEmpty {
                Text("符合目前網路的案場：\(candidates.count)").font(.callout).foregroundStyle(Theme.accent)
            }
            Divider()
            ScrollView {
                VStack(spacing: 3) {
                    ForEach(catalog.sites) { site in
                        let current = site.id == catalog.currentID
                        HStack(spacing: 8) {
                            Button {
                                if current { presented = false } else { target = site }
                            } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(verbatim: site.name).fontWeight(.semibold)
                                        Text(verbatim: current ? model.range : UserDefaults.standard.string(forKey: site.key("scanRange")) ?? site.profile ?? "—")
                                            .font(Theme.mono(11)).foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    if current { Text("目前").font(.caption) }
                                    if candidates.contains(where: { $0.id == site.id }) {
                                        Text("符合").font(.caption).foregroundStyle(Theme.accent)
                                    }
                                }.lineLimit(1).contentShape(Rectangle())
                            }
                            Button { draft = site; editing = true } label: {
                                Label("編輯案場", systemImage: "pencil").labelStyle(.iconOnly)
                            }.help("編輯案場")
                        }
                        .buttonStyle(.plain).padding(9)
                        .background(current ? Color.secondary.opacity(0.16) : .clear, in: RoundedRectangle(cornerRadius: 6))
                    }
                }
            }.frame(height: min(320, CGFloat(catalog.sites.count) * 58))
        }
    }

    private func editor(_ item: Binding<Site>) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(catalog.sites.contains { $0.id == item.wrappedValue.id } ? LocalizedStringKey("編輯案場") : "新增案場").font(.headline)
            TextField("案場名稱", text: item.name).textFieldStyle(InputFieldStyle())
            Picker("路由設定檔", selection: item.profile) {
                Text("未關聯").tag(String?.none)
                ForEach(routes.profiles) { p in Text(verbatim: p.name).tag(Optional(p.name)) }
            }
            Text("只記住關聯，套用路由需另行確認。").font(.callout).foregroundStyle(.secondary)
            if let problem { Text(problem).foregroundStyle(Theme.accent) }
            HStack {
                Spacer()
                Button("取消") { editing = false; problem = nil }.keyboardShortcut(.cancelAction)
                Button("儲存") {
                    do {
                        try catalog.save(item.wrappedValue)
                        editing = false
                        problem = nil
                    } catch { problem = error.localizedDescription }
                }.buttonStyle(AccentButtonStyle())
            }
        }
    }
}
