import AppKit
import ScannerCore
import SwiftUI
import UniformTypeIdentifiers

struct RevisionView: View {
    @Bindable var book: InspectionBook
    @Binding var presented: Bool
    @State private var selected: Int?
    @State private var focus: UUID?
    @State private var sheet: RevisionAction?
    @State private var preview: Data?
    @State private var photos = false
    @State private var error = ""

    enum RevisionAction: String, Identifiable {
        case freeze, rejudge, retest
        var id: String { rawValue }
    }

    var body: some View {
        if let p = book.current {
            let revisions = p.revisions
            let current = revisions.first { $0.id == selected } ?? revisions.last
            VStack(alignment: .leading, spacing: 12) {
                PageHeading(command: "review", title: String(localized: "驗收版本")) {
                    Button("返回巡檢專案") { presented = false }
                    Button("現場照片") { photos.toggle() }
                    if p.locked {
                        Menu("建立版本") {
                            Button("重新判定") { sheet = .rejudge }
                            Button("現場複驗") { sheet = .retest }
                        }.fixedSize()
                    } else {
                        Button(p.retest == nil ? LocalizedStringKey("凍結初驗…") : "完成複驗…") { sheet = .freeze }
                            .buttonStyle(AccentButtonStyle()).disabled(!p.canFreeze)
                    }
                }
                if !error.isEmpty || !book.message.isEmpty {
                    Text(error.isEmpty ? book.message : error).foregroundStyle(Theme.accent)
                }
                HStack {
                    Text(p.name).font(.title3.bold())
                    if let plan = p.retest {
                        Text(RevisionType.retest.title + " · \(plan.tasks.count) · " + plan.reason)
                            .lineLimit(1).foregroundStyle(Theme.accent)
                    }
                    Spacer()
                    if let current {
                        Picker("驗收版本", selection: Binding(get: { current.id }, set: { selected = $0 })) {
                            ForEach(revisions) { version in Text(version.title).tag(version.id) }
                        }.labelsHidden().frame(width: 180)
                        Button("版本 PDF") { render(p, current) }
                    }
                }
                if photos {
                    AttachmentReview(book: book, project: p)
                } else if let current {
                    comparison(p, current)
                } else {
                    ContentUnavailableView("初驗", systemImage: "checklist",
                                           description: Text("凍結初驗後即可比較各版本。"))
                }
            }.padding(20)
                .sheet(item: $sheet) { action in
                    RevisionEditor(project: p, action: action) { reason, ids, rule in
                        let success = book.edit { project in
                            switch action {
                            case .freeze: try project.finalize()
                            case .rejudge: try project.reassess(rule: rule, selected: ids, reason: reason)
                            case .retest: try project.beginRetest(ids, reason: reason)
                            }
                        }
                        if success {
                            selected = nil
                            if action == .retest { presented = false }
                        }
                        sheet = nil
                    }
                }
                .sheet(isPresented: Binding(get: { preview != nil }, set: { if !$0 { preview = nil } })) {
                    if let preview {
                        VStack {
                            ReportPreview(data: preview)
                            HStack {
                                Button("完成") { self.preview = nil }
                                Spacer()
                                Button("儲存 PDF…") {
                                    Task {
                                        do { _ = try await ReportPDF.save(preview, panel: NSSavePanel(), allowed: { self.preview == preview }) }
                                        catch { self.error = error.localizedDescription }
                                    }
                                }
                            }
                        }.padding().frame(width: 740, height: 620)
                    }
                }
                #if QA
                .onReceive(NotificationCenter.default.publisher(for: QARunner.reviewPhotos)) { _ in photos.toggle() }
                #endif
        }
    }

    private func render(_ p: InspectionProject, _ version: InspectionRevision) {
        let snapshot = p.snapshot(version)
        let input = ReportInput(site: book.site, snapshots: [], evidence: [], history: .init(), inspection: snapshot)
        var draft = version.draft
        // Freeze only the work package. Never substitute live site observations into an earlier revision.
        draft.sections = [.issues]
        draft.includeAddressDiagnostics = false
        do { preview = try ReportPDF.render(AcceptanceReport(input, draft), logo: nil) }
        catch { self.error = error.localizedDescription }
    }

    private func comparison(_ p: InspectionProject, _ selected: InspectionRevision) -> some View {
        let tasks = selected.tasks
        let item = tasks.first { $0.id == focus } ?? tasks.first { $0.status != .pass } ?? tasks.first
        let lookup = p.revisions.map { Dictionary(uniqueKeysWithValues: $0.tasks.map { ($0.id,$0) }) }
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 20) {
                ForEach(InspectionStatus.allCases, id: \.self) { status in
                    HStack(alignment: .firstTextBaseline) {
                        Text(verbatim: "\(tasks.filter { $0.status == status }.count)")
                            .font(Theme.mono(28,.bold)).foregroundStyle(status.color)
                        Text(status.title).font(.caption)
                    }
                }
                Spacer()
                Text(selected.time, format: .dateTime.year().month().day().hour().minute())
            }
            Text(selected.reason.isEmpty ? selected.type.title : selected.reason).lineLimit(2).help(selected.reason)
            HStack(alignment: .top) {
                ScrollView([.horizontal,.vertical]) {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        HStack {
                            Text("必測項").frame(width: 156, alignment: .leading)
                            ForEach(p.revisions) { r in
                                Button(r.title) { self.selected = r.id }
                                    .frame(width: 142).foregroundStyle(selected.id == r.id ? Theme.accent : Color.primary)
                            }
                        }.padding(8)
                        ForEach(selected.devices) { device in
                            ForEach(device.tasks) { task in
                                HStack {
                                    VStack(alignment: .leading) {
                                        Text(device.name).bold()
                                        Text(task.kind.title).foregroundStyle(.secondary)
                                    }.frame(width: 156, alignment: .leading)
                                    ForEach(p.revisions.indices, id: \.self) { i in
                                        if let t = lookup[i][task.id] {
                                            Button {
                                                focus = task.id
                                                self.selected = p.revisions[i].id
                                            } label: {
                                                VStack {
                                                    Label(t.status.title, systemImage: t.status.symbol).foregroundStyle(t.status.color)
                                                    Text(t.samples.last?.value.map { WindowResult.format($0) + " ms" } ?? "—")
                                                }.frame(width: 142, height: 45).contentShape(Rectangle())
                                            }.buttonStyle(.plain)
                                        } else { Text("—").frame(width: 142) }
                                    }
                                }.padding(8).background(task.id == item?.id ? Color.secondary.opacity(0.14) : .clear)
                                Divider()
                            }
                        }
                    }
                }.frame(maxWidth: .infinity)
                Divider()
                if let item {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 10) {
                            Text(selected.title).font(.headline)
                            Text(item.kind.title)
                            Text(verbatim: "v\(selected.conditionVersion) · " + item.rule.text(item.kind))
                            Label(item.status.title, systemImage: item.status.symbol).foregroundStyle(item.status.color)
                            Divider()
                            if let sample = item.samples.last {
                                Text(selected.measured.contains(item.id) ? LocalizedStringKey("新量測") : "沿用量測").bold()
                                Text("採樣時間").foregroundStyle(.secondary)
                                Text(sample.time, format: .dateTime.year().month().day().hour().minute().second())
                                Text(verbatim: sample.id.uuidString).font(Theme.mono(10)).textSelection(.enabled)
                                Text(sample.note)
                            }
                            Text("判定時間").foregroundStyle(.secondary)
                            Text(selected.time, format: .dateTime.year().month().day().hour().minute().second())
                            Text(selected.reason)
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }.frame(width: 210)
                }
            }
        }
    }
}

private struct RevisionEditor: View {
    let project: InspectionProject
    let action: RevisionView.RevisionAction
    let save: (String, Set<UUID>, InspectionRule) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var reason = ""
    @State private var selected = Set<UUID>()
    @State private var rule = InspectionRule()

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(project.name + " · R\(project.revisions.count+1)").font(.title2.bold())
            if action == .freeze {
                Text("凍結後保留當時的條件、證據、判定與勾選的附件。")
                Text(verbatim: "\(project.tasks.count) · " + String(localized: "必測項"))
            } else {
                Text(action == .rejudge ? LocalizedStringKey("只使用既有量測，不會向設備發出請求。") : "每個勾選項目都要重新量測才能完成。")
                TextField("異動原因", text: $reason)
                if action == .rejudge {
                    TextField("ms", value: $rule.limit, format: .number.grouping(.never)).formRow("延遲上限 (ms)")
                    TextField("TCP", value: $rule.port, format: .number.grouping(.never)).formRow("Port")
                }
                ScrollView {
                    LazyVStack(alignment: .leading) {
                        ForEach(project.devices) { device in
                            ForEach(device.tasks.filter { action == .retest || $0.kind.automatic }) { task in
                                Toggle(isOn: Binding(get: { selected.contains(task.id) }, set: {
                                    if $0 { selected.insert(task.id) } else { selected.remove(task.id) }
                                })) {
                                    HStack {
                                        Text(device.name + " · " + task.kind.title)
                                        Spacer()
                                        Text(task.rule.text(task.kind))
                                        Text(task.status.title).foregroundStyle(task.status.color)
                                    }
                                }
                            }
                        }
                    }
                }.frame(height: 230)
            }
            HStack {
                Spacer()
                Button("取消") { dismiss() }
                Button("確認") { save(reason,selected,rule) }
                    .disabled(action != .freeze && (selected.isEmpty || reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !rule.valid))
            }
        }.textFieldStyle(.roundedBorder).padding(20).frame(width: 540)
    }
}

private struct AttachmentReview: View {
    let book: InspectionBook
    let project: InspectionProject
    @State private var device: UUID?
    @State private var role = PhotoRole.device
    @State private var selected: UUID?
    @State private var error = ""

    var body: some View {
        let current = project.photos.first { $0.id == selected } ?? project.photos.first
        let id = device ?? project.devices.first?.id
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                if let id {
                    Picker("設備", selection: Binding(get: { id }, set: { device = $0 })) {
                        ForEach(project.devices) { d in Text(d.name).tag(d.id) }
                    }
                    Picker("現場照片", selection: $role) {
                        ForEach(PhotoRole.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    Button("加入照片…") { add(id) }
                }
            }
            Text("匯入時清除中繼資料。照片內的文字、標籤及人像仍須人工核對，勾選後才會交付。")
                .foregroundStyle(Theme.accent)
            if !error.isEmpty { Text(error).foregroundStyle(Theme.accent) }
            HStack {
                List(project.photos, selection: $selected) { photo in
                    VStack(alignment: .leading) {
                        Text(project.devices.first { $0.id == photo.deviceID }?.name ?? "—")
                        Text(photo.role.title).foregroundStyle(.secondary)
                        Toggle("納入交付", isOn: Binding(get: { photo.include }, set: { value in
                            book.edit { $0.includePhoto(photo.id, value) }
                        }))
                    }.tag(photo.id)
                }.frame(width: 220)
                if let current, let image = NSImage(data: current.jpeg) {
                    VStack {
                        Image(nsImage: image).resizable().scaledToFit()
                        Text(current.include ? LocalizedStringKey("納入交付") : "不交付").bold()
                    }.frame(maxWidth: .infinity)
                } else { ContentUnavailableView("現場照片", systemImage: "photo") }
            }
        }
    }

    private func add(_ deviceID: UUID) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.jpeg,.png,.heic]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let file = try FileHandle(forReadingFrom: url)
            defer { try? file.close() }
            let photo = try InspectionPhoto(data: file.read(upToCount: 25_000_001) ?? Data(), deviceID: deviceID, role: role)
            if book.edit({ try $0.attach(photo) }) { selected = photo.id }
        } catch { self.error = error.localizedDescription }
    }
}
