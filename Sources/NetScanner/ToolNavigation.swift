import SwiftUI

struct WorkspaceTool: Identifiable {
    let item: SidebarItem
    let title: String
    let symbol: String
    let id: String
    init(_ item: SidebarItem, _ title: String, _ symbol: String) {
        self.item = item
        self.title = title
        self.symbol = symbol
        id = String(describing: item)
    }
}

struct ToolSection: Identifiable {
    let id: String
    let title: String
    let tools: [WorkspaceTool]
    static let sections = [
        ToolSection(id: "home", title: String(localized: "總覽"), tools: [
            .init(.all, String(localized: "所有主機"), "network"),
            .init(.favorites, String(localized: "我的最愛"), "star"),
            .init(.snapshots, String(localized: "掃描快照"), "rectangle.on.rectangle"),
            .init(.alertCenter, String(localized: "告警中心"), "bell.badge")
        ]),
        ToolSection(id: "inventory", title: String(localized: "設備與資產"), tools: [
            .init(.overview, String(localized: "設備總覽"), "rectangle.split.2x1"),
            .init(.assets, String(localized: "資產身分"), "person.text.rectangle"),
            .init(.dual, String(localized: "雙協定設備"), "network"),
            .init(.ipam, String(localized: "位址規劃"), "square.grid.3x3"),
            .init(.topology, String(localized: "網路拓樸"), "point.3.connected.trianglepath.dotted"),
            .init(.groups, String(localized: "智慧群組"), "calendar.badge.clock"),
            .init(.labels, String(localized: "資產標籤"), "qrcode"),
            .init(.racks, String(localized: "機櫃與配線"), "server.rack")
        ]),
        ToolSection(id: "monitoring", title: String(localized: "監測與診斷"), tools: [
            .init(.quality, String(localized: "連線品質"), "waveform.path.ecg"),
            .init(.diagnostics, String(localized: "網路診斷"), "stethoscope"),
            .init(.clockHealth, String(localized: "時間偏差"), "clock.badge.checkmark"),
            .init(.certificates, String(localized: "TLS 憑證"), "checkmark.seal"),
            .init(.services, String(localized: "服務健康"), "waveform.path"),
            .init(.wifi, String(localized: "Wi-Fi 品質"), "wifi"),
            .init(.incidents, String(localized: "故障回溯"), "timeline.selection")
        ]),
        ToolSection(id: "industrial", title: String(localized: "工控工具"), tools: [
            .init(.simulator, String(localized: "解碼模擬器"), "function")
        ]),
        ToolSection(id: "projects", title: String(localized: "工程管理"), tools: [
            .init(.inspections, String(localized: "巡檢專案"), "checklist"),
            .init(.report, String(localized: "工程驗收"), "doc.text.magnifyingglass"),
            .init(.replay, String(localized: "離線重播"), "archivebox"),
            .init(.routines, String(localized: "定期巡檢"), "calendar.badge.clock"),
            .init(.delivery, String(localized: "工程報告"), "doc.richtext")
        ]),
        ToolSection(id: "local", title: String(localized: "本機工具"), tools: [
            .init(.local, String(localized: "本機連線"), "laptopcomputer"),
            .init(.routes, String(localized: "本機路由"), "arrow.triangle.branch")
        ])
    ]
    static let tools = sections.flatMap(\.tools)
}

/// Move pinned tools out of their original sections. Two rows with the same tag break List selection.
struct ToolNavigation: View {
    let selection: SidebarItem?
    let hosts: Int
    let problems: Int
    @AppStorage("workspace.pinned") private var pins = ""
    @AppStorage("workspace.collapsed") private var collapsed = ""

    private func contains(_ values: String, _ id: String) -> Bool { values.split(separator: ",").contains(Substring(id)) }
    private func toggle(_ values: String, _ id: String) -> String {
        var ids = Set(values.split(separator: ",").map(String.init))
        if !ids.insert(id).inserted { ids.remove(id) }
        return ids.sorted().joined(separator: ",")
    }

    var body: some View {
        let pinned = ToolSection.tools.filter { contains(pins, $0.id) }
        if !pinned.isEmpty {
            Section("已釘選") { ForEach(pinned) { row($0, pinned: true) } }
        }
        ForEach(ToolSection.sections) { section in
            let tools = section.tools.filter { !contains(pins, $0.id) }
            if !tools.isEmpty {
                Section(isExpanded: Binding(get: { !contains(collapsed, section.id) }, set: { expanded in
                    if expanded == contains(collapsed, section.id) { collapsed = toggle(collapsed, section.id) }
                })) {
                    ForEach(tools) { row($0, pinned: false) }
                } header: { Text(section.title) }
                .onChange(of: selection) { _, new in
                    if tools.contains(where: { $0.item == new }), contains(collapsed, section.id) {
                        collapsed = toggle(collapsed, section.id)
                    }
                }
            }
        }
    }

    private func row(_ tool: WorkspaceTool, pinned: Bool) -> some View {
        Label(tool.title, systemImage: tool.symbol)
            .badge(tool.item == .all ? hosts : tool.item == .quality ? problems : 0)
            .tag(tool.item)
            .contextMenu {
                Button(pinned ? LocalizedStringKey("取消釘選") : "釘選至側欄頂端") { pins = toggle(pins,tool.id) }
            }
    }
}
