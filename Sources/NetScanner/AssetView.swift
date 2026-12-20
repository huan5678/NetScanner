import ScannerCore
import SwiftUI

extension AppModel {
    /// Import immutable references only. Favorites, notes and Keychain records retain their own keys.
    func refreshAssets() async throws -> [ScanSnapshot] {
        var snapshots = try await archive.load()
        guard !retired else { throw CancellationError() }
        if let capture, !snapshots.contains(where: { $0.id == capture.id }) { snapshots.append(capture) }
        snapshots.sort { $0.time < $1.time }
        let now = Date()
        let starred = favorites.values.compactMap { h -> AssetEvidence? in
            guard let address = DeviceAddress(h.ip) else { return nil }
            let details = devices[h]
            return AssetEvidence(source: .favorite, sourceID: h.favoriteKey + "/" + h.ip + "/" + details.assetID,
                                 address: address, mac: h.mac, observed: now, name: displayName(h), assetNumber: details.assetID)
        }
        let inventory = sortedHosts.compactMap { h -> AssetEvidence? in
            let details = devices[h]
            guard let address = DeviceAddress(h.ip), !details.assetID.isEmpty || !details.alias.isEmpty || !details.notes.isEmpty else { return nil }
            return AssetEvidence(source: .inventory, sourceID: h.favoriteKey + "/" + h.ip + "/" + details.assetID,
                                 address: address, mac: h.mac, observed: now, name: displayName(h), assetNumber: details.assetID)
        }
        let work = inspections.state.projects.flatMap { project in
            project.devices.compactMap { device -> AssetEvidence? in
                guard let address = DeviceAddress(device.ip) else { return nil }
                return AssetEvidence(source: .inspection, sourceID: project.id.uuidString + "/" + device.id.uuidString,
                                     address: address, observed: device.tasks.flatMap(\.samples).map(\.time).max() ?? now, name: device.name)
            }
        }
        assets.change { ledger in
            for s in snapshots { try ledger.observe(s) }
            try ledger.ingest(starred, siteID: site.id)
            try ledger.ingest(inventory, siteID: site.id)
            try ledger.ingest(work, siteID: site.id)
        }
        return snapshots
    }
}

struct AssetView: View {
    let model: AppModel
    let search: String
    let showOverview: (UUID) -> Void
    @State private var snapshots: [ScanSnapshot] = []
    @State private var ready = false
    @State private var selected: UUID?
    @State private var compare = false
    @State private var plan: [ExpectedAsset] = []
    @State private var preview = false
    @State private var target: UUID?
    @State private var moveIDs: Set<UUID> = []
    @State private var moving = false
    @State private var attaching = false
    @State private var address = ""
    @State private var mac = ""
    @State private var adapter = ""
    @State private var number = ""
    @State private var error = ""
    private var book: AssetBook { model.assets }
    private var assets: [Asset] { book.ledger.assets }

    var body: some View {
        let records = assets
        let matches = records.filter { item in
            search.isEmpty || ([item.name,item.number,item.id.uuidString] + item.links.map {
                $0.evidence.address.description + " " + ($0.evidence.mac ?? "")
            }).joined(separator: " ").localizedCaseInsensitiveContains(search)
        }
        let item = matches.first { $0.id == selected } ?? matches.first
        VStack(alignment: .leading, spacing: 12) {
            PageHeading(command: "assets", title: String(localized: "資產身分")) {
                Button("復原關聯") { book.change { $0.undo() } }.disabled(!book.ledger.canUndo)
                Button("匯入預期清單…") {
                    do {
                        guard let text = try LocalDocuments.readCSV() else { return }
                        plan = try ExpectedAsset.parse(text, site: SiteCatalog.shared.current)
                        preview = true
                        error = ""
                    } catch { self.error = error.localizedDescription }
                }
            }
            HStack {
                ForEach([false,true], id: \.self) { mode in
                    Button(mode ? LocalizedStringKey("配置差異") : "位址紀錄") { compare = mode }
                        .foregroundStyle(compare == mode ? Theme.accent : Color.primary)
                }
                Spacer()
                Text("設備")
                Text(verbatim: "\(records.count)").font(Theme.mono(22,.bold))
                Text("待確認")
                Text(verbatim: "\(records.filter(\.candidate).count)").font(Theme.mono(22,.bold)).foregroundStyle(Theme.accent)
            }
            if !error.isEmpty || !book.error.isEmpty { Text(error.isEmpty ? book.error : error).foregroundStyle(Theme.accent) }
            if !ready {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if compare {
                differences(book.ledger.expected)
            } else if let item {
                HStack(alignment: .top) {
                    List(matches, selection: $selected) { record in
                        VStack(alignment: .leading) {
                            HStack {
                                Text(record.name).bold().lineLimit(1)
                                if record.candidate { Image(systemName: "questionmark.circle").foregroundStyle(Theme.accent) }
                            }
                            Text(verbatim: record.number.isEmpty ? String(record.id.uuidString.prefix(8)) : record.number)
                                .font(Theme.mono(11)).foregroundStyle(.secondary)
                        }.padding(.vertical, 4).tag(record.id)
                    }.frame(width: 200)
                    Divider()
                    detail(item)
                }
            } else {
                ContentUnavailableView("尚無設備紀錄", systemImage: "desktopcomputer",
                                       description: Text("可從快照、最愛與巡檢專案建立關聯。"))
            }
        }
        .padding(20)
        .task {
            // Mount the native list only after migration has finished changing its data source.
            defer { ready = true }
            do { snapshots = try await model.refreshAssets() }
            catch { self.error = error.localizedDescription }
        }
        .sheet(isPresented: $preview) {
            VStack(alignment: .leading, spacing: 14) {
                Text("匯入預覽").font(.title2.bold())
                Text("確認後取代預期清單。觀測與設備資料維持原狀。")
                differences(plan)
                HStack {
                    Button("取消") { preview = false }
                    Spacer()
                    Button("確認") { book.change { $0.expected = plan }; compare = true; preview = false }
                        .buttonStyle(AccentButtonStyle())
                }
            }.padding(20).frame(width: 735,height: 520)
        }
        .sheet(isPresented: $moving) { linkEditor(records) }
        .sheet(isPresented: $attaching) { if let item { attachEditor(item) } }
        #if QA
        .onReceive(NotificationCenter.default.publisher(for: QARunner.assetCompare)) { _ in compare.toggle() }
        #endif
    }

    private func notes(_ ip: UInt32, _ mac: String?) -> String {
        var host = ScanHost(ipValue: ip)
        host.mac = mac
        return model.devices[host].notes
    }

    private func detail(_ item: Asset) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(item.name).font(.title2.bold())
                Spacer()
                Button("設備總覽") { showOverview(item.id) }
            }
            Text(verbatim: "ID " + item.id.uuidString).font(Theme.mono(11)).textSelection(.enabled)
            HStack {
                Button("關聯網卡…") {
                    address = ""; mac = ""; adapter = ""; number = item.number
                    attaching = true
                }
                Button("合併資產…") {
                    moveIDs = Set(item.links.map(\.id))
                    target = assets.first { $0.id != item.id }?.id
                    moving = true
                }.disabled(assets.count < 2)
                if item.candidate {
                    Button("人工確認") {
                        book.change { try $0.move(Set(item.links.map(\.id)), to: item.id) }
                    }
                }
            }
            Text("關聯不會移轉帳密或設備操作授權。").font(.caption).foregroundStyle(.secondary)
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 9) {
                    ForEach(item.links) { link in
                        let e = link.evidence
                        HStack {
                            Text(e.address.description).font(Theme.mono(14,.bold)).textSelection(.enabled)
                            Text(e.adapter).foregroundStyle(.secondary)
                            Spacer()
                            Text(e.source.title)
                            if item.links.count > 1 {
                                Button("拆分…") { moveIDs = [link.id]; target = nil; moving = true }
                            }
                        }
                        Text(verbatim: [e.mac ?? "—",e.name,e.assetNumber].filter { !$0.isEmpty }.joined(separator: " · "))
                        HStack {
                            Text("觀測時間")
                            Text(e.observed, format: .dateTime.year().month().day().hour().minute().second())
                            Spacer()
                            if let time = link.confirmed {
                                Text("確認時間")
                                Text(time, format: .dateTime.year().month().day().hour().minute())
                            } else { Text("待確認").foregroundStyle(Theme.accent) }
                        }.font(.caption)
                        Text(verbatim: e.sourceID).font(Theme.mono(10)).textSelection(.enabled).foregroundStyle(.secondary)
                        if let ip = IPv4.parse(e.address.literal) {
                            let note = notes(ip, e.mac)
                            if !note.isEmpty { Text(note).font(.callout) }
                        }
                        Divider()
                    }
                }.padding(.trailing, 8)
            }
        }.padding(.leading, 8)
    }

    private func linkEditor(_ records: [Asset]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(target == nil ? LocalizedStringKey("拆分資產") : "合併資產").font(.title2.bold())
            if let first = book.ledger.links.first(where: { moveIDs.contains($0.id) }), let target {
                Picker("目標設備", selection: Binding(get: { target }, set: { self.target = $0 })) {
                    ForEach(records.filter { $0.id != first.owner }) { r in
                        Text(verbatim: r.name + " · " + String(r.id.uuidString.prefix(8))).tag(r.id)
                    }
                }
            }
            ScrollView {
                ForEach(book.ledger.links.filter { moveIDs.contains($0.id) }) { l in
                    Text(verbatim: l.evidence.address.description + " · " + (l.evidence.mac ?? "—"))
                }
            }.frame(height: 145)
            Text("關聯不會移轉帳密或設備操作授權。").foregroundStyle(Theme.accent)
            HStack {
                Button("取消") { moving = false }
                Spacer()
                Button("確認") {
                    book.change { try $0.move(moveIDs, to: target) }
                    selected = book.ledger.links.first { moveIDs.contains($0.id) }?.owner
                    moving = false
                }
            }
        }.padding(20).frame(width: 460)
    }

    private func attachEditor(_ asset: Asset) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(asset.name).font(.headline)
            TextField("IP 位址", text: $address).formRow("IP 位址")
            TextField("MAC", text: $mac).formRow("MAC")
            TextField("介面", text: $adapter).formRow("介面")
            TextField("資產編號", text: $number).formRow("資產編號")
            HStack {
                Button("取消") { attaching = false }
                Spacer()
                Button("確認") {
                    guard let parsed = DeviceAddress(address) else { return }
                    let e = AssetEvidence(source: .manual, sourceID: UUID().uuidString, address: parsed,
                                          mac: mac, adapter: adapter, observed: Date(), name: asset.name, assetNumber: number)
                    book.change { try $0.associate(e, with: asset.id) }
                    attaching = false
                }.disabled(DeviceAddress(address) == nil || (!mac.isEmpty && NetScan.normalizeMAC(mac) == nil))
            }
        }.padding(20).frame(width: 430).textFieldStyle(.roundedBorder)
    }

    private func differences(_ plan: [ExpectedAsset]) -> some View {
        let differences = book.ledger.differences(plan, snapshot: snapshots.last)
        return VStack(alignment: .leading) {
            if let latest = snapshots.last {
                Text(latest.name + " · " + latest.time.formatted()).foregroundStyle(.secondary)
            } else { Text("缺資料") }
            if plan.isEmpty { Text("請匯入預期清單。").foregroundStyle(Theme.accent) }
            ScrollView {
                LazyVStack(alignment: .leading) {
                    ForEach(differences) { d in
                        HStack {
                            Text(d.expected?.number ?? "—").frame(width: 100, alignment: .leading)
                            Text(d.expected?.address.description ?? "—").frame(maxWidth: .infinity, alignment: .leading)
                            Image(systemName: "arrow.right")
                            VStack(alignment: .leading) {
                                Text(d.actual?.evidence.address.description ?? "—")
                                Text(d.actual?.evidence.mac ?? "—").font(Theme.mono(11)).foregroundStyle(.secondary)
                            }.frame(maxWidth: .infinity, alignment: .leading)
                            Text(d.status.title).foregroundStyle(d.status == .matched ? Color.green : Theme.accent)
                                .frame(width: 110, alignment: .trailing)
                        }.padding(8).contentShape(Rectangle()).onTapGesture {
                            if let link = d.actual { selected = link.owner; compare = false }
                        }
                        Divider()
                    }
                }
            }
        }
    }
}
