import AppKit
import ScannerCore

/// Presentation-ready content. No original site photo, device name, address, user note,
/// test instrument file or live model is handed to the PDF writer.
struct DeliveryDocument {
    struct Picture { let label: String; let pixels: Data }
    struct Position { let index: Int; let bottom: Int; let top: Int; let label: String }
    enum Block {
        case text(String)
        case table([String],[[String]],[CGFloat])
        case pictures([Picture])
        case elevation(Int,[Position])
    }
    struct Chapter {
        let kind: DeliveryChapter
        let blocks: [Block]
    }
    let layout: DeliveryTemplate
    let date: Date
    let chapters: [Chapter]

    init(plan: DeliveryPlan, project: InspectionProject?, rack: RackLedger, incident: IncidentCase?,
         routine: RoutineTemplate? = nil) throws {
        let available = DeliveryPhoto.collect(project:project,ledger:rack,cabinet:plan.cabinetID)
        let hasRevisions = project?.revisions.isEmpty == false
        guard project?.id == plan.projectID, incident?.id == plan.incidentID,
              plan.ready(available,hasRevisions:hasRevisions) else { throw CocoaError(.fileWriteUnknown) }
        let tech = plan.layout.audience == .technical
        layout = plan.layout
        date = plan.date
        var sections = [Chapter]()
        for kind in plan.chapters(hasRevisions:hasRevisions) {
            var content = [Block]()
            switch kind {
            case .summary:
                guard let project else { throw CocoaError(.fileReadUnknown) }
                let summary = InspectionStatus.allCases.map { [$0.title,String(project.count($0))] }
                let overall: ReportVerdict = project.tasks.contains { $0.status == .fail } ? .fail :
                    (!project.tasks.isEmpty && project.tasks.allSatisfy { $0.status == .pass } ? .pass : .missing)
                content.append(.text(String(localized:"整體判定") + " · " + overall.title))
                content.append(.text(String(localized:"必測項")+" \(project.tasks.count) · v\(project.conditionVersion)"))
                if let routine { content.append(.text(routine.preset.title + " · v\(routine.version)")) }
                if let last = project.revisions.last {
                    content.append(.text(last.title + " · " + last.time.formatted()))
                }
                if project.retest != nil { content.append(.text(String(localized:"複驗進行中"))) }
                content.append(.table([String(localized:"狀態"),String(localized:"項目數")],summary,[3,1]))
            case .checks:
                guard let project else { throw CocoaError(.fileReadUnknown) }
                var rows: [[String]] = []
                for (i,device) in project.devices.enumerated() {
                    for task in device.tasks where tech || task.status != .pass {
                        var result = task.status.title
                        if let sample = task.samples.last, task.status != .pending {
                            if let value = sample.value { result += " · " + WindowResult.format(value) + " ms" }
                            if tech { result += "\n" + sample.time.formatted(date:.numeric,time:.standard) }
                        }
                        rows.append(["#\(i+1)",task.kind.title,task.rule.text(task.kind),result])
                    }
                }
                if rows.isEmpty { content.append(.text(String(localized:"沒有符合的項目"))) }
                else {
                    content.append(.table([String(localized:"設備"),String(localized:"驗收項目"),
                            String(localized:"驗收條件"),String(localized:"結果")],rows,[1,2,3,3]))
                }
            case .revisions:
                guard let project else { throw CocoaError(.fileReadUnknown) }
                var prior: InspectionRevision?
                for revision in project.revisions {
                    content.append(.text(revision.title + " · v\(revision.conditionVersion) · " + revision.time.formatted()))
                    let counts = InspectionStatus.allCases.map { status in
                        status.title + " \(revision.tasks.filter { $0.status == status }.count)"
                    }
                    content.append(.text(counts.joined(separator:"  ·  ")))
                    if let before = prior {
                        var rows: [[String]] = []
                        let old = Dictionary(before.tasks.map { ($0.id,$0) },uniquingKeysWith:{ a,_ in a })
                        for (i,device) in revision.devices.enumerated() {
                            for t in device.tasks {
                                let previous = old[t.id]
                                if previous?.status != t.status || previous?.rule != t.rule || revision.measured.contains(t.id) {
                                    let condition = tech ? "\n" + t.rule.text(t.kind) : ""
                                    rows.append(["#\(i+1)",t.kind.title,previous?.status.title ?? "—",t.status.title + condition])
                                }
                            }
                        }
                        if !rows.isEmpty {
                            content.append(.table([String(localized:"設備"),String(localized:"驗收項目"),
                                "R\(before.id)","R\(revision.id)"],rows,[1,2,2,3]))
                        }
                    }
                    prior = revision
                }
            case .photos:
                for pair in DeliveryPhoto.pairs(available.filter { plan.photos.contains($0.id) }) {
                    let pictures = try pair.map { photo in
                        guard let processed = plan.reviews[photo.id] else { throw CocoaError(.fileReadUnknown) }
                        return Picture(label:photo.label,pixels:processed.pixels)
                    }
                    content.append(.pictures(pictures))
                }
            case .rack:
                guard let cabinet = rack.cabinets.first(where:{ $0.id == plan.cabinetID }) else { throw CocoaError(.fileReadUnknown) }
                let items = rack.mounts.filter { $0.cabinet == cabinet.id }.sorted { $0.start > $1.start }
                let positions = items.enumerated().map { index, item -> Position in
                    let role = item.panel ? String(localized:"配線架") : String(localized:"設備")
                    return Position(index:index+1,bottom:item.start,top:item.highest,
                                    label:role + " #\(index+1) · \(item.ports) " + String(localized:"埠"))
                }
                content.append(.elevation(cabinet.units,positions))
                if tech {
                    func jack(_ jack: RackJack) -> String {
                        guard let i = items.firstIndex(where:{ $0.id == jack.mount }) else { return String(localized:"其他機櫃") }
                        return "#\(i+1) · " + jack.label
                    }
                    var lines: [[String]] = []
                    for (i,cable) in rack.cables.enumerated() where items.contains(where:{ item in
                        cable.ends.contains { $0.mount == item.id }
                    }) {
                        let kind = cable.fiber ? String(localized:"光纖") : String(localized:"銅纜")
                        lines.append(["C\(i+1)",jack(cable.first),jack(cable.second),kind + " · " + cable.length.formatted() + " m"])
                    }
                    if !lines.isEmpty { content.append(.table([String(localized:"線材"),"A","B",String(localized:"規格")],lines,[1,2,2,3])) }
                }
            case .incident:
                guard let entry = incident?.masked else { throw CocoaError(.fileReadUnknown) }
                content.append(.text(entry.anchor.formatted(date:.numeric,time:.standard)+" ± \(entry.minutes) min"))
                content.append(.text(entry.finding.title+" · "+String(localized:"受影響目標")+" \(entry.affected.count)"))
                content.append(.text("NTP · " + (entry.clock?.detail ?? String(localized:"時間可信度不足"))))
                content.append(.text(String(localized:"個案代號僅適用於本章。時間相近無法證明因果。")))
                if tech {
                    let rows = entry.points.map { [$0.time.formatted(date:.numeric,time:.standard),$0.lane.title,$0.subject,$0.detail] }
                    content.append(.table([String(localized:"時間"),String(localized:"來源"),
                                           String(localized:"目標"),String(localized:"觀測事實")],rows,[3,2,1,4]))
                }
            }
            sections.append(Chapter(kind:kind,blocks:content))
        }
        chapters = sections
    }
}
