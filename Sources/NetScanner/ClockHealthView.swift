import ScannerCore
import SwiftUI

struct ClockHealthView: View {
    let model: AppModel
    let search: String
    private var watch: ClockWatch { model.clockHealth }
    @State private var host = ""
    @State private var limit = "10"
    @State private var continuous = false
    @State private var selected: UUID?
    @State private var error = ""
    private var threshold: Double { Double(limit) ?? 0 }
    private var valid: Bool {
        ServiceHost.valid(host) && threshold.isFinite && (0.1...60000).contains(threshold)
    }

    var body: some View {
        let all = watch.log.value
        let visible = all.reversed().filter { search.isEmpty || $0.host.localizedCaseInsensitiveContains(search) }
        let current = visible.first { $0.id == selected } ?? visible.first
        VStack(alignment:.leading,spacing:12) {
            PageHeading(command:"ntp",title:String(localized:"時間偏差")) {
                Button("匯出 CSV…") {
                    do { try LocalDocuments.writeCSV(ClockReading.csv(visible),name:"NTP.csv") }
                    catch { self.error = error.localizedDescription }
                }.disabled(visible.isEmpty)
            }
            HStack {
                HStack {
                    TextField("時間來源",text:$host).textFieldStyle(.roundedBorder)
                    Menu {
                        ForEach(Array(Set(all.map(\.host))).sorted(),id:\.self) { name in
                            Button(name) { host = name }
                        }
                    } label: { Image(systemName:"clock.arrow.circlepath") }.fixedSize().disabled(all.isEmpty)
                    Text("UDP 123").font(Theme.mono(11)).foregroundStyle(.secondary)
                    Divider().frame(height:16)
                    Text("門檻")
                    TextField("10",text:$limit).textFieldStyle(.roundedBorder).frame(width:66)
                    Text("ms")
                    Toggle("64 s",isOn:$continuous).toggleStyle(.checkbox).help("每 64 秒量測")
                }.disabled(watch.active != nil)
                if watch.active != nil {
                    Button("停止") { watch.stop() }
                } else {
                    Button(continuous ? LocalizedStringKey("開始監測") : "量測一次") {
                        selected = nil
                        error = ""
                        watch.start(host:host,threshold:threshold,repeatChecks:continuous)
                    }.buttonStyle(AccentButtonStyle()).disabled(!valid || !model.policy.online || watch.log.blocked)
                }
            }
            if !error.isEmpty || !watch.log.error.isEmpty {
                Text(error.isEmpty ? watch.log.error : error).foregroundStyle(Theme.accent)
            }
            if !model.policy.online { Text(SiteMode.offline.detail).foregroundStyle(.secondary) }
            else if !host.isEmpty && !valid { Text("請指定單一來源，門檻為 0.1–60000 ms。").foregroundStyle(Theme.accent) }
            else if let active = watch.active {
                HStack {
                    ProgressView().controlSize(.small)
                    Text(active)
                    if continuous { Text("每 64 秒量測") }
                }
            } else { Text("僅比對指定來源與這台 Mac，不變更系統時間。").foregroundStyle(.secondary) }
            if let current {
                Divider()
                HStack {
                    Text(current.host).font(Theme.mono(14,.semibold)).textSelection(.enabled)
                    Text(current.time.formatted(date:.abbreviated,time:.standard)).font(.caption)
                    Spacer()
                    Text(current.status.title)
                    Text(current.verdict.title).bold().foregroundStyle(tint(current))
                }
                HStack(alignment:.top,spacing:22) {
                    figure(value(current.offset,signed:true),String(localized:"來源減本機（ms）"))
                    figure(value(current.uncertainty),"± ms")
                    figure(value(current.delay),"RTT (ms)")
                    figure(current.stratum.map(String.init) ?? "—","Stratum")
                    figure(value(current.threshold),String(localized:"門檻")+" (ms)")
                }
                Text("正值代表來源較快。估計誤差跨過門檻時，需再量測。").font(.caption).foregroundStyle(.secondary)
                HStack(spacing:3) {
                    ForEach(visible.filter { $0.host == current.host }.prefix(60).reversed()) { item in
                        Button { selected = item.id } label: {
                            Rectangle().fill(tint(item).opacity(item.id == current.id ? 1 : 0.55))
                                .frame(height: item.id == current.id ? 16 : 9)
                        }.buttonStyle(.plain).help(item.time.formatted() + " · " + item.verdict.title)
                            .accessibilityLabel(item.time.formatted() + " · " + item.verdict.title)
                    }
                }
                List(visible,selection:$selected) { item in
                    HStack {
                        VStack(alignment:.leading,spacing:4) {
                            Text(item.host).fontWeight(.semibold).lineLimit(1)
                            Text(item.time.formatted(date:.abbreviated,time:.standard)).font(.caption).foregroundStyle(.secondary)
                        }.frame(maxWidth:.infinity,alignment:.leading)
                        Text(value(item.offset,signed:true) + " ± " + value(item.uncertainty) + " ms").font(Theme.mono(12))
                        Spacer()
                        Text(item.status.title)
                        Text(item.verdict.title).foregroundStyle(tint(item)).frame(minWidth:95,alignment:.trailing)
                    }.padding(.vertical,5).tag(item.id)
                }.listStyle(.plain)
            } else {
                ContentUnavailableView("尚無時間觀測",systemImage:"clock",
                    description:Text("指定授權的 NTP 名稱或 IP，再開始量測。"))
            }
        }.padding(18)
        .onAppear {
            host = watch.active ?? watch.log.value.last?.host ?? ""
            continuous = watch.active != nil && watch.repeating
            if watch.active != nil { limit = String(watch.activeLimit) }
            else if let last = watch.log.value.last { limit = String(last.threshold) }
        }
        #if QA
        .onReceive(NotificationCenter.default.publisher(for:QARunner.clockSelection)) { n in selected = n.object as? UUID }
        #endif
    }

    private func figure(_ number: String, _ name: String) -> some View {
        VStack(alignment:.leading,spacing:5) {
            Text(number).font(Theme.mono(26,.bold)).lineLimit(1).minimumScaleFactor(0.55).help(number)
            Text(name).font(.caption).foregroundStyle(.secondary)
        }.frame(maxWidth:.infinity,alignment:.leading)
    }
    private func value(_ number: Double?, signed: Bool = false) -> String {
        guard let number else { return "—" }
        return (signed && number > 0 ? "+" : "") + number.formatted(.number.precision(.fractionLength(0...3)))
    }
    private func tint(_ item: ClockReading) -> Color {
        switch item.verdict {
        case .pass: .green
        case .missing: .secondary
        default: Theme.accent
        }
    }
}
