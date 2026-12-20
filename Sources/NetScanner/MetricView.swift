import ScannerCore
import SwiftUI
import UserNotifications

@MainActor @Observable final class MetricLibrary {
    private let file: SiteFile<MetricStore>
    private(set) var saved = MetricStore()
    var error = ""
    private var blocked = false

    init(siteID: String, base: URL) {
        file = SiteFile(base: base, siteID: siteID, name: "metrics")
        do { saved = try file.load() ?? MetricStore() }
        catch { self.error = error.localizedDescription; blocked = true }
    }

    func change(_ edit: (inout MetricStore) -> Void) {
        guard !blocked else { return }
        var next = saved
        edit(&next)
        do { try file.save(next); saved = next; error = "" }
        catch { self.error = error.localizedDescription }
    }
}

@MainActor @Observable final class MetricSession {
    var visible = false
    var power = false
    var interval = 5.0
    private(set) var catalog = MetricCatalog([])
    private(set) var time: Date?
    private(set) var device: String?
    private(set) var series: [UUID:MetricSeries] = [:]
    private(set) var running = false
    private(set) var invalid: Set<UUID> = []
    var message = ""

    func reset() {
        time = nil
        device = nil
        catalog = MetricCatalog([])
        invalid = []
        series = [:]
        message = ""
    }

    func capture(_ rows: [WalkRow], key: String, time: Date) {
        reset()
        catalog = MetricCatalog(rows.map { SNMPVarBind(oid: $0.oid, value: $0.value) })
        self.time = time
        device = key
    }

    func clearSeries(_ id: UUID) {
        series[id] = nil
        invalid.remove(id)
    }

    func record(_ definitions: [DeviceMetric], values: [OID: SNMPValue], at t: Date, muted: Bool) -> [String] {
        let uptime: UInt32? = if case .timeTicks(let value) = values[MetricCatalog.uptime] { value } else { nil }
        var alerts = [String]()
        for metric in definitions {
            guard !invalid.contains(metric.id), let binding = catalog.resolve(metric) else { continue }
            let value = binding.checked(values)
            if let key = binding.identityOID, let received = values[key], received.display != binding.name || value == nil && values[binding.oid] != nil {
                invalid.insert(metric.id)
                series[metric.id] = nil
                continue
            }
            let alert = series[metric.id, default: MetricSeries()].record(value, at: t, definition: metric,
                                                                        interval: interval, uptime: uptime, muted: muted)
            if alert { alerts.append(metric.name) }
        }
        return alerts
    }

    func observe(_ definitions: [DeviceMetric], host: ScanHost, model: AppModel, session: HostSession, key: String) async {
        let policy = model.policy
        let credentials = session.snmp.creds
        let original = model.site.key(host.favoriteKey) + "|" + host.ip
        guard device == original, !definitions.isEmpty, !running else { return }
        let quality = Monitoring.shared.quality
        let ip = host.ipValue
        let catalog = catalog
        let includeUptime = catalog.values[MetricCatalog.uptime] != nil
        running = true
        message = ""
        series = [:]
        defer { running = false }
        while !Task.isCancelled && policy.online && !model.retired {
            guard let current = model.host(for: key), current.ipValue == ip, current.favoriteKey == host.favoriteKey,
                  session.snmp.canUse(account: model.account(for: key)), session.snmp.creds == credentials,
                  device == original, quality.site.id == model.site.id else { reset(); return }
            let mode = quality.schedule.mode(ip, at: Date())
            if mode == .pause {
                message = MaintenanceMode.pause.title
                for d in definitions { series[d.id]?.interrupt() }
                try? await Task.sleep(for: .seconds(1))
                continue
            }
            let bindings = definitions.filter { !invalid.contains($0.id) }.compactMap { catalog.resolve($0) }
            guard !bindings.isEmpty else { message = String(localized: "請重新核對資料列身分。"); return }
            let task = Task.detached(priority: .utility) { () throws -> [OID:SNMPValue] in
                try Task.checkCancellation()
                let client = try SNMPClient(host: ip, credentials: credentials, retries: 0)
                var values = [OID:SNMPValue]()
                for binding in bindings {
                    try Task.checkCancellation()
                    let requested = binding.fields
                    if let batch = try? client.get(requested) {
                        for vb in batch where requested.contains(vb.oid) { values[vb.oid] = vb.value }
                    }
                }
                if includeUptime && values[MetricCatalog.uptime] == nil {
                    try Task.checkCancellation()
                    if let observed = try? client.get([MetricCatalog.uptime]).first, observed.oid == MetricCatalog.uptime {
                        values[observed.oid] = observed.value
                    }
                }
                return values
            }
            let values = await withTaskCancellationHandler(operation: { try? await task.value }, onCancel: { task.cancel() })
            guard !Task.isCancelled, policy.online, !model.retired, device == original,
                  model.host(for: key)?.favoriteKey == host.favoriteKey,
                  model.host(for: key)?.ipValue == ip, session.snmp.creds == credentials else { return }
            let t = Date()
            let effective = quality.schedule.mode(ip, at: t)
            if effective != .pause {
                message = values?.isEmpty == false ? "" : String(localized: "讀取失敗")
                let alerts = record(definitions, values: values ?? [:], at: t, muted: effective != nil)
                #if !QA
                if !alerts.isEmpty, quality.alerts.contains(ip), !quality.denied, effective == nil,
                   model.site.id == SiteCatalog.shared.currentID, !Task.isCancelled {
                    let note = UNMutableNotificationContent()
                    note.title = String(localized: "自訂監測") + " · " + model.displayName(host)
                    note.body = String(localized: "已超過告警上限") + " · " + alerts.joined(separator: " · ")
                    note.userInfo = ["qualitySite": model.site.id]
                    do { try await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: note, trigger: nil)) }
                    catch { message = error.localizedDescription }
                }
                #endif
            }
            try? await Task.sleep(for: .seconds(interval))
        }
    }
}

struct MetricView: View {
    let model: AppModel
    let host: ScanHost
    let key: String
    let session: HostSession
    @Bindable var monitor: MetricSession
    @State private var editor: DeviceMetric?
    @State private var editing = false
    @State private var template: MetricTemplate?
    @State private var confirmed = false
    @State private var name = ""
    @State private var saving = false
    @State private var authorizing = false
    private var book: MetricLibrary { model.metrics }
    private var device: String { model.site.key(host.favoriteKey) + "|" + host.ip }
    private var definitions: [DeviceMetric] { book.saved.devices[host.favoriteKey] ?? [] }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Picker("顯示", selection: $monitor.power) {
                    Text("自訂監測").tag(false)
                    Text("PoE").tag(true)
                }.pickerStyle(.segmented).frame(maxWidth: 225).labelsHidden()
                Spacer()
                if !monitor.power {
                    Menu("同型範本") {
                        Button("儲存為範本…") { name = ""; saving = true }.disabled(definitions.isEmpty)
                        ForEach(book.saved.templates) { t in
                            Button(t.name) { confirmed = false; template = t }
                        }
                    }.fixedSize().disabled(session.busy)
                    Button("新增監測…") { editor = nil; editing = true }.disabled(session.busy || monitor.device != device)
                }
            }
            if let time = monitor.time, monitor.device == device {
                HStack {
                    Text("來源")
                    Text("SNMP Walk")
                    Text(time, format: .dateTime.month().day().hour().minute().second())
                    Spacer()
                    if !monitor.power {
                        Picker("間隔", selection: $monitor.interval) {
                            ForEach([5.0,10,30,60], id: \.self) { Text(verbatim: "\(Int($0)) s").tag($0) }
                        }.frame(width: 115).disabled(session.busy)
                        Button("開始監看") { authorizing = true }.disabled(!model.policy.online || session.busy ||
                            !session.snmp.canUse(account: model.account(for: key)) || definitions.isEmpty)
                    }
                }.font(.caption).controlSize(.small)
                if !book.error.isEmpty || !monitor.message.isEmpty { Text(book.error.isEmpty ? monitor.message : book.error).foregroundStyle(Theme.accent) }
                if monitor.power { power(time) } else {
                    if definitions.isEmpty {
                        ContentUnavailableView("新增監測…", systemImage: "waveform.path.ecg", description: Text("僅能選取本次已授權讀取的數值。"))
                    } else {
                        ScrollView {
                            LazyVStack(spacing: 9) {
                                ForEach(definitions) { definition in row(definition); Divider() }
                            }
                        }
                    }
                }
            } else {
                ContentUnavailableView("請先完成這台設備的 SNMP Walk。", systemImage: "checkmark.shield")
            }
        }
        .sheet(isPresented: $editing) {
            MetricEditor(catalog: monitor.catalog, existing: editor) { item in
                monitor.clearSeries(item.id)
                book.change { db in
                    var list = definitions
                    if let i = list.firstIndex(where: { $0.id == item.id }) { list[i] = item }
                    else { list.append(item) }
                    db.devices[host.favoriteKey] = list
                }
            }
        }
        .sheet(item: $template) { t in templatePreview(t) }
        .alert("儲存為範本", isPresented: $saving) {
            TextField("名稱", text: $name)
            Button("取消", role: .cancel) {}
            Button("儲存") {
                book.change { $0.templates.append(.init(name: name, model: monitor.catalog.model, definitions: definitions)) }
            }.disabled(name.isEmpty)
        }
        .alert("確認唯讀監測範圍", isPresented: $authorizing) {
            Button("取消", role: .cancel) {}.keyboardShortcut(.defaultAction)
            Button("開始監看") {
                let items = definitions
                session.perform { await monitor.observe(items, host: host, model: model, session: session, key: key) }
            }
        } message: {
            let fields = definitions.compactMap { monitor.catalog.resolve($0) }.flatMap(\.fields)
            let extra = monitor.catalog.values[MetricCatalog.uptime] == nil ? [] : [MetricCatalog.uptime]
            Text(verbatim: host.ip + "\n" + Set(fields + extra).sorted().map(\.description).joined(separator: "\n"))
        }
    }

    private func templatePreview(_ t: MetricTemplate) -> some View {
        let ready = t.verified(in: monitor.catalog, confirmedModel: confirmed)
        return VStack(alignment: .leading, spacing: 12) {
            Text(t.name).font(.title2.bold())
            Text("確認後取代目前監測定義，不會移轉認證資料。")
            ForEach(t.definitions) { d in
                HStack {
                    Text(d.name)
                    Spacer()
                    Text(monitor.catalog.resolve(d)?.oid.description ?? String(localized: "無法判斷"))
                }
            }
            if t.model == nil || monitor.catalog.model == nil {
                Toggle("已核對為相同型號", isOn: $confirmed)
            }
            if ready == nil { Text("請重新核對資料列身分。").foregroundStyle(Theme.accent) }
            HStack {
                Button("取消") { template = nil }
                Spacer()
                Button("套用") {
                    if let ready { book.change { $0.devices[host.favoriteKey] = ready } }
                    template = nil
                }.disabled(ready == nil)
            }
        }.padding(20).frame(width: 460)
    }

    private func row(_ definition: DeviceMetric) -> some View {
        let series = monitor.series[definition.id]
        let bound = monitor.catalog.resolve(definition)
        let valid = bound != nil && !monitor.invalid.contains(definition.id)
        let last = series?.points.last
        return VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(definition.name).font(.headline)
                Text(definition.mode.title).foregroundStyle(.secondary)
                Spacer()
                if series?.breached == true { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.accent) }
                Button("編輯") { editor = definition; editing = true }.disabled(session.busy)
                Button("移除") {
                    book.change { $0.devices[host.favoriteKey]?.removeAll { $0.id == definition.id } }
                }.disabled(session.busy)
            }.controlSize(.small)
            if valid {
                HStack {
                    Text(verbatim: (last?.value.map { ModbusTrend.display($0) } ?? "—") + " " + definition.unit)
                        .font(Theme.mono(19,.bold)).frame(width: 150, alignment: .leading)
                    trend(series?.points ?? [])
                    if let limit = definition.limit { Text(verbatim: "≤ " + ModbusTrend.display(limit)) }
                }
                if let time = last?.time { Text(time, format: .dateTime.hour().minute().second()).font(.caption) }
            } else { Text("請重新核對資料列身分。").foregroundStyle(Theme.accent) }
            Text(verbatim: (bound?.oid ?? definition.oid).description + " · " + definition.type + " · " + (definition.identity ?? ""))
                .font(Theme.mono(11)).foregroundStyle(.secondary).textSelection(.enabled)
        }.padding(.trailing,8)
    }

    private func trend(_ points: [MetricPoint]) -> some View {
        Canvas { context, size in
            let values = points.compactMap(\.value)
            guard let low = values.min(), let high = values.max() else { return }
            var path = Path(), started = false
            for (i,item) in points.enumerated() {
                guard let value = item.value else { started = false; continue }
                let x = Double(i) / Double(max(points.count-1,1)) * size.width
                let y = (size.height-6) * (high == low ? 0.5 : (high-value)/(high-low)) + 3
                let point = CGPoint(x: x, y: y)
                if i > 0 && item.time.timeIntervalSince(points[i-1].time) > monitor.interval * 1.5 { started = false }
                if started { path.addLine(to: point) } else { path.move(to: point) }
                if item.alert || !started { context.fill(Path(ellipseIn: CGRect(x:x-2,y:y-2,width:4,height:4)), with: .color(item.alert ? Theme.accent : .teal)) }
                started = true
            }
            context.stroke(path, with: .color(.teal), lineWidth: 1.75)
        }.frame(height: 40)
    }

    private func power(_ time: Date) -> some View {
        let mapped: [(DeviceMetric,Double)] = definitions.compactMap { d in
            guard d.power != .none, let binding = monitor.catalog.resolve(d),
                  let raw = binding.checked(monitor.catalog.values)?.metricValue else { return nil }
            return (d, raw*d.scale + d.offset)
        }
        let data = PowerSummary(catalog: monitor.catalog, time: time, verified: mapped)
        return ScrollView {
            if data.groups.isEmpty { Text("未取得 PoE 資料").foregroundStyle(.secondary) }
            ForEach(data.groups.keys.sorted(), id: \.self) { key in
                if let group = data.groups[key] {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(verbatim: "PoE · \(key)").font(.headline)
                        HStack(spacing: 24) {
                            watts("額定功率",group.nominal)
                            watts("供電預算",group.budget)
                            watts("實際消耗",group.usage)
                        }
                        ForEach(group.ports.values.sorted { $0.number < $1.number }) { port in
                            Divider()
                            HStack {
                                Text(verbatim: port.id).font(Theme.mono(13,.bold))
                                Text(port.title)
                                Spacer()
                                Text(verbatim: port.watts.map { ModbusTrend.display($0) + " W" } ?? "—")
                            }
                        }
                    }.padding(10)
                }
            }
            Text("來源").font(.caption)
            Text(verbatim: "POWER-ETHERNET-MIB · RFC 3621").foregroundStyle(.secondary)
            ForEach(mapped.map(\.0)) { field in Text(verbatim: field.name + " · " + field.oid.description) }
        }
    }

    private func watts(_ label: LocalizedStringKey, _ n: Double?) -> some View {
        VStack(alignment: .leading) {
            Text(label).font(.caption)
            Text(verbatim: n.map { ModbusTrend.display($0) + " W" } ?? "—").font(Theme.mono(20,.bold))
        }
    }
}

private struct MetricEditor: View {
    let catalog: MetricCatalog
    let existing: DeviceMetric?
    let save: (DeviceMetric) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var draft: DeviceMetric?
    @State private var query = ""
    @State private var threshold = false

    private var fields: [OID] {
        catalog.values.keys.filter { oid in
            (query.isEmpty || oid.description.contains(query) || MIBLibrary.shared.index.name(for: oid).localizedCaseInsensitiveContains(query))
                && catalog.definition(oid, name: "M") != nil
        }.sorted()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("自訂監測").font(.title2.bold())
            Text("僅能選取本次已授權讀取的數值。").foregroundStyle(.secondary)
            TextField("OID", text: $query)
            ScrollView {
                LazyVStack(alignment: .leading) {
                    ForEach(fields, id: \.self) { oid in
                        let name = MIBLibrary.shared.index.name(for: oid)
                        Button {
                            draft = catalog.definition(oid, name: name)
                            threshold = false
                        } label: {
                            HStack {
                                Text(name).lineLimit(1)
                                Spacer()
                                Text(catalog.values[oid]?.display ?? "—").font(Theme.mono(11))
                            }.padding(5).background(draft?.oid == oid ? Color.secondary.opacity(0.15) : .clear)
                        }.buttonStyle(.plain)
                    }
                }
            }.frame(height: 125)
            if let item = Binding($draft) {
                let value = item.wrappedValue
                Text(verbatim: value.oid.description + " · " + value.type + " · " + (value.identity ?? ""))
                    .font(Theme.mono(11)).foregroundStyle(.secondary)
                TextField("名稱", text: item.name).formRow("名稱")
                Picker("取樣方式", selection: item.mode) {
                    ForEach(MetricMode.allCases, id: \.self) { Text($0.title).tag($0) }
                }.pickerStyle(.segmented)
                HStack {
                    TextField("倍率", value: item.scale, format: .number).formRow("倍率")
                    TextField("偏移", value: item.offset, format: .number).formRow("偏移")
                    TextField("單位", text: item.unit).formRow("單位")
                }
                HStack {
                    Toggle("告警上限", isOn: $threshold)
                    if threshold {
                        TextField("告警上限", value: Binding(get: { item.wrappedValue.limit ?? 0 },
                                                          set: { item.wrappedValue.limit = $0 }), format: .number)
                    }
                }.onChange(of: threshold) { if let _ = draft { draft?.limit = threshold ? (value.limit ?? 0) : nil } }
                Picker("PoE", selection: item.power) {
                    ForEach(PowerRole.allCases, id: \.self) { Text($0.title).tag($0) }
                }.onChange(of: value.power) {
                    if value.power != .none { draft?.unit = "W"; draft?.mode = .gauge }
                }
                if value.power != .none {
                    HStack {
                        TextField("供電群組", value: item.group, format: .number.grouping(.never)).formRow("供電群組")
                        if value.power == .portConsumption {
                            TextField("Port", value: item.port, format: .number.grouping(.never)).formRow("Port")
                        }
                    }
                }
            }
            HStack {
                Button("取消") { dismiss() }
                Spacer()
                Button("儲存") {
                    if var draft {
                        if let existing { draft.id = existing.id }
                        save(draft)
                        dismiss()
                    }
                }.disabled(draft?.valid != true || draft.flatMap { catalog.resolve($0) } == nil)
            }
        }.textFieldStyle(.roundedBorder).padding(20).frame(width: 510)
            .onAppear { draft = existing; threshold = existing?.limit != nil }
    }
}
