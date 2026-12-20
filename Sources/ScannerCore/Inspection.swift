import Foundation
import Observation

public enum InspectionKind: String, Codable, CaseIterable, Sendable {
    case latency, service, label, wiring
    public var automatic: Bool { self == .latency || self == .service }
    public var title: String {
        switch self {
        case .latency: DiagnosticCheck.latency.title
        case .service: DiagnosticCheck.service.title
        case .label: String(localized: "設備標籤")
        case .wiring: String(localized: "配線檢查")
        }
    }
}

public enum InspectionStatus: String, Codable, CaseIterable, Sendable {
    case pass, fail, missing, pending
    public var title: String {
        switch self {
        case .pass: ReportVerdict.pass.title
        case .fail: ReportVerdict.fail.title
        case .missing: ReportVerdict.missing.title
        case .pending: String(localized: "未執行")
        }
    }
}

public struct InspectionRule: Codable, Sendable, Equatable {
    public var limit = 30
    public var port = 443
    public var preset: RoutinePreset?
    public init() {}
    public var valid: Bool { (1...60000).contains(limit) && (1...65535).contains(port) }
    public func text(_ kind: InspectionKind) -> String {
        switch kind {
        case .latency: "ICMP ≤ \(limit) ms"
        case .service: "TCP \(port)"
        case .label: String(localized: "設備標籤與圖面一致")
        case .wiring: preset?.instruction ?? String(localized: "線號及端子核對")
        }
    }
}

public struct InspectionSample: Identifiable, Codable, Sendable, Equatable {
    public let id: UUID
    public let time: Date
    public let value: Double?
    public let status: InspectionStatus
    public let note: String
    public let rule: InspectionRule
    public init(status: InspectionStatus, rule: InspectionRule, value: Double? = nil, note: String = "", time: Date = Date()) {
        id = UUID()
        self.status = status
        self.time = time
        self.value = value
        self.note = note
        self.rule = rule
    }
    public var text: String {
        [value.map { WindowResult.format($0) + " ms" } ?? "", status.title, note].filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

public struct InspectionTask: Identifiable, Codable, Sendable, Equatable {
    public var id = UUID()
    public var kind: InspectionKind
    public var rule: InspectionRule
    public var samples: [InspectionSample] = []
    public internal(set) var carriedStatus: InspectionStatus?
    var awaiting: Bool?
    public var status: InspectionStatus {
        guard awaiting != true, let original = samples.last else { return .pending }
        if kind == .latency && rule.limit != original.rule.limit {
            guard let value = original.value else { return .missing }
            return value <= Double(rule.limit) ? .pass : .fail
        }
        if kind == .service && rule.port != original.rule.port { return .missing }
        return original.status
    }
    public init(_ kind: InspectionKind, rule: InspectionRule) {
        self.kind = kind
        self.rule = rule
    }
}

public struct InspectionDevice: Identifiable, Codable, Sendable, Equatable {
    public var id = UUID()
    public var name: String
    public var ip: String
    public var tasks: [InspectionTask]
    public init(name: String, ip: String, checks: Set<InspectionKind>, rule: InspectionRule) {
        self.name = name
        self.ip = ip
        tasks = InspectionKind.allCases.filter(checks.contains).map { InspectionTask($0, rule: rule) }
    }
    public var valid: Bool {
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, name.count <= 160,
              let number = IPv4.parse(ip), IPv4.string(number) == ip,
              (1...223).contains(number >> 24), !tasks.isEmpty else { return false }
        return Set(tasks.map(\.kind)).count == tasks.count && tasks.allSatisfy { $0.rule.valid }
    }
}

public struct InspectionProject: Identifiable, Codable, Sendable, Equatable {
    public let id: UUID
    public let siteID: String
    public var name: String
    public var client: String
    public var devices: [InspectionDevice] = []
    public var draft: ReportDraft
    public var conditionVersion = 1
    public var interrupted = false
    var frozen: [InspectionRevision]?
    var attachments: [InspectionPhoto]?
    public internal(set) var retest: RetestPlan?

    public init(siteID: String, name: String, client: String) {
        id = UUID()
        self.siteID = siteID
        self.name = name
        self.client = client
        draft = ReportDraft()
        draft.project = name
        draft.sections = [.issues]
    }

    public var tasks: [InspectionTask] { devices.flatMap(\.tasks) }
    public func count(_ status: InspectionStatus) -> Int { tasks.filter { $0.status == status }.count }
    public var pending: [InspectionJob] {
        let ids = Set(tasks.filter { $0.status == .pending }.map(\.id))
        return jobs.filter { ids.contains($0.task) }
    }
    public var jobs: [InspectionJob] {
        devices.flatMap { device in
            device.tasks.filter { $0.kind.automatic && allows($0.id) }.map {
                InspectionJob(project: id, task: $0.id, ip: device.ip, kind: $0.kind, rule: $0.rule)
            }
        }
    }

    public func copy(name: String) -> Self {
        var copy = Self(siteID: siteID, name: name, client: client)
        copy.devices = devices.map { original in
            var device = InspectionDevice(name: original.name, ip: original.ip, checks: [], rule: .init())
            device.tasks = original.tasks.map { InspectionTask($0.kind, rule: $0.rule) }
            return device
        }
        return copy
    }

    public mutating func record(_ sample: InspectionSample, for id: UUID) throws {
        guard allows(id), let i = devices.firstIndex(where: { $0.tasks.contains { $0.id == id } }),
              let j = devices[i].tasks.firstIndex(where: { $0.id == id }),
              devices[i].tasks[j].rule == sample.rule, sample.status != .pending else {
            throw CocoaError(.fileReadCorruptFile)
        }
        if let plan = retest {
            guard sample.time >= plan.start, !tasks.flatMap(\.samples).contains(where: { $0.id == sample.id }) else {
                throw CocoaError(.fileWriteUnknown)
            }
        }
        devices[i].tasks[j].samples.append(sample)
        devices[i].tasks[j].awaiting = nil
    }
}

public struct InspectionJob: Sendable, Equatable {
    public let project: UUID
    public let task: UUID
    public let ip: String
    public let kind: InspectionKind
    public let rule: InspectionRule

    public func measure() async -> InspectionSample {
        var list = DiagnosticList()
        list.name = kind.title
        list.target = ip
        list.limit = rule.limit
        if kind == .service { list.port = String(rule.port) }
        guard kind.automatic, list.valid, DeviceGate.shared.online, !Task.isCancelled else {
            return .init(status: .missing, rule: rule)
        }
        let check: DiagnosticCheck = kind == .latency ? .latency : .service
        let evidence = await DiagnosticProbe.run(check, list, DiagnosticEvidence())
        let outcome = evidence.outcome(check, list).0
        let status: InspectionStatus = outcome == .passed ? .pass : outcome == .failed || outcome == .timeout ? .fail : .missing
        return .init(status: status, rule: rule, value: evidence.latency)
    }
}

public struct InspectionImport: Identifiable, Sendable {
    public let id: Int
    public let ip: String
    public let name: String
    public let problem: String?
    public static func preview(_ text: String, site: Site, existing: [InspectionDevice]) throws -> [Self] {
        let rows = try SiteCSV.read(text, header: ["site","ip","name"])
        let counts = Dictionary(grouping: rows.filter { $0.count == 3 }, by: { $0[1] }).mapValues(\.count)
        let used = Set(existing.map(\.ip))
        return rows.enumerated().map { index, fields in
            let ip = fields.count == 3 ? fields[1] : ""
            let name = fields.count == 3 ? fields[2] : ""
            let message: String?
            if fields.count != 3 || !InspectionDevice(name: name, ip: ip, checks: [.label], rule: .init()).valid {
                message = String(localized: "資料無效")
            } else if fields[0] != site.name && fields[0] != site.id {
                message = String(localized: "其他案場")
            } else if counts[ip] != 1 || used.contains(ip) {
                message = String(localized: "重複位址")
            } else { message = nil }
            return Self(id: index + 2, ip: ip, name: name, problem: message)
        }
    }
}

@MainActor @Observable public final class InspectionBook {
    public struct State: Codable, Sendable {
        public var projects: [InspectionProject] = []
        var routines: RoutinePlanner? = RoutinePlanner()
        public var selected: UUID?
        public init() {}
    }
    public private(set) var state = State()
    public private(set) var running = false
    public var message = ""
    public var current: InspectionProject? { state.projects.first { $0.id == state.selected } }
    public let site: Site
    private let file: SiteFile<State>
    private var blocked = false
    private var token = UUID()
    private var task: Task<Void,Never>?

    public init(site: Site, base: URL) {
        self.site = site
        file = SiteFile(base: base, siteID: site.id, name: "inspections")
        do {
            let saved = try file.load() ?? State()
            guard saved.projects.allSatisfy({ $0.siteID == site.id }) else { throw SnapshotError.wrongSite }
            guard saved.routines?.schedules.allSatisfy({ $0.siteID == site.id }) != false else { throw SnapshotError.wrongSite }
            state = saved
            if state.routines == nil { state.routines = RoutinePlanner() }
        } catch { message = error.localizedDescription; blocked = true }
    }

    @discardableResult private func commit(_ next: State) -> Bool {
        guard !blocked else { return false }
        do {
            try file.save(next)
            state = next
            return true
        } catch { message = error.localizedDescription; return false }
    }

    public func select(_ id: UUID?) {
        guard !running, id == nil || state.projects.contains(where: { $0.id == id }) else { return }
        var next = state
        next.selected = id
        commit(next)
    }

    public func add(_ project: InspectionProject) {
        guard !running, project.siteID == site.id, !project.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              project.devices.allSatisfy(\.valid), Set(project.devices.map(\.ip)).count == project.devices.count,
              !state.projects.contains(where: { $0.id == project.id }) else { return }
        var next = state
        next.projects.append(project)
        next.selected = project.id
        commit(next)
    }

    @discardableResult public func edit(_ update: (inout InspectionProject) throws -> Void) -> Bool {
        guard !running, let i = state.projects.firstIndex(where: { $0.id == state.selected }) else { return false }
        var next = state
        do {
            try update(&next.projects[i])
            let p = next.projects[i]
            guard p.revisions.starts(with: state.projects[i].revisions),
                  p.siteID == site.id, p.id == state.selected, p.devices.allSatisfy(\.valid),
                  Set(p.devices.map(\.ip)).count == p.devices.count else { throw CocoaError(.fileReadCorruptFile) }
            return commit(next)
        } catch { message = error.localizedDescription; return false }
    }

    public func cancel() {
        token = UUID()
        task?.cancel()
        task = nil
        running = false
    }

    /// Authorization is scoped to this preview only. Persist interruption before the first request.
    public func run(_ preview: [InspectionJob], policy: SitePolicy,
                    measure: @escaping @Sendable (InspectionJob) async -> InspectionSample = { await $0.measure() }) {
        guard !running, !preview.isEmpty, let project = current, policy.siteID == project.siteID,
              project.pending == preview || (preview.count == 1 && project.jobs.contains(preview[0])),
              policy.online, edit({ $0.interrupted = true }) else { return }
        running = true
        let ticket = UUID()
        token = ticket
        task = Task { [weak self] in
            guard let self else { return }
            defer { if ticket == token { running = false; task = nil } }
            for job in preview {
                guard ticket == token, policy.online, !Task.isCancelled else { return }
                let sample = await measure(job)
                guard ticket == token, policy.online, !Task.isCancelled, state.selected == job.project,
                      let i = state.projects.firstIndex(where: { $0.id == job.project }) else { return }
                var next = state
                do { try next.projects[i].record(sample, for: job.task) }
                catch { message = error.localizedDescription; return }
                guard commit(next) else { return }
            }
            var next = state
            if let i = next.projects.firstIndex(where: { $0.id == project.id }) {
                next.projects[i].interrupted = false
                commit(next)
            }
        }
    }
}

extension InspectionBook {
    public var routines: RoutinePlanner { state.routines ?? RoutinePlanner() }

    @discardableResult public func plan(_ update: (inout RoutinePlanner) throws -> Void) -> Bool {
        var next = state
        var planner = routines
        do {
            try update(&planner)
            guard planner.schedules.allSatisfy({ $0.siteID == site.id }) else { throw SnapshotError.wrongSite }
            next.routines = planner
            return commit(next)
        } catch { message = error.localizedDescription; return false }
    }

    public func catchUp(at time: Date = Date()) {
        var planner = routines
        guard planner.catchUp(at:time) > 0 else { return }
        var next = state
        next.routines = planner
        commit(next)
    }

    /// Commit the ticket link and the new, unmeasured project in one site-file write.
    @discardableResult public func openTicket(_ id: String, carry: Bool) -> Bool {
        guard !running, let ticket = routines.tickets.first(where:{ $0.id == id }) else { return false }
        if let existing = ticket.project {
            select(existing)
            return current?.id == existing
        }
        guard let project = routines.work(ticket,projects:state.projects,carry:carry), project.siteID == site.id,
              project.devices.allSatisfy(\.valid), !project.devices.isEmpty else { return false }
        var next = state
        var planner = routines
        do { try planner.link(ticket,to:project.id) }
        catch { message = error.localizedDescription; return false }
        next.routines = planner
        next.projects.append(project)
        next.selected = project.id
        return commit(next)
    }
}
