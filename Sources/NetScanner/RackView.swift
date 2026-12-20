import PDFKit
import ScannerCore
import SwiftUI
import UniformTypeIdentifiers

struct RackView: View {
    let model: AppModel
    @Binding var search: String
    @Binding var selection: SidebarItem?
    @State private var rackID: UUID?
    @State private var mountID: UUID?
    @State private var selected: UUID?
    @State private var rear = false
    @State private var reverse = false
    @State private var changes = false
    @State private var sheet: RackSheet?
    @State private var removing: RackSheet?
    @State private var error = ""
    private var book: SiteRecord<RackLedger> { model.racks }
    private var ledger: RackLedger { book.value }
    private var cabinet: Cabinet? { ledger.cabinets.first { $0.id == rackID } ?? ledger.cabinets.first }
    private var mounts: [RackMount] { ledger.mounts.filter { $0.cabinet == cabinet?.id } }
    private var device: RackMount? { mounts.first { $0.id == mountID } ?? mounts.first }
    private var matching: [RackCable] {
        ledger.cables.filter { item in
            search.isEmpty || [item.summary,ledger.describe(item.first),ledger.describe(item.second)]
                .contains { $0.localizedCaseInsensitiveContains(search) }
        }
    }
    private var current: RackCable? {
        matching.first { $0.id == selected } ?? matching.first { item in item.ends.contains { $0.mount == device?.id } }
    }

    var body: some View {
        VStack(alignment:.leading,spacing:11) {
            PageHeading(command:"rack",title:String(localized:"機櫃與配線")) {
                Button("新增機櫃…") { sheet = .cabinet(Cabinet()) }
                if let rack = cabinet {
                    Button("上架…") { sheet = .mount(RackMount(cabinet:rack.id)) }
                    Button("接線…") { newCable() }.buttonStyle(AccentButtonStyle()).disabled(ledger.mounts.count < 2)
                }
            }
            if !book.error.isEmpty || !error.isEmpty || !model.labels.error.isEmpty {
                Text([error,book.error,model.labels.error].first { !$0.isEmpty } ?? "").foregroundStyle(Theme.accent)
            }
            if let rack = cabinet {
                HStack {
                    Picker("",selection:Binding(get:{ rack.id },set:{ id in
                        rackID = id; mountID = nil; selected = nil
                    })) {
                        ForEach(ledger.cabinets) { c in Text(c.name+" · \(c.units)U").tag(c.id) }
                    }.labelsHidden().frame(maxWidth:200)
                    Button("編輯…") { sheet = .cabinet(rack) }
                    Picker("",selection:$rear) {
                        Text("正面").tag(false)
                        Text("背面").tag(true)
                    }.labelsHidden().pickerStyle(.segmented).frame(width:136)
                    Spacer()
                    Toggle("異動比對",isOn:$changes).toggleStyle(.button)
                }
                HStack(alignment:.top,spacing:14) {
                    elevation(rack).frame(minWidth:246,idealWidth:310,maxWidth:375)
                    Divider()
                    if changes { history }
                    else {
                        ScrollView {
                            VStack(alignment:.leading,spacing:12) {
                                if let device { ports(device) }
                                if !matching.isEmpty {
                                    Picker("線材",selection:Binding(get:{ current?.id },set:{ id in
                                        if let id { focus(id) }
                                    })) {
                                        Text("選擇線材").tag(nil as UUID?)
                                        ForEach(matching) { item in
                                            Text(item.number + " · " + item.specification).tag(item.id as UUID?)
                                        }
                                    }
                                }
                                if let current { route(current) }
                                else {
                                    Text("選取埠位查看路徑。先上架設備或配線架，再新增線材。")
                                        .foregroundStyle(.secondary)
                                }
                            }.frame(maxWidth:.infinity,alignment:.leading).padding(.trailing,7)
                        }.frame(minWidth:340)
                    }
                }
            } else {
                ContentUnavailableView("尚無機櫃",systemImage:"server.rack",
                    description:Text("先建立機櫃，再加入設備與配線架。"))
            }
        }.padding(18)
        .task {
            if let id = model.cableFocus { focus(id); model.cableFocus = nil }
            do { _ = try await model.refreshAssets() } catch { self.error = error.localizedDescription }
        }
        .sheet(item:$sheet) { editing in
            switch editing {
            case .proof(let proof): ProofDetail(proof:proof)
            case .label(let cable): CableLabelView(model:model,cable:cable)
            default: RackEditor(model:model,edit:editing,done:didEdit)
            }
        }
        .confirmationDialog("移除後保留異動紀錄。",isPresented:Binding(get:{ removing != nil },set:{ if !$0 { removing = nil } }),presenting:removing) { target in
            Button("移除",role:.destructive) {
                switch target {
                case .mount(let item): book.change { try $0.removeMount(item.id) }
                case .cable(let item):
                    if book.change({ $0.disconnect(item.id) }), model.labels.value.code(for:item.id) != nil {
                        model.labels.change { try $0.record(.revoke,devices:[item.id]) }
                    }
                default: break
                }
                selected = nil
            }
            Button("取消",role:.cancel) {}
        }
        #if QA
        .onReceive(NotificationCenter.default.publisher(for:QARunner.rackMode)) { msg in
            if let value = msg.object as? Int { rear = value == 1; changes = value == 2; reverse = value == 1 }
        }
        #endif
    }

    private func focus(_ id: UUID) {
        guard let cable = ledger.cables.first(where:{ $0.id == id }) else { return }
        let jack = reverse ? cable.second : cable.first
        mountID = jack.mount
        rackID = ledger.mounts.first { $0.id == jack.mount }?.cabinet
        rear = jack.rear
        selected = id
        changes = false
    }

    private func didEdit(_ result: RackSheet) {
        error = ""
        changes = false
        search = ""
        switch result {
        case .cabinet(let rack): rackID = rack.id; mountID = nil; selected = nil
        case .mount(let item): mountID = item.id; rackID = item.cabinet; selected = nil; rear = item.rear
        case .cable(let item): focus(item.id)
        default: break
        }
    }

    private func newCable(_ first: RackJack? = nil) {
        guard let start = device ?? ledger.mounts.first, let end = ledger.mounts.first(where:{ $0.id != start.id }) else { return }
        let jack = first ?? RackJack(start.id,rear:start.panel ? rear : start.rear)
        sheet = .cable(RackCable(jack,RackJack(end.id,rear:end.rear)))
    }

    private func elevation(_ rack: Cabinet) -> some View {
        let items = mounts
        return ScrollViewReader { reader in
            ScrollView {
                VStack(spacing:2) {
                    ForEach((1...rack.units).reversed(),id:\.self) { u in
                        let mount = items.first { $0.start <= u && $0.highest >= u }
                        if mount == nil || mount?.highest == u {
                            HStack(spacing:6) {
                                Text(verbatim:"\(u)").font(Theme.mono(11)).foregroundStyle(.secondary).frame(width:25)
                                if let mount {
                                    Button {
                                        mountID = mount.id; selected = nil; changes = false
                                    } label: {
                                        HStack {
                                            Image(systemName:mount.panel ? "rectangle.split.3x1" : "server.rack")
                                            Text(mount.name).lineLimit(1)
                                            Spacer()
                                            Text(verbatim:"\(mount.height)U").font(Theme.mono(11))
                                        }.padding(.horizontal,8).frame(height:CGFloat(mount.height)*30-2)
                                            .background(mount.id == device?.id ? Color.secondary.opacity(0.26) : .secondary.opacity(0.10))
                                            .overlay(Rectangle().stroke(mount.id == device?.id ? Theme.accent : Color.secondary.opacity(0.4)))
                                            .contentShape(Rectangle())
                                    }.buttonStyle(.plain).help(ledger.summary(mount))
                                } else {
                                    Button {
                                        var entry = RackMount(cabinet:rack.id)
                                        entry.start = u
                                        entry.rear = rear
                                        sheet = .mount(entry)
                                    } label: {
                                        Rectangle().fill(Color.secondary.opacity(0.05)).frame(height:28)
                                            .overlay(Rectangle().stroke(Color.secondary.opacity(0.12)))
                                    }.buttonStyle(.plain).accessibilityLabel("U \(u)")
                                }
                            }.id(u)
                        }
                    }
                }.padding(.trailing,7)
            }.onChange(of:device?.id,initial:true) {
                if let device { reader.scrollTo(device.highest,anchor:.center) }
            }
        }
    }

    private func ports(_ item: RackMount) -> some View {
        let activeID = current?.id
        return VStack(alignment:.leading,spacing:8) {
            HStack {
                Text(item.name).font(.headline)
                Spacer()
                if let asset = item.asset, model.assets.ledger.assets.contains(where:{ $0.id == asset }) {
                    Button("設備總覽") { search = ""; model.overviewID = asset; selection = .overview }
                }
                Button("編輯…") { sheet = .mount(item) }
                Button("移除…") { removing = .mount(item) }
            }
            Text(ledger.summary(item)).font(.caption).foregroundStyle(.secondary)
            if item.panel || item.rear == rear {
                LazyVGrid(columns:[GridItem(.adaptive(minimum:35,maximum:52),spacing:4)],spacing:4) {
                    ForEach(1...item.ports,id:\.self) { n in
                        let end = RackJack(item.id,port:n,rear:rear)
                        let cable = ledger.cables.first { $0.ends.contains(end) }
                        Button {
                            if let cable { selected = cable.id; reverse = cable.second == end }
                            else { newCable(end) }
                        } label: {
                            Text(end.label).font(Theme.mono(11,.semibold))
                                .frame(maxWidth:.infinity,minHeight:24)
                                .foregroundStyle(cable != nil && cable?.id == activeID ? Theme.accent : Color.primary)
                                .background(cable != nil ? Color.secondary.opacity(0.22) : .secondary.opacity(0.05),
                                            in:RoundedRectangle(cornerRadius:4))
                        }.buttonStyle(.plain).help(cable?.number ?? String(localized:"接線…"))
                            .disabled(cable == nil && ledger.mounts.count < 2)
                    }
                }
            } else {
                Button("查看另一面") { rear.toggle() }
            }
            Divider()
        }
    }

    private func route(_ cable: RackCable) -> some View {
        let path = ledger.trace(from:reverse ? cable.second : cable.first)
        return VStack(alignment:.leading,spacing:9) {
            Text(cable.summary + " " + String(localized:"芯")).font(.callout).textSelection(.enabled)
            HStack {
                Button("反向追線") { reverse.toggle() }
                Button("編輯…") { sheet = .cable(cable) }
                Button("QR") { sheet = .label(cable) }
                Button("移除…") { removing = .cable(cable) }
            }
            ForEach(path.hops.indices,id:\.self) { i in
                let hop = path.hops[i]
                if let id = hop.via, let line = ledger.cables.first(where:{ $0.id == id }) {
                    Text("↕  " + line.number + " · " + line.specification).font(Theme.mono(12,.bold))
                        .foregroundStyle(line.id == cable.id ? Theme.accent : Color.secondary).padding(.leading,20)
                }
                HStack {
                    Button(ledger.describe(hop.jack)) {
                        mountID = hop.jack.mount
                        rackID = ledger.mounts.first { $0.id == mountID }?.cabinet
                        rear = hop.jack.rear
                        selected = cable.id
                    }.buttonStyle(.link)
                    if path.openEnds.contains(hop.jack) { Text("未接續").foregroundStyle(Theme.accent) }
                }
            }
            Divider()
            HStack {
                Text("現場證據").font(.headline)
                Spacer()
                Button("照片…") { addProof(cable,photo:true) }
                Button("測試儀…") { addProof(cable,photo:false) }
            }
            Text("匯入檔案尚未驗證，不能視為認證通過。").font(.caption).foregroundStyle(.secondary)
            ForEach(ledger.proofs.filter { $0.cable == cable.id }) { proof in
                Button(proof.source + " · " + proof.time.formatted()) { sheet = .proof(proof) }.buttonStyle(.link)
            }
        }
    }

    private var history: some View {
        List(ledger.changes.reversed()) { change in
            VStack(alignment:.leading,spacing:5) {
                Text(change.time.formatted(date:.abbreviated,time:.standard)).font(.caption)
                Text("− " + change.before).foregroundStyle(.secondary)
                Text("+ " + change.after)
                if change.after == "—" {
                    ForEach(ledger.proofs.filter { $0.cable == change.subject }) { proof in
                        Button(proof.source) { sheet = .proof(proof) }
                    }
                }
            }.padding(.vertical,4)
        }.listStyle(.plain)
    }

    private func addProof(_ cable: RackCable,photo: Bool) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = photo ? [.png,.jpeg,.heic] : [.pdf,.commaSeparatedText]
        guard panel.runModal() == .OK, let url = panel.url, !model.retired else { return }
        do {
            let handle = try FileHandle(forReadingFrom:url)
            defer { try? handle.close() }
            let data = try handle.read(upToCount:16_000_001) ?? Data()
            let kind: CableProof.Kind = photo ? .photo : url.pathExtension.lowercased() == "pdf" ? .pdf : .csv
            if kind == .pdf {
                guard let doc = PDFDocument(data:data), !doc.isLocked, doc.pageCount > 0 else { throw CocoaError(.fileReadCorruptFile) }
            }
            let proof = try CableProof(cable:cable.id,source:url.lastPathComponent,kind:kind,bytes:data)
            book.change { try $0.attach(proof) }
            error = ""
        } catch { self.error = error.localizedDescription }
    }
}

private struct ProofDetail: View {
    let proof: CableProof
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(alignment:.leading,spacing:12) {
            HStack {
                Text(proof.source).font(.headline)
                Spacer()
                Button("完成") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Text(proof.time.formatted()+" · "+(proof.recordedPath ?? "—"))
            Text("匯入檔案尚未驗證，不能視為認證通過。").foregroundStyle(Theme.accent)
            switch proof.kind {
            case .pdf: ReportPreview(data:proof.bytes)
            case .photo:
                if let image = NSImage(data:proof.bytes) { Image(nsImage:image).resizable().scaledToFit() }
            case .csv:
                ScrollView([.vertical,.horizontal]) {
                    Text(String(decoding:proof.bytes,as:UTF8.self)).font(Theme.mono(12)).textSelection(.enabled)
                }
            }
        }.padding(20).frame(width:650,height:480)
    }
}

private struct CableLabelView: View {
    let model: AppModel
    let cable: RackCable
    @Environment(\.dismiss) private var dismiss
    @State private var data: Data?
    @State private var error = ""
    @State private var confirming = false
    private var labels: SiteRecord<LabelRegister> { model.labels }
    private var payload: String? { labels.value.code(for:cable.id) }
    var body: some View {
        VStack(alignment:.leading,spacing:12) {
            HStack {
                Text(cable.number).font(.title2.bold())
                Spacer()
                Button("完成") { dismiss() }
            }
            if let data {
                ReportPreview(data:data)
                HStack {
                    Button("撤銷標籤") { confirming = true }
                    Spacer()
                    Button("儲存 PDF…") {
                        let panel = NSSavePanel()
                        panel.allowedContentTypes = [.pdf]
                        panel.nameFieldStringValue = "Cable.pdf"
                        Task {
                            do {
                                if try await ReportPDF.save(data,panel:panel,allowed:{ !model.retired && self.data == data }) {
                                    labels.change { try $0.record(.pdf,devices:[cable.id]) }
                                }
                            } catch { self.error = error.localizedDescription }
                        }
                    }
                }
            } else {
                Text("以資產標籤頁的讀碼器或圖片回查線材。")
                Button("發行標籤") { labels.change { try $0.record(.issue,devices:[cable.id]) } }
                    .disabled(labels.blocked || payload != nil)
            }
            if !error.isEmpty || !labels.error.isEmpty {
                Text(error.isEmpty ? labels.error : error).foregroundStyle(Theme.accent)
            }
        }.padding(20).frame(width:435,height:data == nil ? 190 : 340)
        .task(id:payload) {
            data = nil
            guard let payload, let sheet = LabelSheet(widthMM:62,heightMM:30,single:true) else { return }
            let entry = LabelPDF.Entry(id:cable.id,title:cable.number,subtitle:cable.specification,payload:payload)
            do { data = try LabelPDF.render([entry],sheet:sheet,logo:nil) }
            catch { self.error = error.localizedDescription }
        }
        .confirmationDialog("撤銷後，舊標籤將無法回查。",isPresented:$confirming) {
            Button("撤銷標籤",role:.destructive) { labels.change { try $0.record(.revoke,devices:[cable.id]) } }
            Button("取消",role:.cancel) {}
        }
    }
}
