import ScannerCore
import SwiftUI

struct GroupView: View {
    let model: AppModel
    @Bindable var quality: QualityModel
    let search: String
    @State private var selected: UUID?
    @State private var draft = SmartGroup()
    @State private var editing = false
    @State private var scheduling = false
    @State private var members: [ScanHost] = []
    @State private var mode = MaintenanceMode.mute
    @State private var reason = ""
    @State private var start = Date()
    @State private var end = Date().addingTimeInterval(3600)
    @State private var cancel: MaintenanceWindow?
    @State private var showWindows = false

    private var groups: [SmartGroup] { quality.schedule.groups }
    private var group: SmartGroup? { groups.first { $0.id == selected } }
    private var hosts: [ScanHost] {
        var known = model.hosts
        for h in model.favorites.values where known[h.ipValue] == nil { known[h.ipValue] = h }
        for ip in quality.targets where known[ip] == nil { known[ip] = ScanHost(ipValue: ip) }
        for d in model.inspections.current?.devices ?? [] {
            if let ip = IPv4.parse(d.ip), known[ip] == nil {
                var host = ScanHost(ipValue: ip)
                host.name = d.name
                known[ip] = host
            }
        }
        let results = Dictionary(grouping: model.inspections.current?.devices ?? [], by: \.ip)
        let cutoff = quality.now.addingTimeInterval(-86400)
        return known.values.filter { host in
            let details = model.devices[host]
            guard details.matches(search, host: host) else { return false }
            guard let group else { return true }
            let issue = quality.history.spans[host.ipValue]?.contains { $0.end >= cutoff && $0.state != .ok } ?? false
            let statuses = Set((results[host.ip] ?? []).flatMap(\.tasks).map(\.status))
            return group.matches(details, recent: issue, results: statuses)
        }.sorted { $0.ipValue < $1.ipValue }
    }

    var body: some View {
        let list = hosts
        VStack(alignment: .leading, spacing: 14) {
            PageHeading(command: "groups", title: String(localized: "智慧群組")) {
                Button("新增篩選…") { draft = SmartGroup(); editing = true }
                Button("維護預覽…") { begin(list) }.disabled(list.isEmpty).buttonStyle(AccentButtonStyle())
            }
            HStack(spacing: 22) {
                metric(list.count, "符合設備")
                metric(list.filter { quality.schedule.active[$0.ipValue] == .mute }.count, "維護靜音")
                metric(list.filter { quality.schedule.active[$0.ipValue] == .pause }.count, "暫停監測")
                Spacer()
                Button("維護時段") { showWindows.toggle() }
                if quality.denied { Text("通知權限已關閉").foregroundStyle(.secondary) }
            }
            if !quality.error.isEmpty { Text(quality.error).foregroundStyle(Theme.accent) }
            HStack(alignment: .top, spacing: 14) {
                VStack(alignment: .leading) {
                    Button("所有主機") { selected = nil }.buttonStyle(.plain)
                    Divider()
                    ScrollView {
                        ForEach(groups) { g in
                            Button { selected = g.id } label: {
                                Text(g.name).bold().lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(8).background(g.id == selected ? Color.secondary.opacity(0.17) : .clear, in: RoundedRectangle(cornerRadius: 6))
                            }.buttonStyle(.plain)
                        }
                    }
                    if let group { Button("編輯") { draft = group; editing = true } }
                }.frame(width: 148)
                Divider()
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 4) {
                        ForEach(list) { h in
                            let details = model.devices[h]
                            HStack {
                                VStack(alignment: .leading) {
                                    Text(model.displayName(h)).bold().lineLimit(1)
                                    Text(verbatim: h.ip).font(Theme.mono(12)).foregroundStyle(.secondary)
                                    Text([details.location, details.category ?? ""] .filter { !$0.isEmpty }.joined(separator: " · ")).font(.caption)
                                }
                                Spacer()
                                if details.important == true { Image(systemName: "star.fill").foregroundStyle(Theme.accent) }
                                let status = quality.status(h.ipValue)
                                Text(qualityText(status)).foregroundStyle(qualityColor(status))
                                if let mode = quality.schedule.active[h.ipValue] {
                                    Text(mode.title).font(.caption.bold()).foregroundStyle(Theme.accent)
                                }
                                Button { begin([h]) } label: { Image(systemName: "calendar.badge.clock") }.help("維護時段")
                            }.padding(8)
                            Divider()
                        }
                    }
                }.frame(maxWidth: .infinity)
                if showWindows || !quality.schedule.windows.isEmpty {
                    Divider()
                    ScrollView {
                        VStack(alignment: .leading) {
                            Text("維護時段").font(.headline)
                            ForEach(quality.schedule.windows.reversed()) { w in
                                Text(w.reason).bold()
                                Text(w.mode.title).foregroundStyle(w.contains(quality.now) ? Theme.accent : Color.secondary)
                                Text(w.start, format: .dateTime.month().day().hour().minute())
                                Text(w.until, format: .dateTime.month().day().hour().minute())
                                Text(w.targets.sorted().map(IPv4.string).joined(separator: ", ")).font(Theme.mono(10))
                                if w.until > quality.now {
                                    Button("提前結束…") { cancel = w }
                                } else { Text("已結束").font(.caption) }
                                Divider()
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }.frame(width: 184)
                }
            }
        }
        .padding(20)
        .sheet(isPresented: $editing) { editor }
        .sheet(isPresented: $scheduling) { preview }
        .alert("結束維護？", isPresented: Binding(get: { cancel != nil }, set: { if !$0 { cancel = nil } }), presenting: cancel) { window in
            Button("取消", role: .cancel) {}
            Button("確認") { quality.configure { $0.cancel(window.id, at: Date()) } }
        } message: { Text($0.reason) }
        .task { quality.startClock() }
        #if QA
        .onReceive(NotificationCenter.default.publisher(for: QARunner.maintenancePreview)) { _ in
            if scheduling { scheduling = false } else { begin(list); reason = "QA · Rack A" }
        }
        #endif
    }

    private func metric(_ count: Int, _ label: LocalizedStringKey) -> some View {
        VStack(alignment: .leading) {
            Text(verbatim: String(count)).font(Theme.mono(30,.bold))
            Text(label).font(.caption)
        }
    }

    private func begin(_ list: [ScanHost]) {
        members = list
        mode = .mute
        reason = ""
        start = Date()
        end = start.addingTimeInterval(3600)
        scheduling = true
    }

    private var preview: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("維護時段").font(.title2.bold())
            Picker("維護時段", selection: $mode) {
                Text("維護靜音").tag(MaintenanceMode.mute)
                Text("暫停監測").tag(MaintenanceMode.pause)
            }.pickerStyle(.segmented).labelsHidden()
            Text(mode == .mute ? LocalizedStringKey("持續取樣並記錄事件，暫停通知。") : "停止取樣，這段時間列為未監測。")
                .foregroundStyle(Theme.accent)
            DatePicker("開始時間", selection: $start)
            DatePicker("結束時間", selection: $end)
            TextField("維護原因", text: $reason).textFieldStyle(.roundedBorder)
            Text("確認後僅套用至下列位址。").font(.headline)
            ScrollView {
                LazyVStack(alignment: .leading) {
                    ForEach(members) { host in
                        Text(verbatim: host.ip + " · " + model.displayName(host))
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.frame(height: 140)
            HStack {
                Button("取消") { scheduling = false }
                Spacer()
                Button("確認") {
                    let item = MaintenanceWindow(targets: Set(members.map(\.ipValue)), start: max(start, Date()), end: end,
                                                 mode: mode, reason: reason)
                    guard item.valid, !model.retired else { return }
                    quality.configure { try $0.add(item) }
                    scheduling = false
                }.disabled(start >= end || end <= Date() || reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }.padding(20).frame(width: 465)
    }

    private var editor: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("智慧群組").font(.title2.bold())
            TextField("名稱", text: $draft.name).formRow("名稱")
            TextField("標籤", text: $draft.tag).formRow("標籤")
            TextField("位置", text: $draft.location).formRow("位置")
            TextField("設備類型", text: $draft.category).formRow("設備類型")
            Picker("驗收狀態", selection: $draft.acceptance) {
                Text("全部").tag(InspectionStatus?.none)
                ForEach(InspectionStatus.allCases, id: \.self) { item in Text(item.title).tag(Optional(item)) }
            }
            Toggle("重要設備", isOn: $draft.important)
            Toggle("缺資產編號", isOn: $draft.noAsset)
            Toggle("最近 24 小時異常", isOn: $draft.recentIssue)
            HStack {
                Button("取消") { editing = false }
                Spacer()
                Button("儲存") {
                    quality.configure { schedule in
                        if let i = schedule.groups.firstIndex(where: { $0.id == draft.id }) { schedule.groups[i] = draft }
                        else { schedule.groups.append(draft) }
                    }
                    selected = draft.id
                    editing = false
                }.disabled(draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }.textFieldStyle(.roundedBorder).padding(20).frame(width: 410)
    }
}
