import Foundation

public enum RoutinePreset: String, CaseIterable, Codable, Sendable {
    case plc, networkSwitch, nas, wifi, camera, construction
    public var title: String {
        switch self {
        case .plc: "PLC"
        case .networkSwitch: String(localized:"交換器")
        case .nas: "NAS"
        case .wifi: "Wi-Fi"
        case .camera: String(localized:"監視設備")
        case .construction: String(localized:"施工")
        }
    }
    public var instruction: String {
        switch self {
        case .plc: String(localized:"核對端子編號、通訊線與運轉指示燈")
        case .networkSwitch: String(localized:"核對上游埠、跳線與供電狀態")
        case .nas: String(localized:"核對網路備援線路與磁碟陣列健康狀態")
        case .wifi: String(localized:"核對基地台配線、覆蓋範圍與漫遊紀錄")
        case .camera: String(localized:"核對供電、影像回傳及錄影時間")
        case .construction: String(localized:"核對線號、端接、標籤與竣工照片")
        }
    }
}

public struct RoutineTemplate: Codable, Identifiable, Equatable, Sendable {
    public let id: UUID
    public let preset: RoutinePreset
    public private(set) var version: Int
    public var name = ""
    public var checks: Set<InspectionKind>
    public var rule: InspectionRule
    public var title: String { (name.isEmpty ? preset.title : name) + " · v\(version)" }
    public var valid: Bool { !checks.isEmpty && rule.valid && rule.preset == preset && name.count <= 80 }

    public init(_ preset: RoutinePreset) {
        self.preset = preset
        version = 1
        id = UUID()
        var settings = InspectionRule()
        settings.preset = preset
        switch preset {
        case .plc: settings.port = 502; settings.limit = 20
        case .camera: settings.port = 554
        case .nas: settings.port = 445
        case .networkSwitch: settings.port = 443; settings.limit = 10
        case .wifi: settings.limit = 50
        case .construction: break
        }
        rule = settings
        switch preset {
        case .construction: checks = [.label,.wiring]
        case .wifi: checks = [.latency,.label,.wiring]
        default: checks = [.latency,.service,.label,.wiring]
        }
    }
    func revision(_ number: Int) -> Self {
        var copy = self
        copy.version = number
        return copy
    }
}

public enum RoutineInterval: String, CaseIterable, Codable, Sendable {
    case daily, weekly, monthly
    public var title: String {
        switch self {
        case .daily: String(localized:"每日")
        case .weekly: String(localized:"每週")
        case .monthly: String(localized:"每月")
        }
    }
}

public struct RoutineSchedule: Identifiable, Codable, Sendable {
    public struct Target: Codable, Sendable {
        public let name: String
        public let ip: String
    }
    public let id: UUID
    public let name: String
    public let siteID: String
    public let template: RoutineTemplate
    public let targets: [Target]
    public let start: Date
    public let interval: RoutineInterval
    public let zone: TimeZone
    public let original: UUID?
    public fileprivate(set) var active = true
    public fileprivate(set) var next = 0

    public init(name: String, template: RoutineTemplate, from source: InspectionProject,
                start: Date, interval: RoutineInterval, zone: TimeZone = .current) throws {
        let title = name.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !title.isEmpty, title.count <= 120, template.valid, !source.devices.isEmpty,
              source.devices.allSatisfy(\.valid), Set(source.devices.map(\.ip)).count == source.devices.count else {
            throw CocoaError(.fileReadCorruptFile)
        }
        id = UUID()
        self.name = title
        original = source.id
        siteID = source.siteID
        self.template = template
        targets = source.devices.map { Target(name:$0.name,ip:$0.ip) }
        self.interval = interval
        self.zone = zone
        self.start = start
    }

    /// Always count from the original date. Clamping February must not shift later months.
    public func due(_ index: Int) -> Date? {
        guard (0...1_000_000).contains(index) else { return nil }
        var calendar = Calendar(identifier:.gregorian)
        calendar.timeZone = zone
        switch interval {
        case .daily: return calendar.date(byAdding:.day,value:index,to:start)
        case .weekly: return calendar.date(byAdding:.day,value:7*index,to:start)
        case .monthly: return calendar.date(byAdding:.month,value:index,to:start)
        }
    }
}

public struct RoutineTicket: Identifiable, Codable, Sendable {
    public let schedule: UUID
    public let index: Int
    public let due: Date
    public fileprivate(set) var project: UUID?
    public var id: String { schedule.uuidString + "/" + String(index) }

    public func completed(_ projects: [InspectionProject]) -> Bool {
        guard let existing = projects.first(where:{ $0.id == project }) else { return false }
        return !existing.tasks.isEmpty && existing.tasks.allSatisfy { $0.status == .pass }
    }
}

public struct RoutinePlanner: Codable, Sendable {
    public private(set) var templates = RoutinePreset.allCases.map(RoutineTemplate.init)
    public private(set) var schedules: [RoutineSchedule] = []
    public private(set) var tickets: [RoutineTicket] = []
    public init() {}

    public mutating func save(_ draft: RoutineTemplate) throws {
        guard draft.valid, templates.contains(where:{ $0.id == draft.id && $0.preset == draft.preset }) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let version = templates.filter { $0.id == draft.id }.map(\.version).max() ?? 0
        templates.append(draft.revision(version+1))
    }

    public mutating func schedule(_ plan: RoutineSchedule, siteID: String) throws {
        guard plan.siteID == siteID, templates.contains(plan.template), !schedules.contains(where:{ $0.id == plan.id }) else {
            throw SnapshotError.wrongSite
        }
        schedules.append(plan)
    }

    public mutating func stop(_ id: UUID) {
        if let index = schedules.firstIndex(where:{ $0.id == id }) { schedules[index].active = false }
    }

    @discardableResult public mutating func catchUp(at time: Date) -> Int {
        let before = tickets.count
        for i in schedules.indices where schedules[i].active {
            while let due = schedules[i].due(schedules[i].next), due <= time, tickets.count-before < 3660 {
                let plan = schedules[i]
                let ticket = RoutineTicket(schedule:plan.id,index:plan.next,due:due)
                if !tickets.contains(where:{ $0.id == ticket.id }) { tickets.append(ticket) }
                schedules[i].next += 1
            }
        }
        return tickets.count-before
    }

    public func forecasts(in month: DateInterval) -> [(RoutineSchedule,Date)] {
        var result: [(RoutineSchedule,Date)] = []
        for plan in schedules where plan.active {
            var calendar = Calendar(identifier:.gregorian)
            calendar.timeZone = plan.zone
            let days = calendar.dateComponents([.day],from:plan.start,to:month.start).day ?? 0
            let months = calendar.dateComponents([.month],from:plan.start,to:month.start).month ?? 0
            let offset = plan.interval == .daily ? days : plan.interval == .weekly ? days/7 : months
            var i = max(plan.next,offset-1)
            while let date = plan.due(i), date < month.end {
                if date >= month.start { result.append((plan,date)) }
                i += 1
            }
        }
        return result
    }

    public func prior(_ ticket: RoutineTicket, projects: [InspectionProject]) -> InspectionProject? {
        guard let plan = schedules.first(where:{ $0.id == ticket.schedule }) else { return nil }
        let last = tickets.filter { $0.schedule == ticket.schedule && $0.index < ticket.index && $0.project != nil }
            .max(by:{ $0.index < $1.index })
        return projects.first { $0.id == (last?.project ?? plan.original) && $0.siteID == plan.siteID }
    }

    public func work(_ ticket: RoutineTicket, projects: [InspectionProject], carry: Bool) -> InspectionProject? {
        guard let plan = schedules.first(where:{ $0.id == ticket.schedule }), plan.template.valid else { return nil }
        let previous = carry ? prior(ticket,projects:projects) : nil
        var project = InspectionProject(siteID:plan.siteID,name:plan.name + " · " + ticket.due.formatted(date:.numeric,time:.omitted),client:"")
        for target in plan.targets {
            var device = InspectionDevice(name:target.name,ip:target.ip,checks:plan.template.checks,rule:plan.template.rule)
            if let old = previous?.devices.first(where:{ $0.ip == target.ip && $0.name == target.name }) {
                for task in old.tasks where task.status != .pass {
                    if let i = device.tasks.firstIndex(where:{ $0.kind == task.kind }) {
                        device.tasks[i].carriedStatus = task.status
                    } else {
                        var extra = InspectionTask(task.kind,rule:task.rule)
                        extra.carriedStatus = task.status
                        device.tasks.append(extra)
                    }
                }
            }
            project.devices.append(device)
        }
        return project
    }

    mutating func link(_ ticket: RoutineTicket, to project: UUID) throws {
        guard let i = tickets.firstIndex(where:{ $0.id == ticket.id && $0.due == ticket.due }),
              tickets[i].project == nil else { throw CocoaError(.fileWriteFileExists) }
        tickets[i].project = project
    }
}
