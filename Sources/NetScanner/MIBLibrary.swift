import AppKit
import ScannerCore
import SwiftUI

/// 使用者匯入的 MIB 檔：複製到 Application Support，所有主機共用
@Observable @MainActor final class MIBLibrary {
    static let shared = MIBLibrary()

    private(set) var index = MIBIndex()
    private(set) var loading = false
    var error: String?

    let folder: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent(Bundle.main.bundleIdentifier ?? "NetScanner").appendingPathComponent("MIBs")
    }()

    private init() { Task { await reload() } }

    func reload() async {
        loading = true
        let folder = folder
        index = await Task.detached {
            let urls = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
            let files = urls.filter { !$0.lastPathComponent.hasPrefix(".") }.compactMap { url -> (String, String)? in
                guard let data = try? Data(contentsOf: url) else { return nil }
                // MIB 檔多半是 ASCII；偶爾有 Latin-1 的作者名稱
                let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1)
                return text.map { (url.lastPathComponent, $0) }
            }
            return MIBIndex.build(files)
        }.value
        loading = false
    }

    func importFiles() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.message = String(localized: "選擇 MIB 檔（.mib、.my、.txt）；有 IMPORTS 其他 MIB 的話一起選")
        guard panel.runModal() == .OK else { return }
        importURLs(panel.urls)
    }

    func importURLs(_ urls: [URL]) {
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let fm = FileManager.default
            for url in urls {
                let dest = folder.appendingPathComponent(url.lastPathComponent)
                // 選到的就是資料夾裡那個檔案：已經匯入過，不要先刪再複製（會把它弄丟）
                if url.resolvingSymlinksInPath().standardizedFileURL == dest.resolvingSymlinksInPath().standardizedFileURL { continue }
                // 先複製成暫存檔，成功後才取代舊檔；複製失敗時舊檔還在
                let tmp = folder.appendingPathComponent(".import-\(UUID().uuidString)")
                try fm.copyItem(at: url, to: tmp)
                if fm.fileExists(atPath: dest.path) {
                    _ = try fm.replaceItemAt(dest, withItemAt: tmp)
                } else {
                    try fm.moveItem(at: tmp, to: dest)
                }
            }
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
        Task { await reload() }
    }

    func remove(_ module: MIBIndex.Module) {
        do {
            try FileManager.default.trashItem(at: folder.appendingPathComponent(module.file), resultingItemURL: nil)
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
        Task { await reload() }
    }
}

/// SNMP 設定欄裡的「MIB 檔」區塊
struct MIBSection: View {
    @State private var library = MIBLibrary.shared

    var body: some View {
        Section {
            ForEach(library.index.modules, id: \.file) { m in
                LabeledContent {
                    Button(role: .destructive) { library.remove(m) } label: { Image(systemName: "minus.circle") }
                        .buttonStyle(.borderless)
                        .help("移除這個 MIB 檔（移到垃圾桶）")
                } label: {
                    Text(m.name)
                    Text("\(m.objects) 個定義 · \(m.file)")
                }
            }
            Button("匯入 MIB 檔…", action: library.importFiles)
        } header: {
            Text("MIB 檔")
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                if library.index.unresolved > 0 {
                    Text("有 \(library.index.unresolved) 個定義找不到上層節點：請把它 IMPORTS 的 MIB 檔也一起匯入。")
                        .foregroundStyle(Theme.accent)
                }
                if let e = library.error { Text(e).foregroundStyle(Theme.accent) }
                Text("匯入後，結果的名稱、列舉值（例如 up (1)）與說明會改用 MIB 的定義；所有主機共用。")
                    .foregroundStyle(.secondary)
            }
            .multilineTextAlignment(.leading)
        }
    }
}
