import ScannerCore
import SwiftUI

struct DeviceOverviewView: View {
    @Bindable var model: AppModel
    let quality: QualityModel
    let search: String
    @Binding var selection: SidebarItem?
    @State private var error = ""
    @State private var ready = false

    var body: some View {
        let all = model.assets.ledger.assets
        let visible = all.filter { asset in
            if search.isEmpty { return true }
            let fields = [asset.name,asset.number,asset.id.uuidString] + asset.links.flatMap {
                [$0.evidence.address.description,$0.evidence.mac ?? ""]
            }
            return fields.contains { $0.localizedCaseInsensitiveContains(search) }
                || asset.links.contains { link in
                    guard let ip = IPv4.parse(link.evidence.address.description), let host = model.hosts[ip],
                          host.mac == link.evidence.mac else { return false }
                    return model.devices[host].matches(search, host: host)
                }
        }
        let current = visible.first { $0.id == model.overviewID } ?? visible.first
        VStack(alignment: .leading, spacing: 12) {
            PageHeading(command: "360", title: String(localized: "設備總覽")) {
                Button("資產身分") { selection = .assets }
                Button("網路拓樸") { selection = .topology }
            }
            if !error.isEmpty || !model.assets.error.isEmpty {
                Text(error.isEmpty ? model.assets.error : error).foregroundStyle(Theme.accent)
            }
            if !ready { ProgressView().frame(maxWidth: .infinity,maxHeight: .infinity) }
            else if let current, let context = DeviceContext(id: current.id, ledger: model.assets.ledger, siteID: model.site.id) {
                HStack(spacing: 14) {
                    List(visible, selection: Binding(get: { current.id as UUID? }, set: { if let id = $0 { model.overviewID = id } })) { asset in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(asset.name).fontWeight(.semibold).lineLimit(1)
                            Text(asset.number.isEmpty ? asset.addresses.first?.description ?? "—" : asset.number)
                                .font(Theme.mono(12)).foregroundStyle(.secondary).lineLimit(1)
                        }.padding(.vertical, 4).tag(asset.id)
                    }.listStyle(.plain).frame(minWidth: 150, idealWidth: 198, maxWidth: 225)
                    Divider()
                    DeviceSummary(model: model, quality: quality, all: all, context: context, selection: $selection)
                        .id(current.id).frame(minWidth: 440, maxWidth: .infinity)
                }
            } else {
                ContentUnavailableView {
                    Label("沒有符合的設備", systemImage: "rectangle.split.2x1")
                } description: { Text("檢查搜尋條件，或從資產身分確認設備。") }
            }
        }
        .padding(18)
        .task {
            do { _ = try await model.refreshAssets() }
            catch { self.error = error.localizedDescription }
            ready = true
        }
    }
}

private struct DeviceSummary: View {
    let model: AppModel
    let quality: QualityModel
    let all: [Asset]
    let context: DeviceContext
    @Binding var selection: SidebarItem?
    private var asset: Asset { context.asset }

    private var hosts: [ScanHost] {
        asset.addresses.compactMap { address in
            guard let ip = IPv4.parse(address.description), context.addresses[address] != nil else { return nil }
            let record = asset.links.first { $0.evidence.address == address && !$0.candidate }
            var stored = ScanHost(ipValue: ip)
            stored.mac = record?.evidence.mac
            let host = model.hosts[ip] ?? stored
            return context.since(host) == nil ? nil : host
        }
    }

    var body: some View {
        let matched = hosts
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .firstTextBaseline) {
                    Text(asset.name).font(.title.bold()).textSelection(.enabled)
                    Spacer()
                    Text(asset.number).font(Theme.mono(15,.bold))
                }
                Text(asset.id.uuidString).font(Theme.mono(11)).foregroundStyle(.secondary).textSelection(.enabled)
                ForEach(asset.addresses,id: \.self) { address in
                    if let e = asset.links.first(where: { $0.evidence.address == address })?.evidence {
                        HStack {
                            Text(address.description).font(Theme.mono(13,.semibold)).textSelection(.enabled)
                            Text(e.mac ?? "—").font(Theme.mono(11))
                            Spacer()
                            Text(e.source.title).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                if asset.candidate || context.addresses.count != asset.addresses.count {
                    Label("關聯待確認，未合併有疑義的位址紀錄。",systemImage: "exclamationmark.triangle")
                        .foregroundStyle(Theme.accent)
                }
                if matched.isEmpty {
                    Text("沒有可關聯的 IPv4 觀測").foregroundStyle(.secondary)
                }
                ForEach(matched) { h in
                    if let start = context.since(h) {
                        let location = model.devices[h].location
                        if !location.isEmpty { Label(location,systemImage: "mappin") }
                        Divider()
                        HStack {
                            Text("觀測紀錄").font(.headline)
                            Text(h.ip).font(Theme.mono(12))
                            Spacer()
                            Button("連線品質") { quality.selected = h.ipValue; selection = .quality }
                            if model.host(for: h.favoriteKey)?.ip == h.ip {
                                Button("主機頁") { selection = .host(h.favoriteKey) }
                            }
                        }
                        TimelineView(.periodic(from: .now, by: 1)) { tick in
                            readings(h, since: start, now: tick.date)
                        }
                        recentEvents(h, since: start)
                        let alarms = quality.alertCenter.book.value.events.filter {
                            $0.ip == h.ipValue && $0.started >= start && $0.state.unresolved
                        }
                        ForEach(alarms.prefix(3)) { alarm in
                            Button {
                                quality.alertCenter.requested = alarm.id
                                selection = .alertCenter
                            } label: {
                                Label(alarm.source.rawValue + " · " + alarm.state.title,systemImage:"bell.badge")
                            }
                        }
                    }
                }
                upstream
                work
            }.frame(maxWidth: .infinity, alignment: .leading).padding(.trailing, 8)
        }
    }

    @ViewBuilder private var upstream: some View {
        let graph = TopologyGraph(assets: all, wires: model.topology.graph.wires, now: Date())
        let wires = graph.wires.filter { $0.target == asset.id }
        Divider()
        Text("上游連接").font(.headline)
        if wires.isEmpty { Text("缺資料").foregroundStyle(.secondary) }
        ForEach(wires) { wire in
            let device = all.first { $0.id == wire.port.device }
            Button { model.overviewID = device?.id } label: {
                Label([device?.name ?? "—",wire.port.slot,(graph.states[wire.id] ?? .unknown).title].joined(separator: "  ·  "),
                      systemImage: "arrow.up.left")
            }.disabled(device == nil)
            Text(wire.source + " · " + wire.time.formatted()).font(.caption).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var work: some View {
        let projects = model.inspections.state.projects.filter { !context.devices(in: $0).isEmpty }
        Divider()
        HStack {
            Text("巡檢與複驗").font(.headline)
            Spacer()
            Button("巡檢專案") { selection = .inspections }
        }
        if projects.isEmpty { Text("未執行").foregroundStyle(.secondary) }
        ForEach(projects) { project in
            ForEach(context.devices(in: project)) { device in
                Text(project.name + " · " + (project.revisions.last?.title ?? "—")).bold()
                Text(device.tasks.map { $0.kind.title + " · " + $0.status.title }.joined(separator: "  /  "))
                ForEach(project.photos.filter { $0.deviceID == device.id }) { photo in
                    if let image = NSImage(data: photo.jpeg) {
                        HStack {
                            Image(nsImage: image).resizable().scaledToFit().frame(width: 80,height: 56)
                            Text(photo.role.title)
                        }
                    }
                }
            }
        }
    }

    private func trend(_ h: ScanHost) -> ModbusTrend? {
        guard let trend = model.existingSession(h.favoriteKey)?.modbus.trend, let source = trend.source,
              source.siteID == context.siteID, source.hostKey == model.site.key(h.favoriteKey), source.ip == h.ip else { return nil }
        return trend
    }

    @ViewBuilder private func recentEvents(_ h: ScanHost, since: Date) -> some View {
        let windows = quality.schedule.windows.filter { $0.targets.contains(h.ipValue) && $0.until >= since }
        let changes = (quality.history.notes + quality.history.breaks).filter { $0.ip == h.ipValue && $0.time >= since }
        let outages = quality.history.spans[h.ipValue]?.filter { $0.start >= since && $0.state == .down } ?? []
        let events = trend(h)?.events.filter { $0.start >= since } ?? []
        DisclosureGroup("近期事件與維護") {
            VStack(alignment: .leading, spacing: 6) {
                if windows.isEmpty && changes.isEmpty && events.isEmpty && outages.isEmpty {
                    Text("缺資料").foregroundStyle(.secondary)
                }
                ForEach(windows.suffix(3)) { w in
                    Text(w.mode.title + " · " + w.start.formatted() + " – " + w.until.formatted() + " · " + w.reason)
                }
                ForEach(changes.sorted { $0.time > $1.time }.prefix(5)) { c in Text(c.time.formatted() + " · " + c.text) }
                ForEach(outages.suffix(5),id: \.start) { span in
                    Text("Ping · " + span.start.formatted() + " · " + FieldMeasurement.Quality.offline.title)
                }
                ForEach(events.suffix(5)) { event in
                    Text("Modbus · " + event.start.formatted() + " · " + event.status.title)
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder private func readings(_ host: ScanHost, since: Date, now: Date) -> some View {
        let ip = host.ipValue
        let samples = (quality.samples[ip] ?? []).suffix(12).filter { $0.t >= since }
        let pings = samples.isEmpty ? quality.history.recent(ip, since: since) : samples
        let session = model.existingSession(host.favoriteKey)
        let defs = model.metrics.saved.devices[host.favoriteKey] ?? []
        VStack(alignment: .leading, spacing: 10) {
            measurement("Ping", "ms", pings.map { ($0.t,$0.rtt) }, pings.last?.interval ?? quality.interval,
                        now, tracked: quality.targets.contains(ip), timeout: true)
            if defs.isEmpty { empty("SNMP") }
            ForEach(defs) { def in
                let monitor = session?.snmp.metrics
                let valid = monitor?.device == model.site.key(host.favoriteKey) + "|" + host.ip
                let points = valid ? (monitor?.series[def.id]?.points ?? []).suffix(12).filter { $0.time >= since } : []
                measurement("SNMP · " + def.name,def.unit,points.map { ($0.time,$0.value) },monitor?.interval ?? 5,
                            now,tracked: monitor?.running == true)
            }
            if let trend = trend(host), let source = trend.source {
                ForEach(Array(trend.addresses.prefix(6)),id: \.self) { address in
                    let index = trend.addresses.firstIndex(of: address) ?? 0
                    let label = session?.modbus.labels[address]
                    let reads = trend.reads.suffix(12).filter { $0.t >= since }
                    measurement("Modbus · \(source.unit)/\(address) " + (label?.name ?? ""),label?.unit ?? "",
                                reads.map { ($0.t,$0.value(index,label: label)) },source.interval,now,tracked: true,
                                cycles: session?.modbus.freshnessCycles ?? 3)
                }
            } else { empty("Modbus") }
        }
    }

    private func empty(_ title: String) -> some View {
        HStack { Text(title).bold(); Spacer(); Text("未監測").foregroundStyle(.secondary) }
    }

    private func measurement(_ name: String, _ unit: String, _ samples: [(Date,Double?)], _ interval: Double,
                             _ now: Date, tracked: Bool, timeout: Bool = false, cycles: Int = 3) -> some View {
        let latest = samples.last
        let value = latest?.1
        let state: FieldMeasurement.Quality = latest == nil ? (tracked ? .missing : .unmonitored)
            : value == nil ? (timeout ? .offline : .missing) : .measured
        let record = FieldMeasurement(source: name, time: latest?.0, value: value, unit: unit,
                                      conditions: "\(interval.formatted()) s × \(cycles)", quality: state,
                                      interval: interval, cycles: cycles)
        let status = record.status(at: now)
        return VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(name).bold()
                Spacer()
                Text(value.map { $0.formatted(.number.precision(.fractionLength(0...3))) + " " + unit } ?? "—")
                    .font(Theme.mono(14,.semibold))
                Text(status.title).foregroundStyle(status == .measured || status == .unmonitored ? Color.secondary : Theme.accent)
            }
            if let latest {
                Text(latest.0.formatted(date: .abbreviated,time: .standard) + "  ·  " + record.conditions)
                    .font(.caption).foregroundStyle(.secondary)
                Text(samples.suffix(6).map { $0.1.map { $0.formatted(.number.precision(.fractionLength(0...2))) } ?? "—" }
                    .joined(separator: "  ›  ")).font(Theme.mono(11)).textSelection(.enabled)
            }
        }
    }
}
