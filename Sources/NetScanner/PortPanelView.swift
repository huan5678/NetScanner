import ScannerCore
import SwiftUI

struct PortPanelView: View {
    @Bindable var step: TrafficStep
    let selected: UInt32?

    private var source: String {
        if step.draft != nil { return String(localized: "校正預覽") }
        if step.savedLayout != nil { return String(localized: "手動校正") }
        return step.ports.allSatisfy(\.mapped) ? String(localized: "設備對應") : String(localized: "含名稱推估")
    }

    var body: some View {
        let interfaces = Dictionary(uniqueKeysWithValues: step.interfaces.map { ($0.index, $0) })
        let layout = step.layout
        let rows = layout.banks(step.ports)
        let groups = rows.map { row in
            layout.slot(for: row[0].id).split(separator: "/").dropLast().joined(separator: "/")
        }
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text(source).font(.headline)
                Spacer()
                Button("其他介面 \(step.interfaces.count - step.ports.count) 個 · 查看表格") {
                    step.filter = .all
                    step.panel = false
                }
                    .buttonStyle(.plain).disabled(step.draft != nil)
            }
            ScrollView(.horizontal) {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(rows.indices, id: \.self) { k in
                        let row = rows[k]
                        if k == 0 || (layout.separateOptical && groups[k] != groups[k-1]) {
                            Text(verbatim: layout.separateOptical ? groups[k] : "IF")
                                .font(Theme.mono(11, .bold)).foregroundStyle(.secondary)
                        }
                        HStack(spacing: 4) {
                            ForEach(row) { port in
                                if let item = interfaces[port.index] {
                                    jack(port, item)
                                }
                            }
                        }
                    }
                }.padding(8)
            }
            .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(.separator).allowsHitTesting(false))
            Text("橙色需注意 · × 中斷 · − 管理停用 · ? 未知 · 排列為示意")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func jack(_ port: PanelPort, _ item: NetInterface) -> some View {
        let alert = step.attention(item)
        let state = step.status(item)
        let visible = step.matches(item)
        let color: Color = alert ? Theme.accent : state == .up ? .green : .secondary
        let symbol: String = switch state {
        case .disabled: "minus"
        case .failed, .unknown: "questionmark"
        case .down: "xmark"
        case .up: alert ? "exclamationmark" : "circle.fill"
        }
        let slot = step.layout.slot(for: port.id)
        let picked = step.draft == nil ? selected == port.index : step.firstSlot == slot
        let title = [item.name, item.alias, step.stateText(item),
                     port.mapped ? String(localized: "設備對應") : String(localized: "名稱推估")].joined(separator: " · ")
        return Button { step.pick(port) } label: {
            VStack(spacing: 4) {
                HStack(spacing: 3) {
                    Text(verbatim: String(format: "%02d", port.number)).font(Theme.mono(12, .bold))
                    Image(systemName: symbol).font(.system(size: 9, weight: .bold)).foregroundStyle(color)
                }
                ZStack {
                    RoundedRectangle(cornerRadius: 2).fill(Color(white: 0.09))
                        .overlay(RoundedRectangle(cornerRadius: 2).stroke(alert ? Theme.accent : Color.gray))
                    if port.optical {
                        Rectangle().fill(.gray).frame(width: 23, height: 4)
                    } else {
                        VStack(spacing: 4) {
                            HStack(spacing: 1) {
                                ForEach(0..<8, id: \.self) { _ in Rectangle().fill(Color(white: 0.76)).frame(width: 2, height: 6) }
                            }
                            Rectangle().fill(Color.gray).frame(width: 10, height: 3)
                        }
                    }
                }.frame(width: 33, height: port.optical ? 15 : 19).frame(height: 20)
            }
            .padding(5)
            .frame(minWidth: 44)
            .background(Color.secondary.opacity(picked ? 0.24 : 0.09), in: RoundedRectangle(cornerRadius: 5))
            .overlay(RoundedRectangle(cornerRadius: 5).stroke(picked ? Color.primary : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(title).accessibilityLabel(title)
        .opacity(visible ? (state == .disabled ? 0.55 : 1) : 0.2)
        .disabled(!visible)
    }
}

struct PortPanelSettings: View {
    @Bindable var step: TrafficStep

    var body: some View {
        if !step.interfaces.isEmpty {
            if step.panel {
                Section("面板設定") {
                    if step.draft != nil {
                        let draft = Binding(get: { step.draft ?? step.layout }, set: { step.draft = $0 })
                        Picker("排數", selection: draft.doubleRow) {
                            Text("單排").tag(false)
                            Text("雙排").tag(true)
                        }.pickerStyle(.segmented)
                        if draft.wrappedValue.doubleRow {
                            Picker("編號方向", selection: draft.across) {
                                Text("上下交錯").tag(false)
                                Text("左右連續").tag(true)
                            }
                        }
                        Picker("每排最多", selection: draft.columns) {
                            ForEach([4, 8, 12, 16, 24, 48], id: \.self) { Text(verbatim: String($0)).tag($0) }
                        }
                        Toggle("依模組與光纖埠分組", isOn: draft.separateOptical)
                        Text(step.firstSlot == nil ? LocalizedStringKey("依序點選兩埠以交換位置。") : "請選第二個埠。")
                        HStack {
                            Button("取消") { step.draft = nil; step.firstSlot = nil }
                            Button("儲存排列") { step.saveLayout(draft.wrappedValue) }.buttonStyle(AccentButtonStyle())
                        }
                        Button("恢復自動排列") { step.saveLayout(nil) }
                    } else {
                        Button("校正埠位") { step.filter = .all; step.draft = step.layout }
                    }
                }
            }
            if let i = step.interfaces.first(where: { $0.index == step.selected }) {
                let h = step.history.health
                let totals = h.totals[i.index]
                Section {
                    LabeledContent("介面索引", value: String(i.index))
                    if let port = step.ports.first(where: { $0.index == i.index }) {
                        LabeledContent(port.mapped ? LocalizedStringKey("設備對應") : "名稱推估", value: port.id)
                    }
                    LabeledContent("管理狀態", value: admin(h.current[i.index]?.admin))
                    LabeledContent("運作狀態", value: step.stateText(i))
                    LabeledContent("收 / 發錯誤", value: pair(totals, .inErrors, .outErrors))
                    LabeledContent("收 / 發丟棄", value: pair(totals, .inDiscards, .outDiscards))
                } header: { Text(verbatim: i.name) }
            }
        }
    }

    private func admin(_ value: UInt64?) -> String {
        switch value {
        case 1: String(localized: "啟用")
        case 2: String(localized: "停用")
        default: "—"
        }
    }

    private func pair(_ values: [InterfaceMetric: UInt64]?, _ a: InterfaceMetric, _ b: InterfaceMetric) -> String {
        [a,b].map { values?[$0].map(String.init) ?? "—" }.joined(separator: " / ")
    }
}

struct InterfaceEventsView: View {
    @Bindable var step: TrafficStep
    let selected: UInt32?

    var body: some View {
        let events = step.history.health.events.reversed().filter { step.allEvents || $0.index == selected }
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text("介面事件").font(.headline)
                Spacer()
                Picker("介面事件", selection: $step.allEvents) {
                    Text("選取埠").tag(false)
                    Text("全部").tag(true)
                }.pickerStyle(.segmented).labelsHidden().fixedSize()
            }
            if events.isEmpty { Text("最近 5 分鐘沒有觀測到事件。").foregroundStyle(.secondary) }
            else {
                ScrollView {
                    LazyVStack(spacing: 3) {
                        ForEach(events.indices, id: \.self) { k in
                            let event = events[k]
                            Button {
                                step.filter = .all
                                if !step.ports.contains(where: { $0.index == event.index }) { step.panel = false }
                                step.selected = event.index
                            } label: {
                                HStack {
                                    Text(event.time.formatted(date: .omitted, time: .standard))
                                    Text(verbatim: message(event))
                                    Spacer()
                                    Text(verbatim: step.interfaces.first { $0.index == event.index }?.name ?? "—")
                                }.font(.callout.monospacedDigit()).contentShape(Rectangle())
                            }.buttonStyle(.plain).disabled(step.draft != nil)
                        }
                    }
                }.frame(height: 72)
            }
        }.padding(.vertical, 4)
    }

    private func message(_ event: InterfaceEvent) -> String { interfaceMessage(event) }
}

func interfaceMessage(_ event: InterfaceEvent) -> String {
    switch event.kind {
    case .down: String(localized: "連線中斷")
    case .recovered: String(localized: "連線恢復")
    case .disabled: String(localized: "管理停用")
    case .failed: String(localized: "讀取失敗")
    case .reset: String(localized: "計數器重設，重新建立基準")
    case .errors: String(localized: "收發錯誤") + " +\(event.count)"
    case .discards: String(localized: "丟棄封包") + " +\(event.count)"
    }
}
