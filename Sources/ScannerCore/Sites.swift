import Foundation
import Observation

public struct Site: Codable, Identifiable, Equatable, Sendable {
    public static let legacyID = "default"
    public let id: String
    public var name: String
    public var profile: String?

    public init(id: String = UUID().uuidString, name: String, profile: String? = nil) {
        self.id = id
        self.name = name
        self.profile = profile
    }

    /// 預設案場直接使用原有鍵，不複製舊資料或鑰匙圈項目。
    public func key(_ original: String) -> String {
        id == Self.legacyID ? original : "site.\(id).\(original)"
    }

    /// 只有本次觀測到的 MAC 與主機頁的身分一致，才可使用這個帳號。
    public func credentialAccount(for hostKey: String, observed: ScanHost?) -> String? {
        guard let mac = observed?.mac, mac == hostKey, NetScan.normalizeMAC(mac) != nil else { return nil }
        return key(mac)
    }

    public func matches(_ network: NetworkState?, profiles: [RouteProfile]) -> Bool {
        guard let network, let profile,
              let trigger = profiles.first(where: { $0.name == profile })?.trigger else { return false }
        return Routes.matches(trigger, network)
    }
}

@MainActor @Observable public final class SiteCatalog {
    public static let shared = SiteCatalog(defaults: .standard, gate: .shared)
    public private(set) var policy: SitePolicy
    private let defaults: UserDefaults
    public private(set) var sites: [Site]
    public private(set) var currentID: String
    public var current: Site { sites.first { $0.id == currentID } ?? sites[0] }

    public convenience init(defaults: UserDefaults = .standard) {
        self.init(defaults: defaults, gate: DeviceGate())
    }

    init(defaults: UserDefaults, gate: DeviceGate) {
        self.defaults = defaults
        let saved = defaults.data(forKey: "sites").flatMap { try? JSONDecoder().decode([Site].self, from: $0) } ?? []
        let list = saved.contains { $0.id == Site.legacyID } ? saved :
            [Site(id: Site.legacyID, name: String(localized: "預設案場"))] + saved
        sites = list
        let selected = defaults.string(forKey: "activeSite")
        let active = list.first { $0.id == selected } ?? list.first { $0.id == Site.legacyID } ?? list[0]
        currentID = active.id
        policy = SitePolicy(site: active, defaults: defaults, gate: gate)
    }

    public func save(_ site: Site) throws {
        var item = site
        item.name = item.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !item.name.isEmpty, !sites.contains(where: {
            $0.id != item.id && $0.name.localizedCaseInsensitiveCompare(item.name) == .orderedSame
        }) else { throw SiteError.invalidName }
        var list = sites
        if let index = list.firstIndex(where: { $0.id == item.id }) { list[index] = item }
        else { list.append(item) }
        defaults.set(try JSONEncoder().encode(list), forKey: "sites")
        sites = list
    }

    public func activate(_ id: String) {
        guard id != currentID, let next = sites.first(where: { $0.id == id }) else { return }
        policy.retire()
        policy = SitePolicy(site: next, defaults: defaults, gate: policy.gate)
        currentID = id
        defaults.set(id, forKey: "activeSite")
    }

    public func unlink(_ profile: String) {
        for var site in sites where site.profile == profile {
            site.profile = nil
            try? save(site)
        }
    }

    public func candidates(network: NetworkState?, profiles: [RouteProfile]) -> [Site] {
        sites.filter { $0.matches(network, profiles: profiles) }
    }

    public enum SiteError: LocalizedError {
        case invalidName
        public var errorDescription: String? { String(localized: "請輸入不重複的案場名稱。") }
    }
}
