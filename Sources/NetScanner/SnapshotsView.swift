import ScannerCore
import SwiftUI

private extension ScanSnapshot {
    var stamp: String { time.formatted(date: .numeric, time: .standard) }
    var caption: String { "\(name) · \(stamp)" }
    var conditions: String {
        let tcp = ports.sorted().map(String.init).joined(separator: ", ")
        return "\(addressRanges)\nTCP \(tcp)\nUDP \(udp.map(String.init).joined(separator: ", "))"
    }
    var scope: String {
        var parts = [String(localized: "目標 \(targets.count) 個位址"), "TCP \(ports.count) · UDP \(udp.count)"]
        if favoritesOnly { parts.append(String(localized: "只重查最愛")) }
        if cancelled { parts.append(String(localized: "已停止")) }
        if arpUnavailable { parts.append(String(localized: "無法讀取 ARP")) }
        return parts.joined(separator: " · ")
    }
}

struct SaveSnapshot: View {
    let model: AppModel
    let capture: ScanSnapshot
    let saved: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var saving = false
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            PageHeading(command: "snapshot", title: String(localized: "儲存快照"), detail: capture.stamp)
            Text(verbatim: capture.scope)
            Text(verbatim: capture.addressRanges).lineLimit(2).help(capture.conditions)
            Text("本次觀測到 \(capture.hosts.count) 台設備")
            TextField("快照名稱", text: $name).textFieldStyle(InputFieldStyle())
            if let error { Text(error).foregroundStyle(Theme.accent) }
            HStack {
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("儲存") {
                    var copy = capture
                    copy.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
                    saving = true
                    Task {
                        defer { saving = false }
                        do {
                            try await model.archive.save(copy)
                            guard !model.retired else { return }
                            if model.capture?.id == copy.id { model.savedSnapshot = copy.id }
                            dismiss()
                            saved()
                        } catch { self.error = error.localizedDescription }
                    }
                }.buttonStyle(AccentButtonStyle()).disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }.disabled(saving)
        }.padding(22).frame(width: 470).interactiveDismissDisabled(saving)
    }
}

struct SnapshotsView: View {
    let model: AppModel
    let search: String
    @State private var snapshots: [ScanSnapshot] = []
    @State private var before: UUID?
    @State private var after: UUID?
    @State private var changes: [SnapshotChange] = []
    @State private var filter: SnapshotChange.Kind?
    @State private var selected: Int?
    @State private var history = false
    @State private var dual = false
    @State private var error: String?
    @State private var loading = true
    @State private var comparing = false

    private var left: ScanSnapshot? { snapshots.first { $0.id == before } }
    private var right: ScanSnapshot? { snapshots.first { $0.id == after } }
    private var visible: [Int] { changes.indices.filter { changes[$0].matches(search, kind: filter) } }

    var body: some View {
        let shown = visible
        VStack(alignment: .leading, spacing: 12) {
            PageHeading(command: "diff", title: String(localized: "快照比對")) {
                Button("儲存快照") { model.namingSnapshot = true }
                    .disabled(model.capture == nil || model.savedSnapshot != nil)
                Button("匯出差異 CSV") { export(shown) }.buttonStyle(AccentButtonStyle())
                    .disabled(shown.isEmpty || comparing || dual)
            }
            if let error { Text(error).foregroundStyle(Theme.accent).textSelection(.enabled) }
            if loading { ProgressView() }
            else if let a = left, let b = right {
                HStack {
                    chooser("比對前", id: $before, other: after)
                    Button { (before, after) = (after, before) } label: {
                        Label("交換前後", systemImage: "arrow.left.arrow.right").labelStyle(.iconOnly)
                    }.help("交換前後")
                    chooser("比對後", id: $after, other: before)
                }
                if a.comparable(to: b) {
                    Text(verbatim: a.addressRanges + " · " + a.scope).lineLimit(1).foregroundStyle(.secondary).help(a.conditions)
                } else {
                    Text("掃描範圍或條件有差異，未配對的設備列為無法判定。")
                        .foregroundStyle(Theme.accent).help(a.scope + "\n" + b.scope)
                }
                if a.addressLinks != nil || b.addressLinks != nil {
                    Toggle("雙協定設備",isOn:$dual).toggleStyle(.button)
                }
                if dual && (a.addressLinks != nil || b.addressLinks != nil) {
                    AddressComparisonView(before: a, after: b)
                } else if comparing { ProgressView() }
                else { comparison(a, b, shown) }
            } else if let b = right {
                Text(verbatim: b.caption).font(.headline)
                Text(verbatim: b.scope).foregroundStyle(.secondary).help(b.conditions)
                Text("再儲存一次掃描結果即可比對。")
                List(b.hosts.indices.filter { search.isEmpty || b.hosts[$0].matches(search) }, id: \.self) { index in
                    hostCell(b.hosts[index])
                }
                Button("查看歷史") { history = true }.disabled(b.hosts.isEmpty)
            } else {
                ContentUnavailableView("尚無快照", systemImage: "rectangle.on.rectangle",
                    description: Text("完成掃描後，按「儲存快照」為本次結果命名。"))
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .task(id: model.savedSnapshot) {
            do {
                let list = try await model.archive.load()
                guard !Task.isCancelled else { return }
                snapshots = list
                after = list.last?.id
                before = list.dropLast().last?.id
            } catch { self.error = error.localizedDescription }
            loading = false
        }
        .task(id: [before, after]) {
            dual = false
            guard let a = left, let b = right else { return }
            comparing = true
            changes = []
            filter = nil
            selected = nil
            do {
                let result = try await Task.detached { try a.differences(to: b) }.value
                guard !Task.isCancelled else { return }
                changes = result
                selected = result.indices.first
            } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
            if !Task.isCancelled { comparing = false }
        }
        #if QA
        .onReceive(NotificationCenter.default.publisher(for: QARunner.showHistory)) { _ in
            selected = changes.firstIndex { $0.kind == .moved }
            history.toggle()
        }
        #endif
        .sheet(isPresented: $history) {
            if let base = right {
                SnapshotHistory(base: base, snapshots: snapshots,
                    initial: selected.flatMap { shown.contains($0) ? changes[$0] : nil })
            }
        }
    }

    private func chooser(_ title: LocalizedStringKey, id: Binding<UUID?>, other: UUID?) -> some View {
        Picker(title, selection: id) {
            ForEach(snapshots.reversed()) { item in
                Text(verbatim: item.caption).tag(Optional(item.id)).disabled(item.id == other)
            }
        }.labelsHidden().help(snapshots.first { $0.id == id.wrappedValue }.map { $0.scope + "\n" + $0.conditions } ?? "")
    }

    @ViewBuilder private func comparison(_ a: ScanSnapshot, _ b: ScanSnapshot, _ shown: [Int]) -> some View {
        HStack(spacing: 24) {
            stat(nil, title: String(localized: "全部差異"), count: changes.count)
            ForEach(SnapshotChange.Kind.allCases, id: \.self) { kind in
                stat(kind, title: kind.title, count: changes.lazy.filter { $0.kind == kind }.count)
            }
            Spacer()
        }
        HStack {
            Text(verbatim: "\(a.name) · \(a.hosts.count)").frame(maxWidth: .infinity, alignment: .leading)
            Text("差異").frame(width: 108)
            Text(verbatim: "\(b.name) · \(b.hosts.count)").frame(maxWidth: .infinity, alignment: .leading)
        }.lineLimit(1).font(.caption.bold()).foregroundStyle(.secondary).padding(.horizontal, 10)
        List(shown, id: \.self, selection: $selected) { index in
            let row = changes[index]
            HStack {
                hostCell(row.before)
                Text(verbatim: row.kind.title).font(.callout.weight(.semibold)).frame(width: 108)
                    .foregroundStyle(row.kind == .uncertain ? Theme.accent : Color.primary)
                hostCell(row.after)
            }.padding(.vertical, 5).contentShape(Rectangle()).tag(index)
        }
        .listStyle(.plain)
        .overlay { if shown.isEmpty { Text("沒有符合條件的差異").foregroundStyle(.secondary) } }
        .onChange(of: search) { selected = nil }
        HStack {
            Text("顯示 \(shown.count) 筆差異")
            Spacer()
            if let selected, shown.contains(selected) {
                let row = changes[selected]
                Text(verbatim: row.reason).lineLimit(2)
            }
            Button("查看歷史") { history = true }
        }.font(.callout)
    }

    private func stat(_ kind: SnapshotChange.Kind?, title: String, count: Int) -> some View {
        Button {
            filter = kind
            selected = nil
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: String(count)).font(Theme.mono(42, .bold)).lineLimit(1).minimumScaleFactor(0.5)
                    .foregroundStyle(kind == .uncertain ? Theme.accent : Color.primary)
                Text(verbatim: title).font(.caption).foregroundStyle(.secondary)
                Rectangle().fill(filter == kind ? Color.primary : .clear).frame(height: 2)
            }.fixedSize(horizontal: false, vertical: true)
        }.buttonStyle(.plain)
    }

    private func hostCell(_ host: SnapshotHost?) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            if let host {
                HStack {
                    Text(verbatim: host.displayName).fontWeight(.semibold)
                    Spacer()
                    Text(verbatim: host.ip).font(Theme.mono(12)).fixedSize()
                }
                Text(verbatim: host.mac ?? "—").font(Theme.mono(11)).foregroundStyle(.secondary)
                if !host.detail.isEmpty {
                    Text(verbatim: host.detail).font(.caption).foregroundStyle(.secondary).help(host.detail)
                }
            } else { Text(verbatim: "—") }
        }.lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
    }

    private func export(_ indices: [Int]) {
        let fields = ["IP", "MAC", "Name", "Alias", "Vendor", "Services"]
        do {
            try saveCSV(name: "snapshot-diff.csv",
                        header: ["Change"] + fields.map { "Before " + $0 } + fields.map { "After " + $0 },
                        rows: indices.map { changes[$0].csv })
        } catch { self.error = error.localizedDescription }
    }
}

private extension SnapshotHost {
    var detail: String {
        [alias == nil ? nil : name, vendor, services.joined(separator: " ")].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

private extension SnapshotChange {
    var reason: String {
        switch kind {
        case .moved: String(localized: "相同 MAC，IP 已變更。")
        case .changed: String(localized: "設備資料已變更。")
        case .added: String(localized: "本次首次觀測到。")
        case .missing: String(localized: "本次未觀測到，不代表已斷線。")
        case .uncertain:
            if let before, let after, before.mac == nil || after.mac == nil {
                String(localized: "缺少 MAC，無法核對設備身分。")
            } else if let before, let after, before.ip == after.ip, before.mac != after.mac {
                String(localized: "同一 IP 出現不同 MAC，請確認設備身分。")
            } else {
                String(localized: "身分或涵蓋範圍待確認，未合併紀錄。")
            }
        }
    }
}

private struct SnapshotHistory: View {
    let base: ScanSnapshot
    let snapshots: [ScanSnapshot]
    @Environment(\.dismiss) private var dismiss
    @State private var byIP: Bool
    @State private var current: SnapshotHost?
    @State private var query = ""

    init(base: ScanSnapshot, snapshots: [ScanSnapshot], initial: SnapshotChange?) {
        self.base = base
        self.snapshots = snapshots
        let host = initial?.after ?? initial?.before ?? base.hosts.first
        _current = State(initialValue: host)
        _byIP = State(initialValue: initial?.kind == .uncertain || host?.mac == nil)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            PageHeading(command: "history", title: String(localized: "觀測歷史")) {
                Button("關閉") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            TextField("搜尋設備、IP 或 MAC", text: $query).textFieldStyle(InputFieldStyle())
            HStack(alignment: .top, spacing: 16) {
                ScrollView {
                    LazyVStack(alignment: .leading) {
                        ForEach(snapshots.reversed()) { snapshot in
                            let hits = snapshot.hosts.indices.filter { query.isEmpty || snapshot.hosts[$0].matches(query) }
                            if !hits.isEmpty {
                                Text(verbatim: snapshot.caption).font(.caption).foregroundStyle(.secondary)
                                ForEach(hits, id: \.self) { i in
                                    let h = snapshot.hosts[i]
                                    Button {
                                        current = h
                                        if h.mac == nil { byIP = true }
                                    } label: {
                                        VStack(alignment: .leading) {
                                            Text(verbatim: h.displayName)
                                            Text(verbatim: h.ip).font(Theme.mono(12))
                                        }.padding(6).frame(maxWidth: .infinity, alignment: .leading)
                                            .background(h == current ? Color.secondary.opacity(0.16) : .clear)
                                    }.buttonStyle(.plain)
                                }
                            }
                        }
                    }
                }.frame(width: 220)
                Divider()
                if let h = current {
                    let timeline = base.history(of: h, byIP: byIP, in: snapshots)
                    VStack(alignment: .leading, spacing: 10) {
                        Picker("觀測歷史", selection: $byIP) {
                            Text(verbatim: "MAC").tag(false).disabled(h.mac == nil)
                            Text(verbatim: "IP").tag(true)
                        }.pickerStyle(.segmented).labelsHidden()
                        Text(verbatim: byIP ? h.ip : h.mac ?? "—").font(Theme.mono(16, .bold))
                        if let first = timeline.first, let last = timeline.last {
                            LabeledContent("首次觀測", value: first.time.formatted(date: .numeric, time: .standard))
                            LabeledContent("最後觀測", value: last.time.formatted(date: .numeric, time: .standard))
                        }
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 8) {
                                ForEach(timeline.indices, id: \.self) { i in
                                    let item = timeline[i]
                                    Divider()
                                    Text(verbatim: item.name + " · " + item.time.formatted(date: .numeric, time: .standard)).font(.caption)
                                    Text(verbatim: item.host.displayName).fontWeight(.semibold)
                                    Text(verbatim: item.host.ip + " · " + (item.host.mac ?? "—")).font(Theme.mono(12))
                                    Text(verbatim: item.host.detail).font(.caption).foregroundStyle(.secondary)
                                }
                            }.textSelection(.enabled)
                        }
                    }
                }
            }
        }.padding(20).frame(width: 680, height: 470)
    }
}
