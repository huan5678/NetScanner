import ScannerCore
import SwiftUI

struct DiagnosticsView: View {
    @Bindable var model: Diagnostics
    let site: Site
    let search: String
    let archive: EvidenceArchive
    @State private var draft: DiagnosticList?
    @State private var selected = DiagnosticCheck.route
    @State private var exportError = ""
    private var list: DiagnosticList { model.selected }
    private var busy: Bool { model.active != nil }
    private var records: [DiagnosticRecord] { model.records }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            PageHeading(command: "check", title: String(localized: "網路診斷")) {
                if busy {
                    Button("取消檢查", systemImage: "stop.fill") { model.cancel() }
                } else {
                    Button {
                        selected = .route
                        model.start()
                    } label: {
                        Label(records.isEmpty ? LocalizedStringKey("開始檢查") : "重新檢查", systemImage: "play.fill")
                    }.buttonStyle(AccentButtonStyle()).disabled(!SiteCatalog.shared.policy.online)
                }
            }
            HStack {
                Picker("檢查清單", selection: Binding(get: { list.id }, set: { id in
                    if let next = model.lists.first(where: { $0.id == id }) { model.select(next) }
                })) {
                    ForEach(model.lists) { item in Text(verbatim: item.name).tag(item.id) }
                }.labelsHidden().frame(maxWidth: 210)
                Button("編輯") { draft = list }.disabled(busy)
                Button("新增清單") { draft = DiagnosticList() }.disabled(busy)
                Spacer()
                if let record = records.first { Text(record.time.formatted(date: .omitted, time: .standard)).foregroundStyle(.secondary) }
                if !busy && !records.isEmpty {
                    SaveEvidenceButton(archive: archive) {
                        ReportEvidence(siteID: site.id, kind: .diagnostics, source: list.target,
                                       time: records[0].time, readings: records.map {
                            .init([.local, .gateway].contains($0.id) ? "" : $0.condition, value: Double($0.milliseconds),
                                  unit: "ms", status: $0.status, time: $0.time, check: $0.id)
                        }, dnsName: list.dns)
                    }
                }
                Button("匯出 CSV…") { export() }.disabled(busy || records.isEmpty)
            }
            HStack {
                Text(list.offline ? LocalizedStringKey("離線案場") : "一般網路")
                Text(verbatim: [list.dns, list.target, list.port.isEmpty ? "" : "TCP " + list.port]
                    .filter { !$0.isEmpty }.joined(separator: " · ")).lineLimit(1)
                Spacer()
                Text("只檢查指定目標，不變更路由。")
            }.font(.callout).foregroundStyle(.secondary)
            if !exportError.isEmpty { Text(exportError).foregroundStyle(Theme.accent) }
            if !busy && records.isEmpty {
                ContentUnavailableView {
                    Label("檢查清單", systemImage: "checklist")
                } description: {
                    Text("可只檢查本機，或按「編輯」指定 DNS 名稱、IPv4 目標與 TCP 服務。")
                } actions: {
                    Button("編輯檢查清單") { draft = list }
                }
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        let path = records.first { $0.id == .route }
                        HStack {
                            Text(verbatim: list.target.isEmpty ? "IPv4" : list.target).font(Theme.mono(22, .bold))
                            Spacer()
                            Text(verbatim: path?.result ?? "—").foregroundStyle(.secondary)
                        }
                        DiagnosticMap(data: model.evidence, list: list, records: records, selection: $selected)
                        checks
                        if let record = records.first(where: { $0.id == selected }) {
                            HStack(alignment: .top, spacing: 24) {
                                VStack(alignment: .leading, spacing: 6) {
                                    HStack {
                                        Text(record.id.title).bold()
                                        Text(record.status.title).foregroundStyle(record.status.tint)
                                    }
                                    Text(verbatim: record.result).textSelection(.enabled)
                                    Text(verbatim: record.time.formatted(date: .abbreviated, time: .standard) + " · \(record.milliseconds) ms")
                                        .font(.caption).foregroundStyle(.secondary)
                                }.frame(maxWidth: .infinity, alignment: .leading)
                                VStack(alignment: .leading, spacing: 6) {
                                    Text("檢查條件").bold()
                                    Text(verbatim: record.condition)
                                    if record.suggestion != "—" { Text(record.suggestion).foregroundStyle(.secondary) }
                                }.frame(maxWidth: .infinity, alignment: .leading)
                            }
                        } else if busy { ProgressView().controlSize(.small) }
                    }
                }
            }
        }
        .padding(24)
        .onChange(of: list.id) { exportError = "" }
        .sheet(item: $draft) { value in
            DiagnosticEditor(value: value, lists: model.lists) { model.select($0) }
        }
        .onChange(of: model.active) {
            if !busy {
                selected = records.first(where: { [.failed,.timeout,.uncertain,.cancelled].contains($0.status) })?.id
                    ?? (list.target.isEmpty ? .local : .route)
            }
        }
    }

    private var checks: some View {
        let items = DiagnosticCheck.allCases.filter { check in
            let r = records.first { $0.id == check }
            return search.isEmpty || [check.title, check.condition(list), r?.status.title ?? "", r?.result ?? ""]
                .joined(separator: " ").localizedCaseInsensitiveContains(search)
        }
        return LazyVGrid(columns: Array(repeating: GridItem(.flexible(minimum: 60), spacing: 6), count: 6), spacing: 6) {
            ForEach(items, id: \.self) { check in
                let record = records.first { $0.id == check }
                Button { selected = check } label: {
                    VStack(spacing: 4) {
                        Text(check.title).font(.callout.weight(.medium)).lineLimit(1).minimumScaleFactor(0.75)
                        Text(record?.status.title ?? (model.active == check ? String(localized: "檢查中") : "—"))
                            .foregroundStyle(record?.status.tint ?? .secondary).font(.caption).lineLimit(1).minimumScaleFactor(0.8)
                    }
                    .padding(.vertical, 7).frame(maxWidth: .infinity)
                    .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 6))
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(selected == check ? Theme.accent : .clear))
                    .contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
        }
    }

    private func export() {
        exportError = ""
        do {
            try saveCSV(name: "diagnostics.csv", header: Diagnostics.csvHeader, rows: model.csvRows(site: site))
        } catch { exportError = error.localizedDescription }
    }
}

private extension DiagnosticStatus {
    var tint: Color {
        switch self {
        case .passed: .green
        case .failed, .timeout, .uncertain: Theme.accent
        default: .secondary
        }
    }
}

private struct DiagnosticEditor: View {
    @Environment(\.dismiss) var dismiss
    @State var value: DiagnosticList
    let lists: [DiagnosticList]
    let save: (DiagnosticList) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("編輯檢查清單").font(.title2.bold())
            Form {
                TextField("名稱", text: $value.name)
                Toggle("離線案場", isOn: $value.offline)
                Text("離線清單略過預設閘道。DNS 使用系統解析器，留白不查詢。").foregroundStyle(.secondary)
                TextField("DNS 名稱", text: $value.dns)
                TextField("目標 IPv4", text: $value.target)
                TextField("TCP 連接埠", text: $value.port)
                Toggle("往返延遲", isOn: $value.ping)
                HStack {
                    TextField("延遲門檻（ms）", value: $value.limit, format: .number.grouping(.never))
                    Stepper("", value: $value.limit, in: 1...60000).labelsHidden()
                }.disabled(!value.ping)
                Text("只接受單一 IPv4 位址。服務連接埠為 1～65535，留白不檢查。").foregroundStyle(.secondary)
            }
            let duplicate = lists.contains { $0.id != value.id && $0.name == value.name.trimmingCharacters(in: .whitespacesAndNewlines) }
            if duplicate { Text("請輸入未使用的名稱。").foregroundStyle(Theme.accent) }
            HStack {
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("儲存") {
                    value.name = value.name.trimmingCharacters(in: .whitespacesAndNewlines)
                    save(value)
                    dismiss()
                }.disabled(!value.valid || duplicate).buttonStyle(AccentButtonStyle())
            }
        }.padding(22).frame(width: 460)
    }
}

private struct DiagnosticMap: View {
    let data: DiagnosticEvidence
    let list: DiagnosticList
    let records: [DiagnosticRecord]
    @Binding var selection: DiagnosticCheck

    private func status(_ check: DiagnosticCheck) -> DiagnosticStatus? {
        records.first { $0.id == check }?.status
    }

    private func node(_ check: DiagnosticCheck, _ title: String, _ detail: String, _ color: Color = .primary) -> some View {
        Button { selection = check } label: {
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: title).font(.callout.bold()).foregroundStyle(color)
                Text(verbatim: detail).font(Theme.mono(11)).foregroundStyle(.secondary)
            }.lineLimit(1).minimumScaleFactor(0.8).padding(.horizontal, 8)
                .frame(maxWidth: .infinity, minHeight: 54, alignment: .leading)
                .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 7))
                .overlay(RoundedRectangle(cornerRadius: 7).stroke(selection == check ? Color.primary : Color.secondary.opacity(0.45)))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).help(title + " · " + detail)
    }

    private func link(_ a: CGPoint, _ b: CGPoint, _ color: Color, _ dash: [CGFloat]) -> some View {
        Path { p in
            p.move(to: a)
            let x = (a.x + b.x) / 2
            p.addLine(to: CGPoint(x: x, y: a.y))
            p.addLine(to: CGPoint(x: x, y: b.y))
            p.addLine(to: b)
        }.stroke(color, style: StrokeStyle(lineWidth: 1.8, dash: dash))
    }

    private var height: CGFloat { CGFloat(max(data.interfaces.count, 2)) * 65 + 14 }

    var body: some View {
        VStack(spacing: 8) {
            HStack {
                Button { selection = .gateway } label: {
                    Text(String(localized: "預設閘道") + "　" + (records.first { $0.id == .gateway }?.result ?? "—"))
                        .font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                }.buttonStyle(.plain)
                Spacer()
            }.padding(.horizontal, 12).padding(.top, 10)
            Divider()
            GeometryReader { g in
                let w = g.size.width
                let mid = height / 2
                let uncertain = status(.route) == .uncertain
                ForEach(data.interfaces.indices, id: \.self) { i in
                    let item = data.interfaces[i]
                    let y = mid + (CGFloat(i) - CGFloat(data.interfaces.count - 1) / 2) * 65
                    let observed = data.path == .observed(item)
                    let estimated = data.path == .estimated(item.device)
                    let color: Color = observed ? .green : uncertain ? Theme.accent : .secondary
                    link(.init(x: w*0.16, y: mid), .init(x: w*0.25, y: y), .secondary, [6,5])
                    if (status(.route) == .passed && (observed || estimated)) || uncertain {
                        link(.init(x: w*0.49, y: y), .init(x: w*0.59, y: mid), color, observed ? [] : uncertain ? [2,5] : [6,5])
                    }
                    node(.local, item.name == item.device ? item.name : item.name + " · " + item.device,
                         item.ip, observed ? .green : .primary)
                        .frame(width: w*0.24).position(x: w*0.37, y: y)
                }
                if !list.port.isEmpty {
                    link(.init(x: w*0.79, y: mid), .init(x: w*0.84, y: mid), status(.service)?.tint ?? .secondary, status(.service) == .passed ? [] : [5,4])
                }
                node(.local, "Mac", "IPv4 · \(data.interfaces.count)").frame(width: w*0.15).position(x: w*0.085, y: mid)
                node(.route, String(localized: "目標路徑"), list.target.isEmpty ? "—" : list.target)
                    .frame(width: w*0.20).position(x: w*0.69, y: mid)
                node(.service, "TCP " + list.port, status(.service)?.title ?? "—", status(.service)?.tint ?? .primary)
                    .frame(width: w*0.15).position(x: w*0.915, y: mid)
            }.frame(height: height)
            Divider()
            HStack(spacing: 18) {
                legend("實際觀測", .green, [])
                legend("推估路徑", .secondary, [6,4])
                legend("無法判斷", Theme.accent, [2,4])
            }.padding(.bottom, 10)
        }
        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(.separator).allowsHitTesting(false))
    }

    private func legend(_ title: LocalizedStringKey, _ color: Color, _ dash: [CGFloat]) -> some View {
        HStack(spacing: 5) {
            link(.init(x: 0, y: 2), .init(x: 24, y: 2), color, dash).frame(width: 24, height: 4)
            Text(title).font(.caption).foregroundStyle(.secondary)
        }
    }
}
