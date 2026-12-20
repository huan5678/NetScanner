import PDFKit
import ScannerCore
import SwiftUI
import UniformTypeIdentifiers

struct SaveEvidenceButton: View {
    let archive: EvidenceArchive
    let capture: () throws -> ReportEvidence
    @State private var message: String?
    var body: some View {
        Button {
            do {
                try archive.save(capture())
                message = String(localized: "已保存，可從工程驗收選取。")
            } catch { message = error.localizedDescription }
        } label: {
            Label("保存驗收結果", systemImage: "tray.and.arrow.down").labelStyle(.iconOnly)
        }
        .help("保存驗收結果")
        .alert(message ?? "", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("完成") {}
        }
    }
}

struct AcceptanceView: View {
    let model: AppModel
    let quality: QualityModel
    var inspection: InspectionProject? = nil
    @State private var input: ReportInput?
    @State private var draft = ReportDraft()
    @State private var tab = 0
    @State private var timeline = false
    @State private var results: [UInt32: WindowResult] = [:]
    @State private var pdf: Data?
    @State private var rendered: ReportDraft?
    @State private var pageCount = 0
    @State private var error = ""
    @State private var reviewing = false
    @State private var enlarged = false
    @State private var saving = false
    @State private var refresh = UUID()
    private var valid: Bool {
        !draft.project.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        (inspection != nil || draft.includeAddressDiagnostics == true || !draft.sections.subtracting([.issues]).isEmpty || !draft.manual.isEmpty) &&
        (!draft.sections.contains(.quality) || draft.validWindow) && draft.lower.isFinite && draft.upper.isFinite &&
        draft.lower <= draft.upper && draft.minDevices >= 0 && draft.maxErrors >= 0 && draft.maxMissing >= 0
    }
    private var current: Data? { rendered == draft && valid ? pdf : nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            PageHeading(command: "report", title: timeline ? String(localized: "驗收時段") : String(localized: "工程驗收")) {
                Button(timeline ? LocalizedStringKey("客戶版預覽") : "驗收時段") {
                    if !timeline { draft.sections.insert(.quality) }
                    timeline.toggle()
                }
                if !timeline { Button("放大預覽") { enlarged = true }.disabled(current == nil) }
                Button("遮蔽核對…") { reviewing = true }.buttonStyle(AccentButtonStyle()).disabled(current == nil)
            }
            if let input, timeline {
                AcceptanceTimeline(input: input, model: model, draft: $draft, results: rendered == draft ? results : [:])
            } else if let input {
                HStack(spacing: 16) {
                    VStack(spacing: 12) {
                        Picker("工程驗收", selection: $tab) {
                            Text("內容").tag(0)
                            Text("驗收條件").tag(1)
                            Text("遮蔽").tag(2)
                        }.pickerStyle(.segmented).labelsHidden()
                        ScrollView {
                            VStack(alignment: .leading, spacing: 12) {
                                if tab == 0 { content(input) }
                                if tab == 1 { criteria(input) }
                                if tab == 2 { masks }
                            }.padding(.trailing, 8)
                        }
                        if !valid { Text("請檢查專案名稱、章節及門檻。").foregroundStyle(Theme.accent) }
                    }.frame(width: 304)
                    Divider()
                    VStack {
                        HStack {
                            Text("客戶版預覽").font(.headline)
                            if current != nil { Text("\(pageCount) 頁").foregroundStyle(.secondary) }
                            Spacer()
                            Text(verbatim: input.site.name).foregroundStyle(.secondary)
                        }
                        if let current { ReportPreview(data: current) }
                        else if error.isEmpty && valid { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity) }
                        else { Color.clear }
                    }
                }
            }
            if !error.isEmpty { Text(error).foregroundStyle(Theme.accent) }
        }
        .padding(20)
        .task {
            guard input == nil else { return }
            do {
                let snapshots = try await model.archive.load()
                let loaded = try ReportInput(site: model.site, snapshots: snapshots,
                                             evidence: model.evidence.load(), history: quality.history, inspection: inspection, addresses: model.addressHistory.readings)
                draft = inspection?.draft ?? model.reportDraft ?? loaded.initial()
                input = loaded
                refresh = UUID()
            } catch { self.error = error.localizedDescription }
        }
        .onChange(of: draft) {
            if let inspection {
                if model.inspections.current?.id == inspection.id {
                    model.inspections.edit { $0.draft = draft }
                }
            } else { model.reportDraft = draft }
            refresh = UUID()
        }
        .task(id: refresh) {
            guard let input else { return }
            let canRender = valid
            guard canRender || (draft.sections.contains(.quality) && draft.validWindow) else { return }
            do {
                try await Task.sleep(for: .milliseconds(200))
                let snapshot = draft
                let (report, rows) = await Task.detached(priority: .userInitiated) {
                    let report = AcceptanceReport(input, snapshot)
                    var rows = Dictionary(uniqueKeysWithValues: zip(snapshot.qualityIPs.sorted(), report.timelines.map(\.result)))
                    if snapshot.sections.contains(.quality) {
                        for ip in input.history.spans.keys where rows[ip] == nil {
                            rows[ip] = input.history.result(for: ip, in: snapshot.window)
                        }
                    }
                    return (report, rows)
                }.value
                try Task.checkCancellation()
                guard draft == snapshot else { return }
                pdf = canRender ? try ReportPDF.render(report, logo: model.reportLogo) : nil
                pageCount = pdf.flatMap(PDFDocument.init(data:))?.pageCount ?? 0
                results = rows
                rendered = draft
                error = ""
            } catch is CancellationError {} catch { self.error = error.localizedDescription; pdf = nil }
        }
        #if QA
        .onReceive(NotificationCenter.default.publisher(for: QARunner.showWindow)) { _ in timeline = true }
        .onReceive(NotificationCenter.default.publisher(for: QARunner.reviewReport)) { _ in reviewing.toggle() }
        #endif
        .sheet(isPresented: $enlarged) {
            VStack {
                if let current { ReportPreview(data: current) }
                Button("完成") { enlarged = false }
            }.padding().frame(width: 760, height: 650)
        }
        .sheet(isPresented: $reviewing) { if let input { review(input) } }
    }

    @ViewBuilder private func content(_ input: ReportInput) -> some View {
        if let work = input.inspection {
            Label(work.name, systemImage: "checklist").font(.headline)
            Text(verbatim: work.client + " · v\(work.conditionVersion) · \(work.tasks.count)").foregroundStyle(.secondary)
        }
        Text("報告資訊").font(.headline)
        TextField("專案名稱", text: $draft.project).formRow("專案名稱")
        TextField("檢測人員", text: $draft.engineer).formRow("檢測人員")
        DatePicker("報告日期", selection: $draft.date, displayedComponents: .date)
        HStack {
            Button("選擇 Logo…") { chooseLogo() }
            if model.reportLogo != nil {
                Button("移除") { setLogo(nil) }
            }
        }
        Text("工程備註").font(.headline)
        TextEditor(text: $draft.note).frame(height: 72).border(.separator)
        Divider()
        Text("已保存的結果").font(.headline)
        snapshot("施工前", $draft.before, input)
        snapshot("完工", $draft.after, input)
        HStack {
            Text("連線品質")
            Spacer()
            Text(verbatim: "\(draft.qualityIPs.count) / \(input.history.spans.count)")
            Button("驗收時段…") { draft.sections.insert(.quality); timeline = true }
        }
        ForEach(ReportEvidence.Kind.allCases, id: \.self) { kind in
            Picker(kind.title, selection: Binding(get: { draft.sources[kind] }, set: {
                draft.sources[kind] = $0
                if kind == .modbus { draft.point = 0 }
            })) {
                Text("未選取").tag(UUID?.none)
                ForEach(input.evidence.filter { $0.kind == kind }) { item in
                    Text(verbatim: item.displaySource + " · " + item.time.formatted(date: .numeric, time: .standard)).tag(Optional(item.id))
                }
            }
        }
        Text("請先在檢測頁保存結果。預覽與匯出不會連線。").font(.caption).foregroundStyle(.secondary)
        Divider()
        if !input.addresses.isEmpty || draft.includeAddressDiagnostics == true {
            Toggle("納入雙協定診斷紀錄", isOn: Binding(get: { draft.includeAddressDiagnostics == true },
                                                set: { draft.includeAddressDiagnostics = $0 }))
        }
        Text("納入章節").font(.headline)
        LazyVGrid(columns: [GridItem(.flexible()),GridItem(.flexible())], alignment: .leading) {
            ForEach(ReportSection.allCases, id: \.self) { section in
                Toggle(section.title, isOn: binding($draft.sections, section)).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func binding<T: Hashable>(_ values: Binding<Set<T>>, _ key: T) -> Binding<Bool> {
        Binding(get: { values.wrappedValue.contains(key) }, set: {
            if $0 { values.wrappedValue.insert(key) } else { values.wrappedValue.remove(key) }
        })
    }

    private func snapshot(_ title: LocalizedStringKey, _ id: Binding<UUID?>, _ input: ReportInput) -> some View {
        Picker(title, selection: id) {
            Text("未選取").tag(UUID?.none)
            ForEach(input.snapshots.reversed()) { item in
                Text(verbatim: item.name + " · " + item.time.formatted(date: .numeric, time: .standard)).tag(Optional(item.id))
            }
        }
    }

    @ViewBuilder private func criteria(_ input: ReportInput) -> some View {
        Text("通過門檻").font(.headline)
        if draft.sections.contains(.inventory) { TextField("設備數量 ≥", value: $draft.minDevices, format: .number).formRow("設備數量 ≥") }
        if draft.sections.contains(.changes) { TextField("未再出現 ≤", value: $draft.maxMissing, format: .number).formRow("未再出現 ≤") }
        if draft.sections.contains(.quality) { WindowLimits(draft: $draft) }
        if draft.sections.contains(.traffic) { TextField("收發錯誤 ≤", value: $draft.maxErrors, format: .number).formRow("收發錯誤 ≤") }
        if draft.sections.contains(.modbus), let item = input.evidence.first(where: { $0.id == draft.sources[.modbus] }) {
            Picker("Modbus", selection: $draft.point) {
                ForEach(item.readings.indices, id: \.self) { i in
                    Text(verbatim: item.readings[i].label + " · " + item.readings[i].unit).tag(i)
                }
            }
            TextField("下限", value: $draft.lower, format: .number).formRow("下限")
            TextField("上限", value: $draft.upper, format: .number).formRow("上限")
        }
        Divider()
        ForEach($draft.manual) { $item in
            TextField("驗收項目", text: $item.title)
            TextField("驗收條件", text: $item.condition)
            TextField("結果", text: $item.result)
            DatePicker("採樣時間", selection: $item.time)
            Picker("判定", selection: $item.verdict) {
                ForEach(ReportVerdict.allCases, id: \.self) { status in Text(status.title).tag(status) }
            }
            Button("移除") { draft.manual.removeAll { $0.id == item.id } }
            Divider()
        }
        Button("新增驗收項目") { draft.manual.append(ManualCheck()) }
    }

    private var masks: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(ReportMask.allCases, id: \.self) { mask in
                Toggle(mask.title, isOn: binding($draft.masks, mask))
            }
            Text("勾選要遮蔽的欄位。請另行核對自由文字與 Logo。").foregroundStyle(.secondary)
        }
    }

    private func review(_ input: ReportInput) -> some View {
        let filter = ReportFilter(input: input, draft: draft)
        return VStack(alignment: .leading, spacing: 14) {
            Text("遮蔽核對").font(.title2.bold())
            Text("勾選要遮蔽的欄位。請另行核對自由文字與 Logo。")
            HStack {
                Text("遮蔽").frame(width: 124, alignment: .leading)
                Text("內部紀錄").frame(maxWidth: .infinity, alignment: .leading)
                Text("客戶版預覽").frame(maxWidth: .infinity, alignment: .leading)
            }.foregroundStyle(.secondary)
            Divider()
            ForEach(ReportMask.allCases, id: \.self) { mask in
                let raw = filter.examples[mask] ?? "—"
                HStack {
                    Toggle(mask.title, isOn: binding($draft.masks, mask)).frame(width: 124, alignment: .leading)
                    Text(verbatim: raw).frame(maxWidth: .infinity, alignment: .leading)
                    let example = mask == .name && draft.masks.contains(.name) && raw != "—" ? "#1" : filter.clean(raw)
                    Text(verbatim: example).frame(maxWidth: .infinity, alignment: .leading)
                }.lineLimit(2)
            }
            Divider()
            Text("工程備註").font(.headline)
            ScrollView {
                HStack(alignment: .top) {
                    if let logo = model.reportLogo { Image(nsImage: logo).resizable().scaledToFit().frame(width: 124, height: 54) }
                    Text(verbatim: filter.clean(draft.note)).frame(maxWidth: .infinity, alignment: .leading)
                }
            }.frame(height: 90)
            if !error.isEmpty { Text(error).foregroundStyle(Theme.accent) }
            if let work = input.inspection, work.photos.contains(where: \.include) {
                Text("請人工核對照片內的文字與人像。").foregroundStyle(Theme.accent)
                ScrollView(.horizontal) {
                    HStack {
                        ForEach(work.photos.filter(\.include)) { photo in
                            if let image = NSImage(data: photo.jpeg) {
                                Image(nsImage: image).resizable().scaledToFit().frame(height: 84)
                            }
                        }
                    }
                }
            }
            Text("報告不讀取帳密、SNMP community 或鑰匙圈。").foregroundStyle(.secondary)
            HStack {
                Button("返回預覽") { reviewing = false }
                Spacer()
                Button("儲存 PDF…") { Task { await save() } }.buttonStyle(AccentButtonStyle()).disabled(current == nil)
            }
        }.padding(24).frame(width: 670).disabled(saving).interactiveDismissDisabled(saving)
    }

    private func setLogo(_ image: NSImage?) {
        model.reportLogo = image
        pdf = nil
        refresh = UUID()
    }

    private func chooseLogo() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.png,.jpeg]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard let image = NSImage(contentsOf: url), image.isValid else { error = "Logo"; return }
        setLogo(ReportPDF.rasterLogo(image))
    }

    private func save() async {
        guard let current, !model.retired, !saving else { return }
        saving = true
        defer { saving = false }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "NetScanner.pdf"
        panel.allowedContentTypes = [.pdf]
        do {
            guard try await ReportPDF.save(current, panel: panel, allowed: { !model.retired && reviewing && self.current == current }) else { return }
            error = ""
        }
        catch { self.error = error.localizedDescription }
        reviewing = false
    }
}
