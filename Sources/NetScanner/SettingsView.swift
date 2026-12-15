import AppKit
import SwiftUI

/// 設定（⌘,）：App 介面語言。寫入 AppleLanguages，重新啟動後生效（與系統「App 語言」設定相同機制）。
struct SettingsView: View {
    /// 空字串 = 跟隨系統
    @AppStorage("appLanguage") private var language = ""
    @AppStorage("autoCheckUpdates") private var autoCheckUpdates = true
    @AppStorage("qualityMenu") private var menuEnabled = false
    @State private var changed = false

    private static let languages: [(code: String, name: String)] = [
        ("zh-Hant", "繁體中文"), ("zh-Hans", "简体中文"), ("en", "English"), ("ja", "日本語"), ("ko", "한국어"),
    ]

    var body: some View {
        Form {
            Picker("語言", selection: $language) {
                Text("跟隨系統").tag("")
                // 語言名稱一律用該語言本身顯示，不翻譯
                ForEach(Self.languages, id: \.code) { Text(verbatim: $0.name).tag($0.code) }
            }
            Toggle("自動檢查更新（每天最多一次）", isOn: $autoCheckUpdates)
            Toggle("顯示在選單列，關窗後繼續監測", isOn: $menuEnabled)
            if changed {
                HStack {
                    Text("變更語言後需重新啟動 App 才會生效。").foregroundStyle(.secondary)
                    Button("立即重新啟動", action: relaunch)
                }
            }
        }
        .padding(20)
        .frame(width: 420)
        .onChange(of: language) { _, code in
            if code.isEmpty { UserDefaults.standard.removeObject(forKey: "AppleLanguages") }
            else { UserDefaults.standard.set([code], forKey: "AppleLanguages") }
            changed = true
        }
    }

    private func relaunch() {
        let config = NSWorkspace.OpenConfiguration()
        config.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: config) { _, _ in
            DispatchQueue.main.async { NSApp.terminate(nil) }
        }
    }
}
