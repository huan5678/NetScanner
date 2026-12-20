import ScannerCore
import SwiftUI
import UniformTypeIdentifiers

struct SimulationView: View {
    let model: AppModel
    let search: String
    @State private var fixture = DecodeCase()
    @State private var error = ""
    @State private var tracks: [ReplayTrack] = []
    @State private var source = ""
    @State private var reading = false
    @State private var filter: DecodeCase.Outcome?
    private var book: SiteRecord<[DecodeCase]> { model.simulations }

    var body: some View {
        let result = try? fixture.run()
        VStack(alignment:.leading,spacing:10) {
            PageHeading(command:"sim",title:String(localized:"解碼模擬器")) {
                Menu("載入案例") {
                    ForEach(book.value.reversed()) { item in
                        Button(item.name) { fixture = item; reset() }
                    }
                }.disabled(book.value.isEmpty).fixedSize()
                Button("匯出測試報告…") {
                    do { try LocalDocuments.writeCSV(fixture.report(),name:"Simulation.csv") }
                    catch { self.error = error.localizedDescription }
                }.disabled(result == nil)
            }
            Label("模擬，禁止用於驗收",systemImage:"exclamationmark.triangle").foregroundStyle(Theme.accent)
            if !error.isEmpty || !book.error.isEmpty {
                Text(error.isEmpty ? book.error : error).foregroundStyle(Theme.accent)
            }
            HStack(alignment:.top,spacing:14) {
                ScrollView { controls.padding(.trailing,6) }.frame(width:255)
                Divider()
                if let result {
                    results(result)
                } else {
                    ContentUnavailableView("請檢查參數與資料列數",systemImage:"function",
                        description:Text("每列一筆，最多 1,000 筆。倍率與偏移請用小數點。"))
                }
            }
        }
        .padding(18)
        #if QA
        .onReceive(NotificationCenter.default.publisher(for:QARunner.changeSimulation)) { n in
            if n.object as? Bool == true { fixture.generate(.interruption) }
            else { fixture.order = "CDAB" }
        }
        #endif
    }

    private var controls: some View {
        VStack(alignment:.leading,spacing:10) {
            HStack {
                TextField("案例名稱",text:$fixture.name)
                Button("儲存案例") {
                    let saved = fixture.copy()
                    if book.change({ $0.append(saved) }) { fixture = saved }
                }.disabled(fixture.name.trimmingCharacters(in:.whitespaces).isEmpty || (try? fixture.run()) == nil)
            }
            Menu("合成資料") {
                ForEach(DecodeCase.Pattern.allCases,id:\.self) { p in
                    Button(p.title) { fixture.generate(p); reset() }
                }
            }
            HStack {
                Button("匯入 CSV…") {
                    do {
                        guard let input = try LocalDocuments.readCSV() else { return }
                        try fixture.loadCSV(input)
                        reset()
                    } catch { self.error = error.localizedDescription }
                }.help("registers,expected")
                Button(".nscan…") { openArchive() }.disabled(reading)
                if reading { ProgressView().controlSize(.small) }
            }
            if !tracks.isEmpty {
                Menu("封存點位") {
                    ForEach(tracks) { track in
                        Button(track.id) { apply(track) }
                    }
                }
                Text(source).font(.caption).textSelection(.enabled)
            }
            Divider()
            Picker("",selection:$fixture.radix) {
                Text("HEX").tag(16)
                Text("DEC").tag(10)
                Text("BIN").tag(2)
            }.pickerStyle(.segmented).labelsHidden()
            Text("原始暫存器，預期值").font(.headline)
            TextEditor(text:$fixture.input).font(Theme.mono(12)).frame(height:122)
                .overlay(RoundedRectangle(cornerRadius:4).stroke(.separator))
            Text("空格分隔各暫存器。以 - 表示中斷。").font(.caption).foregroundStyle(.secondary)
            Picker("資料型別",selection:Binding(get:{ fixture.type },set:{ value in
                fixture.type = value
                fixture.order = DecodeCase.orders(value).first ?? ""
            })) {
                ForEach(DecodeCase.types,id:\.self) { Text($0) }
            }
            Picker("排列",selection:$fixture.order) {
                ForEach(DecodeCase.orders(fixture.type),id:\.self) { Text($0) }
            }
            Grid(alignment:.leading) {
                GridRow { Text("倍率"); TextField("1",text:$fixture.scale) }
                GridRow { Text("偏移"); TextField("0",text:$fixture.offset) }
                GridRow { Text("單位"); TextField("°C",text:$fixture.unit) }
                GridRow { Text("容許誤差"); TextField("0",text:$fixture.tolerance) }
            }
        }.textFieldStyle(.roundedBorder)
    }

    private func results(_ values: [DecodeCase.Result]) -> some View {
        let rows = values.filter {
            (filter == nil || filter == $0.outcome) && (search.isEmpty || [$0.input,$0.expected,$0.actual,$0.outcome.title]
                .contains { $0.localizedCaseInsensitiveContains(search) })
        }
        return VStack(alignment:.leading,spacing:10) {
            HStack(spacing:16) {
                ForEach([DecodeCase.Outcome.match,.mismatch,.gap,.invalid,.unchecked],id:\.self) { state in
                    Button {
                        filter = filter == state ? nil : state
                    } label: {
                        VStack(alignment:.leading,spacing:3) {
                            Text(verbatim:String(values.filter { $0.outcome == state }.count))
                                .font(Theme.mono(24,.bold))
                            Text(state.title).font(.caption)
                        }
                    }.buttonStyle(.plain).foregroundStyle(filter == state ? Theme.accent : Color.primary)
                }
                Spacer()
            }
            if filter != nil { Button("全部") { filter = nil } }
            GeometryReader { frame in
                if frame.size.width < 630 {
                    compactResults(rows)
                } else {
                    Table(rows) {
                        TableColumn("#") { row in Text(verbatim:String(row.id)) }.width(38)
                        TableColumn("原始暫存器") { row in Text(row.input).help(row.input) }.width(min:80,ideal:125)
                        TableColumn("解碼值") { row in Text(row.decoded).help(row.decoded) }.width(min:76,ideal:95)
                        TableColumn("預期值") { row in Text(row.expected.isEmpty ? "—" : row.expected).help(row.expected) }.width(min:80,ideal:90)
                        TableColumn("換算值") { row in
                            Text(row.actual == "—" ? "—" : row.actual + " " + fixture.unit).help(row.actual)
                        }.width(min:95,ideal:110)
                        TableColumn("比較結果") { row in
                            Text(row.outcome.title).foregroundStyle(row.outcome == .match ? Color.green :
                                row.outcome == .unchecked ? Color.secondary : Theme.accent)
                            .help(row.outcome.title)
                        }.width(min:115,ideal:123)
                    }.resultTable()
                }
            }
        }
    }

    private func compactResults(_ rows: [DecodeCase.Result]) -> some View {
        List(rows) { row in
            VStack(alignment:.leading,spacing:5) {
                HStack {
                    Text(verbatim:"#\(row.id)   " + row.input).font(Theme.mono(12,.semibold))
                    Spacer()
                    Text(row.outcome.title).fixedSize()
                        .foregroundStyle(row.outcome == .match ? Color.green :
                            row.outcome == .unchecked ? Color.secondary : Theme.accent)
                }
                let expected = row.expected.isEmpty ? "—" : row.expected
                let actual = row.actual == "—" ? "—" : row.actual + " " + fixture.unit
                Text(String(localized:"解碼值") + " " + row.decoded + " · " +
                     String(localized:"預期值") + " " + expected + " · " + String(localized:"換算值") + " " + actual)
                    .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
            }.padding(.vertical,4)
        }.listStyle(.plain)
    }

    private func reset() {
        error = ""
        tracks = []
        source = ""
        filter = nil
    }

    private func openArchive() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.data]
        guard panel.runModal() == .OK,let url = panel.url else { return }
        reading = true
        reset()
        Task {
            defer { reading = false }
            do {
                let list = try await Task.detached {
                    try ReplayArchive.load(from:url).tracks.filter { $0.kind == .modbus && $0.items.contains { $0.registers != nil } }
                }.value
                guard !model.retired else { return }
                guard let first = list.first else {
                    error = String(localized:"封存缺少原始暫存器，無法從換算值還原。")
                    return
                }
                tracks = list
                apply(first)
            } catch { self.error = error.localizedDescription }
        }
    }

    private func apply(_ track: ReplayTrack) {
        do {
            try fixture.loadSamples(track.items)
            filter = nil
            source = track.id + " · \(min(track.items.count,DecodeCase.limit))/\(track.items.count)"
            error = track.items.count > DecodeCase.limit ? String(localized:"僅載入最後 1,000 筆。") : ""
        } catch { self.error = error.localizedDescription }
    }
}
