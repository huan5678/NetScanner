import Foundation

/// GitHub 上的一個 release
public struct Release: Equatable, Sendable {
    public let version: String        // 去掉 v 的版本，例如 0.4
    public let notes: String
    public let page: URL
    public let assets: [String: URL]  // 檔名 → 下載網址

    public init(version: String, notes: String, page: URL, assets: [String: URL]) {
        self.version = version; self.notes = notes; self.page = page; self.assets = assets
    }
}

public enum UpdateError: LocalizedError, Equatable {
    case badResponse
    case noAsset(String)
    case verifyFailed(String)
    case notNewer(String)

    public var errorDescription: String? {
        switch self {
        case .badResponse: String(localized: "讀不到 GitHub 上的版本資訊，請稍後再試")
        case .noAsset(let name): String(localized: "這個版本沒有 \(name)，請到下載頁手動下載")
        case .verifyFailed(let why): String(localized: "下載的 App 簽章跟目前的不同，已停止更新：\(why)")
        case .notNewer(let v): String(localized: "下載到的是 v\(v)，不比目前新，已停止更新")
        }
    }
}

public enum Updates {
    public static let latestURL = URL(string: "https://api.github.com/repos/huan5678/NetScanner/releases/latest")!

    /// "v0.3.1" → [0, 3, 1]；看不懂的段落當 0
    public static func components(_ version: String) -> [Int] {
        let trimmed = version.hasPrefix("v") ? String(version.dropFirst()) : version
        return trimmed.split(separator: ".").map { Int($0) ?? 0 }
    }

    public static func isNewer(_ candidate: String, than current: String) -> Bool {
        let a = components(candidate), b = components(current)
        for i in 0..<max(a.count, b.count) {
            let x = i < a.count ? a[i] : 0, y = i < b.count ? b[i] : 0
            if x != y { return x > y }
        }
        return false
    }

    /// 跟 build-app.sh 打包出來的檔名一致
    public static func assetName(version: String, arm64: Bool) -> String {
        "NetScanner-v\(version)-" + (arm64 ? "AppleSilicon-M-arm64" : "Intel-x86_64") + ".zip"
    }

    public static func parseLatest(_ data: Data) throws -> Release {
        struct Asset: Decodable { let name: String; let browser_download_url: URL }
        struct Body: Decodable { let tag_name: String; let body: String?; let html_url: URL; let assets: [Asset] }
        guard let b = try? JSONDecoder().decode(Body.self, from: data) else { throw UpdateError.badResponse }
        let version = b.tag_name.hasPrefix("v") ? String(b.tag_name.dropFirst()) : b.tag_name
        return Release(version: version, notes: b.body ?? "", page: b.html_url,
                       assets: Dictionary(b.assets.map { ($0.name, $0.browser_download_url) }, uniquingKeysWith: { a, _ in a }))
    }

    static let pageURL = URL(string: "https://github.com/huan5678/NetScanner/releases/latest")!

    /// 先問 GitHub API（有說明文字）；API 每小時只給 60 次，超過就改讀網頁轉址拿版本號
    public static func latest() async throws -> Release {
        var req = URLRequest(url: latestURL)
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue("NetScanner", forHTTPHeaderField: "User-Agent")
        if let (data, response) = try? await URLSession.shared.data(for: req),
           (response as? HTTPURLResponse)?.statusCode == 200, let r = try? parseLatest(data) {
            return r
        }
        var head = URLRequest(url: pageURL)
        head.httpMethod = "HEAD"
        let (_, response) = try await URLSession.shared.data(for: head)
        guard let final = response.url, let r = releaseFromTagURL(final) else { throw UpdateError.badResponse }
        return r
    }

    /// `…/releases/tag/v0.4` → 版本 0.4，下載網址照 build-app.sh 的檔名規則組出來（沒有說明文字）
    public static func releaseFromTagURL(_ url: URL) -> Release? {
        let parts = url.pathComponents
        guard let i = parts.firstIndex(of: "tag"), i + 1 < parts.count else { return nil }
        let tag = parts[i + 1]
        let version = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
        guard !components(version).isEmpty, components(version).allSatisfy({ $0 >= 0 }) else { return nil }
        let base = URL(string: "https://github.com/huan5678/NetScanner/releases/download/\(tag)/")!
        let names = [assetName(version: version, arm64: true), assetName(version: version, arm64: false)]
        return Release(version: version, notes: "", page: url,
                       assets: Dictionary(uniqueKeysWithValues: names.map { ($0, base.appendingPathComponent($0)) }))
    }

    // MARK: 簽章檢查

    /// `codesign -d -r-` 輸出裡 designated => 之後的那段
    public static func parseRequirement(_ text: String) -> String? {
        guard let r = text.range(of: "designated => ") else { return nil }
        let req = text[r.upperBound...].split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        return req.isEmpty ? nil : req
    }

    /// 臨時簽章的要求只有 cdhash，每次打包都不同，不能拿來比對新版本
    public static func isStableRequirement(_ req: String) -> Bool { !req.hasPrefix("cdhash") }

    // 只有由既有發行憑證簽署的過渡版可切換信任來源，正式版永不回頭接受舊憑證。
    static let legacyRequirement = #"identifier "local.netscanner" and certificate leaf = H"d3c7560917590dc55f12149c0cca9e42a4f4754b""#
    static let developerRequirement = #"identifier "local.netscanner" and anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] exists and certificate leaf[field.1.2.840.113635.100.6.1.13] exists and certificate leaf[subject.OU] = "YR5U4S48F4""#

    public static func updateRequirement(current: String, version: String) -> String {
        if version == "0.13.1", current == legacyRequirement { return developerRequirement }
        return current
    }

    /// 目前這個 App 的簽章要求
    public static func designatedRequirement(of app: URL) async -> String? {
        let r = await run("/usr/bin/codesign", ["-d", "-r-", app.path])
        return parseRequirement(r.out + r.err)
    }

    /// 新下載的 App 必須通過嚴格檢查，而且滿足目前 App 的簽章要求（同一張憑證、同一個 bundle id）
    public static func verify(_ app: URL, matches requirement: String) async throws {
        let r = await run("/usr/bin/codesign", ["--verify", "--deep", "--strict", "--all-architectures", "-R=\(requirement)", app.path])
        guard r.status == 0 else { throw UpdateError.verifyFailed(r.err.trimmingCharacters(in: .whitespacesAndNewlines)) }
    }

    static func run(_ path: String, _ args: [String]) async -> (status: Int32, out: String, err: String) {
        await withCheckedContinuation { c in
            Thread.detachNewThread {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: path)
                p.arguments = args
                let o = Pipe(), e = Pipe()
                p.standardOutput = o
                p.standardError = e
                do { try p.run() } catch { return c.resume(returning: (-1, "", error.localizedDescription)) }
                let od = o.fileHandleForReading.readDataToEndOfFile()
                let ed = e.fileHandleForReading.readDataToEndOfFile()
                p.waitUntilExit()
                c.resume(returning: (p.terminationStatus, String(decoding: od, as: UTF8.self), String(decoding: ed, as: UTF8.self)))
            }
        }
    }
}

/// GitHub release 說明的 Markdown 拆成區塊；SwiftUI 的 Markdown 只認行內語法（粗體、`code`），標題、清單、表格要自己排
public enum NotesBlock: Equatable, Sendable {
    case heading(String)
    case paragraph(String)
    case bullet(String)
    case table(header: [String], rows: [[String]])

    public static func parse(_ md: String) -> [NotesBlock] {
        var out: [NotesBlock] = []
        var table: [[String]] = []
        var afterBlank = true
        func flushTable() {
            guard !table.isEmpty else { return }
            out.append(.table(header: table[0], rows: Array(table.dropFirst())))
            table = []
        }
        for raw in md.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("|") {
                let cells = line.trimmingCharacters(in: CharacterSet(charactersIn: "|")).split(separator: "|", omittingEmptySubsequences: false)
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                // 分隔列 |---|:--:| 不顯示
                if !cells.allSatisfy({ !$0.isEmpty && $0.allSatisfy { "-:".contains($0) } }) { table.append(cells) }
                continue
            }
            flushTable()
            if line.isEmpty { afterBlank = true; continue }
            defer { afterBlank = false }
            if line.hasPrefix("#") {
                out.append(.heading(line.drop(while: { $0 == "#" }).trimmingCharacters(in: .whitespaces)))
            } else if line.hasPrefix("- ") || line.hasPrefix("* ") {
                out.append(.bullet(String(line.dropFirst(2))))
            } else if !afterBlank, case .paragraph(let prev)? = out.last {
                out[out.count - 1] = .paragraph(prev + "\n" + line)   // 連續的文字行併成一段
            } else {
                out.append(.paragraph(line))
            }
        }
        flushTable()
        return out
    }
}
