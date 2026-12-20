import Foundation

/// A file belongs to one site and one schema. A failed read never falls back to an empty write.
public struct SiteFile<Value: Codable & Sendable>: Sendable {
    private struct Envelope: Codable {
        let version: Int
        let siteID: String
        let value: Value
    }
    private let url: URL
    private let siteID: String

    public init(base: URL, siteID: String, name: String) {
        self.siteID = siteID
        let key = Data(siteID.utf8).base64EncodedString().replacingOccurrences(of: "/", with: "_")
        url = base.appendingPathComponent("Sites").appendingPathComponent(key).appendingPathComponent(name + ".json")
    }

    public func load() throws -> Value? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let file = try JSONDecoder().decode(Envelope.self, from: Data(contentsOf: url))
        guard file.siteID == siteID else { throw SnapshotError.wrongSite }
        guard file.version == 1 else { throw CocoaError(.fileReadUnknown) }
        return file.value
    }

    public func save(_ value: Value) throws {
        let data = try JSONEncoder().encode(Envelope(version: 1, siteID: siteID, value: value))
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try data.write(to: url, options: .atomic)
    }
}

public enum SiteCSV {
    public static func read(_ text: String, header: [String]) throws -> [[String]] {
        guard text.utf8.count <= 2_000_000 else { throw CocoaError(.fileReadTooLarge) }
        let invalid = CocoaError(.fileReadCorruptFile)
        var rows: [[String]] = [], row: [String] = [], value = ""
        var quoted = false, closed = false
        func finish() throws {
            guard !row.isEmpty || !value.isEmpty || closed else { return }
            guard rows.count <= 10000 else { throw CocoaError(.fileReadTooLarge) }
            rows.append(row + [value])
            value = ""
            row = []
            closed = false
        }
        for c in text.dropFirst(text.first == "\u{feff}" ? 1 : 0) {
            if quoted {
                if c == "\"" { quoted = false; closed = true } else { value.append(c) }
            } else if c == "\"" && (value.isEmpty || closed) {
                if closed { value.append("\"") }
                quoted = true
                closed = false
            } else if c == "," {
                guard row.count < 128 else { throw invalid }
                row.append(value)
                value = ""
                closed = false
            } else if c == "\n" || c == "\r" || c == "\r\n" {
                try finish()
            } else {
                if closed || c == "\"" { throw invalid }
                value.append(c)
            }
        }
        guard !quoted else { throw invalid }
        try finish()
        guard rows.first == header, rows.count > 1 else { throw invalid }
        return rows.dropFirst().map { fields in
            fields.map { field in
                guard field.first == "'", let head = field.dropFirst().trimmingCharacters(in: .whitespacesAndNewlines).first,
                      "=+-@'".contains(head) else { return field }
                return String(field.dropFirst())
            }
        }
    }

    public static func encode(_ rows: [[String]]) -> String {
        rows.map { row in
            row.map { text in
                let escape = text.trimmingCharacters(in: .whitespacesAndNewlines).first.map { "=+-@'".contains($0) } ?? false
                return "\"" + (escape ? "'" : "") + text.replacingOccurrences(of: "\"", with: "\"\"") + "\""
            }.joined(separator: ",")
        }.joined(separator: "\r\n") + "\r\n"
    }
}
