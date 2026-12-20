import ScannerCore
import SwiftUI

private extension WireConfidence {
    var color: Color {
        switch self {
        case .verified: .green
        case .manual: .blue
        case .shared, .conflicting: Theme.accent
        case .inferred, .indirect: .purple
        case .stale, .unknown: .secondary
        }
    }
}

struct TopologyView: View {
    let model: AppModel
    let search: String
    @Binding var selection: SidebarItem?
    @State private var mode = 0
    @State private var snapshots: [ScanSnapshot] = []
    @State private var before: UUID?
    @State private var after: UUID?
    @State private var node: UUID?
    @State private var chosen: UUID?
    @State private var editing = false
    @State private var importing = false
    @State private var preview: [Wire] = []
    @State private var message = ""
    @State private var page = 0
    @State private var focusPort: SwitchPort?
    private var book: TopologyBook { model.topology }
    private var assets: [Asset] { model.assets.ledger.assets }

    var body: some View {
        let list = assets
        let names = Dictionary(uniqueKeysWithValues: list.map { ($0.id,$0.name) })
        let graph = TopologyGraph(assets: list, wires: book.graph.wires, now: Date())
        let matches = list.filter { search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) ||
            $0.number.localizedCaseInsensitiveContains(search) || $0.addresses.contains { $0.description.contains(search) } }
        let found = Set(matches.map(\.id))
        let pageItems = graph.page(page, matching: found, focus: nil).0
        let current = node ?? graph.layers.lazy.flatMap { $0 }.first { found.contains($0) && pageItems.contains($0) }
        VStack(alignment: .leading, spacing: 12) {
            PageHeading(command: "map", title: String(localized: "網路拓樸")) {
                Button("復原關聯") { book.change { $0.undo() }; chosen = nil; focusPort = nil }.disabled(!book.graph.canUndo)
                Menu("CSV") {
                    Button("匯入 CSV…") {
                        do {
                            guard let csv = try LocalDocuments.readCSV() else { return }
                            preview = try Topology.parse(csv,site: SiteCatalog.shared.current,assets: list)
                            importing = true
                            message = ""
                        } catch { message = error.localizedDescription }
                    }
                    Button("匯出 CSV") {
                        do { try LocalDocuments.writeCSV(book.graph.export, name: "topology.csv") }
                        catch { message = error.localizedDescription }
                    }.disabled(graph.wires.isEmpty)
                }.fixedSize()
                Button("校正關聯…") { editing = true }.buttonStyle(AccentButtonStyle()).disabled(list.count < 2)
            }
            HStack {
                Picker("顯示", selection: $mode) {
                    Text("關聯圖").tag(0)
                    Text("埠位清單").tag(1)
                    Text("施工前後").tag(2)
                }.pickerStyle(.segmented).labelsHidden().frame(maxWidth: 345)
                Spacer()
                Text("設備")
                Text(verbatim: "\(list.count)").font(Theme.mono(21,.bold))
                Text("關聯證據")
                Text(verbatim: "\(graph.wires.count)").font(Theme.mono(21,.bold))
            }
            if !message.isEmpty || !book.error.isEmpty {
                Text(message.isEmpty ? book.error : message).foregroundStyle(Theme.accent)
            }
            if mode == 2 { comparison(names) }
            else if list.isEmpty {
                ContentUnavailableView("尚無設備紀錄", systemImage: "network", description: Text("可從快照、最愛與巡檢專案建立關聯。"))
            } else {
                HStack(alignment: .top,spacing: 12) {
                    if mode == 0 {
                        diagram(graph, names: names, matches: matches, current: current)
                    } else {
                        links(graph, names: names, matches: Set(matches.map(\.id)))
                    }
                    Divider()
                    ScrollView {
                        inspector(graph, assets: list, names: names, current: current)
                    }.frame(width: 238)
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 120), alignment:.leading)]) {
                    ForEach(WireConfidence.allCases, id: \.self) { state in
                        HStack(spacing: 5) {
                            Canvas { ctx,size in
                                var line = Path()
                                line.move(to: .init(x:0,y:5)); line.addLine(to:.init(x:size.width,y:5))
                                ctx.stroke(line, with: .color(state.color), style: StrokeStyle(lineWidth:2,dash:state.pattern))
                            }.frame(width: 24,height: 10)
                            Text(state.title).font(.caption)
                        }
                    }
                }
            }
        }
        .padding(20)
        .task {
            do {
                snapshots = try await model.refreshAssets()
                before = snapshots.dropLast().last?.id
                after = snapshots.last?.id
                if let focus = model.portFocus {
                    defer { model.portFocus = nil }
                    let found = assets.filter { self.host($0)?.favoriteKey == focus.host }
                    guard found.count == 1, let device = found.first,
                          let port = SwitchPort(device: device.id, slot: focus.slot) else {
                        message = String(localized: "請先核對資產身分。")
                        return
                    }
                    node = device.id
                    focusPort = port
                    chosen = book.graph.wires.first { $0.port == port }?.id
                }
            } catch { message = error.localizedDescription }
        }
        .onChange(of: search) { page = 0; node = nil; chosen = nil; focusPort = nil }
        .sheet(isPresented: $editing) {
            WireEditor(assets: list, initial: focusPort, target: graph.wires.first { $0.id == chosen }?.target ?? current) { link, replace in
                book.change { try $0.apply([link], assets: Set(names.keys), correcting: replace) }
                pick(link)
            }
        }
        .sheet(isPresented: $importing) {
            let proposed = TopologyGraph(assets: list, wires: graph.wires + preview, now: Date())
            VStack(alignment: .leading,spacing: 10) {
                Text("匯入預覽").font(.title2.bold())
                Text("保留原關聯，矛盾資料會標示衝突。")
                ScrollView {
                    LazyVStack {
                        ForEach(preview) { link in line(link, graph: proposed, names: names) }
                    }
                }
                HStack {
                    Button("取消") { importing = false }
                    Spacer()
                    Button("確認") {
                        book.change { try $0.apply(preview,assets:Set(names.keys)) }
                        importing = false
                    }
                }
            }.padding(20).frame(width:680,height:430)
        }
        #if QA
        .onReceive(NotificationCenter.default.publisher(for: QARunner.showTopologyChanges)) { _ in mode = mode == 2 ? 0 : 2 }
        #endif
    }

    private func host(_ asset: Asset) -> ScanHost? {
        for link in asset.links where !link.candidate {
            if let mac = link.evidence.mac, let h = model.host(for: mac), h.mac == mac { return h }
            if link.evidence.mac == nil, let h = model.host(for: "ip:" + link.evidence.address.literal), h.mac == nil { return h }
        }
        return nil
    }

    private func pick(_ link: Wire) {
        node = link.target
        chosen = link.id
        focusPort = link.port
    }

    private func diagram(_ graph: TopologyGraph, names: [UUID:String], matches: [Asset], current: UUID?) -> some View {
        let ids = Set(matches.map(\.id))
        let (visible,count) = graph.page(page, matching: ids, focus: node)
        let layout = WireLayout(layers: graph.layers, visible: visible)
        return VStack {
            if count > 1 {
                HStack {
                    Button("上一頁") { page = max(0,page-1); node = nil; chosen = nil; focusPort = nil }.disabled(page == 0)
                    Text(verbatim: "\(min(count,page+1)) / \(count)")
                    Button("下一頁") { page += 1; node = nil; chosen = nil; focusPort = nil }.disabled(page >= count-1)
                }
            }
            ScrollViewReader { reader in
                ScrollView([.horizontal,.vertical]) {
                    ZStack(alignment: .topLeading) {
                        Canvas { ctx, size in
                            for link in graph.wires {
                                guard let a = layout.positions[link.port.device], let b = layout.positions[link.target] else { continue }
                                let state = graph.states[link.id] ?? .unknown
                                let mid = (a.x+b.x)/2
                                var path = Path()
                                path.move(to: a)
                                path.addCurve(to:b, control1: CGPoint(x:mid,y:a.y), control2: CGPoint(x:mid,y:b.y))
                                ctx.stroke(path, with: .color(state.color), style: StrokeStyle(lineWidth: link.id == chosen ? 4 : 2, dash: state.pattern))
                            }
                        }
                        ForEach(layout.ordered, id: \.self) { id in
                            let upstream = graph.wires.first { $0.target == id }
                            let state = upstream.flatMap { graph.states[$0.id] } ?? .unknown
                            Button {
                                node = id
                                chosen = upstream?.id
                                focusPort = upstream?.port
                            } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(names[id] ?? "—").bold().lineLimit(1)
                                    Text(verbatim: (upstream?.port.slot ?? "—") + " · " + state.title)
                                        .font(.caption).foregroundStyle(state.color).lineLimit(1)
                                }.padding(9).frame(width: 150,height: 62,alignment:.leading)
                                    .background(Color(nsColor:.controlBackgroundColor),in:RoundedRectangle(cornerRadius:9))
                                    .overlay(RoundedRectangle(cornerRadius:9).stroke(id == current ? Theme.accent : Color.secondary.opacity(0.45), lineWidth: id == current ? 2 : 1))
                            }.buttonStyle(.plain).position(layout.positions[id] ?? .zero).id(id)
                        }
                    }.frame(width:layout.width,height:layout.height)
                }
                .onChange(of: node) { if let node { reader.scrollTo(node,anchor:.center) } }
            }
        }.frame(maxWidth:.infinity,maxHeight:.infinity)
    }

    private func line(_ link: Wire, graph: TopologyGraph, names: [UUID:String]) -> some View {
        let state = graph.states[link.id] ?? .unknown
        return HStack {
            Text(names[link.port.device] ?? "—")
            Text(link.port.slot).font(Theme.mono(12))
            Image(systemName:"arrow.right")
            Text(names[link.target] ?? "—")
            Spacer()
            Text(state.title).foregroundStyle(state.color)
        }.lineLimit(1).padding(8)
    }

    private func links(_ graph: TopologyGraph, names: [UUID:String], matches: Set<UUID>) -> some View {
        ScrollView {
            LazyVStack {
                ForEach(graph.wires.filter { search.isEmpty || matches.contains($0.target) || matches.contains($0.port.device) }) { link in
                    Button { pick(link) } label: { line(link,graph:graph,names:names) }
                        .buttonStyle(.plain).background(chosen == link.id ? Color.secondary.opacity(0.16) : .clear)
                    Divider()
                }
            }
        }.frame(maxWidth: .infinity)
    }

    private func inspector(_ graph: TopologyGraph, assets: [Asset], names: [UUID:String], current: UUID?) -> some View {
        let related = graph.wires.filter { $0.target == current || $0.port.device == current }
        let link = related.first { $0.id == chosen } ?? related.first { focusPort == nil || $0.port == focusPort }
        return VStack(alignment:.leading,spacing:10) {
            Text(current.flatMap { names[$0] } ?? "—").font(.title2.bold())
            if let asset = assets.first(where: { $0.id == current }), let host = host(asset) {
                Button("開啟主機頁") { selection = .host(host.favoriteKey) }
                let quality = Monitoring.shared.quality
                if quality.targets.contains(host.ipValue) {
                    Button("連線品質") { quality.page = 1; quality.selected = host.ipValue; selection = .quality }
                }
            }
            if let port = focusPort { Text(port.slot).font(Theme.mono(14, .bold)) }
            Divider()
            if let link {
                Text("關聯證據").font(.headline)
                Text(names[link.port.device] ?? "—")
                Text(verbatim: link.port.slot + " → " + (names[link.target] ?? "—"))
                Text((graph.states[link.id] ?? .unknown).title).bold().foregroundStyle((graph.states[link.id] ?? .unknown).color)
                Text(link.source)
                Text(link.time, format: .dateTime.year().month().day().hour().minute().second())
                if let upstream = assets.first(where: { $0.id == link.port.device }), let h = host(upstream),
                   let s = model.existingSession(h.favoriteKey), s.traffic.draft == nil,
                   let panel = link.port.panelPort(s.traffic.ports, layout: s.traffic.layout),
                   let iface = s.traffic.interfaces.first(where: { $0.index == panel.index }) {
                    Divider()
                    Text(iface.name + " · " + s.traffic.stateText(iface))
                    if let point = s.traffic.history.latest(panel.index) {
                        Text(verbatim: "↓ " + (point.inBps.map { Traffic.format($0) } ?? "—") +
                             "  ↑ " + (point.outBps.map { Traffic.format($0) } ?? "—"))
                        Text(point.t, format: .dateTime.hour().minute().second()).font(.caption)
                    }
                    Button("定位交換器面板") {
                        s.step = .traffic
                        s.traffic.panel = true
                        s.traffic.filter = .all
                        s.traffic.pick(panel)
                        selection = .host(h.favoriteKey)
                    }.disabled(s.busy && s.step != .traffic)
                    ForEach(Array(s.traffic.history.health.events.filter { $0.index == panel.index }.suffix(4).enumerated()), id: \.offset) { _, e in
                        Text(e.time.formatted() + " · " + interfaceMessage(e)).font(.caption)
                    }
                } else { Text("尚無可對應的面板資料。").foregroundStyle(.secondary) }
            } else { Text("未知").foregroundStyle(.secondary) }
            Divider()
            ForEach(related) { wire in
                Button {
                    chosen = wire.id; focusPort = wire.port
                } label: {
                    Text(verbatim: wire.port.slot + " · " + (names[wire.target] ?? "—") + " · " + wire.source)
                }.buttonStyle(.link)
            }
        }.frame(maxWidth:.infinity,alignment:.leading)
    }

    private func comparison(_ names: [UUID:String]) -> some View {
        VStack {
            HStack {
                Picker("施工前", selection: $before) {
                    ForEach(snapshots) { Text($0.name).tag(Optional($0.id)) }
                }
                Picker("完工", selection: $after) {
                    ForEach(snapshots) { Text($0.name).tag(Optional($0.id)) }
                }
            }
            if let a = snapshots.first(where: { $0.id == before }), let b = snapshots.first(where: { $0.id == after }),
               let differences = TopologyGraph.compare(a,b) {
                if differences.isEmpty { Text("沒有變更") }
                ScrollView {
                    ForEach(differences) { d in
                        Text(names[d.id] ?? d.id.uuidString).font(.headline)
                        HStack(alignment:.top) {
                            version(d.before,names:names)
                            Divider()
                            version(d.after,names:names)
                        }
                        Divider()
                    }
                }
            } else {
                ContentUnavailableView("無法比較", systemImage:"questionmark.circle",
                                       description: Text("請選取兩份含拓樸證據的完整快照。"))
            }
        }
    }

    private func version(_ wires: [Wire], names: [UUID:String]) -> some View {
        VStack(alignment:.leading) {
            if wires.isEmpty { Text("未知") }
            ForEach(wires) { wire in
                Text((names[wire.port.device] ?? String(wire.port.device.uuidString.prefix(8))) + " · " + wire.port.slot)
                Text(wire.source + " · " + wire.time.formatted()).foregroundStyle(.secondary)
            }
        }.frame(maxWidth:.infinity,alignment:.leading)
    }
}

struct WireLayout {
    let positions: [UUID:CGPoint]
    let ordered: [UUID]
    let width: CGFloat
    let height: CGFloat
    init(layers: [[UUID]], visible: Set<UUID>) {
        let levels = layers.map { $0.filter(visible.contains) }.filter { !$0.isEmpty }
        let h = max(300,CGFloat(levels.map(\.count).max() ?? 1)*76)
        var points: [UUID:CGPoint] = [:]
        for (i,level) in levels.enumerated() {
            for (j,id) in level.enumerated() {
                points[id] = CGPoint(x: 88+CGFloat(i)*235, y: (CGFloat(j)+0.5)*h/CGFloat(level.count))
            }
        }
        positions = points
        ordered = levels.flatMap { $0 }
        width = max(190,CGFloat(levels.count)*235)
        height = h
    }
}

private struct WireEditor: View {
    let assets: [Asset]
    let save: (Wire,Bool) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var parent: UUID?
    @State private var device: UUID?
    @State private var slot: String
    @State private var source = ""
    @State private var time = Date()
    @State private var kind = WireConfidence.manual
    @State private var replace = false

    init(assets: [Asset], initial: SwitchPort?, target: UUID?, save: @escaping (Wire,Bool) -> Void) {
        self.assets = assets
        self.save = save
        let chosen = initial?.device ?? assets.first { $0.id != target }?.id
        _parent = State(initialValue: chosen)
        _device = State(initialValue: target == chosen || target == nil ? assets.first { $0.id != chosen }?.id : target)
        _slot = State(initialValue: initial?.slot ?? "")
    }

    private var wire: Wire? {
        guard let parent, let device, let port = SwitchPort(device:parent,slot:slot) else { return nil }
        return Wire(port: port, target: device, source: source, time: time, claim: kind)
    }

    var body: some View {
        VStack(alignment: .leading,spacing: 12) {
            Text("校正關聯").font(.title2.bold())
            Picker("上游設備", selection: $parent) {
                ForEach(assets) { item in Text(item.name + " · " + String(item.id.uuidString.prefix(8))).tag(Optional(item.id)) }
            }
            TextField("Port",text:$slot,prompt:Text(verbatim:"GI1/0/1")).formRow("Port")
            Picker("目標設備",selection:$device) {
                ForEach(assets) { item in Text(item.name + " · " + String(item.id.uuidString.prefix(8))).tag(Optional(item.id)) }
            }
            Picker("狀態",selection:$kind) {
                ForEach([WireConfidence.manual,.verified,.inferred,.indirect],id:\.self) { Text($0.title).tag($0) }
            }
            TextField("關聯證據",text:$source).formRow("關聯證據")
            DatePicker("確認時間",selection:$time,in: ...Date())
            Toggle("取代此目標設備的原關聯", isOn:$replace)
            Text("請填完整模組與埠號。僅變更本機紀錄，不修改交換器。").foregroundStyle(.secondary)
            HStack {
                Button("取消") { dismiss() }
                Spacer()
                Button("確認") { if let wire { save(wire,replace); dismiss() } }
                    .disabled(wire?.valid != true)
            }
        }.padding(20).frame(width:470).textFieldStyle(.roundedBorder)
    }
}
