import Foundation

/// MIB 檔裡定義的一個節點（OBJECT-TYPE、OBJECT IDENTIFIER 等）
public struct MIBObject: Sendable, Equatable {
    public let name: String
    public let module: String
    public let oid: [UInt32]
    public let description: String?
    /// INTEGER 列舉值，例如 1 → up
    public let enums: [Int64: String]
}

/// 一組 MIB 檔解析後的結果；名稱與列舉值以「最長相符的 OID 前綴」查詢
public struct MIBIndex: Sendable {
    public struct Module: Sendable, Equatable {
        public let name: String
        public let file: String
        public let objects: Int
    }

    public private(set) var modules: [Module] = []
    /// 父節點找不到（缺少它 IMPORTS 的 MIB 檔）而無法定位的定義數
    public private(set) var unresolved = 0
    private var byOID: [[UInt32]: MIBObject] = [:]

    public init() {}

    public var isEmpty: Bool { byOID.isEmpty }

    /// 解析多個 MIB 檔。檔案之間可以互相引用（IMPORTS），順序不拘。
    public static func build(_ files: [(file: String, text: String)]) -> MIBIndex {
        var defs: [Def] = []
        var tcEnums: [String: [Int64: String]] = [:]
        var moduleOf: [String: (name: String, file: String)] = [:]   // def name → module
        var moduleNames: [(name: String, file: String)] = []
        for f in files {
            let text = stripComments(f.text)
            let module = firstMatch(#"([A-Za-z][\w-]*)\s+DEFINITIONS\s*(?:[A-Z ]*)::=\s*BEGIN"#, in: text)?[1]
                ?? (f.file as NSString).deletingPathExtension
            moduleNames.append((module, f.file))
            for m in allMatches(#"([A-Z][\w-]*)\s*::=\s*TEXTUAL-CONVENTION((?:(?!::=).)*?)SYNTAX\s+INTEGER\s*\{([^}]*)\}"#, in: text) {
                tcEnums[m[1]] = parseEnums(m[3])
            }
            let pattern = #"(?<![\w-])([a-z][\w-]*)\s+(OBJECT-TYPE|OBJECT\s+IDENTIFIER|MODULE-IDENTITY|OBJECT-IDENTITY|NOTIFICATION-TYPE|OBJECT-GROUP|NOTIFICATION-GROUP|MODULE-COMPLIANCE|AGENT-CAPABILITIES)\b((?:(?!::=).)*?)::=\s*\{([^}]*)\}"#
            for m in allMatches(pattern, in: text) {
                let body = m[3]
                var enums: [Int64: String] = [:]
                if let e = firstMatch(#"SYNTAX\s+INTEGER\s*\{([^}]*)\}"#, in: body) {
                    enums = parseEnums(e[1])
                } else if let tc = firstMatch(#"SYNTAX\s+([A-Z][\w-]*)"#, in: body) {
                    enums = tcEnums[tc[1]] ?? [:]
                }
                let desc = firstMatch(#"DESCRIPTION\s*"([^"]*)""#, in: body)?[1]
                    .split(whereSeparator: \.isWhitespace).joined(separator: " ")
                defs.append(Def(name: m[1], module: module, value: m[4], description: desc, enums: enums))
                moduleOf[m[1]] = (module, f.file)
            }
        }

        // 反覆解析父節點，直到沒有進展（檔案順序不拘）
        var known = baseOIDs
        var pending = defs
        var resolved: [Def: [UInt32]] = [:]
        var progress = true
        while progress && !pending.isEmpty {
            progress = false
            pending.removeAll { d in
                guard let oid = resolve(d.value, known: known) else { return false }
                known[d.name] = oid
                resolved[d] = oid
                progress = true
                return true
            }
        }

        var index = MIBIndex()
        index.unresolved = pending.count
        var counts: [String: Int] = [:]
        for (d, oid) in resolved {
            index.byOID[oid] = MIBObject(name: d.name, module: d.module, oid: oid, description: d.description, enums: d.enums)
            counts[d.module, default: 0] += 1
        }
        index.modules = moduleNames.map { Module(name: $0.name, file: $0.file, objects: counts[$0.name] ?? 0) }
        return index
    }

    /// 最長相符的定義，與後面剩下的 instance 部分（例如 ifDescr 與 .3）
    public func lookup(_ oid: OID) -> (object: MIBObject, rest: [UInt32])? {
        var n = oid.parts.count
        while n >= 1 {
            if let o = byOID[Array(oid.parts.prefix(n))] { return (o, Array(oid.parts.dropFirst(n))) }
            n -= 1
        }
        return nil
    }

    /// 顯示用名稱：MIB 有定義就用它，否則退回內建的 MIB-II 名稱
    public func name(for oid: OID) -> String {
        if let (o, rest) = lookup(oid) { return ([o.name] + rest.map(String.init)).joined(separator: ".") }
        return SNMPNames.name(for: oid)
    }

    /// 數值加上列舉名稱，例如 1 → "up (1)"
    public func display(_ value: SNMPValue, for oid: OID) -> String {
        if case .integer(let v) = value, let label = lookup(oid)?.object.enums[v] { return "\(label) (\(v))" }
        return value.display
    }

    public func description(for oid: OID) -> String? { lookup(oid)?.object.description }

    // MARK: 解析細節

    private struct Def: Hashable {
        let name, module, value: String
        let description: String?
        let enums: [Int64: String]
    }

    /// 頂層的標準節點（RFC 1155／2578），其他都由 MIB 檔往下長
    static let baseOIDs: [String: [UInt32]] = [
        "ccitt": [0], "iso": [1], "joint-iso-ccitt": [2], "org": [1, 3], "dod": [1, 3, 6], "internet": [1, 3, 6, 1],
        "directory": [1, 3, 6, 1, 1], "mgmt": [1, 3, 6, 1, 2], "mib-2": [1, 3, 6, 1, 2, 1],
        "system": [1, 3, 6, 1, 2, 1, 1], "interfaces": [1, 3, 6, 1, 2, 1, 2], "ip": [1, 3, 6, 1, 2, 1, 4],
        "transmission": [1, 3, 6, 1, 2, 1, 10], "snmp": [1, 3, 6, 1, 2, 1, 11],
        "experimental": [1, 3, 6, 1, 3], "private": [1, 3, 6, 1, 4], "enterprises": [1, 3, 6, 1, 4, 1],
        "security": [1, 3, 6, 1, 5], "snmpV2": [1, 3, 6, 1, 6], "snmpDomains": [1, 3, 6, 1, 6, 1],
        "snmpProxys": [1, 3, 6, 1, 6, 2], "snmpModules": [1, 3, 6, 1, 6, 3], "zeroDotZero": [0, 0],
    ]

    /// `{ parent 3 }`、`{ iso org(3) dod(6) 1 }`、`{ 1 3 6 1 }`
    static func resolve(_ value: String, known: [String: [UInt32]]) -> [UInt32]? {
        let tokens = value.split(whereSeparator: { $0.isWhitespace || $0 == "," }).map(String.init)
        guard let first = tokens.first else { return nil }
        var oid: [UInt32]
        if let n = number(first) {
            oid = [n]
        } else {
            let name = first.split(separator: "(").first.map(String.init) ?? first
            guard let base = known[name] else { return nil }
            oid = base
        }
        for t in tokens.dropFirst() {
            guard let n = number(t) else { return nil }
            oid.append(n)
        }
        return oid
    }

    /// `3` 或 `dod(6)` → 數字
    private static func number(_ t: String) -> UInt32? {
        if let n = UInt32(t) { return n }
        if let open = t.firstIndex(of: "("), t.hasSuffix(")") { return UInt32(t[t.index(after: open)..<t.index(before: t.endIndex)]) }
        return nil
    }

    private static func parseEnums(_ s: String) -> [Int64: String] {
        var out: [Int64: String] = [:]
        for m in allMatches(#"([A-Za-z][\w-]*)\s*\(\s*(-?\d+)\s*\)"#, in: s) { if let v = Int64(m[2]) { out[v] = m[1] } }
        return out
    }

    /// `--` 到行尾（或到下一個 `--`）是註解；引號內的不算
    static func stripComments(_ text: String) -> String {
        var out = ""
        out.reserveCapacity(text.count)
        var inQuote = false, inComment = false
        var prev: Character = "\0"
        for c in text {
            if inComment {
                if c == "\n" { inComment = false; out.append(c) }
                else if c == "-" && prev == "-" { inComment = false; prev = "\0"; continue }
                prev = c
                continue
            }
            if c == "\"" { inQuote.toggle() }
            if !inQuote && c == "-" && prev == "-" {
                out.removeLast()
                inComment = true
                prev = "\0"
                continue
            }
            out.append(c)
            prev = c
        }
        return out
    }

    private static func allMatches(_ pattern: String, in text: String) -> [[String]] {
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators]) else { return [] }
        let ns = text as NSString
        return re.matches(in: text, range: NSRange(location: 0, length: ns.length)).map { m in
            (0..<m.numberOfRanges).map { m.range(at: $0).location == NSNotFound ? "" : ns.substring(with: m.range(at: $0)) }
        }
    }

    private static func firstMatch(_ pattern: String, in text: String) -> [String]? {
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators]) else { return nil }
        let ns = text as NSString
        guard let m = re.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) else { return nil }
        return (0..<m.numberOfRanges).map { m.range(at: $0).location == NSNotFound ? "" : ns.substring(with: m.range(at: $0)) }
    }
}
