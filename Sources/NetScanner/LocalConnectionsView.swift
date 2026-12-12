import ScannerCore
import SwiftUI

/// 本機哪些 port 在監聽、哪些連線正在使用（lsof）
/// 本機連線頁的資料；放在視窗層，讓視窗層的設定欄也讀得到選中的那一列
@Observable @MainActor final class LocalModel {
    enum Filter: String, CaseIterable { case all = "全部", listening = "監聽中", connected = "連線中" }

    var sockets: [LocalSocket] = []
    var filter = Filter.all
    var loading = false
    var selection: LocalSocket.ID?
    var pendingKill: LocalSocket?   // 等使用者確認要結束的程式
    var killError: String?

    var selected: LocalSocket? { sockets.first { $0.id == selection } }

    func end(_ s: LocalSocket, force: Bool) {
        do {
            try NetScan.terminate(pid: s.pid, force: force)
        } catch {
            killError = error.localizedDescription
            return
        }
        selection = nil
        Task {
            try? await Task.sleep(for: .milliseconds(500))   // 等程式關掉 socket 再重新整理
            await reload()
        }
    }

    func reload() async {
        loading = true
        // 監聽中的排前面，再依 port 排序
        sockets = await NetScan.localSockets().sorted {
            ($0.isListening ? 0 : 1, $0.localPort, $0.command) < ($1.isListening ? 0 : 1, $1.localPort, $1.command)
        }
        loading = false
    }
}

struct LocalConnectionsView: View {

    @Bindable var model: LocalModel
    let search: String
    let refreshToken: Int              // 選單「重新整理本機連線」（⌘R）每按一次加 1

    private var shown: [LocalSocket] {
        let q = search.lowercased()
        return model.sockets.filter { s in
            switch model.filter {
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
            VStack(alignment: .leading, spacing: 0) {
                PageHeading(command: "lsof", title: "-nP -i", detail: String(localized: "只列出目前使用者的程式；系統服務要在終端機執行 sudo lsof -nP -i")) {
                    if model.loading { ProgressView().controlSize(.small) }
                    Button("重新整理") { Task { await model.reload() } }
                        .help("重新讀取本機連線（⌘R）")
                        .disabled(model.loading)
                }
                // 大數字就是篩選：點了只看那一類
                HStack(alignment: .bottom, spacing: 36) {
                    BigStat(value: "\(model.sockets.count)", label: "個 socket", selected: model.filter == .all) { model.filter = .all }
                    BigStat(value: "\(model.sockets.filter(\.isListening).count)", label: "個監聽中", selected: model.filter == .listening) {
                        model.filter = model.filter == .listening ? .all : .listening
                    }
                    BigStat(value: "\(model.sockets.filter { $0.remote != nil }.count)", label: "個連線中", selected: model.filter == .connected) {
                        model.filter = model.filter == .connected ? .all : .connected
                    }
                    Spacer(minLength: 0)
                }
                .padding(.vertical, 14)
            }
            .padding(.horizontal, 20)
            .padding(.top, 14)
            Divider()

            Table(shown, selection: $model.selection) {
                TableColumn("程式") { s in Text(s.command).textSelection(.enabled) }
                    .width(min: 120, ideal: 160)
                TableColumn("PID") { s in Text(String(s.pid)).font(Theme.mono(12)).foregroundStyle(.secondary) }
                    .width(60)
                TableColumn("協定") { s in Text("\(s.proto) \(s.family == "IPv6" ? "v6" : "v4")") }
                    .width(70)
                TableColumn("本機位址") { s in Text(s.local).font(Theme.mono(13, .bold)).textSelection(.enabled) }
                    .width(min: 140, ideal: 200)
                TableColumn("遠端位址") { s in Text(s.remote ?? "").font(Theme.mono(12)).foregroundStyle(.secondary).textSelection(.enabled) }
                    .width(min: 140, ideal: 220)
                TableColumn("狀態") { s in
                    Text(s.state ?? (s.isListening ? "LISTEN" : ""))
                        .font(Theme.mono(12))
                        .foregroundStyle(s.isListening ? Color.green : Color.secondary)
                }
                .width(min: 80, ideal: 100)
            }
            .alternatingRowBackgrounds(.disabled)
            .contextMenu(forSelectionType: LocalSocket.ID.self) { ids in
                if let s = model.sockets.first(where: { $0.id == ids.first }) {
                    Button("結束程式…") { model.pendingKill = s }
                }
            }

        }
        .task { await model.reload() }
        .onChange(of: refreshToken) { Task { await model.reload() } }
        .alert(model.pendingKill.map { Text("要結束「\($0.command)」（PID \(String($0.pid))）嗎？") } ?? Text(verbatim: ""),
               isPresented: Binding(get: { model.pendingKill != nil }, set: { if !$0 { model.pendingKill = nil } }),
               presenting: model.pendingKill) { s in
            Button("取消", role: .cancel) {}.keyboardShortcut(.defaultAction)
            Button("結束", role: .destructive) { model.end(s, force: false) }
            Button("強制結束", role: .destructive) { model.end(s, force: true) }
        } message: { s in
            Text("它正在使用 \(s.local)。強制結束會立刻停止程式，未儲存的資料可能遺失。")
        }
        .alert("無法結束程式", isPresented: Binding(get: { model.killError != nil }, set: { if !$0 { model.killError = nil } })) {
            Button("好") {}
        } message: {
            Text(model.killError ?? "")
        }
    }
}

/// 本機連線頁的設定欄：選中那一列的程式細節與結束按鈕（掛在視窗層）
struct LocalDetails: View {
    let model: LocalModel

    var body: some View { details }

    /// 右側設定欄：選中那一列的程式細節與結束按鈕（和主機頁一樣，動作都在右邊）
    @ViewBuilder private var details: some View {
        if let s = model.selected {
            VStack(spacing: 0) {
                Form {
                    Section(s.command) {
                        LabeledContent(String("PID"), value: String(s.pid))
                        LabeledContent("佔用", value: s.local)
                        if let remote = s.remote { LabeledContent("遠端位址", value: remote) }
                        LabeledContent("狀態", value: s.state ?? (s.isListening ? "LISTEN" : "—"))
                        LabeledContent("同程式其他 socket", value: String(model.sockets.filter { $0.pid == s.pid }.count - 1))
                    }
                    Section {
                        Text("只結束這一個 PID，不會連同名的其他程式一起關。").foregroundStyle(.secondary)
                    }
                }
                .formStyle(.grouped)
                Button("結束程式…", role: .destructive) { model.pendingKill = s }
                    .buttonStyle(AccentButtonStyle())
                    .frame(maxWidth: .infinity)
                    .padding(12)
            }
        } else {
            ContentUnavailableView("選一列查看程式細節", systemImage: "cursorarrow.click",
                                   description: Text("可以在這裡結束佔用 port 的程式。"))
        }
    }
}
