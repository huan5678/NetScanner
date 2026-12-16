import AppKit
import ScannerCore
import SwiftUI

extension QualityBand {
    var tint: Color {
        switch self {
        case .reply: .green
        case .timeout: Theme.accent
        case .sleep: .gray
        case .pause: .purple
        case .inactive: .blue
        case .unsampled: .secondary.opacity(0.25)
        case .legacy: .brown
        }
    }
}

struct AcceptanceTimeline: View {
    let input: ReportInput
    let model: AppModel
    @Binding var draft: ReportDraft
    let results: [UInt32: WindowResult]
    @State private var focus: UInt32?
    @State private var limits = false

    private static let zones: [TimeZone] = {
        let utc = TimeZone(secondsFromGMT: 0)!
        return [utc] + TimeZone.knownTimeZoneIdentifiers.compactMap(TimeZone.init(identifier:)).filter { $0 != utc }
    }()

    private var ips: [UInt32] { Set(input.history.spans.keys).union(draft.qualityIPs).sorted() }

    var body: some View {
        let devices = ips
        let failed = devices.first { draft.qualityIPs.contains($0) && results[$0]?.verdict(draft) == .fail }
        let selected = focus ?? failed ?? devices.first(where: draft.qualityIPs.contains) ?? devices.first
        VStack(alignment: .leading, spacing: 11) {
            controls
            if !draft.validWindow {
                Text("請檢查起訖時間及五項門檻。").foregroundStyle(Theme.accent)
            } else if devices.isEmpty {
                ContentUnavailableView("此時段沒有有效樣本。", systemImage: "clock")
            } else if results.isEmpty {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                summary
                Group {
                    headings
                    Divider()
                    ScrollView {
                        LazyVStack(spacing: 2) {
                            ForEach(Array(devices.enumerated()), id: \.element) { index, ip in
                                if let result = results[ip] { row(ip, index, result, selected == ip) }
                            }
                        }
                    }.frame(minHeight: 85)
                }
                ViewThatFits {
                    HStack(spacing: 14) { legend }
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 116), alignment: .leading)]) { legend }
                }
                if let ip = selected, let result = results[ip] { detail(ip, result) }
            }
        }
    }

    private var controls: some View {
        VStack(alignment: .leading) {
            HStack {
                Text("開始時間")
                SecondPicker(date: $draft.start, zone: draft.zone).fixedSize()
                Text("結束時間")
                SecondPicker(date: $draft.end, zone: draft.zone).fixedSize()
                Spacer()
                Button("驗收門檻…") { limits = true }
                    .popover(isPresented: $limits) {
                        VStack(alignment: .leading, spacing: 12) {
                            Text("驗收門檻").font(.headline)
                            WindowLimits(draft: $draft)
                            if !draft.validWindow { Text("請檢查起訖時間及五項門檻。").foregroundStyle(Theme.accent) }
                        }.padding().frame(width: 360)
                    }
            }.environment(\.timeZone, draft.zone)
            HStack {
                Picker("時區", selection: $draft.zone) {
                    ForEach(Self.zones, id: \.self) { zone in
                        Text(verbatim: zone == Self.zones.first ? "UTC" : zone.identifier).tag(zone)
                    }
                    if !Self.zones.contains(draft.zone) {
                        Text(verbatim: draft.zone.identifier).tag(draft.zone)
                    }
                }.frame(width: 210)
                Button("最近一小時") {
                    draft.end = input.history.latestEnd ?? Date()
                    draft.start = draft.end.addingTimeInterval(-3600)
                }
                Spacer()
                Text("含開始，不含結束").font(.callout).foregroundStyle(.secondary)
            }
        }
    }

    private var summary: some View {
        HStack(spacing: 24) {
            metric(String(draft.qualityIPs.count), String(localized: "納入設備"), .primary)
            ForEach(ReportVerdict.allCases, id: \.self) { status in
                let count = draft.qualityIPs.filter { results[$0]?.verdict(draft) == status }.count
                metric(String(count), status.title, status == .pass ? .green : Theme.accent)
            }
            Spacer()
            Button("全選") { draft.qualityIPs = Set(ips) }
            Button("取消全選") { draft.qualityIPs = [] }
        }
    }

    private func metric(_ value: String, _ title: String, _ color: Color) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(value).font(Theme.mono(28, .bold)).foregroundStyle(color)
            Text(title).foregroundStyle(.secondary)
        }
    }

    private var legend: some View {
        ForEach(QualityBand.allCases, id: \.self) { band in
            HStack(spacing: 4) {
                RoundedRectangle(cornerRadius: 2).fill(band.tint).frame(width: 10, height: 10)
                Text(band.title).font(.caption)
            }
        }
    }

    private var headings: some View {
        let clock = draft.windowClock()
        clock.dateFormat = draft.window.duration >= 86400 ? "MM/dd HH:mm" : "HH:mm:ss"
        return HStack {
            Text("納入設備").frame(width: 175, alignment: .leading)
            HStack {
                Text(clock.string(from: draft.start))
                Spacer()
                Text(clock.string(from: draft.end))
            }.font(Theme.mono(10))
            Text("監測覆蓋率").frame(width: 86)
            Text("掉封包率").frame(width: 80)
            Text("判定").frame(width: 90)
        }.foregroundStyle(.secondary).font(.caption).padding(.horizontal, 8)
    }

    private func row(_ ip: UInt32, _ index: Int, _ r: WindowResult, _ active: Bool) -> some View {
        let included = draft.qualityIPs.contains(ip)
        let host = model.hosts[ip] ?? model.favorites.values.first { $0.ipValue == ip }
        let name = host.map(model.displayName) ?? IPv4.string(ip)
        return HStack {
            HStack {
                Toggle(IPv4.string(ip), isOn: Binding(get: { included }, set: { value in
                    if value { draft.qualityIPs.insert(ip) } else { draft.qualityIPs.remove(ip) }
                    focus = ip
                })).labelsHidden()
                VStack(alignment: .leading) {
                    Text(verbatim: "#\(index+1)  \(name)").bold().lineLimit(1)
                    Text(verbatim: IPv4.string(ip)).font(Theme.mono(11)).foregroundStyle(.secondary)
                }
            }.frame(width: 175, alignment: .leading)
            Canvas { context, size in
                for s in r.segments where s.band != .timeout {
                    let left = s.start.timeIntervalSince(r.range.start) / r.range.duration
                    let length = s.end.timeIntervalSince(s.start) / r.range.duration
                    let rect = CGRect(x: left * size.width, y: 0, width: max(1, length * size.width), height: size.height)
                    context.fill(Path(rect), with: .color(s.band.tint))
                    if s.band == .sleep || s.band == .legacy {
                        var stripes = Path()
                        for x in stride(from: rect.minX, to: rect.maxX, by: 6) {
                            stripes.move(to: CGPoint(x: x, y: 0))
                            stripes.addLine(to: CGPoint(x: x + rect.height/2, y: rect.height))
                        }
                        var clipped = context
                        clipped.clip(to: Path(rect))
                        clipped.stroke(stripes, with: .color(.black.opacity(0.35)), lineWidth: 2)
                    }
                }
                for s in r.segments where s.band == .timeout {
                    let left = s.start.timeIntervalSince(r.range.start) / r.range.duration
                    let length = s.end.timeIntervalSince(s.start) / r.range.duration
                    let rect = CGRect(x: min(size.width-1, left * size.width), y: 0,
                                      width: max(1, length * size.width), height: size.height)
                    context.fill(Path(rect), with: .color(Theme.accent))
                }
            }.frame(height: 21).clipShape(RoundedRectangle(cornerRadius: 4))
            Text(r.values[1]).frame(width: 86)
            Text(r.values[2]).frame(width: 80)
            Text(included ? r.verdict(draft).title : String(localized: "未選取"))
                .foregroundStyle(!included ? Color.secondary : r.verdict(draft) == .pass ? .green : Theme.accent)
                .frame(width: 90)
        }
        .monospacedDigit().padding(8).opacity(included ? 1 : 0.65)
        .background(active ? Color.secondary.opacity(0.18) : Color.clear, in: RoundedRectangle(cornerRadius: 6))
        .contentShape(Rectangle()).onTapGesture { focus = ip }
    }

    private func detail(_ ip: UInt32, _ r: WindowResult) -> some View {
        let clock = draft.windowClock()
        let values = r.values
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(verbatim: IPv4.string(ip)).font(Theme.mono(14, .bold))
                Spacer()
                Text(draft.qualityIPs.contains(ip) ? r.reason(draft) : String(localized: "未選取"))
                    .foregroundStyle(r.verdict(draft) == .pass ? Color.green : Theme.accent)
            }
            HStack(alignment: .top) {
                ForEach(0..<5, id: \.self) { i in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(ReportDraft.metrics[i]).font(.caption)
                        Text(values[i]).font(Theme.mono(16, .bold))
                        Text(draft.limits[i]).foregroundStyle(.secondary)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            Divider()
            HStack {
                Text("監測覆蓋率")
                Text(verbatim: r.durationText)
                Text("逾時")
                Text(verbatim: String(r.count - r.replies))
            }.font(.callout)
            ScrollView {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(Array(r.records(clock).enumerated()), id: \.offset) { _, cells in
                        Text(verbatim: cells.joined(separator: "  ·  "))
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.frame(height: 52).font(.caption).foregroundStyle(.secondary)
        }.padding(12).background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
    }
}

struct WindowLimits: View {
    @Binding var draft: ReportDraft
    var body: some View {
        VStack(spacing: 9) {
            TextField("有效樣本 ≥", value: $draft.minSamples, format: .number).formRow("有效樣本 ≥")
            TextField("監測覆蓋率 ≥ (%)", value: $draft.minCoverage, format: .number).formRow("監測覆蓋率 ≥ (%)")
            TextField("掉封包率 ≤ (%)", value: $draft.lossLimit, format: .number).formRow("掉封包率 ≤ (%)")
            TextField("平均延遲 ≤ (ms)", value: $draft.maxLatency, format: .number).formRow("平均延遲 ≤ (ms)")
            TextField("最長連續失聯 ≤ (s)", value: $draft.maxOutage, format: .number).formRow("最長連續失聯 ≤ (s)")
        }
    }
}

private struct SecondPicker: NSViewRepresentable {
    @Binding var date: Date
    let zone: TimeZone
    final class Coordinator: NSObject {
        var date: Binding<Date>
        init(_ date: Binding<Date>) { self.date = date }
        @objc func changed(_ sender: NSDatePicker) {
            date.wrappedValue = Date(timeIntervalSinceReferenceDate: floor(sender.dateValue.timeIntervalSinceReferenceDate))
        }
    }
    func makeCoordinator() -> Coordinator { Coordinator($date) }
    func makeNSView(context: Context) -> NSDatePicker {
        let picker = NSDatePicker()
        picker.datePickerStyle = .textFieldAndStepper
        picker.datePickerElements = [.yearMonthDay, .hourMinuteSecond]
        picker.target = context.coordinator
        picker.action = #selector(Coordinator.changed(_:))
        return picker
    }
    func updateNSView(_ picker: NSDatePicker, context: Context) {
        context.coordinator.date = $date
        if picker.timeZone != zone { picker.timeZone = zone }
        if picker.dateValue != date { picker.dateValue = date }
    }
}
