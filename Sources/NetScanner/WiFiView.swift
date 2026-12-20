import Charts
import CoreLocation
import ScannerCore
import SwiftUI

struct WiFiView: View {
    let model: AppModel
    let quality: QualityModel
    let search: String
    private var watch: WirelessWatch { model.wifi }
    @State private var selected: UUID?
    @State private var eventsOnly = false
    @State private var clearing = false

    var body: some View {
        let history = watch.history.readings
        let rows = history.reversed().filter { row in
            (!eventsOnly || row.event != nil || row.routeChanged) &&
                (search.isEmpty || [row.ssid,row.bssid,row.route,row.event?.title,row.state.title,row.adapter]
                    .compactMap { $0 }.contains { $0.localizedCaseInsensitiveContains(search) })
        }
        let current = rows.first { $0.id == selected } ?? rows.first
        VStack(alignment:.leading,spacing:11) {
            PageHeading(command:"wifi",title:String(localized:"Wi-Fi 品質")) {
                Button("清除紀錄…") { clearing = true }.disabled(history.isEmpty)
                if watch.running { Button("停止") { watch.stop() } }
                else {
                    Button("開始監測") { selected = nil; watch.start(quality:quality) }
                        .buttonStyle(AccentButtonStyle()).disabled(!quality.online || watch.blocked)
                }
            }
            HStack {
                Toggle("記錄 SSID 與 BSSID", isOn:Binding(get:{ watch.includeNames },set:{ watch.setNames($0) }))
                Spacer()
                Picker("Ping",selection:Binding(get:{ watch.pingIP },set:{ watch.pingIP = $0 })) {
                    Text("未監測").tag(nil as UInt32?)
                    ForEach(quality.targets,id:\.self) { ip in Text(IPv4.string(ip)).tag(ip as UInt32?) }
                }.frame(width:218)
                Toggle("僅事件",isOn:$eventsOnly).toggleStyle(.checkbox)
            }
            if !watch.error.isEmpty { Text(watch.error).foregroundStyle(Theme.accent) }
            if !quality.online { Text(SiteMode.offline.detail).foregroundStyle(.secondary) }
            if watch.denied {
                Text("未取得定位權限，仍可檢視可用的訊號資料。").foregroundStyle(Theme.accent)
            } else {
                Text("每 5 秒記錄本機連線。讀取網路識別碼需定位權限，不記錄座標。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let current {
                Divider()
                HStack {
                    Text(current.ssid ?? current.state.title).font(.title3.bold()).lineLimit(1)
                    Text(current.bssid ?? "—").font(Theme.mono(12)).textSelection(.enabled)
                    Spacer()
                    Text(current.time.formatted(date:.abbreviated,time:.standard)).font(.caption)
                    if selected != nil { Button("回到最新") { selected = nil } }
                }
                HStack(spacing:14) {
                    metric("RSSI · dBm",current.rssi)
                    metric(String(localized:"雜訊") + " · dBm",current.noise)
                    metric("SNR · dB",current.snr)
                    metric(String(localized:"頻道"),current.channel)
                    metric(String(localized:"頻寬")+" · MHz",current.width)
                    metric("PHY · Mbps",current.rate)
                }
                if let i = history.firstIndex(where:{ $0.id == current.id }) {
                    chart(Array(history[max(0,i-100)..<min(history.count,i+21)]),focus:current)
                }
                HStack {
                    Label(current.adapter ?? "—",systemImage:"wifi")
                    Label(current.route ?? "—",systemImage:"arrow.triangle.branch").lineLimit(1)
                    Spacer()
                    Text("Ping " + (current.pingIP.map(IPv4.string) ?? "—") + " · " + latency(current))
                        .help(current.pingTime?.formatted(date:.numeric,time:.standard) ?? "—")
                }.font(.caption).foregroundStyle(.secondary)
                List(rows,selection:$selected) { row in
                    HStack {
                        Text(row.time.formatted(date:.omitted,time:.standard)).font(Theme.mono(12)).frame(width:103,alignment:.leading)
                        Text(row.event?.title ?? row.state.title).lineLimit(1)
                            .foregroundStyle(row.event == nil ? Color.primary : Theme.accent)
                        if row.routeChanged { Image(systemName:"arrow.triangle.branch").help("路由變更") }
                        Spacer()
                        Text(row.bssid ?? "—").font(Theme.mono(11))
                        Text(row.rssi.map { "\($0) dBm" } ?? "—").frame(width:84,alignment:.trailing)
                        Text(latency(row)).frame(width:85,alignment:.trailing)
                    }.padding(.vertical,4).tag(row.id)
                }.listStyle(.plain)
            } else {
                ContentUnavailableView("沒有符合的 Wi-Fi 紀錄",systemImage:"wifi",
                    description:Text("開始監測或調整篩選。只觀察目前的連線。"))
            }
        }.padding(18)
        .confirmationDialog("清除本案場的 Wi-Fi 紀錄並停止監測？",isPresented:$clearing) {
            Button("清除紀錄",role:.destructive) { watch.clear(); selected = nil }
            Button("取消",role:.cancel) {}
        }
        #if QA
        .onReceive(NotificationCenter.default.publisher(for:QARunner.wifiMode)) { n in
            watch.demo(n.object as? Int ?? 0)
            selected = nil
        }
        #endif
    }

    private func metric<T: BinaryInteger>(_ label: String,_ value: T?) -> some View {
        figure(label,value.map { String($0) } ?? "—")
    }
    private func metric(_ label: String,_ value: Double?) -> some View {
        figure(label,value?.formatted(.number.precision(.fractionLength(0...1))) ?? "—")
    }
    private func figure(_ label: String,_ value: String) -> some View {
        VStack(alignment:.leading,spacing:3) {
            Text(value).font(Theme.mono(22,.bold)).lineLimit(1).minimumScaleFactor(0.65)
            Text(label).font(.caption).foregroundStyle(.secondary)
        }.frame(maxWidth:.infinity,alignment:.leading)
    }
    private func latency(_ row: WirelessReading) -> String {
        guard row.pingTime != nil else { return "—" }
        return row.ping.map { $0.formatted(.number.precision(.fractionLength(0...1)))+" ms" } ?? String(localized:"逾時")
    }

    private struct SignalPoint: Identifiable {
        let row: WirelessReading
        let segment: Int
        var id: UUID { row.id }
    }

    private func chart(_ readings: [WirelessReading], focus: WirelessReading) -> some View {
        var segment = 0
        let points = readings.map { item -> SignalPoint in
            if item.rssi == nil || item.event == .gap { segment += 1 }
            return SignalPoint(row:item,segment:segment)
        }
        return Chart(points) { point in
            let row = point.row
            if let value = row.rssi {
                LineMark(x:.value("時間",row.time),y:.value("RSSI",value),series:.value("段",point.segment))
                    .foregroundStyle(Color.secondary)
            }
            if row.event != nil || row.routeChanged || row.id == focus.id {
                RuleMark(x:.value("時間",row.time)).foregroundStyle(row.id == focus.id ? Color.primary : Theme.accent)
            }
        }
        .chartLegend(.hidden)
        .chartYScale(domain:-110 ... -15)
        .frame(height:103)
    }
}
