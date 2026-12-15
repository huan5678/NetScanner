import ScannerCore
import SwiftUI
import UniformTypeIdentifiers

struct PointTemplateView: View {
    let model: AppModel
    @Bindable var step: ModbusStep
    let host: ScanHost
    @State private var target = ""
    @State private var unit: UInt8 = 1
    @State private var title = ""
    @State private var name = ""
    @State private var library: [String: String] = [:]
    @State private var entries: [PointTemplate.Entry] = []
    @State private var snapshot: PointTemplate.Map = [:]
    @State private var review: [PointTemplate.Review] = []
    @State private var selection: Int?
    @State private var filter = 0
    @State private var replace: Set<Int> = []
    @State private var error = ""
    @State private var naming = false
    private var libraryKey: String { model.site.key("modbus.templates.v1") }
    private var targets: [ScanHost] {
        var seen = Set<String>()
        return ([host] + model.sortedHosts + model.favorites.values.sorted { $0.ipValue < $1.ipValue })
            .filter { seen.insert($0.favoriteKey).inserted }
    }
    private var statuses: [LocalizedStringKey] { ["全部", "新增", "衝突", "無效"] }
    private var colors: [Color] { [.primary, .green, Theme.accent, .red] }
    private var shown: [PointTemplate.Review] { review.filter { filter == 0 || $0.status == filter } }
    private var count: Int { review.filter { $0.included(replace) }.count }
    private var trimmed: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            ViewThatFits(in: .horizontal) {
                HStack { source; Spacer(); destination }.fixedSize()
                VStack(alignment: .leading) { source; destination }
            }
            if !error.isEmpty { Text(error).foregroundStyle(Theme.accent) }
            if review.isEmpty {
                ContentUnavailableView("點位範本", systemImage: "tablecells", description: Text("從目前設備的標籤建立範本，或匯入 CSV 預覽。"))
            } else {
                HStack(spacing: 16) {
                    ForEach(0..<4) { n in
                        Button {
                            filter = n
                            selection = shown.first?.id
                        } label: {
                            HStack(spacing: 4) {
                                Text(String(n == 0 ? review.count : review.filter { $0.status == n }.count))
                                    .font(Theme.mono(21, .bold)).foregroundStyle(colors[n])
                                Text(statuses[n]).font(.callout)
                            }
                            .padding(.bottom, 4)
                            .overlay(alignment: .bottom) { if filter == n { Rectangle().fill(Theme.accent).frame(height: 2) } }
                        }.buttonStyle(.plain)
                    }
                }
                comparison
            }
            Divider()
            HStack {
                Text("只更新本機設定，略過無效列。").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("取消") { step.templatesOpen = false }
                Button("套用 \(count) 筆") { apply() }.buttonStyle(AccentButtonStyle()).disabled(count == 0)
            }
        }
        .onAppear {
            library = UserDefaults.standard.dictionary(forKey: libraryKey) as? [String:String] ?? [:]
            target = host.favoriteKey
            unit = step.unit
            capture()
            #if QA
            if step.templateDemo {
                load(PointTemplate.example + "\n1,holdingRegisters,65535,0,累計運轉,UInt32,ABCD,1,0,h", "meter.csv")
            }
            #endif
        }
        .onChange(of: target) { refresh() }
        .onChange(of: unit) { refresh() }
        .alert("儲存範本", isPresented: $naming) {
            TextField("名稱", text: $name)
            Button("取消", role: .cancel) {}
            Button("儲存") {
                library[trimmed] = PointTemplate.csv(entries)
                UserDefaults.standard.set(library, forKey: libraryKey)
                title = trimmed
            }.disabled(trimmed.isEmpty || library[trimmed] != nil)
        } message: { Text("請輸入未使用的名稱。") }
    }

    private var source: some View {
        HStack {
            Menu {
                Menu("目前設備的標籤") {
                    Button("0 起算") { capture() }
                    Button("1 起算") { capture(base: 1) }
                }
                Button("匯入 CSV…") { open() }
                Button("下載 CSV 範例…") { export(PointTemplate.example) }
                Divider()
                ForEach(library.keys.sorted(), id: \.self) { key in
                    Button { load(library[key] ?? "", key) } label: { Text(verbatim: key) }
                }
            } label: { Text(title.isEmpty ? String(localized: "選擇來源") : title).lineLimit(1) }
            .frame(width: 158)
            Menu {
                Button("儲存範本") { name = ""; naming = true }
                Button("匯出 CSV…") { export(PointTemplate.csv(entries)) }
            } label: { Image(systemName: "square.and.arrow.up") }
            .frame(width: 48).help("儲存範本").disabled(entries.isEmpty || entries.contains { $0.error != nil })
        }
    }

    private var destination: some View {
        HStack {
            Picker("目標", selection: $target) {
                ForEach(targets, id: \.favoriteKey) { h in
                    Text(verbatim: model.displayName(h) == h.ip ? h.ip : model.displayName(h) + " · " + h.ip).tag(h.favoriteKey)
                }
            }.frame(maxWidth: 250)
            Picker("Unit ID", selection: $unit) {
                ForEach(0..<256) { i in Text(String(i)).tag(UInt8(i)) }
            }.frame(width: 120)
        }
    }

    private var comparison: some View {
        let items = shown
        let selected = items.first { $0.id == selection } ?? items.first
        return HStack(spacing: 0) {
            List(items, selection: $selection) { item in
                HStack(spacing: 7) {
                    Text(verbatim: "#\(item.id)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    if item.entry.error == nil {
                        Text(String(item.entry.address)).font(Theme.mono(13, .bold))
                        Text(verbatim: item.entry.label.name).lineLimit(1).help(item.entry.label.name)
                    } else { Text(item.error ?? "").lineLimit(1) }
                    Spacer()
                    Text(statuses[item.status]).foregroundStyle(colors[item.status]).fixedSize()
                    if replace.contains(item.id) { Image(systemName: "checkmark") }
                }.padding(.vertical, 5).tag(item.id)
            }.listStyle(.plain).frame(minWidth: 185)
            Divider()
            ScrollView {
                if let item = selected {
                    VStack(alignment: .leading, spacing: 10) {
                        if item.entry.error == nil {
                            Text(verbatim: "\(item.entry.table.rawValue) · \(item.entry.address)").font(.headline)
                            HStack(alignment: .top) {
                                column("目標現況", item.existing)
                                column("範本內容", item.entry.label)
                            }
                        }
                        if let reason = item.error {
                            Text(verbatim: "#\(item.id) · \(reason)").foregroundStyle(Theme.accent)
                        } else if item.existing != nil {
                            Divider()
                            Toggle("改用範本", isOn: Binding(get: { replace.contains(item.id) }, set: {
                                if $0 { replace.insert(item.id) } else { replace.remove(item.id) }
                            }))
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(12)
                }
            }.frame(minWidth: 210)
        }.background(.quaternary.opacity(0.4))
    }

    private func column(_ heading: LocalizedStringKey, _ label: ModbusLabel?) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(heading).font(.caption).foregroundStyle(.secondary)
            if let l = label {
                Text(verbatim: l.name).bold()
                if let spec = l.encoding {
                    Text(verbatim: spec.type)
                    Text(verbatim: spec.order).foregroundStyle(Theme.accent)
                    Text(spec.base == 0 ? LocalizedStringKey("0 起算") : "1 起算")
                } else { Text("沿用讀取格式") }
                Text(verbatim: "× \(l.scale) + \(l.offset)")
                Text(verbatim: l.unit)
            } else { Text("—") }
        }.frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
    }

    private func capture(base: Int = 0) {
        let labels = ModbusLabels.load(host: model.site.key(host.favoriteKey), unit: step.unit, table: step.table)
        let source = labels.isEmpty ? "" : "\(step.table.rawValue) · ID \(step.unit)"
        let points = PointTemplate.capture(labels, table: step.table, fallback: PointEncoding(step.format, swap: step.wordSwap, base: base))
        load(points.isEmpty ? "" : PointTemplate.csv(points), source)
    }

    private func load(_ csv: String, _ source: String) {
        title = source
        entries = []
        error = ""
        if !csv.isEmpty {
            do { entries = try PointTemplate.parse(csv) }
            catch { self.error = error.localizedDescription }
        }
        refresh()
    }

    private func refresh() {
        snapshot = PointTemplate.load(host: model.site.key(target), unit: unit)
        review = PointTemplate.review(entries, against: snapshot)
        replace = []
        filter = 0
        selection = review.first { $0.status == 2 }?.id ?? review.first?.id
    }

    private func apply() {
        guard !model.retired, let device = targets.first(where: { $0.favoriteKey == target }) else {
            error = String(localized: "目標已變更，請重新預覽")
            return
        }
        let sessions = model.pointSessions(device)
        guard !sessions.contains(where: { $0.busy }) else { error = String(localized: "請先停止目標設備的監看"); return }
        do {
            try PointTemplate.apply(review, replacing: replace, snapshot: snapshot, host: model.site.key(target), unit: unit)
            for session in sessions where session.modbus.lastUnit == unit &&
                review.contains(where: { $0.included(replace) && $0.entry.table == session.modbus.lastTable }) {
                session.modbus.labelHost = model.site.key(target)
                session.modbus.refreshPoints()
            }
            step.templatesOpen = false
            step.state = .done(String(localized: "已套用 \(count) 筆") + " · \(device.ip) · Unit ID \(unit)")
        } catch { self.error = error.localizedDescription; refresh() }
    }

    private func open() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let file = try FileHandle(forReadingFrom: url)
            defer { try? file.close() }
            let bytes = try file.read(upToCount: 2_000_001) ?? Data()
            guard let text = String(data: bytes, encoding: .utf8), !text.isEmpty else { throw ModbusError.invalid("UTF-8 CSV") }
            load(text, url.lastPathComponent)
        } catch { load("", ""); self.error = error.localizedDescription }
    }

    private func export(_ csv: String) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.nameFieldStringValue = "modbus-template.csv"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try csv.write(to: url, atomically: true, encoding: .utf8) }
        catch { self.error = error.localizedDescription }
    }
}
