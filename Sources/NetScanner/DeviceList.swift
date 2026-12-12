import AppKit
import ScannerCore
import SwiftUI

/// 編輯區要跨所有欄並能單獨捲動到可見處，因此將表頭和資料列對齊，編輯區獨立為不可選取的列。
struct DeviceList: View {
    let model: AppModel
    let hosts: [ScanHost]
    let open: (ScanHost) -> Void
    @State private var selection: Row?

    private struct ScrollTarget: Equatable {
        let id: UInt32?
        let height: CGFloat
    }

    private enum Row: Hashable {
        case host(UInt32), editor(UInt32)
    }

    private func host(in rows: Set<Row>) -> ScanHost? {
        guard case .host(let id) = rows.first else { return nil }
        return model.hosts[id]
    }

    private var rows: [Row] {
        var result = hosts.map { Row.host($0.id) }
        if let draft = model.deviceDraft, let index = hosts.firstIndex(where: draft.matches) {
            result.insert(.editor(draft.host.id), at: index + 1)
        }
        return result
    }

    var body: some View {
        // macOS 的 plain List 保留兩側各 8 pt，常駐捲軸也會占用內容寬度。
        let gutter = NSScroller.preferredScrollerStyle == .legacy
            ? NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy) : 0
        columns(nil)
            .padding(.horizontal, 8).padding(.trailing, gutter)
            .font(.caption.bold()).foregroundStyle(.secondary)
            .frame(height: 28).background(.quaternary.opacity(0.4))
        Divider()
        GeometryReader { geometry in
            ScrollViewReader { proxy in
                let target = ScrollTarget(id: model.deviceDraft?.host.id, height: geometry.size.height)
                list
                    .task(id: target) {
                        guard let id = target.id, let draft = model.deviceDraft, hosts.contains(where: draft.matches) else { return }
                        selection = .host(id)
                        // 先讓 List 裝入新列並完成自動列高，再確認整個編輯區都在視窗內。
                        await Task.yield()
                        if !Task.isCancelled { proxy.scrollTo(Row.editor(id)) }
                    }
            }
        }
    }

    private var list: some View {
        List(rows, id: \.self, selection: $selection) { row in
            switch row {
            case .host(let id):
                if let h = model.hosts[id] {
                    columns(h)
                        .frame(minHeight: 38)
                        .listRowInsets(EdgeInsets())
                        .tag(row)
                }
            case .editor(let id):
                if let draft = model.deviceDraft, draft.host.id == id {
                    DeviceEditor(model: model, draft: draft)
                        .listRowInsets(EdgeInsets())
                        .selectionDisabled()
                }
            }
        }
        .listStyle(.plain)
        .contextMenu(forSelectionType: Row.self) { ids in
            if let h = host(in: ids) {
                Button("開啟主機頁") { open(h) }
                Button("編輯設備資料") { model.editDevice(h) }
                Button(model.favoriteKey(for: h) == nil ? LocalizedStringKey("加入我的最愛") : "從我的最愛移除") {
                    model.toggleFavorite(h)
                }
            }
        } primaryAction: { ids in
            if let h = host(in: ids) { open(h) }
        }
    }

    private func columns(_ host: ScanHost?) -> some View {
        HStack(spacing: 8) {
            if let h = host {
                let details = model.devices[h]
                let starred = model.favoriteKey(for: h) != nil
                let expanded = model.deviceDraft?.matches(h) == true
                Button { model.toggleFavorite(h) } label: {
                    Image(systemName: starred ? "star.fill" : "star")
                        .foregroundStyle(starred ? Color.primary : Color.secondary)
                        .contentTransition(.symbolEffect(.replace))
                        .frame(width: 22, height: 26)
                }
                .help(starred ? LocalizedStringKey("從我的最愛移除") : "加入我的最愛")
                .accessibilityLabel(starred ? LocalizedStringKey("從我的最愛移除") : "加入我的最愛")
                HStack(spacing: 3) {
                    Text(verbatim: ".\(h.ipValue & 255)").font(Theme.mono(17, .bold))
                    if model.newKeys.contains(h.favoriteKey) {
                        Text("新").font(.caption.bold()).foregroundStyle(Theme.accent)
                            .help("第一次在這個網路上看到這台裝置")
                    }
                }
                .frame(width: 62, alignment: .leading)
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: details.name(for: h) ?? "—").fontWeight(.medium).textSelection(.enabled)
                    if !details.location.isEmpty {
                        Text(verbatim: details.location).font(.caption).foregroundStyle(.secondary)
                    }
                }
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                .help([h.name, details.location, details.assetID].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
                let services = h.ports.map { $0.service.isEmpty ? "\($0.port)" : "\($0.port) \($0.service)" }.joined(separator: " · ")
                Text(verbatim: services).font(Theme.mono(12)).foregroundStyle(.secondary)
                    .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading).help(services)
                Text(verbatim: h.vendor ?? "").foregroundStyle(.secondary)
                    .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading).help(h.vendor ?? "")
                Text(verbatim: h.ip).font(Theme.mono(11)).foregroundStyle(.secondary)
                    .frame(width: 103, alignment: .leading).textSelection(.enabled)
                Text(verbatim: h.mac ?? "").font(Theme.mono(11)).foregroundStyle(.secondary)
                    .frame(width: 118, alignment: .leading).textSelection(.enabled)
                Button {
                    if expanded { model.deviceDraft = nil } else { model.editDevice(h) }
                } label: {
                    Image(systemName: expanded ? "chevron.down" : "pencil").frame(width: 22, height: 26)
                }
                .help(expanded ? LocalizedStringKey("取消") : "編輯設備資料")
                .accessibilityLabel(expanded ? LocalizedStringKey("取消") : "編輯設備資料")
            } else {
                Color.clear.frame(width: 22, height: 1)
                Text("位址").frame(width: 62, alignment: .leading)
                Text("名稱 / 位置").frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                Text("開放 port").frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                Text("製造商").frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                Text(verbatim: "IP").frame(width: 103, alignment: .leading)
                Text("MAC 位址").frame(width: 118, alignment: .leading)
                Color.clear.frame(width: 22, height: 1)
            }
        }
        .lineLimit(1)
        .buttonStyle(.plain)
        .padding(.horizontal, 12)
        .contentShape(Rectangle())
    }
}
