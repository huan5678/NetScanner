import PDFKit
import ScannerCore
import SwiftUI
import UniformTypeIdentifiers

struct DeliveryView: View {
    let model: AppModel
    @State private var plan = DeliveryPlan()
    @State private var tab = 0
    @State private var reviewing: DeliveryPhoto?
    @State private var error = ""
    @State private var notice = ""
    @State private var rendered: Rendered?
    @State private var saving = false
    @State private var enlarged = false
    @State private var confirmed = false
    @State private var jump: Int?
    @State private var initialized = false

    private struct Input: Equatable {
        let plan: DeliveryPlan
        let project: InspectionProject?
        let routine: RoutineTemplate?
        let rackRevision: Int
        let proofCount: Int
        let incident: UUID?
    }
    private struct Rendered {
        let input: Input
        let data: Data
        let count: Int
    }
    private var projects: [InspectionProject] { model.inspections.state.projects }
    private var project: InspectionProject? { projects.first { $0.id == plan.projectID } }
    private var routine: RoutineTemplate? {
        let board = model.inspections.routines
        guard let id = plan.projectID, let ticket = board.tickets.first(where:{ $0.project == id }) else { return nil }
        return board.schedules.first { $0.id == ticket.schedule }?.template
    }
    private var sheets: SiteRecord<[DeliveryTemplate]> { model.deliveryTemplates }
    private var rack: RackLedger { model.racks.value }
    private var incident: IncidentCase? { model.cases.value.first { $0.id == plan.incidentID } }
    private var images: [DeliveryPhoto] { DeliveryPhoto.collect(project:project,ledger:rack,cabinet:plan.cabinetID) }
    private var chapters: [DeliveryChapter] { plan.chapters(hasRevisions:project?.revisions.isEmpty == false) }
    private var input: Input {
        Input(plan:plan,project:project,routine:routine,rackRevision:rack.changes.count,
              proofCount:rack.proofs.count,incident:incident?.id)
    }
    private var current: Rendered? { rendered?.input == input ? rendered : nil }
    private var outstanding: Int { plan.photos.filter { plan.reviews[$0] == nil }.count }
    private var pending: Bool { chapters.contains(.photos) && outstanding > 0 }

    var body: some View {
        VStack(alignment:.leading,spacing:11) {
            PageHeading(command:"pdf",title:String(localized:"工程報告")) {
                Button("放大預覽") { enlarged = true }.disabled(current == nil)
                Button("儲存 PDF…") { savePDF() }.buttonStyle(AccentButtonStyle())
                    .disabled(current == nil || !confirmed || saving)
            }
            if !error.isEmpty || !sheets.error.isEmpty || !notice.isEmpty {
                Text([error,sheets.error,notice].first { !$0.isEmpty } ?? "").foregroundStyle(Theme.accent)
            }
            HStack(alignment:.top,spacing:14) {
                VStack(alignment:.leading,spacing:12) {
                    Picker("",selection:$tab) {
                        Text("章節").tag(0)
                        Text("品牌").tag(1)
                        Text("照片").tag(2)
                    }.labelsHidden().pickerStyle(.segmented)
                    ScrollView {
                        VStack(alignment:.leading,spacing:11) {
                            switch tab {
                            case 1: branding
                            case 2: photos
                            default: content
                            }
                        }.padding(.trailing,6)
                    }
                }.frame(width:287)
                Divider()
                VStack(alignment:.leading,spacing:9) {
                    HStack {
                        Text("客戶版預覽").font(.headline)
                        Spacer()
                        if let current { Text("\(current.count) 頁").foregroundStyle(.secondary) }
                    }
                    preview
                    Toggle("已核對整份 PDF、品牌與影像",isOn:$confirmed).disabled(current == nil)
                    Text("OCR 僅提供建議，仍需人工核對。").font(.caption).foregroundStyle(.secondary)
                }.frame(maxWidth:.infinity)
            }
        }
        .padding(18)
        .onAppear {
            guard !initialized else { return }
            initialized = true
            chooseProject(model.inspections.current?.id ?? projects.first?.id)
        }
        .task(id:input) { await refresh() }
        .sheet(item:$reviewing) { image in
            PhotoReview(source:image,previous:plan.reviews[image.id]) { review in
                plan.reviews[review.id] = review
                plan.photos.insert(review.id)
            }
        }
        .sheet(isPresented:$enlarged) {
            VStack {
                HStack { Spacer(); Button("完成") { enlarged = false }.keyboardShortcut(.cancelAction) }
                preview
            }.frame(width:830,height:580).padding()
        }
        #if QA
        .onReceive(NotificationCenter.default.publisher(for:QARunner.deliveryMode)) { signal in
            if let demo = signal.object as? DeliveryPlan { plan = demo; jump = 1; tab = 0 }
            if let page = signal.object as? Int {
                if page == -1 { tab = 2; reviewing = images.first }
                else if page == -2 { reviewing = nil; tab = 0 }
                else { tab = 0; jump = page }
            }
        }
        #endif
    }

    @ViewBuilder private var preview: some View {
        if let current {
            ReportPreview(data:current.data,startPage:jump).id(jump)
        } else if pending {
            ContentUnavailableView {
                Label("尚有照片未核對",systemImage:"photo.on.rectangle.angled")
            } description: {
                Text("逐張檢查遮蔽結果，或取消選取照片。")
            } actions: { Button("核對照片") { tab = 2 } }
        } else if chapters.isEmpty || !plan.layout.valid {
            ContentUnavailableView("請選擇來源與章節",systemImage:"doc.richtext")
        } else if !error.isEmpty { Spacer() }
        else { ProgressView().frame(maxWidth:.infinity,maxHeight:.infinity) }
    }

    private var content: some View {
        VStack(alignment:.leading,spacing:11) {
            Picker("",selection:Binding(get:{ plan.layout.audience },set:{ plan.layout.preset($0) })) {
                ForEach(DeliveryAudience.allCases,id:\.self) { item in Text(item.title).tag(item) }
            }.pickerStyle(.segmented).labelsHidden()
            Menu("套用範本") {
                ForEach(sheets.value.reversed()) { layout in
                    Button(layout.name) { plan.layout = layout }
                }
            }.disabled(sheets.value.isEmpty)
            Divider()
            Picker("巡檢專案",selection:Binding(get:{ plan.projectID },set:chooseProject)) {
                Text("不納入").tag(nil as UUID?)
                ForEach(projects) { item in Text(item.name).tag(item.id as UUID?) }
            }
            Picker("機櫃",selection:Binding(get:{ plan.cabinetID },set:{ value in
                plan.cabinetID = value
                trimReviews()
            })) {
                Text("不納入").tag(nil as UUID?)
                ForEach(rack.cabinets) { item in Text(item.name).tag(item.id as UUID?) }
            }
            Picker("個案",selection:$plan.incidentID) {
                Text("不納入").tag(nil as UUID?)
                ForEach(model.cases.value.reversed()) { item in
                    Text(item.title + " · " + item.anchor.formatted()).tag(item.id as UUID?)
                }
            }
            DatePicker("報告日期",selection:$plan.date,displayedComponents:.date)
            Divider()
            ForEach(plan.layout.order,id:\.self) { item in
                HStack {
                    Toggle(item.title,isOn:Binding(get:{ plan.layout.enabled.contains(item) },set:{ yes in
                        if yes { plan.layout.enabled.insert(item) } else { plan.layout.enabled.remove(item) }
                    }))
                    Spacer()
                    if !chapters.contains(item) { Text("未納入").font(.caption).foregroundStyle(.secondary) }
                    Button { plan.layout.move(item,by:-1) } label: { Image(systemName:"chevron.up") }
                        .disabled(item == plan.layout.order.first).help("上移")
                    Button { plan.layout.move(item,by:1) } label: { Image(systemName:"chevron.down") }
                        .disabled(item == plan.layout.order.last).help("下移")
                }.buttonStyle(.borderless)
            }
            Text("只輸出有資料且已勾選的章節。設備與線材以代號呈現。").font(.caption).foregroundStyle(.secondary)
            if !images.isEmpty {
                Button("核對照片") { tab = 2 }
            }
        }
    }

    private var branding: some View {
        VStack(alignment:.leading,spacing:11) {
            Text("品牌與版面").font(.headline)
            TextField("品牌名稱",text:$plan.layout.brand)
            TextField("封面標題",text:$plan.layout.title)
            TextField("頁首",text:$plan.layout.header)
            TextField("頁尾",text:$plan.layout.footer)
            HStack {
                Button("選擇 Logo…") { logo() }
                if let data = plan.layout.logo, let image = NSImage(data:data) {
                    Image(nsImage:image).resizable().scaledToFit().frame(width:78,height:44)
                    Button("移除") { plan.layout.logo = nil }
                }
            }
            Text("自訂文字和 Logo 會原樣顯示，請勿填入機密。").font(.caption).foregroundStyle(Theme.accent)
            Divider()
            TextField("範本名稱",text:$plan.layout.name)
            Button("儲存範本") {
                let copy = plan.layout.copy()
                if sheets.change({ $0.append(copy) }) { notice = String(localized:"已儲存") }
            }.disabled(!plan.layout.valid || plan.layout.name.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
            Text("範本只保存版面和品牌，不包含案場資料或照片。").font(.caption).foregroundStyle(.secondary)
        }.textFieldStyle(.roundedBorder)
    }

    @ViewBuilder private var photos: some View {
        if images.isEmpty {
            Text("先選擇有照片的巡檢專案或機櫃。").foregroundStyle(.secondary)
        } else {
            Text("勾選要交付的照片，再逐張核對。原圖保留在本機。").font(.caption).foregroundStyle(.secondary)
            if !plan.layout.enabled.contains(.photos) {
                Button("加入照片章節") { plan.layout.enabled.insert(.photos) }
            }
            ForEach(images) { image in
                VStack(alignment:.leading,spacing:7) {
                    Toggle(image.label,isOn:Binding(get:{ plan.photos.contains(image.id) },set:{ enabled in
                        if enabled { plan.photos.insert(image.id) }
                        else { plan.photos.remove(image.id); plan.reviews[image.id] = nil }
                    }))
                    HStack {
                        if let thumb = NSImage(data:plan.reviews[image.id]?.pixels ?? image.bytes) {
                            Image(nsImage:thumb).resizable().scaledToFit().frame(width:93,height:61)
                        }
                        if plan.reviews[image.id] != nil {
                            Image(systemName:"checkmark.circle.fill").foregroundStyle(.green)
                        }
                        Button("核對…") { reviewing = image }
                    }
                    Divider()
                }
            }
        }
    }

    private func chooseProject(_ id: UUID?) {
        plan.projectID = id
        plan.photos = Set(project?.photos.filter(\.include).map(\.id) ?? [])
        plan.reviews = [:]
    }
    private func trimReviews() {
        let ids = Set(images.map(\.id))
        plan.photos.formIntersection(ids)
        plan.reviews = plan.reviews.filter { ids.contains($0.key) }
    }
    private func logo() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.png,.jpeg,.heic]
        guard panel.runModal() == .OK,let url = panel.url else { return }
        do {
            let file = try FileHandle(forReadingFrom:url)
            defer { try? file.close() }
            plan.layout.logo = try InspectionPhoto.sanitize(file.read(upToCount:25_000_001) ?? Data())
        } catch { self.error = error.localizedDescription }
    }

    private func refresh() async {
        let key = input
        confirmed = false
        rendered = nil
        notice = ""
        error = ""
        guard plan.ready(images,hasRevisions:project?.revisions.isEmpty == false) else { return }
        do {
            try await Task.sleep(for:.milliseconds(180))
            guard !model.retired, input == key else { return }
            let document = try DeliveryDocument(plan:key.plan,project:key.project,rack:rack,incident:incident,routine:key.routine)
            let bytes = try ReportPDF.delivery(document)
            guard !model.retired, input == key, !Task.isCancelled, let parsed = PDFDocument(data:bytes) else { return }
            rendered = Rendered(input:key,data:bytes,count:parsed.pageCount)
            #if QA
            if plan.layout.name == "QA Delivery",let path = ProcessInfo.processInfo.environment["NETSCAN_QA_DIR"] {
                let prefix = ProcessInfo.processInfo.environment["NETSCAN_QA_PREFIX"] ?? ""
                let dir = URL(fileURLWithPath:path)
                let exported = dir.appendingPathComponent(prefix+"56-export.pdf")
                try bytes.write(to:dir.appendingPathComponent(prefix+"56-preview.pdf"))
                try ReportPDF.writeApproved(bytes,to:exported)
                let saved = try Data(contentsOf:exported)
                precondition(saved == current?.data && parsed.pageCount == 8)
            }
            #endif
        } catch is CancellationError { return }
        catch { self.error = error.localizedDescription }
    }

    private func savePDF() {
        guard let current, confirmed else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.nameFieldStringValue = "Engineering.pdf"
        saving = true
        Task {
            defer { saving = false }
            do {
                if try await ReportPDF.save(current.data,panel:panel,allowed:{
                    !model.retired && self.current?.input == current.input && confirmed
                }) { notice = String(localized:"已儲存") }
            } catch { self.error = error.localizedDescription }
        }
    }
}
