import AppKit
import ScannerCore
import SwiftUI
import UniformTypeIdentifiers

/// 工具視窗（SNMP Walk、Modbus）要操作的主機
struct ToolTarget: Codable, Hashable {
    var ip = ""
    var key = ""    // Keychain account：主機的 favoriteKey（有 MAC 用 MAC）
    var name = ""

    init() {}
    init(_ h: ScanHost) { ip = h.ip; key = h.favoriteKey; name = h.name ?? h.ip }

    /// 視窗裡手動改了 IP 時，Keychain 改用 IP 當 key
    func key(forIP ip: String) -> String { ip == self.ip && !key.isEmpty ? key : "ip:\(ip)" }
}

/// 把表格存成 CSV（UTF-8 BOM，Excel 可直接開）
@MainActor func saveCSV(name: String, header: [String], rows: [[String]]) throws {
    let panel = NSSavePanel()
    panel.nameFieldStringValue = name
    panel.allowedContentTypes = [.commaSeparatedText]
    guard panel.runModal() == .OK, let url = panel.url else { return }
    func q(_ s: String) -> String { "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }
    let text = "\u{FEFF}" + ([header] + rows).map { $0.map(q).joined(separator: ",") }.joined(separator: "\n") + "\n"
    try text.write(to: url, atomically: true, encoding: .utf8)
}

struct WalkRow: Identifiable {
    let id: Int
    let oid: String, name: String, type: String, value: String
}

struct SNMPWalkView: View {
    let target: ToolTarget
    private let store = CredentialStore()

    @State private var ip = ""
    @State private var creds = SNMPCredentials()
    @State private var rootText = "1.3.6.1.2.1"
    @State private var remember = true
    @State private var rows: [WalkRow] = []
    @State private var filter = ""
    @State private var task: Task<Void, Never>?
    @State private var status = String(localized: "就緒")
    @State private var error: String?

    private var shown: [WalkRow] {
        let q = filter.lowercased()
        return q.isEmpty ? rows : rows.filter { "\($0.oid) \($0.name) \($0.value)".lowercased().contains(q) }
    }

    var body: some View {
        VStack(spacing: 0) {
            Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 8) {
                GridRow {
                    Text("主機").gridColumnAlignment(.trailing)
                    HStack {
                        TextField("主機", text: $ip).frame(width: 160).labelsHidden()
                        Text(verbatim: "Port")
                        TextField("Port", value: $creds.port, format: .number.grouping(.never)).frame(width: 70).labelsHidden()
                        Picker("版本", selection: $creds.version) {
                            ForEach(SNMPVersion.allCases, id: \.self) { Text(verbatim: $0.rawValue) }
                        }
                        .fixedSize()
                    }
                }
                if creds.version == .v3 {
                    GridRow {
                        Text("使用者")
                        HStack {
                            TextField("使用者", text: $creds.user).frame(width: 160).labelsHidden()
                            Text(verbatim: "Context")
                            TextField("Context", text: $creds.contextName).frame(width: 120).labelsHidden()
                        }
                    }
                    GridRow {
                        Text("驗證")
                        HStack {
                            Picker("驗證", selection: $creds.auth) {
                                Text("無").tag(SNMPAuthProtocol?.none)
                                ForEach(SNMPAuthProtocol.allCases, id: \.self) { Text(verbatim: $0.rawValue).tag(SNMPAuthProtocol?.some($0)) }
                            }
                            .labelsHidden().frame(width: 110)
                            SecureField("驗證密碼", text: $creds.authPassword).frame(width: 200).disabled(creds.auth == nil)
                        }
                    }
                    GridRow {
                        Text("加密")
                        HStack {
                            Picker("加密", selection: $creds.priv) {
                                Text("無").tag(SNMPPrivProtocol?.none)
                                ForEach(SNMPPrivProtocol.allCases, id: \.self) { Text(verbatim: $0.rawValue).tag(SNMPPrivProtocol?.some($0)) }
                            }
                            .labelsHidden().frame(width: 110).disabled(creds.auth == nil)
                            SecureField("加密密碼", text: $creds.privPassword).frame(width: 200).disabled(creds.priv == nil)
                        }
                    }
                } else {
                    GridRow {
                        Text(verbatim: "Community")
                        SecureField("Community", text: $creds.community).frame(width: 200).labelsHidden()
                    }
                }
                GridRow {
                    Text("起始 OID")
                    HStack {
                        TextField("起始 OID", text: $rootText).frame(width: 200).labelsHidden()
                        Menu("常用") {
                            ForEach(SNMPNames.shortcuts, id: \.oid) { s in
                                Button("\(s.name)  (\(s.oid))") { rootText = s.oid }
                            }
                        }
                        .fixedSize()
                        Toggle("記住在 Keychain", isOn: $remember)
                        Spacer()
                        Button(task == nil ? LocalizedStringKey("開始 Walk") : "停止") { task == nil ? start() : task?.cancel() }
                            .keyboardShortcut(.defaultAction)
                    }
                }
            }
            .padding(10)

            Table(shown) {
                TableColumn("名稱") { r in Text(r.name).textSelection(.enabled) }.width(min: 140, ideal: 200)
                TableColumn("OID") { r in Text(r.oid).font(.body.monospaced()).textSelection(.enabled) }.width(min: 140, ideal: 220)
                TableColumn("型別", value: \.type).width(min: 70, ideal: 100)
                TableColumn("值") { r in Text(r.value).textSelection(.enabled) }.width(min: 160, ideal: 320)
            }

            HStack {
                if task != nil { ProgressView().controlSize(.small) }
                Text(error ?? status).foregroundStyle(error == nil ? Color.secondary : Color.red).lineLimit(2)
                Spacer()
                TextField("過濾", text: $filter).frame(width: 180).textFieldStyle(.roundedBorder)
                Button("忘記這台的設定") {
                    store.delete(account: target.key(forIP: ip))
                    creds = SNMPCredentials()
                }
                Button("匯出 CSV") {
                    do {
                        try saveCSV(name: "snmpwalk-\(ip).csv", header: ["OID", String(localized: "名稱"), String(localized: "型別"), String(localized: "值")],
                                    rows: shown.map { [$0.oid, $0.name, $0.type, $0.value] })
                    } catch { self.error = error.localizedDescription }
                }
                .disabled(rows.isEmpty)
            }
            .font(.callout)
            .padding(8)
        }
        .frame(minWidth: 820, minHeight: 520)
        .navigationTitle(Text("SNMP Walk — \(target.name.isEmpty ? ip : target.name)"))
        .onAppear {
            ip = target.ip
            if let saved = store.load(SNMPCredentials.self, account: target.key(forIP: ip)) { creds = saved }
        }
        .onDisappear { task?.cancel() }
        // 手動輸入主機時，若 Keychain 有這台的設定就帶入
        .onChange(of: ip) { _, new in
            if let saved = store.load(SNMPCredentials.self, account: target.key(forIP: new)) { creds = saved }
        }
    }

    private func start() {
        guard let host = IPv4.parse(ip) else { error = String(localized: "主機必須是 IPv4 位址"); return }
        guard let root = OID(rootText) else { error = String(localized: "OID 格式不正確"); return }
        if creds.auth == nil { creds.priv = nil }
        error = nil
        rows = []
        status = String(localized: "Walk 中…")
        let account = target.key(forIP: ip), creds = creds, remember = remember
        task = Task {
            var buffer: [WalkRow] = []
            var n = 0
            @MainActor func flush() { rows += buffer; buffer.removeAll() }
            do {
                for try await vb in SNMPClient.walkStream(host: host, credentials: creds, root: root) {
                    buffer.append(WalkRow(id: n, oid: vb.oid.description, name: SNMPNames.name(for: vb.oid),
                                          type: vb.value.typeName, value: vb.value.display))
                    n += 1
                    if buffer.count >= 200 { flush() }   // 分批更新表格，避免上萬筆時一筆一筆重繪
                }
                flush()
                status = Task.isCancelled ? String(localized: "已停止") : String(localized: "完成，共 \(n) 筆")
                if remember, n > 0 { try? store.save(creds, account: account) }
            } catch {
                flush()
                self.error = error.localizedDescription
            }
            task = nil
        }
    }
}
