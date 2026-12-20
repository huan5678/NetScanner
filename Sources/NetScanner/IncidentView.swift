import ScannerCore
import SwiftUI
import UniformTypeIdentifiers

struct IncidentView: View {
    let model: AppModel
    let quality: QualityModel
    let search: String
    @State private var file = IncidentCase(anchor:Date(),minutes:5,points:[])
    @State private var anchor = Date()
    @State private var minutes = 5
    @State private var message = ""
    @State private var imported = false
    @State private var pdf: Data?
    @State private var loading = false
    private var canExport: Bool {
        !file.points.isEmpty && (imported || file.finding != .confirmed || !file.note.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
    }
    private var book: SiteRecord<[IncidentCase]> { model.cases }

    var body: some View {
        VStack(alignment:.leading,spacing:10) {
            PageHeading(command:"case",title:String(localized:"故障回溯")) {
                if pdf != nil {
                    Button("返回") { pdf = nil }
                    Button("儲存 PDF…") { if let pdf { save(pdf,kind:.pdf) } }
                } else {
                    Menu("個案") {
                        ForEach(book.value.reversed()) { saved in
                            Button(saved.title + " · " + saved.anchor.formatted()) { load(saved) }
                        }
                    }.fixedSize().disabled(book.value.isEmpty)
                    Button("開啟封存…") { open() }.disabled(loading)
                    Button("PDF") { preview() }.disabled(!canExport)
                    Button(".nscan") { archive() }.disabled(!canExport)
                }
            }
            if !book.error.isEmpty || !message.isEmpty {
                Text(message.isEmpty ? book.error : message).foregroundStyle(Theme.accent)
            }
            if let pdf { ReportPreview(data:pdf) }
            else {
                HStack {
                    DatePicker("事件時間",selection:$anchor,displayedComponents:[.date,.hourAndMinute])
                    Picker("",selection:$minutes) {
                        ForEach(IncidentCase.spans,id:\.self) { n in Text(verbatim:"±\(n) min").tag(n) }
                    }.labelsHidden().frame(width:112)
                    Button("擷取時段") { capture() }.disabled(loading)
                    Spacer()
                    if loading { ProgressView().controlSize(.small) }
                    if imported { Label("唯讀重播",systemImage:"lock") }
                }
                if file.points.isEmpty {
                    ContentUnavailableView("時段內沒有觀測",systemImage:"clock",
                        description:Text("調整時間後擷取，或從告警中心進入。"))
                } else {
                    timeline
                    HStack(alignment:.top,spacing:12) {
                        observations
                        Divider()
                        ScrollView { notes.padding(.trailing,6) }.frame(width:250)
                    }
                }
                Text("時間接近無法證明因果。個案名稱與註記僅留本機。").font(.caption).foregroundStyle(.secondary)
            }
        }.padding(18)
        .onAppear {
            if let focus = model.incidentAnchor { anchor = focus; model.incidentAnchor = nil; capture() }
            else if let draft = model.incidentDraft { load(draft) }
            else { capture() }
        }
        .onDisappear { if !imported { model.incidentDraft = file } }
        #if QA
        .onReceive(NotificationCenter.default.publisher(for:QARunner.caseDemo)) { signal in
            if let caseFile = signal.object as? IncidentCase { load(caseFile) }
            else if pdf != nil { pdf = nil }
            else { preview() }
        }
        #endif
    }

    private var timeline: some View {
        let grouped = Dictionary(grouping:file.points,by:\.lane)
        return VStack(alignment:.leading,spacing:5) {
            HStack {
                Text(file.window.start.formatted(date:.omitted,time:.standard))
                Slider(value:Binding(get:{ file.cursor.timeIntervalSince(file.window.start) },
                    set:{ file.cursor = file.window.start.addingTimeInterval($0) }),in:0...file.window.duration)
                Text(file.window.end.formatted(date:.omitted,time:.standard))
                Text(file.cursor.formatted(date:.omitted,time:.standard)).font(Theme.mono(13,.bold))
            }
            ScrollView {
                VStack(spacing:4) {
                    ForEach(IncidentLane.allCases,id:\.self) { lane in
                        if let points = grouped[lane] {
                            HStack {
                                Text(lane.title).frame(width:92,alignment:.leading)
                                band(points)
                                Text(file.atCursor(lane)?.detail ?? "—").lineLimit(1).frame(width:174,alignment:.leading)
                            }.font(.caption)
                        }
                    }
                }
            }.frame(height:CGFloat(min(grouped.count,6))*22)
            HStack {
                Text(String(localized:"受影響目標") + " \(file.affected.count)").bold()
                Text("NTP · " + (file.clock?.detail ?? String(localized:"時間可信度不足")))
                    .foregroundStyle(file.clock?.mark == .observed ? Color.secondary : Theme.accent)
                Spacer()
            }
            if !file.missing.isEmpty {
                Text(String(localized:"缺資料") + " · " + file.missing.map(\.title).joined(separator:", "))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
        }
    }

    private func band(_ points: [IncidentPoint]) -> some View {
        GeometryReader { proxy in
            let scale = proxy.size.width/file.window.duration
            Canvas { ctx,size in
                ctx.fill(Path(CGRect(origin:.zero,size:size)),with:.color(.secondary.opacity(0.1)))
                for point in points {
                    let x = point.time.timeIntervalSince(file.window.start)*scale
                    let width = max(4,(point.end?.timeIntervalSince(point.time) ?? 0)*scale)
                    let color = point.mark == .fault || point.mark == .clockUncertain ? Theme.accent :
                        point.mark == .gap ? Color.secondary.opacity(0.3) : .secondary
                    ctx.fill(Path(CGRect(x:min(size.width-4,x),y:1,width:width,height:size.height-2)),with:.color(color))
                }
                let cursor = file.cursor.timeIntervalSince(file.window.start)*scale
                ctx.fill(Path(CGRect(x:cursor-1,y:0,width:2,height:size.height)),with:.color(.primary))
            }
            .contentShape(Rectangle())
            .onTapGesture { location in
                guard scale > 0 else { return }
                let time = file.window.start.addingTimeInterval(location.x/scale)
                if let closest = points.min(by:{ abs($0.time.timeIntervalSince(time)) < abs($1.time.timeIntervalSince(time)) }) {
                    file.cursor = closest.time
                }
            }
        }.frame(height:16)
    }

    private var observations: some View {
        let found = file.points.filter { p in
            search.isEmpty || [p.subject,p.parent ?? "",p.lane.title,p.detail].contains { $0.localizedCaseInsensitiveContains(search) }
        }
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment:.leading,spacing:0) {
                    ForEach(found) { point in
                        Button { file.cursor = point.time } label: {
                            HStack {
                                Text(point.time.formatted(date:.omitted,time:.standard)).font(Theme.mono(11))
                                VStack(alignment:.leading,spacing:4) {
                                    Text(point.lane.title + " · " + point.subject).lineLimit(1).help(point.subject)
                                    Text(point.detail).font(.caption).foregroundStyle(point.mark == .fault ? Theme.accent : Color.secondary)
                                }
                                Spacer()
                            }.padding(8).background(point.time == file.cursor ? Color.secondary.opacity(0.15) : .clear)
                                .contentShape(Rectangle())
                        }.buttonStyle(.plain).id(point.id)
                        Divider()
                    }
                }
            }
            .onChange(of:file.cursor) {
                if let item = found.min(by:{ abs($0.time.timeIntervalSince(file.cursor)) < abs($1.time.timeIntervalSince(file.cursor)) }) {
                    proxy.scrollTo(item.id,anchor:.center)
                }
            }
        }
    }

    private var notes: some View {
        VStack(alignment:.leading,spacing:8) {
            Text("工程師判讀").font(.headline)
            if imported {
                Text(file.finding.title)
                Text("唯讀重播").foregroundStyle(.secondary)
            } else {
                TextField("個案名稱",text:$file.title).textFieldStyle(.roundedBorder)
                Picker("",selection:$file.finding) {
                    ForEach(IncidentFinding.allCases,id:\.self) { Text($0.title).tag($0) }
                }.labelsHidden()
                TextEditor(text:$file.note).frame(minHeight:65).overlay(Rectangle().stroke(.separator))
                if file.finding == .confirmed && file.note.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty {
                    Text("人工確認需填寫佐證。").font(.caption).foregroundStyle(Theme.accent)
                }
                Button("儲存個案") {
                    let saved = file.snapshot()
                    if book.change({ $0.append(saved) }) { message = String(localized:"已儲存"); file = saved }
                }.buttonStyle(AccentButtonStyle()).disabled(!file.canSave || book.blocked)
            }
            Text(String(localized:"受影響目標") + " · " + file.affected.sorted().joined(separator:", "))
                .font(.caption).textSelection(.enabled)
        }
    }

    private func capture() {
        let captured = IncidentCollection.collect(model:model,quality:quality,anchor:anchor,minutes:minutes)
        guard captured.points.count <= 5000 else { message = String(localized:"資料過多，請縮短時段。"); return }
        load(captured)
    }
    private func load(_ current: IncidentCase, fromFile: Bool = false) {
        file = current
        anchor = file.anchor
        minutes = file.minutes
        message = ""
        imported = fromFile
        pdf = nil
    }
    private func preview() {
        do { pdf = try ReportPDF.incident(file) }
        catch { message = error.localizedDescription }
    }
    private func archive() {
        do { save(try ReplayArchive(incident:file).encoded(),kind:.data) }
        catch { message = error.localizedDescription }
    }
    private func save(_ data: Data,kind: UTType) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [kind]
        panel.nameFieldStringValue = kind == .pdf ? "Incident.pdf" : "Incident.nscan"
        Task {
            do { _ = try await ReportPDF.save(data,panel:panel,allowed:{ !model.retired }) }
            catch { message = error.localizedDescription }
        }
    }
    private func open() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.data]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        loading = true
        Task {
            defer { loading = false }
            do {
                let review = try await Task.detached { try ReplayArchive.load(from:url).incident }.value
                guard !model.retired else { return }
                guard let review else { message = String(localized:"請在離線重播開啟一般封存。"); return }
                load(review,fromFile:true)
            } catch { message = error.localizedDescription }
        }
    }
}
