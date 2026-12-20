import Foundation
import Observation

/// Publish edits only after the site file has been replaced successfully.
@MainActor @Observable public final class SiteRecord<Value: Codable & Sendable> {
    private let file: SiteFile<Value>
    public private(set) var value: Value
    public private(set) var error = ""
    public private(set) var blocked = false

    public init(base: URL, siteID: String, name: String, initial: Value) {
        file = SiteFile(base: base, siteID: siteID, name: name)
        value = initial
        do { value = try file.load() ?? initial }
        catch { self.error = error.localizedDescription; blocked = true }
    }

    @discardableResult public func change(_ edit: (inout Value) throws -> Void) -> Bool {
        guard !blocked else { return false }
        do {
            var next = value
            try edit(&next)
            try file.save(next)
            value = next
            error = ""
            return true
        } catch { self.error = error.localizedDescription; return false }
    }
}
