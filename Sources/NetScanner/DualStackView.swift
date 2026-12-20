import SwiftUI
import ScannerCore

struct DualStackView: View {
    let model: AppModel
    let search: String
    @State private var assetID: UUID?
    @State private var linkID: UUID?
    @State private var editor = false
    @State private var newDevice = false
    @State private var name = ""
    @State private var address = ""
    @State private var rotate = false
    @State private var mask = true
    @State private var repeatChecks = false
    @State private var confirming = false
    @State private var error = ""
    @State private var showHistory = false
    @State private var snapshots: [ScanSnapshot] = []
    @State private var pdf: Data?
    private var log: AddressHistory { model.addressHistory }

    var body: some View {
        let assets = model.assets.ledger.assets.filter { a in
            search.isEmpty || a.name.localizedCaseInsensitiveContains(search) ||
                a.addresses.contains { $0.description.localizedCaseInsensitiveContains(search) }
        }
        let asset = assets.first { $0.id == assetID } ?? assets.first { $0.addressSnapshot != nil } ?? assets.first
        let readings = log.readings.filter { $0.asset == asset?.id }
        VStack(alignment: .leading,spacing: 12) {
            PageHeading(command: "dual", title: String(localized:"雙協定設備")) {
                Button("新增設備…") { newDevice = true; name = ""; address = ""; rotate = false; editor = true }
                    .disabled(log.running)
                Button("加入位址…") { newDevice = false; address = ""; rotate = false; editor = true }
                    .disabled(log.running || asset == nil)
                Menu("匯出") {
                    Button("匯出 CSV") {
                        do { try LocalDocuments.writeCSV(AddressReading.csv(readings,mask:mask), name:"diagnostics.csv") }
                        catch { self.error = error.localizedDescription }
                    }
                    Button("PDF") { render(readings) }
                }.fixedSize().disabled(readings.isEmpty)
            }
            if !error.isEmpty || !log.error.isEmpty || !model.assets.error.isEmpty {
                Text([error,log.error,model.assets.error].filter { !$0.isEmpty }.joined(separator: " · ")).foregroundStyle(Theme.accent)
            }
            if let asset {
                HStack {
                    Picker("設備", selection: Binding(get: { asset.id }, set: { assetID = $0; linkID = nil })) {
                        ForEach(assets) { a in
                            Text(verbatim: a.name + " · " + String(a.id.uuidString.prefix(8))).tag(a.id)
                        }
                    }.frame(maxWidth: 265).disabled(log.running)
                    Spacer()
                    Toggle("歷史", isOn: $showHistory).toggleStyle(.button)
                    Toggle("匯出時遮蔽位址與介面",isOn:$mask)
                }
                if showHistory {
                    history(asset,readings)
                } else {
                    HStack(alignment:.top,spacing:14) {
                        addressList(asset).frame(width:225)
                        Divider()
                        if let link = active(asset) {
                            target(asset, link, readings.filter { $0.address == link.evidence.address })
                        }
                    }
                }
            } else {
                ContentUnavailableView("雙協定設備", systemImage: "network", description: Text("新增指定設備，或從資產身分選擇設備並加入位址。"))
            }
        }
        .padding(20)
        .task {
            do { snapshots = try await model.refreshAssets() }
            catch { self.error = error.localizedDescription }
        }
        .onDisappear { log.stop() }
        .onChange(of: search) { log.stop() }
        .sheet(isPresented: $editor) { form(asset) }
        .sheet(isPresented: Binding(get: { pdf != nil }, set: { if !$0 { pdf = nil } })) {
            if let pdf {
                VStack {
                    ReportPreview(data: pdf)
                    HStack {
                        Button("完成") { self.pdf = nil }
                        Spacer()
                        Button("儲存 PDF…") {
                            Task {
                                do { _ = try await ReportPDF.save(pdf, panel: NSSavePanel(), allowed: { self.pdf == pdf && !model.retired }) }
                                catch { self.error = error.localizedDescription }
                            }
                        }
                    }
                }.padding(20).frame(width: 725,height: 615)
            }
        }
        #if QA
        .onReceive(NotificationCenter.default.publisher(for: QARunner.dualHistory)) { _ in showHistory.toggle() }
        .onReceive(NotificationCenter.default.publisher(for: QARunner.dualPDF)) { _ in if pdf == nil { render(readings) } else { pdf = nil } }
        #endif
    }

    private func active(_ asset: Asset) -> AssetLink? {
        asset.activeLinks.first { $0.id == linkID } ??
        asset.activeLinks.first { $0.evidence.address.family == .v6 && !$0.evidence.address.linkLocal } ?? asset.activeLinks.first
    }

    private func addressList(_ asset: Asset) -> some View {
        let current = active(asset)
        return ScrollView {
            VStack(alignment:.leading,spacing:10) {
                ForEach(asset.activeLinks) { link in
                    let e = link.evidence
                    Button { linkID = link.id } label: {
                        VStack(alignment:.leading,spacing:5) {
                            Text(verbatim: e.address.family == .v6 ? "IPv6" : "IPv4").bold()
                            Text(verbatim:e.address.description).font(Theme.mono(12))
                            Text(link.candidate ? String(localized:"待確認") : e.source.title).font(.caption).foregroundStyle(.secondary)
                        }.frame(maxWidth:.infinity,alignment:.leading).padding(10)
                            .background(current?.id == link.id ? Color.secondary.opacity(0.16) : .clear,in:RoundedRectangle(cornerRadius:8))
                    }.buttonStyle(.plain).disabled(log.running)
                }
            }
        }
    }

    private func target(_ asset: Asset, _ link: AssetLink, _ list: [AddressReading]) -> some View {
        let addr = link.evidence.address
        let latest = list.last
        let stats = AddressStats(list)
        let ambiguous = model.assets.ledger.links.contains {
            $0.owner != asset.id && $0.replacedBy == nil && $0.evidence.address == addr && !$0.candidate
        }
        return ScrollView {
            VStack(alignment:.leading,spacing:12) {
                Text(verbatim:addr.description).font(Theme.mono(19,.bold)).lineLimit(2).minimumScaleFactor(0.75).textSelection(.enabled)
                if link.candidate || ambiguous { Text("請先核對資產身分。").foregroundStyle(Theme.accent) }
                HStack {
                    Toggle("每 5 秒取樣",isOn:$repeatChecks).disabled(log.running)
                    Spacer()
                    if log.running {
                        Button("停止") { log.stop() }
                    } else {
                        Button("檢查指定目標…") { confirming = true }
                            .disabled(!model.policy.online || !addr.singleTarget || link.candidate || ambiguous)
                            .buttonStyle(AccentButtonStyle())
                    }
                }
                Divider()
                if let latest {
                    Text(latest.status.title).foregroundStyle(latest.status == .reply ? Color.green : Theme.accent).bold()
                    Text(latest.time, format: .dateTime.year().month().day().hour().minute().second())
                    HStack(spacing: 18) {
                        metric("往返延遲", latest.latency.map { WindowResult.format($0) + " ms" } ?? "—")
                        metric("掉封包率", stats.loss.map { WindowResult.format($0) + "%" } ?? "—")
                        metric("平均延遲", stats.mean.map { WindowResult.format($0) + " ms" } ?? "—")
                    }
                    HStack(spacing:2) {
                        ForEach(list.suffix(60)) { sample in
                            Rectangle().fill(sample.status == .reply ? Color.green : sample.status == .timeout ? Theme.accent : .secondary)
                                .frame(height:14).help(sample.time.formatted() + " · " + sample.result)
                        }
                    }
                    Text("本機路由").font(.headline)
                    LabeledContent("介面",value:latest.route ?? "—")
                    LabeledContent("下一跳",value:latest.gateway ?? "—")
                    Text("路由查詢顯示本機選擇的出口，不代表完整實體路徑。").font(.caption).foregroundStyle(.secondary)
                    Divider()
                    ForEach(list.suffix(12).reversed()) { reading in readingRow(reading) }
                } else { Text("未取樣").foregroundStyle(.secondary) }
            }.frame(maxWidth:.infinity,alignment:.leading).padding(.trailing,8)
        }.alert("確認指定目標",isPresented:$confirming) {
            Button("取消", role:.cancel) {}.keyboardShortcut(.defaultAction)
            Button("確認") {
                guard !model.retired, !ambiguous, !link.candidate else { return }
                log.start(addr,asset:asset.id,policy:model.policy,repeatChecks:repeatChecks)
            }
        } message: {
            Text(verbatim: addr.description + "\n" + (repeatChecks ? String(localized:"每 5 秒取樣") : String(localized:"單次檢查")) +
                 "\n" + String(localized:"僅限已授權目標。"))
        }
    }

    private func metric(_ name: LocalizedStringKey, _ value: String) -> some View {
        VStack(alignment:.leading,spacing:4) {
            Text(value).font(Theme.mono(20,.bold)).lineLimit(1).minimumScaleFactor(0.65)
            Text(name).font(.caption)
        }
    }

    private func readingRow(_ reading: AddressReading) -> some View {
        HStack {
            Text(reading.time, format: .dateTime.month().day().hour().minute().second())
            Text(reading.route ?? "—")
            Spacer()
            Text(reading.result).monospacedDigit()
        }.font(.callout)
    }

    private func history(_ asset: Asset, _ readings: [AddressReading]) -> some View {
        ScrollView {
            LazyVStack(alignment:.leading,spacing:10) {
                Text("位址紀錄").font(.headline)
                ForEach(asset.links) { link in
                    HStack {
                        Text(verbatim:link.evidence.address.description).font(Theme.mono(12))
                        Spacer()
                        if link.replacedBy != nil { Text("已輪替").foregroundStyle(.secondary) }
                        Text(link.evidence.observed, format:.dateTime.year().month().day().hour().minute())
                    }
                }
                Divider()
                if snapshots.count >= 2 {
                    Text("施工前後").font(.headline)
                    AddressComparisonView(before:snapshots[snapshots.count-2],after:snapshots[snapshots.count-1], assetID:asset.id)
                    Divider()
                }
                Text("連線品質").font(.headline)
                ForEach(readings.reversed()) { reading in
                    Text(verbatim:reading.source(mask:false)).font(Theme.mono(11))
                    readingRow(reading)
                    Divider()
                }
            }
        }
    }

    private func form(_ asset: Asset?) -> some View {
        let parsed = DeviceAddress(address)
        let old = asset.flatMap(active)
        let canReplace = !newDevice && old?.evidence.address.family == .v6 && parsed?.family == .v6
        let duplicate = parsed.map { value in model.assets.ledger.links.contains {
            $0.replacedBy == nil && $0.evidence.address == value && !$0.candidate
        } } ?? false
        return VStack(alignment:.leading,spacing:12) {
            Text(newDevice ? String(localized:"新增設備…") : asset?.name ?? "—").font(.title2.bold())
            if newDevice { TextField("名稱",text:$name) }
            TextField("IP 位址", text:$address,prompt:Text(verbatim:"fe80::21%en0"))
            Text(verbatim: String(localized: "鏈路本地位址須附介面。") + "  fe80::21%en0").foregroundStyle(.secondary)
            if duplicate { Text("重複位址").foregroundStyle(Theme.accent) }
            if canReplace {
                Toggle("取代選取的暫時位址並保留歷史",isOn:$rotate)
                if rotate { Text(verbatim:old?.evidence.address.description ?? "") }
            }
            HStack {
                Button("取消") { editor = false }
                Spacer()
                Button("確認") {
                    guard let parsed, !model.retired else { return }
                    let name = self.name
                    var chosen: UUID?
                    model.assets.change { ledger in
                        if newDevice {
                            chosen = try ledger.addManual(name:name,address:parsed)
                        } else if let asset {
                            let evidence = AssetEvidence(source:.manual,sourceID:UUID().uuidString,address:parsed,
                                                         adapter:parsed.scope ?? "",observed:Date(),name:asset.name,assetNumber:asset.number)
                            try ledger.associate(evidence,with:asset.id,replacing:canReplace && rotate ? old?.id : nil)
                            chosen = asset.id
                        }
                    }
                    if model.assets.error.isEmpty {
                        assetID = chosen
                        linkID = model.assets.ledger.links.last?.id
                        editor = false
                        showHistory = false
                    }
                }.disabled(parsed?.singleTarget != true || duplicate || (newDevice && name.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty))
            }
        }.padding(20).frame(width:480).textFieldStyle(.roundedBorder)
    }

    private func render(_ readings: [AddressReading]) {
        let input = ReportInput(site:model.site,snapshots:[],evidence:[],history:.init(),addresses:readings)
        var draft = input.initial()
        draft.includeAddressDiagnostics = true
        draft.sections = []
        if !mask { draft.masks.remove(.ip) }
        do { pdf = try ReportPDF.render(AcceptanceReport(input,draft),logo:nil) }
        catch { self.error = error.localizedDescription }
    }
}

struct AddressComparisonView: View {
    let before: ScanSnapshot
    let after: ScanSnapshot
    var assetID: UUID?

    var body: some View {
        if let changes = AddressSnapshot.compare(before,after) {
            VStack(alignment:.leading) {
                HStack {
                    Text(before.name).bold().frame(maxWidth:.infinity,alignment:.leading)
                    Text(after.name).bold().frame(maxWidth:.infinity,alignment:.leading)
                    Text("判定").frame(width:120)
                }
                ForEach(changes.filter { assetID == nil || assetID == $0.id }) { change in
                    HStack {
                        Text(change.before?.text ?? "—").frame(maxWidth:.infinity,alignment:.leading)
                        Text(change.after?.text ?? "—").frame(maxWidth:.infinity,alignment:.leading)
                        Text(change.title).frame(width:120)
                    }.font(Theme.mono(12)).textSelection(.enabled)
                    Divider()
                }
            }
        } else { Text("無法比較").foregroundStyle(.secondary) }
    }
}
