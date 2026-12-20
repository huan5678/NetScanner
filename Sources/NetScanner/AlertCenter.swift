import ScannerCore
import SwiftUI
import UserNotifications

@MainActor @Observable final class AlertCenter {
    let book: SiteRecord<AlertJournal>
    private let siteID: String
    @ObservationIgnored private weak var app: AppModel?
    @ObservationIgnored private weak var quality: QualityModel?
    @ObservationIgnored private var last: [String:Date] = [:]
    var requested: UUID?
    var error = ""

    init(site: Site, base: URL) {
        siteID = site.id
        book = SiteRecord(base:base,siteID:site.id,name:"alerts",initial:AlertJournal())
    }

    func bind(_ model: AppModel, quality: QualityModel) {
        guard siteID == model.site.id, siteID == quality.site.id else { return }
        app = model
        self.quality = quality
        model.services.didMeasure = { [weak self] item in
            let rule = item.check
            let name = rule.url?.host ?? rule.endpoint
            let identifier = [rule.kind.rawValue,rule.endpoint,rule.resolver,rule.environment.rawValue].joined(separator:"|")
            self?.receive(AlertSignal(rule.kind == .http ? .http : .dns,key:identifier,target:rule.endpoint,
                ip:IPv4.parse(name),at:item.time,unhealthy:!item.passed,detail:item.response,interval:60))
        }
        model.clockHealth.didMeasure = { [weak self] item in
            self?.receive(AlertSignal(.ntp,key:item.host,target:item.host,ip:IPv4.parse(item.host),
                 at:item.time,unhealthy:item.verdict != .pass,detail:item.status.title + " · " + item.verdict.title,interval:64))
        }
        model.certificates.onObservation = { [weak self] entry,now in
            guard let self else { return }
            let service = entry.service
            let failure = entry.lastFailure != nil
            let expired = entry.latest.map { !$0.valid(at:now) || !$0.nameMatches || !$0.trusted } ?? true
            let threshold = entry.thresholds.max() ?? 0
            let due = (entry.latest?.end.timeIntervalSince(now) ?? 0) <= Double(threshold)*86400
            let detail = failure ? entry.reason : (entry.latest?.end.formatted() ?? "—")
            receive(AlertSignal(.tls,key:service.id,target:service.id,ip:IPv4.parse(service.host),
                at:now,unhealthy:failure || expired || due,detail:detail,interval:3600), legacy:entry.notices)
        }
    }

    private func dependency(_ ip: UInt32, at now: Date) -> Bool {
        guard let app, !app.retired, let quality, !app.topology.graph.wires.isEmpty else { return false }
        let assets = app.assets.ledger.assets
        let targets = assets.filter { $0.activeLinks.contains { $0.evidence.address.literal == IPv4.string(ip) } }
        guard targets.count == 1, let device = targets.first, !device.candidate else { return false }
        let graph = TopologyGraph(assets:assets,wires:app.topology.graph.wires,now:now)
        var down = Set<UUID>()
        for wire in graph.wires where wire.target == device.id && graph.states[wire.id] == .verified {
            guard let parent = assets.first(where: { $0.id == wire.port.device }), !parent.candidate else { continue }
            let ips = parent.activeLinks.compactMap { IPv4.parse($0.evidence.address.description) }
            guard ips.count == 1, let upstream = ips.first, quality.status(upstream) == .down,
                  let observed = quality.samples[upstream]?.last?.t, abs(now.timeIntervalSince(observed)) <= quality.interval+3,
                  assets.filter({ $0.addresses.contains { $0.description == IPv4.string(upstream) } }).count == 1 else { continue }
            down.insert(parent.id)
        }
        return graph.suppresses(device.id,failed:down)
    }

    /// Ping uses its existing grouped notifier. Other sources are delivered here once per episode.
    @discardableResult func receive(_ sample: AlertSignal, legacy: Bool = false) -> Bool {
        guard siteID == SiteCatalog.shared.currentID, !book.blocked else { return false }
        if let stamp = last[sample.key], stamp >= sample.time { return false }
        let prior = last.updateValue(sample.time,forKey:sample.key)
        let active = book.value.open(sample.key)
        if !sample.unhealthy && active == nil { return false }
        let policy = book.value.rule(for:sample.source)
        let muted = sample.ip.flatMap { quality?.schedule.mode($0,at:sample.time) } != nil
        let dependent = sample.unhealthy && active?.notified != true && sample.ip.map { dependency($0,at:sample.time) } == true
        let gap = prior.map { sample.time.timeIntervalSince($0) > max(2,sample.interval*2.5) } ?? (active != nil)
        var next = book.value
        let emit = next.observe(sample,maintenance:muted,upstreamDown:dependent,discontinuity:gap)
        guard next != book.value, book.change({ $0 = next }), emit else { return false }
        let legacyPing = sample.source == .ping && legacy
        if (policy.notifications && !legacy) || (legacy && sample.source == .snmp) {
            notify(sample)
        }
        return legacyPing
    }

    func eligiblePing(_ ip: UInt32) -> Bool {
        let key = AlertSource.ping.rawValue + "/" + IPv4.string(ip)
        guard let item = book.value.open(key), item.needsAttention, item.state == .active,
              item.snoozedUntil.map({ $0 > Date() }) != true else { return false }
        return item.rule.severity == .critical || !dependency(ip,at:Date())
    }

    func permitsLegacyTLS(_ service: HTTPSService) -> Bool {
        guard let event = book.value.open("TLS/"+service.id) else { return true }
        return event.state == .active && !event.acknowledged && event.silence == .none
    }

    private func notify(_ sample: AlertSignal) {
        #if !QA
        let message = UNMutableNotificationContent()
        message.title = sample.source.rawValue + " · " + String(localized:"已觸發")
        message.body = sample.target + " · " + sample.detail
        Task {
            guard siteID == SiteCatalog.shared.currentID else { return }
            do { try await UNUserNotificationCenter.current().add(.init(identifier:UUID().uuidString,content:message,trigger:nil)) }
            catch { self.error = error.localizedDescription }
        }
        #endif
    }

    func apply(_ rule: AlertRule, to source: AlertSource) {
        book.change { try $0.set(rule,for:source) }
        if rule.notifications { quality?.authorize() }
    }
}
