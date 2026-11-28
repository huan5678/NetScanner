import ScannerCore
import SwiftUI

/// 本機哪些 port 在監聽、哪些連線正在使用（lsof）
struct LocalConnectionsView: View {
    enum Filter: String, CaseIterable { case all = "全部", listening = "監聽中", connected = "連線中" }

    let search: String
    @State private var sockets: [LocalSocket] = []
    @State private var filter = Filter.all
    @State private var loading = false

    private var shown: [LocalSocket] {
        let q = search.lowercased()
        return sockets.filter { s in
            switch filter {
            case .all: break
            case .listening: guard s.isListening else { return false }
            case .connected: guard s.remote != nil else { return false }
            }
            guard !q.isEmpty else { return true }
            return [s.command, "\(s.pid)", s.proto, s.local, s.remote ?? "", s.state ?? ""]
                .joined(separator: " ").lowercased().contains(q)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Picker("", selection: $filter) {
                    ForEach(Filter.allCases, id: \.self) { Text($0.rawValue) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                Spacer()
                if loading { ProgressView().controlSize(.small) }
                Button("重新整理") { Task { await reload() } }
                    .keyboardShortcut("r")
                    .disabled(loading)
            }
            .padding(8)

            Table(shown) {
                TableColumn("程式") { s in Text(s.command).textSelection(.enabled) }
                    .width(min: 120, ideal: 160)
                TableColumn("PID") { s in Text(String(s.pid)).monospacedDigit() }
                    .width(60)
                TableColumn("協定") { s in Text("\(s.proto) \(s.family == "IPv6" ? "v6" : "v4")") }
                    .width(70)
                TableColumn("本機位址") { s in Text(s.local).font(.body.monospaced()).textSelection(.enabled) }
                    .width(min: 140, ideal: 200)
                TableColumn("遠端位址") { s in Text(s.remote ?? "").font(.body.monospaced()).textSelection(.enabled) }
                    .width(min: 140, ideal: 220)
                TableColumn("狀態") { s in
                    Text(s.state ?? (s.isListening ? "LISTEN" : ""))
                        .foregroundStyle(s.isListening ? Color.green : Color.primary)
                }
                .width(min: 80, ideal: 100)
            }

            HStack {
                Text("\(sockets.filter(\.isListening).count) 個監聽 · \(sockets.filter { $0.remote != nil }.count) 個連線")
                Spacer()
                Text("只列出目前使用者的程式；系統服務要在終端機執行 sudo lsof -nP -i")
            }
            .font(.callout)
            .foregroundStyle(.secondary)
            .padding(8)
        }
        .task { await reload() }
    }

    private func reload() async {
        loading = true
        // 監聽中的排前面，再依 port 排序
        sockets = await NetScan.localSockets().sorted {
            ($0.isListening ? 0 : 1, $0.localPort, $0.command) < ($1.isListening ? 0 : 1, $1.localPort, $1.command)
        }
        loading = false
    }
}
