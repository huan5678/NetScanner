import PDFKit
import ScannerCore
import SwiftUI
import UniformTypeIdentifiers

struct AssetLabelView: View {
    let model: AppModel
    @Binding var search: String
    @Binding var selection: SidebarItem?
    @State private var checked: Set<UUID> = []
    @State private var single = false
    @State private var width = 62
    @State private var height = 30
    @State private var logo: NSImage?
    @State private var error = ""
    @State private var input = ""
    @State private var confirmed = false
    @State private var log = false
    @State private var pdf: Data?
    @State private var page = 1
    @FocusState private var scanning: Bool
    private var book: SiteRecord<LabelRegister> { model.labels }
    private var sheet: LabelSheet? { LabelSheet(widthMM:width,heightMM:height,single:single) }
    private var assets: [Asset] { model.assets.ledger.assets }

    var body: some View {
        let all = assets
        let matches = all.filter { item in
            search.isEmpty || [item.name,item.number,item.id.uuidString].contains { $0.localizedCaseInsensitiveContains(search) }
        }
        let selected = all.filter { checked.contains($0.id) && !$0.candidate }
        let pending = selected.filter { book.value.code(for:$0.id) == nil }.map(\.id)
        let entries = selected.compactMap { asset -> LabelPDF.Entry? in
            guard let code = book.value.code(for:asset.id) else { return nil }
            return LabelPDF.Entry(id:asset.id,title:asset.number.isEmpty ? String(asset.id.uuidString.prefix(8)) : asset.number,
                                  subtitle:asset.name,payload:code)
        }
        VStack(alignment: .leading, spacing: 12) {
            PageHeading(command:"qr",title:String(localized:"資產標籤")) {
                Button("列印紀錄") { log.toggle() }.popover(isPresented:$log) { history(all) }
            }
            HStack {
                TextField("讀碼器輸入後按 Return",text:$input).textFieldStyle(.roundedBorder)
                    .focused($scanning).onSubmit { resolve(input) }
                Button("回查") { resolve(input) }.disabled(input.isEmpty)
                Button("讀取圖片…") { readImage() }
            }
            if !error.isEmpty || !book.error.isEmpty || !model.assets.error.isEmpty {
                Text([error, book.error, model.assets.error].first { !$0.isEmpty } ?? "").foregroundStyle(Theme.accent)
            }
            HStack(alignment:.top,spacing:14) {
                VStack(alignment:.leading,spacing:8) {
                    HStack {
                        Button("全選") { checked = Set(matches.filter { !$0.candidate }.prefix(120).map(\.id)) }
                        Button("清除選取") { checked = [] }
                        Spacer()
                        Text(verbatim:"\(selected.count) / 120").font(Theme.mono(12))
                    }
                    List(matches) { asset in
                        let enabled = !asset.candidate && (checked.contains(asset.id) || checked.count < 120)
                        Toggle(isOn:Binding(get:{ checked.contains(asset.id) },set:{ on in
                            if on { checked.insert(asset.id) } else { checked.remove(asset.id) }
                        })) {
                            VStack(alignment:.leading) {
                                Text(asset.name).lineLimit(1)
                                HStack {
                                    Text(asset.number).lineLimit(1)
                                    if asset.candidate { Text("待確認") }
                                    else if book.value.code(for:asset.id) != nil { Label("已發行",systemImage:"qrcode") }
                                }.font(.caption).foregroundStyle(.secondary)
                            }
                        }.toggleStyle(.checkbox).disabled(!enabled).padding(.vertical,3)
                    }.listStyle(.plain)
                    if matches.isEmpty { Text("檢查搜尋條件，或從資產身分確認設備。").foregroundStyle(.secondary) }
                    HStack {
                        Button("發行標籤") { book.change { try $0.record(.issue,devices:pending) } }
                            .disabled(pending.isEmpty || book.blocked).buttonStyle(AccentButtonStyle())
                        Button("撤銷標籤") { confirmed = true }.disabled(entries.isEmpty)
                    }
                    Text("QR 僅含隨機代碼。紙本另印設備名稱與編號。").font(.caption).foregroundStyle(.secondary)
                }.frame(minWidth:210,idealWidth:240,maxWidth:270)
                Divider()
                VStack(spacing:10) {
                    HStack {
                        Picker("",selection:$single) {
                            Text("A4").tag(false)
                            Text("單張").tag(true)
                        }.labelsHidden().pickerStyle(.segmented).frame(maxWidth:145)
                        Spacer()
                        Button(logo == nil ? LocalizedStringKey("選擇 Logo…") : "移除 Logo") {
                            if logo == nil { chooseLogo() } else { logo = nil }
                        }
                    }
                    HStack {
                        Text("尺寸")
                        TextField("mm",value:$width,format:.number).frame(width:48)
                        Text("×")
                        TextField("mm",value:$height,format:.number).frame(width:48)
                        Text("mm")
                        Spacer()
                        if let sheet { Text(verbatim:"\(sheet.capacity) / " + (single ? "1" : "A4")) }
                    }.textFieldStyle(.roundedBorder)
                    if sheet == nil {
                        Text("寬 38–100 mm，高 20–60 mm，寬度至少多 14 mm。").foregroundStyle(Theme.accent)
                        Spacer()
                    } else if pending.isEmpty, let pdf {
                        ReportPreview(data:pdf)
                        actions(pdf,entries:entries)
                    } else {
                        ContentUnavailableView("選取已確認的設備並發行標籤",systemImage:"qrcode")
                    }
                }.frame(maxWidth:.infinity)
                .task(id: PreviewKey(entries:entries,width:width,height:height,single:single,logo:logo.map(ObjectIdentifier.init))) {
                    page = 1
                    pdf = nil
                    guard let sheet, !entries.isEmpty, pending.isEmpty else { return }
                    do { pdf = try LabelPDF.render(entries,sheet:sheet,logo:logo) }
                    catch { self.error = error.localizedDescription }
                }
            }
        }
        .padding(18)
        .confirmationDialog("撤銷後，舊標籤將無法回查。",isPresented:$confirmed) {
            Button("撤銷標籤",role:.destructive) { book.change { try $0.record(.revoke,devices:entries.map(\.id)) } }
            Button("取消",role:.cancel) {}
        }
        .task {
            do { _ = try await model.refreshAssets() } catch { self.error = error.localizedDescription }
            scanning = true
        }
        #if QA
        .onReceive(NotificationCenter.default.publisher(for:QARunner.showLabels)) { n in
            if let value = n.object as? String { input = value; resolve(input) }
            else { checked = Set(assets.filter { !$0.candidate }.prefix(6).map(\.id)) }
        }
        #endif
    }

    private struct PreviewKey: Equatable {
        let entries: [LabelPDF.Entry]
        let width, height: Int
        let single: Bool
        let logo: ObjectIdentifier?
    }

    private func history(_ all: [Asset]) -> some View {
        VStack(alignment:.leading) {
            Text("列印紀錄").font(.headline)
            List(book.value.events.reversed()) { event in
                Text(event.action.title + " · " + event.time.formatted()).bold()
                Text(event.devices.map { id in all.first { $0.id == id }?.name ?? model.racks.value.cables.first { $0.id == id }?.number ?? String(id.uuidString.prefix(8)) }.joined(separator:" · "))
            }
        }.frame(width:390,height:320).padding()
    }

    private func resolve(_ text: String) {
        guard !model.retired else { return }
        if let cable = book.value.resolve(text,allowed:Set(model.racks.value.cables.map(\.id))) {
            model.cableFocus = cable
            search = ""
            selection = .racks
            return
        }
        guard let id = book.value.resolve(text,in:assets) else {
            error = String(localized:"找不到有效標籤，請確認案場與設備身分。")
            input = ""
            return
        }
        search = ""
        model.overviewID = id
        selection = .overview
    }

    private func readImage() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.png,.jpeg,.heic,.tiff]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let size = try url.resourceValues(forKeys:[.fileSizeKey]).fileSize ?? Int.max
            guard size <= 32_000_000 else { throw CocoaError(.fileReadTooLarge) }
            let token = try AssetQR.read(Data(contentsOf:url))
            resolve(token)
        } catch { self.error = String(localized:"請使用只含一個清晰 QR 碼的圖片。") }
    }

    private func chooseLogo() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.png,.jpeg]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard let image = NSImage(contentsOf:url), let raster = ReportPDF.rasterLogo(image) else {
            error = String(localized:"無法讀取圖片")
            return
        }
        logo = raster
    }

    private func actions(_ data: Data, entries: [LabelPDF.Entry]) -> some View {
        let pages = max(1, PDFDocument(data:data)?.pageCount ?? 1)
        return HStack {
            if pages > 1 {
                Stepper("PNG \(page)/\(pages)",value:$page,in:1...pages)
            }
            Spacer()
            Button("PNG…") { save(data, entries:entries, png:true) }
            Button("PDF…") { save(data, entries:entries, png:false) }
            Button("列印…") {
                guard let sheet, !model.retired, let info = NSPrintInfo.shared.copy() as? NSPrintInfo else { return }
                info.paperSize = sheet.paper
                guard let op = PDFDocument(data:data)?.printOperation(for:info,scalingMode:.pageScaleNone,autoRotate:false),
                      op.run() else { return }
                book.change { try $0.record(.printJob,devices:entries.map(\.id)) }
            }
        }
    }

    private func save(_ data: Data, entries: [LabelPDF.Entry], png: Bool) {
        guard let sheet else { return }
        let number = page - 1
        let ids = entries.enumerated().filter { !png || $0.offset / sheet.capacity == number }.map(\.element.id)
        let panel = NSSavePanel()
        panel.allowedContentTypes = png ? [.png] : [.pdf]
        panel.nameFieldStringValue = "NetScanner-Labels." + (png ? "png" : "pdf")
        Task {
            do {
                let output = try png ? LabelPDF.png(data,page:number) : data
                if try await ReportPDF.save(output,panel:panel,allowed:{ pdf == data && !model.retired }) {
                    book.change { try $0.record(png ? .png : .pdf,devices:ids) }
                }
            } catch { self.error = error.localizedDescription }
        }
    }
}
