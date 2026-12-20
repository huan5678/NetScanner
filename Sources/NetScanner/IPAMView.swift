import ScannerCore
import SwiftUI

private extension AddressState {
    var color: Color {
        switch self {
        case .observed: .green
        case .reserved: .blue
        case .historical: .yellow
        case .unknown: .secondary
        case .conflict: Theme.accent
        case .special: .gray
        }
    }
    var mark: String {
        switch self {
        case .observed: "●"
        case .reserved: "◆"
        case .historical: "?"
        case .unknown: "·"
        case .conflict: "!"
        case .special: "×"
        }
    }
}

struct IPAMView: View {
    let model: AppModel
    let search: String
    @State private var entry = ""
    @State private var subnet: IPv4Subnet?
    @State private var plans: [String: AddressPlan] = [:]
    @State private var inventory: IPInventory?
    @State private var snapshots: [ScanSnapshot] = []
    @State private var page = 0
    @State private var focus: UInt32?
    @State private var grid = true
    @State private var editing = false
    @State private var removal: AddressReservation?
    @State private var importing = false
    @State private var rows: [AddressPlan.Preview] = []
    @State private var first = ""
    @State private var last = ""
    @State private var purpose = ""
    @State private var dhcp = false
    @State private var error = ""
    @State private var blocked = false

    private var file: SiteFile<[String:AddressPlan]> {
        SiteFile(base: model.storageBase, siteID: model.site.id, name: "addressPlans")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            PageHeading(command: "ipam", title: String(localized: "位址規劃")) {
                Menu("CSV") {
                    Button("匯入 CSV…") { loadCSV() }
                    Button("匯出 CSV") {
                        guard let inventory else { return }
                        do { try LocalDocuments.writeCSV(inventory.plan.export(site: model.site, subnet: inventory.subnet), name: "address-plan.csv") }
                        catch { self.error = error.localizedDescription }
                    }.disabled(inventory?.plan.ranges.isEmpty != false)
                }.fixedSize().disabled(inventory == nil || blocked || entry != subnet?.cidr)
                Button("保留範圍…") {
                    guard let subnet else { return }
                    first = IPv4.string(focus.flatMap { subnet.hosts.contains($0) ? $0 : nil } ?? subnet.hosts.lowerBound)
                    last = first
                    purpose = ""
                    dhcp = false
                    editing = true
                }.disabled(inventory == nil || blocked || entry != subnet?.cidr)
            }
            HStack {
                TextField("IPv4 / CIDR", text: $entry, prompt: Text(verbatim: "192.0.2.0/24"))
                    .font(Theme.mono(16,.bold)).textFieldStyle(.roundedBorder).frame(width: 265).onSubmit(calculate)
                Button("試算") { calculate() }.buttonStyle(AccentButtonStyle())
                if !plans.isEmpty {
                    Menu("已存網段") {
                        ForEach(plans.keys.sorted(), id: \.self) { key in Button(key) { entry = key; calculate() } }
                    }.fixedSize()
                }
                Spacer()
                Picker("顯示", selection: $grid) {
                    Text("網格").tag(true)
                    Text("表格").tag(false)
                }.pickerStyle(.segmented).labelsHidden().frame(width: 145)
            }
            if !error.isEmpty { Text(error).foregroundStyle(Theme.accent) }
            if let inventory {
                overview(inventory)
                HStack(alignment: .top, spacing: 14) {
                    addresses(inventory)
                    Divider()
                    ScrollView { evidence(inventory) }.frame(width: 215)
                }
            }
        }.padding(20)
        .task {
            do {
                plans = try file.load() ?? [:]
                snapshots = try await model.refreshAssets()
                let sample = snapshots.last?.targets.min() ?? model.sortedHosts.first?.ipValue
                entry = plans.keys.sorted().first ?? sample.map { IPv4.string($0) + "/24" } ?? "192.0.2.0/24"
                calculate()
            } catch { self.error = error.localizedDescription; blocked = true }
        }
        .onChange(of: search) { if let value = IPv4.parse(search) { jump(value) } }
        .alert("移除保留範圍？", isPresented: Binding(get: { removal != nil }, set: { if !$0 { removal = nil } }), presenting: removal) { item in
            Button("取消", role: .cancel) {}
            Button("移除", role: .destructive) {
                guard var plan = inventory?.plan else { return }
                plan.ranges.removeAll { $0.id == item.id }
                update(plan)
            }
        } message: { item in Text(verbatim: IPv4.string(item.first) + " – " + IPv4.string(item.last)) }
        .sheet(isPresented: $editing) { reservation }
        .sheet(isPresented: $importing) { importPreview }
        #if QA
        .onReceive(NotificationCenter.default.publisher(for: QARunner.ipamTable)) { _ in grid.toggle() }
        .onReceive(NotificationCenter.default.publisher(for: QARunner.ipamFocus)) { _ in jump(IPv4.parse("192.0.2.21")!) }
        #endif
    }

    private func calculate() {
        guard let parsed = IPv4Subnet(entry) else {
            error = String(localized: "請輸入 IPv4/CIDR 或 IPv4/遮罩。")
            inventory = nil; subnet = nil
            return
        }
        subnet = parsed
        entry = parsed.cidr
        page = 0
        focus = parsed.hosts.lowerBound
        update(plans[parsed.cidr] ?? AddressPlan(), persist: false)
    }

    private func update(_ plan: AddressPlan, persist: Bool = true) {
        guard let subnet, !model.retired, !blocked else { return }
        do {
            try plan.validate(subnet)
            let result = IPInventory(subnet: subnet, plan: plan, siteID: model.site.id, snapshots: snapshots,
                                     expected: model.assets.ledger.expected)
            if persist {
                var copy = plans
                copy[subnet.cidr] = plan
                try file.save(copy)
                plans = copy
            }
            inventory = result
            error = ""
        } catch { self.error = error.localizedDescription }
    }

    private func jump(_ ip: UInt32) {
        guard let subnet, (subnet.network...subnet.last).contains(ip) else { return }
        page = Int((ip - subnet.network)/256)
        focus = ip
    }

    private func rate(_ n: UInt64, _ total: UInt64) -> String {
        WindowResult.format(Double(n) * 100 / Double(total)) + "%"
    }

    private func overview(_ data: IPInventory) -> some View {
        let s = data.subnet
        let observed = UInt64(data.observed.count)
        return VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 18) {
                metric("位址", "\(s.total)")
                metric("可配置", "\(s.capacity)")
                metric("配置率", rate(data.configured,s.capacity))
                metric("觀測使用率", data.baseline == nil ? "—" : rate(observed,s.capacity))
                Spacer()
                Picker("有效天數", selection: Binding(get: { data.plan.retention }, set: { n in
                    var plan = data.plan
                    plan.retention = n
                    update(plan)
                })) {
                    ForEach([7,30,90], id: \.self) { Text(verbatim: String($0)).tag($0) }
                }.fixedSize()
            }
            Text(verbatim: "\(IPv4.string(s.mask))  ·  \(IPv4.string(s.hosts.lowerBound)) – \(IPv4.string(s.hosts.upperBound))  ·  \(data.configured)/\(s.capacity)  ·  " +
                 (data.baseline == nil ? "—" : "\(observed)/\(s.capacity)")).font(Theme.mono(12))
            HStack {
                if let reference = data.reference {
                    Picker("比對基準", selection: Binding(get: { reference.id }, set: { id in
                        var plan = data.plan
                        plan.baseline = id
                        update(plan)
                    })) {
                        ForEach(data.choices) { item in
                            Text(item.name + " · " + item.time.formatted()).tag(item.id)
                        }
                    }.frame(maxWidth: 190)
                }
                Text("完整基準")
                if let base = data.baseline {
                    Text(base.time, format: .dateTime.year().month().day().hour().minute())
                    if data.stale { Text("已過期").foregroundStyle(Theme.accent) }
                } else { Text("缺資料").foregroundStyle(Theme.accent) }
                Spacer()
                Text("不可比快照")
                Text(verbatim: "\(data.excluded)")
            }.font(.caption)
        }
    }

    private func metric(_ title: LocalizedStringKey, _ value: String) -> some View {
        VStack(alignment: .leading) {
            Text(value).font(Theme.mono(23,.bold)).lineLimit(1).minimumScaleFactor(0.65)
            Text(title).font(.caption).foregroundStyle(.secondary)
        }
    }

    private func addresses(_ data: IPInventory) -> some View {
        let subnet = data.subnet
        let ips = subnet.page(page)
        return VStack(alignment: .leading) {
            HStack {
                Text(verbatim: ips.first.map(IPv4.string) ?? "—").font(Theme.mono(12))
                Spacer()
                Button { page -= 1; focus = subnet.page(page).first } label: { Image(systemName: "chevron.left") }.disabled(page == 0)
                Text(verbatim: "\(page + 1) / \(subnet.pages)").monospacedDigit()
                Button { page += 1; focus = subnet.page(page).first } label: { Image(systemName: "chevron.right") }.disabled(page + 1 >= subnet.pages)
            }
            ScrollView {
                if grid {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(minimum: 16), spacing: 3), count: 16), spacing: 3) {
                        ForEach(ips, id: \.self) { ip in
                            let state = data.state(ip)
                            Button { focus = ip } label: {
                                Text(verbatim: "\(ip & 255)").font(Theme.mono(11, .semibold)).lineLimit(1).minimumScaleFactor(0.7)
                                    .frame(maxWidth: .infinity, minHeight: 23)
                                    .background(state.color.opacity(state == .unknown ? 0.07 : 0.28), in: RoundedRectangle(cornerRadius: 4))
                                    .overlay(RoundedRectangle(cornerRadius: 4).stroke(focus == ip ? Color.primary : Color.clear))
                            }.buttonStyle(.plain).help(IPv4.string(ip) + " · " + state.title)
                                .accessibilityLabel(IPv4.string(ip) + " · " + state.title)
                        }
                    }.padding(2)
                } else {
                    LazyVStack {
                        ForEach(ips, id: \.self) { ip in
                            let state = data.state(ip)
                            Button { focus = ip } label: {
                                HStack {
                                    Text(IPv4.string(ip)).font(Theme.mono(12))
                                    Spacer()
                                    Text(state.title).foregroundStyle(state.color)
                                    Text(data.history[ip]?.last?.host.mac ?? "—").font(Theme.mono(11))
                                }.padding(6).background(focus == ip ? Color.secondary.opacity(0.18) : .clear)
                            }.buttonStyle(.plain)
                        }
                    }
                }
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 110), alignment: .leading)]) {
                ForEach(AddressState.allCases, id: \.self) { state in
                    Text(state.mark + " " + state.title).foregroundStyle(state.color).font(.caption)
                }
            }
        }
    }

    private func evidence(_ data: IPInventory) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if let ip = focus {
                Text(IPv4.string(ip)).font(Theme.mono(17,.bold))
                Text(data.state(ip).title).foregroundStyle(data.state(ip).color)
                if data.design.contains(ip) { Text("預期配置") }
                Text("未觀測不代表可用，配置前請人工確認。").font(.caption).foregroundStyle(.secondary)
                ForEach(model.assets.ledger.links.filter { $0.evidence.address.literal == IPv4.string(ip) }, id: \.id) { link in
                    Text(verbatim: link.evidence.name + " · " + String(link.owner.uuidString.prefix(8)))
                }
                ForEach(Array((data.history[ip] ?? []).reversed().enumerated()), id: \.offset) { _, record in
                    Text(record.time, format: .dateTime.year().month().day().hour().minute().second())
                    Text(verbatim: (record.host.mac ?? "—") + " · " + String(record.snapshot.uuidString.prefix(8))).font(Theme.mono(11))
                    if !record.comparable { Text("無法判斷").foregroundStyle(.secondary) }
                }
            }
            Divider()
            Text("保留範圍").font(.headline)
            ForEach(data.plan.ranges) { r in
                Button { jump(r.first) } label: {
                    Text(verbatim: IPv4.string(r.first) + " – " + IPv4.string(r.last))
                }.buttonStyle(.link)
                HStack {
                    Text(verbatim: (r.dhcp ? "DHCP · " : "") + r.purpose)
                    Spacer()
                    Button("移除") { removal = r }.controlSize(.small)
                }
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private var reservation: some View {
        let item = AddressReservation(first: first, last: last, dhcp: dhcp, purpose: purpose)
        return VStack(alignment: .leading, spacing: 12) {
            Text("保留範圍").font(.title2.bold())
            TextField("起始位址", text: $first).formRow("起始位址")
            TextField("結束位址", text: $last).formRow("結束位址")
            TextField("用途", text: $purpose).formRow("用途")
            Toggle("DHCP", isOn: $dhcp)
            if !error.isEmpty { Text(error).foregroundStyle(Theme.accent) }
            HStack {
                Button("取消") { editing = false; error = "" }
                Spacer()
                Button("儲存") {
                    guard var plan = inventory?.plan, let item else { return }
                    plan.ranges.append(item)
                    update(plan)
                    if error.isEmpty { jump(item.first); editing = false }
                }.disabled(item == nil)
            }
        }.padding(20).frame(width: 425).textFieldStyle(.roundedBorder)
    }

    private func loadCSV() {
        guard let subnet else { return }
        do {
            guard let text = try LocalDocuments.readCSV() else { return }
            rows = try AddressPlan.review(text, site: SiteCatalog.shared.current, subnet: subnet)
            importing = true
        } catch { self.error = error.localizedDescription }
    }

    private var importPreview: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("匯入預覽").font(.title2.bold())
            Text("確認後將以清單取代本網段的保留範圍。")
            ScrollView {
                LazyVStack(alignment: .leading) {
                    ForEach(rows) { row in
                        Text(verbatim: "\(row.id) · " + row.description)
                        if let problem = row.problem { Text(problem).foregroundStyle(Theme.accent) }
                        Divider()
                    }
                }
            }
            HStack {
                Button("取消") { importing = false }
                Spacer()
                Button("確認") {
                    guard var plan = inventory?.plan else { return }
                    plan.ranges = rows.compactMap(\.item)
                    update(plan)
                    if error.isEmpty { importing = false }
                }.disabled(rows.contains { $0.problem != nil } || rows.isEmpty)
            }
        }.padding(20).frame(width: 580, height: 440)
    }
}
