import AppKit
import Carbon
import ScannerCore
import SwiftUI
import UniformTypeIdentifiers

@main
struct NetScannerApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate
    var body: some Scene {
        WindowGroup("NetScanner") { ContentView() }
            .commands {
                CommandMenu("工具") {
                    OpenToolButton(id: "snmp", title: "SNMP Walk…").keyboardShortcut("1", modifiers: [.command, .shift])
                    OpenToolButton(id: "modbus", title: "Modbus…").keyboardShortcut("2", modifiers: [.command, .shift])
                }
            }
        WindowGroup("SNMP Walk", id: "snmp", for: ToolTarget.self) { $t in SNMPWalkView(target: t ?? ToolTarget()) }
        WindowGroup("Modbus", id: "modbus", for: ToolTarget.self) { $t in ModbusView(target: t ?? ToolTarget()) }
        Settings { SettingsView() }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    // 讓 `swift run`（非 .app）也能出現在 Dock 並取得焦點
    func applicationDidFinishLaunching(_: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
    }
    func applicationShouldTerminateAfterLastWindowClosed(_: NSApplication) -> Bool { true }
    func applicationWillTerminate(_: Notification) { RomanInput.restore() }
}

struct Row: Identifiable {
    let id: String
    var host: ScanHost?   // 只有主機列有值
    var starred = false
    let name: String
    var ip = "", vendor = "", mac = ""
    var children: [Row]?
}

/// 我的最愛：key 為 `ScanHost.favoriteKey`（MAC，沒有才用 IP），存最後一次看到的主機資料到 UserDefaults
enum Favorites {
    static let key = "favorites"
    static func load() -> [String: ScanHost] {
        guard let d = UserDefaults.standard.data(forKey: key),
              let list = try? JSONDecoder().decode([ScanHost].self, from: d) else { return [:] }
        return Dictionary(list.map { ($0.favoriteKey, $0) }, uniquingKeysWith: { a, _ in a })
    }
    static func save(_ favs: [String: ScanHost]) {
        UserDefaults.standard.set(try? JSONEncoder().encode(Array(favs.values)), forKey: key)
    }
}

/// 網段／port 欄位只允許英數輸入法（搜尋欄不限制，才能用中文過濾）。
/// 注音等輸入法會把打的字留在「組字中」，第一次按 Enter 只會送出組字，要按第二次才開始掃描。
/// 切成英數時記住原本的輸入法；離開欄位、App 進入背景或結束時換回去，避免使用者被留在英文。
enum RomanInput {
    private static var saved: TISInputSource?
    /// 目前被限制的 field editor。解除時一定要清掉它的限制：
    /// 否則 App 回到前景時系統會先自動切成英數，接著記下的「原本輸入法」就變成英數。
    private static weak var restricted: NSTextView?

    /// 依目前焦點決定要不要限制。焦點改變、視窗成為／不再是 key window、App 進入背景時呼叫。
    static func update() {
        // 等焦點真正移到新欄位（共用的 field editor）後再判斷
        DispatchQueue.main.async {
            let editor = NSApp.isActive ? NSApp.keyWindow?.firstResponder as? NSTextView : nil
            if let editor, !(editor.delegate is NSSearchField) {
                if saved == nil { saved = TISCopyCurrentKeyboardInputSource().takeRetainedValue() }
                editor.inputContext?.allowedInputSourceLocales = [NSAllRomanInputSourcesLocaleIdentifier]
                restricted = editor
            } else {
                restore()
            }
        }
    }

    /// 解除限制並換回切換前的輸入法
    static func restore() {
        restricted?.inputContext?.allowedInputSourceLocales = nil
        restricted = nil
        guard let s = saved else { return }
        saved = nil
        TISSelectInputSource(s)
    }
}

enum InputField { case range, ports }

enum Tab: String, CaseIterable { case results = "結果", favorites = "我的最愛", local = "本機連線" }

/// 選單「工具」：開一個空白的工具視窗（可自行輸入主機）
struct OpenToolButton: View {
    @Environment(\.openWindow) private var openWindow
    let id: String
    let title: LocalizedStringKey
    var body: some View { Button(title) { openWindow(id: id, value: ToolTarget()) } }
}

struct ContentView: View {
    @Environment(\.openWindow) private var openWindow
    @State private var tab = Tab.results
    @State private var range = NetScan.localSubnet() ?? "192.168.1.1-254"
    @State private var portsText = ""
    @State private var search = ""
    @State private var hosts: [UInt32: ScanHost] = [:]
    @State private var favorites = Favorites.load()
    @State private var scanTask: Task<Void, Never>?
    @State private var progress = 0.0
    @State private var status = String(localized: "就緒")
    @State private var error: String?
    @FocusState private var focus: InputField?

    /// 目前分頁要顯示的主機（掃描時 updateFavorite 已把即時資料寫回最愛）
    private var shownHosts: [ScanHost] {
        let list = tab == .favorites ? Array(favorites.values) : Array(hosts.values)
        return list.sorted { ($0.ipValue, $0.favoriteKey) < ($1.ipValue, $1.favoriteKey) }
    }

    /// 這台主機在最愛裡的 key：先比 MAC，再比沒有 MAC 時存的 IP key
    private func favoriteKey(for h: ScanHost) -> String? {
        if let mac = h.mac, favorites[mac] != nil { return mac }
        let ipKey = "ip:\(h.ip)"
        return favorites[ipKey] != nil ? ipKey : nil
    }

    private var rows: [Row] {
        let q = search.lowercased()
        return shownHosts.compactMap { h in
            let kids = h.ports.map { p in
                Row(id: "\(h.ip)|\(h.mac ?? "")|\(p.id)",
                    name: "\(p.port)/\(p.transport.rawValue)  \(p.service)" + (p.banner.map { "  —  \($0)" } ?? ""))
            }
            // 同一 IP 可能有兩筆最愛（舊 IP key 與新 MAC key），所以 id 同時含 IP 與 MAC
            let row = Row(id: "\(h.ip)|\(h.mac ?? "")", host: h, starred: favoriteKey(for: h) != nil,
                          name: h.name ?? h.ip, ip: h.ip, vendor: h.vendor ?? "", mac: h.mac ?? "",
                          children: kids.isEmpty ? nil : kids)
            if q.isEmpty { return row }
            let hay = ([row.name, row.ip, row.vendor, row.mac] + kids.map(\.name)).joined(separator: " ").lowercased()
            return hay.contains(q) ? row : nil
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            Picker("", selection: $tab) {
                ForEach(Tab.allCases, id: \.self) { Text(LocalizedStringKey($0.rawValue)) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding([.horizontal, .top], 8)

            if tab == .local {
                LocalConnectionsView(search: search)
            } else {
                scannerView
            }
        }
        .searchable(text: $search, prompt: tab == .local ? LocalizedStringKey("過濾程式、位址、port") : "過濾名稱、IP、廠商、服務")
        .frame(minWidth: 820, minHeight: 500)
        .onChange(of: favorites) { Favorites.save($1) }
        .onChange(of: focus) { RomanInput.update() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in RomanInput.update() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in RomanInput.update() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in RomanInput.update() }
    }

    @ViewBuilder private var scannerView: some View {
            HStack {
                // 可貼上多行；以逗號、空白或換行分隔
                TextField("網段，例如 192.168.0.1-254、192.168.0.0/24（可用逗號、空白、換行分隔）",
                          text: $range, axis: .vertical)
                    .lineLimit(1...4)
                    .focused($focus, equals: .range)
                    .disabled(tab == .favorites)   // 我的最愛分頁掃的是最愛清單
                    .help(tab == .favorites ? LocalizedStringKey("我的最愛分頁會直接重新掃描最愛中的主機") : "")
                TextField("Port（留白 = 常用 port），例如 1-1024,3389", text: $portsText)
                    .focused($focus, equals: .ports)
                    .frame(width: 280)
                Button(scanTask == nil ? LocalizedStringKey("掃描") : "停止") { scanTask == nil ? start() : scanTask?.cancel() }
                    .keyboardShortcut(.defaultAction)
            }
            .textFieldStyle(.roundedBorder)
            .onSubmit(start)
            .padding(8)

            Table(rows, children: \.children) {
                TableColumn("") { r in
                    if let h = r.host {
                        Button { toggleFavorite(h) } label: {
                            Image(systemName: r.starred ? "star.fill" : "star")
                                .foregroundStyle(r.starred ? Color.yellow : Color.secondary)
                        }
                        .buttonStyle(.plain)
                        .help(r.starred ? LocalizedStringKey("從我的最愛移除") : "加入我的最愛")
                        .accessibilityLabel(r.starred ? LocalizedStringKey("從我的最愛移除") : "加入我的最愛")
                    }
                }
                .width(22)
                TableColumn("名稱") { r in
                    Label(r.name, systemImage: r.host != nil ? "desktopcomputer" : "point.3.connected.trianglepath.dotted")
                        .textSelection(.enabled)
                }
                .width(min: 200, ideal: 320)
                TableColumn("IP") { r in Text(r.ip).monospacedDigit().textSelection(.enabled) }
                    .width(min: 110, ideal: 120)
                TableColumn("製造商", value: \.vendor)
                TableColumn("MAC 位址") { r in Text(r.mac).font(.body.monospaced()).textSelection(.enabled) }
                    .width(min: 140, ideal: 150)
            }
            .contextMenu(forSelectionType: Row.ID.self) { ids in
                // port 子列也對應到所屬主機（id 以「IP|MAC」開頭）
                if let id = ids.first, let h = shownHosts.first(where: { id.hasPrefix("\($0.ip)|\($0.mac ?? "")") }) {
                    Button("SNMP Walk…") { openWindow(id: "snmp", value: ToolTarget(h)) }
                    Button("Modbus…") { openWindow(id: "modbus", value: ToolTarget(h)) }
                }
            }

            HStack {
                if scanTask != nil { ProgressView(value: progress).frame(width: 120) }
                Text(error ?? status).foregroundStyle(error == nil ? Color.secondary : Color.red)
                Spacer()
                let shown = shownHosts
                Text("\(shown.count) 台主機 · \(shown.reduce(0) { $0 + $1.ports.count }) 個開放 port")
                    .foregroundStyle(.secondary)
                Button("匯出 CSV", action: exportCSV).disabled(shown.isEmpty)
            }
            .font(.callout)
            .padding(8)
    }

    private func toggleFavorite(_ h: ScanHost) {
        if let k = favoriteKey(for: h) { favorites[k] = nil } else { favorites[h.favoriteKey] = h }
    }

    /// 掃描結果更新最愛（MAC 對上就算 IP 變了也更新）；這次沒拿到的欄位保留上次的值。
    /// 原本以 IP 存的最愛，一旦掃到 MAC 就改用 MAC 當 key。
    private func updateFavorite(_ h: ScanHost) {
        guard let k = favoriteKey(for: h), let old = favorites[k] else { return }
        var merged = h
        merged.name = h.name ?? old.name
        merged.mac = h.mac ?? old.mac
        merged.vendor = h.vendor ?? old.vendor
        if h.ports.isEmpty { merged.ports = old.ports }
        favorites[k] = nil
        favorites[merged.favoriteKey] = merged
    }

    private func start() {
        guard scanTask == nil else { return }
        let ips: [UInt32], ports: [UInt16]
        do {
            // 我的最愛分頁：直接重掃最愛清單
            ips = tab == .favorites ? Set(favorites.values.map(\.ipValue)).sorted() : try NetScan.parseRange(range)
            ports = try NetScan.parsePorts(portsText)
        } catch {
            self.error = error.localizedDescription
            return
        }
        guard !ips.isEmpty else { error = String(localized: "我的最愛是空的"); return }
        error = nil
        hosts = [:]
        progress = 0
        scanTask = Task {
            for await event in NetScan.scan(ips: ips, ports: ports) {
                switch event {
                case .host(let h): hosts[h.ipValue] = h; updateFavorite(h)
                case .progress(let p, let s): progress = p; status = s
                }
            }
            if Task.isCancelled { status = String(localized: "已停止") }
            scanTask = nil
        }
    }

    private func exportCSV() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "netscan.csv"
        panel.allowedContentTypes = [.commaSeparatedText]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        func q(_ s: String) -> String { "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }
        var csv = "\u{FEFF}" + String(localized: "IP,名稱,MAC,製造商,開放 Port") + "\n"   // BOM 讓 Excel 正確顯示中文
        for h in shownHosts {
            let ports = h.ports.map { "\($0.port)/\($0.transport.rawValue) \($0.service)" }.joined(separator: "; ")
            csv += [h.ip, h.name ?? "", h.mac ?? "", h.vendor ?? "", ports].map(q).joined(separator: ",") + "\n"
        }
        do { try csv.write(to: url, atomically: true, encoding: .utf8) } catch { self.error = error.localizedDescription }
    }
}
