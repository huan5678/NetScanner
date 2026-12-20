import Foundation
import Network
import Observation

/// 使用者的本機註記。與掃描資料分開，保留原始名稱，也不跟著最愛或 CSV 匯出。
public struct DeviceDetails: Codable, Equatable, Sendable {
    public var alias = ""
    public var location = ""
    public var category: String?
    public var important: Bool?
    public var assetID = ""
    public var tags: [String] = []
    public var notes = ""
    public var managementURL = ""

    public init() {}

    public mutating func addTags(_ text: String) {
        for part in text.split(whereSeparator: { ",，、".contains($0) || $0.isNewline }) {
            let tag = part.trimmingCharacters(in: .whitespacesAndNewlines)
            if !tag.isEmpty && !tags.contains(tag) { tags.append(tag) }
        }
    }

    public var webURL: URL? {
        let text = managementURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.contains("\\"),
              let parts = URLComponents(string: text, encodingInvalidCharacters: false),
              let scheme = parts.scheme?.lowercased(), scheme == "https" || scheme == "http",
              let host = parts.host, !host.isEmpty, parts.user == nil, parts.password == nil,
              let range = parts.rangeOfHost, let string = parts.string else { return nil }
        // Foundation 對空白或溢位的 port 也可能回傳 nil，須區分未填與無效。
        if string[range.upperBound...].hasPrefix(":") {
            guard let port = parts.port, (1...65535).contains(port) else { return nil }
        }
        if host.hasPrefix("[") && host.hasSuffix("]") {
            guard IPv6Address(String(host.dropFirst().dropLast())) != nil else { return nil }
        } else {
            let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: ".-_"))
            guard !host.hasPrefix("."), !host.contains(".."),
                  host.rangeOfCharacter(from: allowed.inverted) == nil else { return nil }
        }
        return parts.url
    }

    public var hasInvalidURL: Bool {
        !managementURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && webURL == nil
    }

    public func name(for host: ScanHost) -> String? { alias.isEmpty ? host.name : alias }

    public func matches(_ query: String, host: ScanHost, includeServices: Bool = false) -> Bool {
        guard !query.isEmpty else { return true }
        var fields = [host.name ?? "", host.ip, host.vendor ?? "", host.mac ?? "", alias, location, assetID, category ?? ""] + tags
        if includeServices {
            fields += host.ports.map { "\($0.port) \($0.service) \($0.banner ?? "")" }
        }
        return fields.joined(separator: " ").localizedCaseInsensitiveContains(query)
    }

    fileprivate func cleaned() -> DeviceDetails {
        var copy = self
        for field in [\Self.alias, \.location, \.assetID, \.notes, \.managementURL] {
            copy[keyPath: field] = self[keyPath: field].trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let kind = category?.trimmingCharacters(in: .whitespacesAndNewlines)
        copy.category = kind?.isEmpty == false ? kind : nil
        copy.important = important == true ? true : nil
        copy.tags = []
        for tag in tags { copy.addTags(tag) }
        return copy
    }
}

@MainActor @Observable public final class DeviceDirectory {
    public static let shared = DeviceDirectory()
    private let defaults: UserDefaults
    private let key: String
    private var records: [String: DeviceDetails]

    public init(defaults: UserDefaults = .standard, siteID: String = "default") {
        self.defaults = defaults
        let key = "deviceDetails.\(siteID)"
        self.key = key
        let saved = defaults.dictionary(forKey: key) ?? [:]
        records = saved.compactMapValues { value in
            guard let data = value as? Data else { return nil }
            return try? JSONDecoder().decode(DeviceDetails.self, from: data)
        }
    }

    // 只接受同一個識別碼。已有 MAC 時不可用 IP 找回其他設備的資料。
    public subscript(host: ScanHost) -> DeviceDetails {
        records[host.favoriteKey.uppercased()] ?? DeviceDetails()
    }

    public func save(_ details: DeviceDetails, for host: ScanHost) throws {
        let value = details.cleaned()
        guard !value.hasInvalidURL else { throw URLError(.badURL) }
        let id = host.favoriteKey.uppercased()
        var saved = defaults.dictionary(forKey: key) ?? [:]
        let record = value == DeviceDetails() ? nil : value
        saved[id] = try record.map { try JSONEncoder().encode($0) }
        defaults.set(saved, forKey: key)
        records[id] = record
    }
}
