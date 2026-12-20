import ScannerCore
import Foundation

@MainActor enum IncidentCollection {
    static func collect(model: AppModel, quality: QualityModel, anchor: Date, minutes: Int) -> IncidentCase {
        let interval = IncidentCase(anchor:anchor,minutes:minutes,points:[]).window
        var points = [IncidentPoint]()
        func add(_ point: IncidentPoint) {
            if interval.contains(point.time) { points.append(point) }
        }
        for (ip,spans) in quality.history.spans {
            for span in spans where span.end >= interval.start && span.start <= interval.end {
                add(IncidentPoint(.ping,span.state == .ok ? .observed : .fault,IPv4.string(ip),
                                  at:max(interval.start,span.start),end:min(interval.end,span.end),
                                  value:interval.contains(span.start) && interval.contains(span.end) ? span.average : nil,unit:"ms"))
            }
        }
        for gap in quality.history.breaks {
            add(IncidentPoint(.ping,.gap,gap.ip.map(IPv4.string) ?? "Ping",at:gap.time))
        }
        for route in quality.history.routes { add(IncidentPoint(.routes,.change,route.text,at:route.time)) }
        for event in quality.alertCenter.book.value.events {
            guard let lane = IncidentLane(rawValue:event.source.rawValue) else { continue }
            for step in event.history {
                guard step.state == .active || step.state == .recovered else { continue }
                add(IncidentPoint(lane,step.state == .recovered ? .cleared : .fault,
                                  event.ip.map(IPv4.string) ?? event.target,at:step.date))
            }
        }
        for sample in model.clockHealth.log.value {
            let mark: IncidentMark = sample.verdict == .pass ? .observed : .clockUncertain
            add(IncidentPoint(.ntp,mark,sample.host,at:sample.time,value:sample.offset,unit:"ms",errorMS:sample.uncertainty))
        }
        for sample in model.services.log.value {
            add(IncidentPoint(sample.check.kind == .http ? .http : .dns,sample.passed ? .observed : .fault,
                              sample.check.endpoint,at:sample.time,value:sample.elapsed,unit:"ms"))
        }
        for entry in model.certificates.catalog.value {
            for record in entry.history {
                let ok = record.nameMatches && record.trusted && record.valid(at:record.time)
                add(IncidentPoint(.tls,ok ? .observed : .fault,record.service.id,at:record.time,
                                  value:Double(record.days(at:record.time)),unit:"d"))
            }
            if let failure = entry.lastFailure { add(IncidentPoint(.tls,.fault,entry.id,at:failure)) }
        }
        for sample in model.wifi.history.readings {
            let state: IncidentMark
            switch sample.event {
            case .gap: state = .gap
            case .disconnect: state = .fault
            case .reconnect: state = .cleared
            case .bssidChange,.networkChange: state = .change
            case nil: state = sample.rssi == nil ? .gap : .observed
            }
            add(IncidentPoint(.wifi,state,sample.adapter ?? "Wi-Fi",at:sample.time,value:sample.rssi.map(Double.init),unit:"dBm"))
        }
        for host in model.sortedHosts {
            guard let session = model.existingSession(host.favoriteKey) else { continue }
            if let trend = session.modbus.trend, trend.source?.siteID == model.site.id, trend.source?.ip == host.ip {
                for event in trend.events where event.end >= interval.start && event.start <= interval.end {
                    let state: IncidentMark = event.status == .paused ? .gap : event.status.failed ? .fault :
                        event.status == .recovered ? .cleared : .observed
                    add(IncidentPoint(.modbus,state,host.ip,at:max(interval.start,event.start),end:min(interval.end,event.end)))
                }
            }
            let metrics = session.snmp.metrics
            if metrics.device == model.site.key(host.favoriteKey) + "|" + host.ip {
                for def in model.metrics.saved.devices[host.favoriteKey] ?? [] {
                    for sample in metrics.series[def.id]?.points ?? [] where interval.contains(sample.time) {
                        let bad = sample.value.map { $0 > (def.limit ?? .infinity) }
                        let unit = ["ms","%","s"].contains(def.unit) ? def.unit : ""
                        add(IncidentPoint(.snmp,bad.map { $0 ? .fault : .observed } ?? .gap,
                                          host.ip,at:sample.time,value:sample.value,unit:unit))
                    }
                }
            }
        }

        let assets = model.assets.ledger.assets
        let wires = model.topology.graph.wires.filter { $0.time <= anchor }
        let graph = TopologyGraph(assets:assets,wires:wires,now:anchor)
        let ips = Dictionary(grouping:assets.flatMap { asset in
            asset.activeLinks.filter { !$0.candidate && $0.evidence.observed <= anchor }
                .map { ($0.evidence.address.description, asset.id) }
        },by:{ $0.0 })
        let impacted = Set(points.filter { $0.mark == .fault }.map(\.subject))
        let parents = Dictionary(uniqueKeysWithValues:assets.map { ($0.id,$0) })
        for subject in impacted {
            guard let links = ips[subject], links.count == 1, let device = links.first?.1 else { continue }
            for edge in wires where edge.target == device {
                guard let parent = parents[edge.port.device] else { continue }
                let name = parent.activeLinks.first { $0.evidence.observed <= anchor && !$0.candidate }?.evidence.address.description
                let verified = graph.states[edge.id] == .verified && name.flatMap { ips[$0]?.count } == 1
                add(IncidentPoint(.topology,verified ? .upstream : .inferred,subject,at:anchor,parent:name ?? parent.name))
            }
        }
        return IncidentCase(anchor:anchor,minutes:minutes,points:points)
    }
}
