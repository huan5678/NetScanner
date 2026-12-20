import ScannerCore
import SwiftUI

struct ServiceHealthView: View {
    let model: AppModel
    let search: String
    @State private var form = ServiceCheck()
    @State private var continuous = false
    @State private var selected: UUID?
    @State private var error = ""
    private var watch: ServiceWatch { model.services }

    var body: some View {
        let history = watch.log.value
        let visible = history.reversed().filter { row in
            search.isEmpty || [row.check.endpoint,row.check.resolver,row.response].contains { $0.localizedCaseInsensitiveContains(search) }
        }
        let current = visible.first { $0.id == selected } ?? visible.first
        VStack(alignment:.leading,spacing:10) {
            PageHeading(command:"http",title:String(localized:"服務健康")) {
                if let current {
                    Button("套用條件") { form = current.check }.disabled(watch.active != nil)
                    SaveEvidenceButton(archive:model.evidence) { current.evidence(siteID:model.site.id) }
                    Button("匯出 CSV…") {
                        do { try LocalDocuments.writeCSV(export(visible),name:"Service.csv") }
                        catch { self.error = error.localizedDescription }
                    }
                }
            }
            controls
            if !watch.log.error.isEmpty || !error.isEmpty {
                Text(error.isEmpty ? watch.log.error : error).foregroundStyle(Theme.accent)
            }
            if !model.policy.online { Text(SiteMode.offline.detail).foregroundStyle(.secondary) }
            else if !form.endpoint.isEmpty && !form.valid {
                Text(form.kind == .http ? LocalizedStringKey("需要 HTTP(S) 完整網址，排除帳密、查詢和片段。預期狀態為 200–399。") :
                    "請指定名稱、解析器 IP 與相同類型的預期值。").foregroundStyle(Theme.accent)
            } else {
                Text(form.kind == .http ? LocalizedStringKey("GET 僅讀取回應標頭，不跟隨轉址。請勿輸入含機密的路徑。") :
                    "僅向指定解析器查詢。VPN 狀態由操作人員標記。").font(.caption).foregroundStyle(.secondary)
            }
            Divider()
            if let current {
                summary(current,history:history)
                List(visible,selection:$selected) { item in
                    HStack {
                        VStack(alignment:.leading,spacing:3) {
                            Text(item.check.endpoint).lineLimit(1).truncationMode(.middle).help(item.check.endpoint)
                            Text(item.time.formatted(date:.abbreviated,time:.standard) + " · " + item.check.environment.title)
                                .foregroundStyle(.secondary).font(.caption)
                        }.frame(maxWidth:.infinity,alignment:.leading)
                        if item.check.kind != .http { Text(item.check.kind.rawValue).font(Theme.mono(11)) }
                        Text(item.response).lineLimit(1).help(item.response).frame(maxWidth:.infinity,alignment:.leading)
                        Text(ms(item.elapsed)).font(Theme.mono(12)).frame(width:94,alignment:.trailing)
                        verdict(item)
                    }.padding(.vertical,4).tag(item.id)
                }.listStyle(.plain)
            } else {
                ContentUnavailableView("尚無服務紀錄",systemImage:"waveform.path",
                    description:Text("指定已授權的單一服務，核對條件後量測。"))
            }
        }.padding(18)
        .onAppear {
            if let active = watch.active { form = active; continuous = watch.repeating }
            else if let latest = history.last { form = latest.check }
        }
        #if QA
        .onReceive(NotificationCenter.default.publisher(for:QARunner.showDNS)) { _ in
            if let latest = history.last { form = latest.check; selected = latest.id }
        }
        #endif
    }

    private var controls: some View {
        VStack(alignment:.leading,spacing:8) {
            HStack {
                Picker("",selection:Binding(get:{ form.kind },set:{ kind in
                    if kind != form.kind {
                        let reset = (kind == .http) != (form.kind == .http)
                        form.kind = kind
                        if reset { form.endpoint = "" }
                        form.expected = kind == .http ? "200" : ""
                    }
                })) {
                    ForEach(ServiceCheck.Kind.allCases,id:\.self) { Text($0.rawValue).tag($0) }
                }.labelsHidden().pickerStyle(.segmented).frame(width:254)
                TextField(form.kind == .http ? "https://app.example/health" : "app.example",text:$form.endpoint)
                Picker("",selection:$form.environment) {
                    ForEach(ServiceCheck.Environment.allCases,id:\.self) { Text($0.title).tag($0) }
                }.labelsHidden().frame(width:125)
            }.disabled(watch.active != nil)
            if form.kind != .http {
                HStack {
                    Text("解析器")
                    TextField("IP",text:$form.resolver)
                    Text("TTL ≥")
                    TextField("0",value:$form.minimumTTL,format:.number.grouping(.never)).frame(width:84)
                    Text("s")
                }.disabled(watch.active != nil)
            }
            HStack {
                HStack {
                    Text("預期值")
                    TextField(form.kind.rawValue,text:$form.expected)
                    Text("≤")
                    TextField("ms",value:$form.limitMS,format:.number.grouping(.never)).frame(width:65)
                    Text("ms")
                    Toggle("60 s",isOn:$continuous).toggleStyle(.checkbox).help("每 60 秒量測")
                }.disabled(watch.active != nil)
                if watch.active == nil {
                    Button(continuous ? LocalizedStringKey("開始監測") : "量測一次") {
                        selected = nil
                        watch.start(form,repeating:continuous)
                    }.buttonStyle(AccentButtonStyle()).disabled(!form.valid || watch.log.blocked || !model.policy.online)
                } else {
                    ProgressView().controlSize(.small)
                    Button("停止") { watch.stop() }
                }
            }
        }.textFieldStyle(.roundedBorder)
    }

    private func summary(_ sample: ServiceSample,history: [ServiceSample]) -> some View {
        let rule = sample.check
        let matching = history.filter { $0.check.sameService(rule) }
        return VStack(alignment:.leading,spacing:9) {
            HStack {
                Text(rule.endpoint).font(Theme.mono(14,.semibold)).lineLimit(1).truncationMode(.middle).help(rule.endpoint)
                Spacer()
                Text(sample.time.formatted(date:.abbreviated,time:.standard)).font(.caption)
                verdict(sample)
            }
            HStack {
                Text(sample.response).font(Theme.mono(17,.bold)).lineLimit(2).help(sample.response).textSelection(.enabled)
                Spacer()
                Text(rule.kind.rawValue + " = " + rule.expected + " · ≤ \(rule.limitMS) ms").font(.callout)
            }
            if rule.kind == .http {
                HStack(spacing:18) {
                    metric("DNS",sample.lookupMS)
                    metric("TCP",sample.connectMS)
                    metric("TLS",sample.tlsMS)
                    metric("TTFB",sample.firstByteMS)
                    Spacer()
                    if let info = sample.certificate {
                        VStack(alignment:.trailing) {
                            Text(info.issuer).lineLimit(1)
                            Text(info.end,style:.date)
                        }.font(.caption).help(info.fingerprint)
                    }
                }
            } else {
                HStack {
                    Text(rule.resolver).font(Theme.mono(13))
                    Text("TTL ≥ \(rule.minimumTTL) s")
                    Spacer()
                    metric("DNS",sample.lookupMS)
                }
            }
            HStack(spacing:16) {
                Text("同條件可用率").font(.caption)
                ForEach(ServiceCheck.Environment.allCases,id:\.self) { env in
                    let matches = matching.filter { $0.check.environment == env }
                    if let rate = ServiceSample.availability(matches) {
                        Text(env.title+"  "+rate.formatted(.number.precision(.fractionLength(0...1)))+"% (\(matches.count))")
                            .font(.callout.monospacedDigit())
                    }
                }
            }
        }
    }

    private func metric(_ label: String,_ value: Double?) -> some View {
        VStack(alignment:.leading,spacing:3) {
            Text(ms(value)).font(Theme.mono(14,.semibold))
            Text(label).font(.caption).foregroundStyle(.secondary)
        }
    }
    private func verdict(_ sample: ServiceSample) -> some View {
        Text(sample.passed ? LocalizedStringKey("通過") : "未通過")
            .fontWeight(.semibold).foregroundStyle(sample.passed ? .green : Theme.accent)
    }
    private func ms(_ number: Double?) -> String {
        number.map { $0.formatted(.number.precision(.fractionLength(0...2)))+" ms" } ?? "—"
    }
    private func export(_ samples: [ServiceSample]) -> [[String]] {
        var rows = [[String(localized:"時間"),String(localized:"服務健康"),"URL / DNS",String(localized:"解析器"),"VPN",
                     String(localized:"預期值"),"TTL min","ms",String(localized:"結果"),"DNS","TCP","TLS","TTFB",String(localized:"比較結果")]]
        for s in samples {
            let c = s.check
            rows.append([s.time.ISO8601Format(),c.kind.rawValue,c.endpoint,c.resolver,c.environment.title,
                         c.expected,String(c.minimumTTL),String(c.limitMS),s.response,ms(s.lookupMS),ms(s.connectMS),
                         ms(s.tlsMS),ms(s.firstByteMS),s.passed ? DiagnosticStatus.passed.title : DiagnosticStatus.failed.title])
        }
        return rows
    }
}
