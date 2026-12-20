import AppKit
import ScannerCore
import SwiftUI
import UniformTypeIdentifiers

extension InspectionStatus {
    var symbol: String {
        switch self {
        case .pass: "checkmark.circle.fill"
        case .fail: "xmark.circle"
        case .missing: "exclamationmark.diamond"
        case .pending: "circle.dashed"
        }
    }
    var color: Color {
        switch self {
        case .pass: .green
        case .pending: .secondary
        default: Theme.accent
        }
    }
}

@MainActor enum LocalDocuments {
    static func readCSV() throws -> String? {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.commaSeparatedText, .plainText]
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let bytes = try file.read(upToCount: 2_000_001) ?? Data()
        guard bytes.count <= 2_000_000, let text = String(data: bytes, encoding: .utf8) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return text
    }

    static func writeCSV(_ rows: [[String]], name: String) throws {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.nameFieldStringValue = name
        guard panel.runModal() == .OK, let url = panel.url else { return }
        try SiteCSV.encode(rows).write(to: url, atomically: true, encoding: .utf8)
    }
}

struct InspectionView: View {
    let model: AppModel
    let search: String
    @Bindable var book: InspectionBook
    private enum Sheet: String, Identifiable {
        case create, copy, device, preview, run, edit
        var id: String { rawValue }
    }
    @State private var sheet: Sheet?
    @State private var focus: UUID?
    @State private var filter: InspectionStatus?
    @State private var incomplete = false
    @State private var report = false
    @State private var versions = false
    @State private var name = ""
    @State private var client = ""
    @State private var ip = ""
    @State private var checks: Set<InspectionKind> = [.latency, .label]
    @State private var rule = InspectionRule()
    @State private var rows: [InspectionImport] = []
    @State private var editing: InspectionDevice?
    @State private var jobs: [InspectionJob] = []
    @State private var authorized = false
    @State private var note = ""

    var body: some View {
        Group {
            if versions {
                RevisionView(book: book, presented: $versions)
            } else if report, let project = book.current {
                VStack(alignment: .leading, spacing: 0) {
                    Button("返回巡檢專案", systemImage: "chevron.left") { report = false }
                        .padding(.leading, 20).padding(.top, 10)
                    AcceptanceView(model: model, quality: Monitoring.shared.quality, inspection: project)
                        .id(project.id)
                }
            } else {
                VStack(alignment: .leading, spacing: 12) {
                    PageHeading(command: "inspect", title: String(localized: "巡檢專案")) {
                        Button("新增專案…") { name = ""; client = ""; sheet = .create }.disabled(book.running)
                        if let project = book.current {
                            Button("複製工作包…") { name = ""; sheet = .copy }.disabled(book.running)
                            Button("工程驗收") { report = true }.disabled(project.tasks.isEmpty || book.running)
                        }
                    }
                    if !book.message.isEmpty { Text(book.message).foregroundStyle(Theme.accent) }
                    if let project = book.current {
                        projectBar(project)
                        HStack {
                            Button("驗收版本") { versions = true }.disabled(book.running || project.tasks.isEmpty)
                            if let last = project.revisions.last { Text(last.title).foregroundStyle(.secondary) }
                            if let plan = project.retest {
                                Text(RevisionType.retest.title + " · " + plan.reason).lineLimit(1).foregroundStyle(Theme.accent)
                            }
                        }
                        summary(project)
                        matrix(project)
                    } else {
                        ContentUnavailableView("新增巡檢專案", systemImage: "checklist",
                                               description: Text("先建立專案，再加入設備與必測項。"))
                    }
                }.padding(20)
            }
        }
        .sheet(item: $sheet) { sheetView($0) }
        .onChange(of: focus) { note = "" }
        .onDisappear { book.cancel() }
        #if QA
        .onReceive(NotificationCenter.default.publisher(for: QARunner.reviewVersions)) { _ in versions = true }
        .onReceive(NotificationCenter.default.publisher(for: QARunner.inspectionMissing)) { _ in
            incomplete = true
            focus = book.current?.tasks.first { $0.status == .pending }?.id
        }
        #endif
    }

    private func projectBar(_ project: InspectionProject) -> some View {
        HStack {
            Picker("專案", selection: Binding(get: { project.id }, set: {
                book.select($0); filter = nil; incomplete = false; focus = nil
            })) {
                ForEach(book.state.projects) { p in Text(verbatim: p.name).tag(p.id) }
            }.labelsHidden().frame(maxWidth: 225).disabled(book.running)
            Text(verbatim: project.client + " · v\(project.conditionVersion)").lineLimit(1).foregroundStyle(.secondary)
            Spacer()
            if book.running {
                ProgressView().controlSize(.small)
                Button("取消") { book.cancel() }
            } else {
                if project.interrupted { Text("已中止").foregroundStyle(Theme.accent) }
                Menu("加入設備") {
                    Button("手動新增…") { ip = ""; name = ""; sheet = .device }
                    Button("匯入 CSV…") {
                        do {
                            guard let csv = try LocalDocuments.readCSV() else { return }
                            rows = try InspectionImport.preview(csv, site: SiteCatalog.shared.current, existing: project.devices)
                            sheet = .preview
                        } catch { book.message = error.localizedDescription }
                    }
                    Button("匯出 CSV") {
                        do { try LocalDocuments.writeCSV([["site","ip","name"]] + project.devices.map { [model.site.id, $0.ip, $0.name] }, name: "inspection.csv") }
                        catch { book.message = error.localizedDescription }
                    }.disabled(project.devices.isEmpty)
                    Divider()
                    ForEach(model.sortedHosts) { host in
                        Button(model.displayName(host)) { ip = host.ip; name = model.displayName(host); sheet = .device }
                            .disabled(project.devices.contains { $0.ip == host.ip })
                    }
                }.fixedSize().disabled(!project.revisions.isEmpty)
                Button("預覽並續做…") { preview(project.pending) }
                    .buttonStyle(AccentButtonStyle()).disabled(!model.policy.online || project.pending.isEmpty)
            }
        }
    }

    private func summary(_ project: InspectionProject) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 18) {
                Button { filter = nil; incomplete = false } label: {
                    metric(project.tasks.count, String(localized: "必測項"), .primary)
                }
                ForEach(InspectionStatus.allCases, id: \.self) { status in
                    Button { filter = filter == status ? nil : status; incomplete = false; focus = nil } label: {
                        metric(project.count(status), status.title, status.color)
                            .underline(filter == status)
                    }
                }
                Spacer()
                Toggle("僅待辦", isOn: Binding(get: { incomplete }, set: { incomplete = $0; filter = nil; focus = nil }))
                    .toggleStyle(.checkbox)
            }.buttonStyle(.plain)
            ProgressView(value: Double(project.count(.pass)), total: Double(max(1,project.tasks.count))).tint(.green)
        }
    }

    private func metric(_ number: Int, _ label: String, _ color: Color) -> some View {
        VStack(alignment: .leading) {
            Text(verbatim: String(number)).font(Theme.mono(30, .bold)).foregroundStyle(color)
            Text(label).font(.caption)
        }
    }

    private func visible(_ t: InspectionTask) -> Bool {
        if let filter { return t.status == filter }
        return !incomplete || t.status != .pass
    }

    private func matrix(_ project: InspectionProject) -> some View {
        let list = project.devices.filter { d in
            (search.isEmpty || d.name.localizedCaseInsensitiveContains(search) || d.ip.contains(search)) && d.tasks.contains(where: visible)
        }
        let tasks = list.flatMap(\.tasks).filter(visible)
        let selected = tasks.first { $0.id == focus } ?? tasks.first { $0.status != .pass } ?? tasks.first
        return HStack(alignment: .top, spacing: 12) {
            ScrollView([.vertical, .horizontal]) {
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 0) {
                        Text("設備").frame(width: 150, alignment: .leading)
                        ForEach(InspectionKind.allCases, id: \.self) { kind in
                            Text(kind.title).frame(width: 98).lineLimit(2)
                        }
                    }.font(.caption).foregroundStyle(.secondary).padding(9).background(.quaternary)
                    ForEach(list) { device in
                        HStack(spacing: 0) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(device.name).bold().lineLimit(1).help(device.name)
                                Text(device.ip).font(Theme.mono(11)).foregroundStyle(.secondary)
                            }.frame(width: 150, alignment: .leading)
                            ForEach(InspectionKind.allCases, id: \.self) { kind in
                                if let task = device.tasks.first(where: { $0.kind == kind }), visible(task) {
                                    Button { focus = task.id } label: {
                                        Label(task.status.title, systemImage: task.status.symbol)
                                            .foregroundStyle(task.status.color).frame(width: 98, height: 34)
                                            .contentShape(Rectangle()).background(selected?.id == task.id ? Color.secondary.opacity(0.2) : .clear,
                                                                                 in: RoundedRectangle(cornerRadius: 6))
                                    }.buttonStyle(.plain)
                                } else { Text("—").foregroundStyle(.secondary).frame(width: 98) }
                            }
                        }.padding(9)
                        Divider()
                    }
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
            if let selected, let device = list.first(where: { $0.tasks.contains(selected) }) {
                Divider()
                ScrollView { detail(project, device, selected) }.frame(width: 230)
            }
        }
    }

    private func detail(_ project: InspectionProject, _ device: InspectionDevice, _ task: InspectionTask) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(device.name).font(.title3.bold())
            Text(device.ip).font(Theme.mono(12))
            Button("修改必測項…") {
                editing = device
                checks = Set(device.tasks.map(\.kind))
                rule = device.tasks.first(where: { $0.samples.isEmpty })?.rule ?? InspectionRule()
                sheet = .edit
            }.disabled(book.running || !project.revisions.isEmpty)
            Divider()
            Text(task.kind.title).font(.headline)
            Text(task.rule.text(task.kind))
            if let previous = task.carriedStatus {
                Label(String(localized:"前次結果") + " · " + previous.title,systemImage:"arrow.uturn.backward")
                    .foregroundStyle(Theme.accent)
            }
            Label(task.status.title, systemImage: task.status.symbol).foregroundStyle(task.status.color)
            if !project.allows(task.id) {
                Text("已凍結").font(.caption).foregroundStyle(.secondary)
            } else if task.kind.automatic {
                Button("重新量測…") { preview(project.jobs.filter { $0.task == task.id }) }
                    .disabled(book.running || !model.policy.online)
            } else {
                TextField("工程備註", text: $note).textFieldStyle(.roundedBorder)
                Menu("記錄檢查結果") {
                    ForEach([InspectionStatus.pass,.fail,.missing], id: \.self) { result in
                        Button(result.title) {
                            book.edit { try $0.record(.init(status: result, rule: task.rule, note: note), for: task.id) }
                            note = ""
                        }
                    }
                }.disabled(book.running)
            }
            Divider()
            Text("量測證據").font(.headline)
            ForEach(task.samples.reversed()) { sample in
                Text(sample.time, format: .dateTime.year().month().day().hour().minute().second()).foregroundStyle(.secondary)
                Text(sample.text)
                Text(verbatim: sample.id.uuidString).font(Theme.mono(10)).textSelection(.enabled)
                Divider()
            }
        }.frame(maxWidth: .infinity, alignment: .leading).padding(.trailing, 6)
    }

    private func preview(_ items: [InspectionJob]) {
        jobs = items
        authorized = false
        sheet = .run
    }

    private var conditions: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("必測項").font(.headline)
            ForEach(InspectionKind.allCases, id: \.self) { kind in
                Toggle(kind.title, isOn: Binding(get: { checks.contains(kind) }, set: { yes in
                    if yes { checks.insert(kind) } else { checks.remove(kind) }
                }))
            }
            if checks.contains(.latency) {
                TextField("ms", value: $rule.limit, format: .number.grouping(.never)).formRow("延遲上限 (ms)")
            }
            if checks.contains(.service) {
                TextField("TCP", value: $rule.port, format: .number.grouping(.never)).formRow("Port")
            }
        }
    }

    private func sheetView(_ item: Sheet) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(SiteCatalog.shared.current.name).font(.headline)
            switch item {
            case .create, .copy:
                TextField("專案名稱", text: $name)
                if item == .create { TextField("客戶名稱", text: $client) }
                else {
                    Text("只複製設備與條件，不沿用量測、草稿或授權。")
                    ScrollView {
                        ForEach(book.current?.devices ?? []) { device in
                            Text(device.name + " · " + device.tasks.map { $0.rule.text($0.kind) }.joined(separator: " / "))
                        }
                    }.frame(maxHeight: 220)
                }
            case .edit:
                Text(editing?.name ?? "").bold()
                Text("已量測的項目會保留原條件。")
                conditions
            case .device:
                TextField("名稱", text: $name)
                TextField("IP 位址", text: $ip)
                if book.current?.devices.contains(where: { $0.ip == ip }) == true {
                    Text("重複位址").foregroundStyle(Theme.accent)
                }
                conditions
            case .preview:
                Text("匯入預覽").font(.headline)
                ScrollView {
                    LazyVStack(alignment: .leading) {
                        ForEach(rows) { row in
                            HStack {
                                Text(verbatim: "\(row.id) · \(row.name) · \(row.ip)")
                                Spacer()
                                Text(row.problem ?? String(localized: "加入")).foregroundStyle(row.problem == nil ? Color.green : Theme.accent)
                            }
                        }
                    }
                }.frame(height: 155)
                conditions
            case .run:
                Text("確認巡檢範圍").font(.title2.bold())
                Text("僅執行列出的唯讀檢查，取消後可續做。")
                ScrollView {
                    LazyVStack(alignment: .leading) {
                        ForEach(jobs, id: \.task) { job in
                            Text(verbatim: job.ip + " · " + job.kind.title + " · " + job.rule.text(job.kind))
                        }
                    }
                }.frame(height: 200)
                Toggle("已取得所列設備的檢查授權", isOn: $authorized)
            }
            HStack {
                Spacer()
                Button("取消") { sheet = nil }.keyboardShortcut(.cancelAction)
                Button("確認") { apply(item) }.disabled(!valid(item)).buttonStyle(AccentButtonStyle())
            }
        }.textFieldStyle(.roundedBorder).padding(20).frame(width: 470)
    }

    private func valid(_ item: Sheet) -> Bool {
        switch item {
        case .create, .copy: !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .edit: !checks.isEmpty && rule.valid && editing != nil
        case .device: InspectionDevice(name: name, ip: ip, checks: checks, rule: rule).valid &&
            book.current?.devices.contains(where: { $0.ip == ip }) == false
        case .preview: !checks.isEmpty && rule.valid && rows.contains { $0.problem == nil }
        case .run: authorized && !jobs.isEmpty && model.policy.online
        }
    }

    private func apply(_ item: Sheet) {
        guard !model.retired, valid(item) else { return }
        switch item {
        case .create: book.add(.init(siteID: model.site.id, name: name, client: client))
        case .copy: if let p = book.current { book.add(p.copy(name: name)) }
        case .edit:
            if let editing {
                book.edit { project in
                    guard let i = project.devices.firstIndex(where: { $0 == editing }) else { return }
                    project.devices[i].tasks = InspectionKind.allCases.compactMap { kind in
                        let old = editing.tasks.first { $0.kind == kind }
                        if let old, !old.samples.isEmpty { return old }
                        return checks.contains(kind) ? InspectionTask(kind, rule: rule) : nil
                    }
                    project.conditionVersion += 1
                }
            }
        case .device: book.edit { $0.devices.append(.init(name: name, ip: ip, checks: checks, rule: rule)) }
        case .preview:
            let added = rows.filter { $0.problem == nil }.map { InspectionDevice(name: $0.name, ip: $0.ip, checks: checks, rule: rule) }
            book.edit { $0.devices += added }
        case .run: book.run(jobs, policy: model.policy)
        }
        if item != .run { filter = nil; incomplete = false; focus = nil }
        sheet = nil
    }
}
