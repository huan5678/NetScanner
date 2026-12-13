import AppKit
import ScannerCore
import SwiftUI

/// 檢查 GitHub 上的新版本，下載、驗證簽章後替換自己並重新開啟
@Observable @MainActor final class Updater {
    static let shared = Updater()

    enum State: Equatable {
        case idle, checking, upToDate
        case available(Release)
        case installing(String)   // 目前步驟
        case failed(String)
    }

    var state = State.idle
    var showing = false

    static let currentVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    private static let lastCheckKey = "lastUpdateCheck"

    /// 啟動時呼叫：開了自動檢查且距離上次超過一天才查，沒有新版本就不打擾
    func checkOnLaunch() {
        let d = UserDefaults.standard
        guard d.object(forKey: "autoCheckUpdates") as? Bool ?? true else { return }
        if let last = d.object(forKey: Self.lastCheckKey) as? Date, Date().timeIntervalSince(last) < 86_400 { return }
        Task { await check(userInitiated: false) }
    }

    func check(userInitiated: Bool) async {
        if userInitiated { state = .checking; showing = true }
        do {
            let r = try await Updates.latest()
            UserDefaults.standard.set(Date(), forKey: Self.lastCheckKey)
            if Updates.isNewer(r.version, than: Self.currentVersion) {
                state = .available(r)
                showing = true
            } else if userInitiated {
                state = .upToDate
            }
        } catch {
            if userInitiated { state = .failed(error.localizedDescription) }
        }
    }

    /// 只有從 .app 執行、而且簽章是固定身分時才能自動替換；其他情況開下載頁
    var canInstall: Bool { Bundle.main.bundleURL.pathExtension == "app" }

    func install(_ r: Release) async {
        let app = Bundle.main.bundleURL
        let name = Updates.assetName(version: r.version, arm64: Self.isArm64)
        do {
            guard let url = r.assets[name] else { throw UpdateError.noAsset(name) }
            guard let req = await Updates.designatedRequirement(of: app), Updates.isStableRequirement(req) else {
                // 臨時簽章沒辦法確認新版本是同一個發行者，改請使用者自己下載
                NSWorkspace.shared.open(r.page)
                state = .failed(String(localized: "目前的 App 是臨時簽章，無法確認新版本的來源，已開啟下載頁請手動更新"))
                return
            }
            state = .installing(String(localized: "下載 \(name)…"))
            let (zip, _) = try await URLSession.shared.download(from: url)
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("NetScanner-update-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            state = .installing(String(localized: "解壓縮與檢查簽章…"))
            let unzip = Process()
            unzip.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
            unzip.arguments = ["-x", "-k", zip.path, dir.path]
            try unzip.run()
            unzip.waitUntilExit()
            guard unzip.terminationStatus == 0,
                  let newApp = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
                    .first(where: { $0.pathExtension == "app" }) else { throw UpdateError.badResponse }
            let required = Updates.updateRequirement(current: req, version: Self.currentVersion)
            try await Updates.verify(newApp, matches: required)
            let newVersion = Bundle(url: newApp)?.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
            guard Updates.isNewer(newVersion, than: Self.currentVersion) else { throw UpdateError.notNewer(newVersion) }
            try relaunch(replacing: app, with: newApp)
        } catch {
            state = .failed(error.localizedDescription)
        }
    }

    /// 交給一個小 shell：等這個程序結束後換掉 .app（失敗就放回原本的），再打開新版
    private func relaunch(replacing target: URL, with newApp: URL) throws {
        guard FileManager.default.isWritableFile(atPath: target.deletingLastPathComponent().path) else {
            NSWorkspace.shared.activateFileViewerSelecting([newApp])
            throw CocoaError(.fileWriteNoPermission, userInfo: [NSLocalizedDescriptionKey:
                String(localized: "沒有權限替換 \(target.path)；已在 Finder 顯示新版本，請手動拖到「應用程式」")])
        }
        let script = """
        while kill -0 "$1" 2>/dev/null; do sleep 0.2; done
        backup="$2.old-$$"
        if mv "$2" "$backup"; then
          if mv "$3" "$2"; then rm -rf "$backup"; else mv "$backup" "$2"; fi
        fi
        open "$2"
        """
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", script, "sh", String(getpid()), target.path, newApp.path]
        try p.run()
        // 更新對話框還開著時 terminate 會被擋下（v0.4 實測），App 不結束、腳本就一直等。
        // 先關對話框再結束；3 秒後還在就直接退出，替換腳本才接得下去。
        showing = false
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { NSApp.terminate(nil) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { exit(0) }
    }

    static var isArm64: Bool {
        #if arch(arm64)
        true
        #else
        false
        #endif
    }
}

/// 檢查更新的對話框：跟其他對話框同樣的標題列與橙色主要按鈕
struct UpdateSheet: View {
    @Bindable var updater: Updater
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                PageHeading(command: "update", title: title)
                Text("目前版本 v\(Updater.currentVersion)").font(.callout).foregroundStyle(.secondary)
            }
            content
            HStack {
                if case .available(let r) = updater.state {
                    Button("查看說明") { NSWorkspace.shared.open(r.page) }
                }
                Spacer()
                Button(isAvailable ? LocalizedStringKey("稍後") : "關閉", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                if case .available(let r) = updater.state {
                    Button(updater.canInstall ? LocalizedStringKey("更新並重新開啟") : "開啟下載頁") {
                        if updater.canInstall { Task { await updater.install(r) } } else { NSWorkspace.shared.open(r.page) }
                    }
                    .buttonStyle(AccentButtonStyle())
                    .keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(20)
        .frame(width: 480)
    }

    private var isAvailable: Bool { if case .available = updater.state { true } else { false } }

    /// 行內 Markdown（粗體、`code`、連結）
    static func inline(_ md: String) -> AttributedString {
        (try? AttributedString(markdown: md, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(md)
    }

    /// release 說明：標題、段落、清單、表格各自排版
    @ViewBuilder static func notesView(_ text: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(NotesBlock.parse(text).enumerated()), id: \.offset) { _, b in
                switch b {
                case .heading(let t):
                    Text(inline(t)).font(.headline).padding(.top, 4)
                case .paragraph(let t):
                    Text(inline(t))
                case .bullet(let t):
                    HStack(alignment: .firstTextBaseline, spacing: 6) { Text(verbatim: "•"); Text(inline(t)) }
                case .table(let header, let rows):
                    Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 6) {
                        GridRow { ForEach(Array(header.enumerated()), id: \.offset) { Text(inline($0.element)).bold() } }
                        Divider().gridCellUnsizedAxes(.horizontal)
                        ForEach(Array(rows.enumerated()), id: \.offset) { _, r in
                            GridRow { ForEach(Array(r.enumerated()), id: \.offset) { Text(inline($0.element)) } }
                        }
                    }
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var title: String {
        switch updater.state {
        case .available(let r): "v\(r.version)"
        default: "NetScanner"
        }
    }

    @ViewBuilder private var content: some View {
        switch updater.state {
        case .idle, .checking:
            HStack(spacing: 8) { ProgressView().controlSize(.small); Text("檢查中…") }
        case .upToDate:
            Text("已經是最新版本。")
        case .available(let r):
            ScrollView {
                Group {
                    if r.notes.isEmpty { Text("這個版本沒有說明。") } else { Self.notesView(r.notes) }
                }
                    .font(.callout)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
            }
            // ponytail: 固定高度；ScrollView 只給 maxHeight 時，sheet 會把它縮到只剩一行
            .frame(height: 220)
        case .installing(let step):
            HStack(spacing: 8) { ProgressView().controlSize(.small); Text(step) }
        case .failed(let message):
            Label(message, systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(Theme.accent)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
